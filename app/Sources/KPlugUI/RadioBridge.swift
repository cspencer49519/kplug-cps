import AppKit
import WebKit

/// Gives the editor page the part of the Web Serial API it uses (`navigator.serial`), which WebKit doesn't have.
@MainActor
final class RadioBridge: NSObject, WKScriptMessageHandlerWithReply {
    /// Asks for a port; nil when the user cancels.
    var choosePort: () async -> RadioPort? = { nil }
    weak var web: WKWebView?

    /// Firmware that may be written to.
    var writable = RadioSession.tested
    var isWriting: Bool { sessions.values.contains(where: \.isWriting) }

    private var sessions: [Int: RadioSession] = [:]
    private var nextID = 1
    private var activity: NSObjectProtocol?

    static let script = """
    (() => {
        const ask = (m) => webkit.messageHandlers.radio.postMessage(m).catch((e) => {
            const text = String(e?.message ?? e), at = text.indexOf("|");
            throw new DOMException(at < 0 ? text : text.slice(at + 1), at < 0 ? "NetworkError" : text.slice(0, at));
        });
        const bytes = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
        const ports = new Map();
        class Port {
            constructor(id) { this.id = id; this.readable = null; this.writable = null; this.control = null; }
            getInfo() { return {}; }
            async open({ baudRate }) {
                if (this.readable) throw new DOMException("The port is already open.", "InvalidStateError");
                await ask({ op: "open", port: this.id, baud: baudRate });
                this.readable = new ReadableStream({ start: (c) => { this.control = c; }, cancel: () => { this.control = null; } });
                this.writable = new WritableStream({ write: (chunk) => ask({ op: "write", port: this.id, data: btoa(String.fromCharCode(...chunk)) }) });
            }
            async close() {
                if (this.readable?.locked || this.writable?.locked) throw new DOMException("A stream of the port is locked.", "InvalidStateError");
                try { this.control?.close(); } catch { /* already ended */ }
                this.control = this.readable = this.writable = null;
                await ask({ op: "close", port: this.id });
            }
        }
        Object.defineProperty(window, "__radio", { value: {
            data(id, text) { ports.get(id)?.control?.enqueue(bytes(text)); },
            lost(id, message) {
                const p = ports.get(id), control = p?.control;
                if (!p) return;
                p.control = p.readable = p.writable = null;
                control?.error(new DOMException(message, "NetworkError"));
            },
        } });
        Object.defineProperty(navigator, "serial", { value: {
            async requestPort() {
                const id = await ask({ op: "request" });
                ports.set(id, new Port(id));
                return ports.get(id);
            },
            async getPorts() { return []; },
            addEventListener() {},
            removeEventListener() {},
        } });
    })();
    """

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == SiteHandler.scheme,
              let body = message.body as? [String: Any], let op = body["op"] as? String
        else { return (nil, "SecurityError|Not allowed.") }
        do {
            return (try await handle(op, body), nil)
        } catch {
            let e = error as? PortError ?? PortError(error.localizedDescription)
            return (nil, "\(e.name)|\(e.message)")
        }
    }

    private func handle(_ op: String, _ body: [String: Any]) async throws -> Any? {
        if op == "request" {
            guard let port = await choosePort() else { throw PortError("No port was chosen.", name: "NotFoundError") }
            let id = nextID
            nextID += 1
            let session = RadioSession(port, writable: writable)
            sessions[id] = session
            port.onData = { [weak self, weak session] in
                session?.arrived($0)
                self?.send("data", id, Data($0).base64EncodedString())
            }
            port.onLost = { [weak self, weak session] in
                session?.ended()
                self?.send("lost", id, $0)
                self?.updateActivity(open: false)
            }
            return id
        }
        guard let id = body["port"] as? Int, let session = sessions[id] else { throw PortError("The port is gone.") }
        switch op {
        case "open":
            try await session.open(baud: body["baud"] as? Int ?? 115_200)
            updateActivity(open: true)
        case "write":
            guard let text = body["data"] as? String, let data = Data(base64Encoded: text) else { throw PortError("Bad data.") }
            try await session.send([UInt8](data))
        case "close":
            session.close()
            updateActivity(open: false)
        default:
            throw PortError("Unknown request.")
        }
        return nil
    }

    func closeAll() {
        sessions.values.forEach { $0.close() }
        sessions = [:]
        updateActivity(open: false)
    }

    private func send(_ function: String, _ id: Int, _ text: String) {
        web?.callAsyncJavaScript("window.__radio?.[name](id, text)", arguments: ["name": function, "id": id, "text": text],
                                 in: nil, in: .page, completionHandler: nil)
    }

    /// A transfer can take minutes: the Mac must not slow the app down or sleep meanwhile.
    private func updateActivity(open: Bool) {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = open ? ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Connected to a radio") : nil
    }
}
