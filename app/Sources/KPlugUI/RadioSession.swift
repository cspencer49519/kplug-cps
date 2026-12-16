import Foundation
import ProbeCore

/// One port the page uses: checks what it sends, and knows which firmware answers and whether a write is under way.
@MainActor
final class RadioSession {
    /// Firmware that codeplugs may be written to: each was tried with this app. A new build is added after a one-channel
    /// write to it was read back and checked.
    static let tested: Set<Firmware> = [Firmware(board: "DM-32UV", build: "11fd0ff8-p25p2")]

    /// From the first write request until the radio was told to load the codeplug or to drop the write.
    private(set) var isWriting = false

    private let port: RadioPort
    private let writable: Set<Firmware>
    /// From the last VERSION answer; the editor asks again before each write, so a swapped radio is noticed.
    private var firmware: Firmware?
    private var awaited: (sequence: UInt8, version: Bool)?
    private var received: [UInt8] = []
    private var reply: CheckedContinuation<Bool, Never>?

    init(_ port: RadioPort, writable: Set<Firmware>) {
        self.port = port
        self.writable = writable
    }

    func open(baud: Int) async throws {
        firmware = nil
        try await port.open(baud: baud)
    }

    func close() {
        port.close()
        ended()
    }

    /// The port is closed or lost.
    func ended() {
        isWriting = false
        firmware = nil
        answer(false)
    }

    func send(_ bytes: [UInt8]) async throws {
        let requests: [RadioGuard.Request]
        do { requests = try RadioGuard.requests(in: bytes) } catch {
            throw PortError("The app blocked \((error as? RadioGuard.Refusal)?.what ?? "a request") and did not send it", name: "OperationError")
        }
        if requests.contains(where: \.writes) { try checkFirmware() }
        if requests.contains(where: { $0.kind == .begin }) { isWriting = true }

        if port.oneAtATime, requests.count > 1 {
            for r in requests { try await sendAndWait(r) }
        } else {
            let version = requests.last { $0.kind == .version }
            if version != nil { firmware = nil }
            expect(version)
            try await port.write(bytes)
        }
        if requests.last?.kind == .end { isWriting = false }
    }

    func arrived(_ bytes: [UInt8]) {
        guard let awaited else { return }
        received += bytes
        guard let frame = DebugLink.frames(in: received).first(where: { $0.sequence == awaited.sequence && $0.command >= 0x80 })
        else { return }
        if awaited.version, frame.command == 0x82, frame.payload.first == 0 {
            firmware = Firmware(version: String(decoding: frame.payload.dropFirst(), as: UTF8.self))
        }
        expect(nil)
        answer(true)
    }

    private func checkFirmware() throws {
        if let firmware, writable.contains(firmware) { return }
        let runs = firmware.map { "\($0.board), build \($0.build.isEmpty ? "unknown" : $0.build)" } ?? "unknown firmware"
        throw PortError("This app hasn't been tested writing to this radio's firmware (\(runs)), so it wrote nothing", name: "OperationError")
    }

    /// The adapter's own buffer is of unknown size, so a burst goes out one request at a time. Only DATA comes in
    /// bursts, and the radio takes a repeated DATA as a repeat (cps-fast.md 3.4).
    private func sendAndWait(_ request: RadioGuard.Request) async throws {
        for _ in 0..<(request.kind == .data ? 3 : 1) {
            expect(request)
            try await port.write(request.bytes)
            if awaited == nil { return }
            let timeout = Task { [weak self] in
                try await Task.sleep(for: .seconds(1))
                self?.answer(false)
            }
            let answered = await withCheckedContinuation { reply = $0 }
            timeout.cancel()
            if answered { return }
        }
        throw PortError("The radio stopped answering.")
    }

    private func expect(_ request: RadioGuard.Request?) {
        awaited = request.flatMap { r in r.sequence.map { ($0, r.kind == .version) } }
        received = []
    }

    private func answer(_ came: Bool) {
        reply?.resume(returning: came)
        reply = nil
    }
}
