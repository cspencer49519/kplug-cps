import Darwin
import ProbeCore
import WebKit
import XCTest
@testable import KPlugUI

/// The real editor page against RadioFoundry's simulated radio (tests/host/cpsSim in its source tree), through the app's
/// bridge and serial port. Needs CPS_SIM=/path/to/cpsSim.
@MainActor
final class EditorTests: XCTestCase {
    private var radio: Process?
    private var slave: Int32 = -1

    override func tearDown() async throws { radio?.terminate() }

    /// The bundled editor, in a copy whose DM-32 entry also goes by the simulator's board name.
    private func site() throws -> URL {
        let original = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("site")
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: original, to: copy)
        addTeardownBlock { try? FileManager.default.removeItem(at: copy) }
        let radios = copy.appendingPathComponent("data/radios.json")
        var list = try JSONSerialization.jsonObject(with: Data(contentsOf: radios)) as! [String: Any]
        var entries = list["radios"] as! [[String: Any]]
        let dm32 = entries.firstIndex { $0["id"] as? String == "dm32" }!
        var codeplug = entries[dm32]["codeplug"] as! [String: Any]
        codeplug["names"] = codeplug["names"] as! [String] + ["sim"]
        entries[dm32]["codeplug"] = codeplug
        list["radios"] = entries
        try JSONSerialization.data(withJSONObject: list).write(to: radios)
        return copy
    }

    private func simulatedRadio(_ arguments: [String]) throws -> String {
        guard let simulator = ProcessInfo.processInfo.environment["CPS_SIM"] else { throw XCTSkip("CPS_SIM is not set") }
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0 else { throw PortError("no pseudo-terminal") }
        let path = String(cString: ptsname(master))
        // Raw before the radio listens, so nothing is echoed.
        slave = Darwin.open(path, O_RDWR | O_NOCTTY)
        var t = termios()
        tcgetattr(slave, &t)
        cfmakeraw(&t)
        tcsetattr(slave, TCSANOW, &t)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: simulator)
        p.arguments = arguments
        p.standardInput = FileHandle(fileDescriptor: master)
        p.standardOutput = FileHandle(fileDescriptor: master)
        p.standardError = FileHandle.nullDevice
        try p.run()
        radio = p
        return path
    }

    /// The simulated radio's flash after the editor lets go of it.
    private func flashAfterwards(_ editor: EditorController, _ dump: URL) async throws -> Data {
        editor.bridge.closeAll()
        Darwin.close(slave)
        try await waitFor("the simulator's end", 20) { self.radio?.isRunning == false }
        return try Data(contentsOf: dump)
    }

    private func temporaryFile() -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bin")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    /// The simulator counts as tested firmware unless `writable` says otherwise.
    private func editor(writable: Set<Firmware> = [Firmware(board: "sim", build: "")]) async throws -> EditorController {
        let editor = EditorController(site: try site(), storage: .nonPersistent())
        editor.bridge.writable = writable
        editor.showWindow(nil)
        try await editor.load()
        try await waitFor("the toolbar", 15) { try await self.js(editor, "return !!document.querySelector('#editor .ed-group button')") as? Bool == true }
        return editor
    }

    private func js(_ editor: EditorController, _ code: String) async throws -> Any? {
        try await editor.web.callAsyncJavaScript(code, contentWorld: .page)
    }

    private func click(_ editor: EditorController, _ label: String) async throws {
        let found = try await js(editor, "const b = [...document.querySelectorAll('button')].find(b => b.textContent.trim() === '\(label)'); b?.click(); return !!b")
        XCTAssertEqual(found as? Bool, true, "no button \(label)")
    }

    private func messages(_ editor: EditorController) async throws -> String {
        try await js(editor, "return [...document.querySelectorAll('#editor .notice, dialog, .ed-status')].map(e => e.textContent).join(' / ')") as? String ?? ""
    }

    private func waitFor(_ what: String, _ seconds: TimeInterval, _ done: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while try await !done() {
            guard Date() < deadline else { throw PortError("gave up waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func testReadsTheSimulatedRadio() async throws {
        let path = try simulatedRadio(["--populate"])
        let editor = try await editor(writable: RadioSession.tested)
        editor.bridge.choosePort = { SerialPort(path: path) }
        try await read(editor)

        let file = temporaryFile()
        editor.chooseDestination = { _ in file }
        _ = try await js(editor, "document.querySelector('.ed-menu-list button').click()")
        try await waitFor("the saved file", 10) { (try? Data(contentsOf: file))?.range(of: Data("Sim 40".utf8)) != nil }

        // The simulator isn't tested firmware: an emptied codeplug, confirmed, must not reach it.
        try await click(editor, "New")
        try await confirmWrite(editor)
        try await waitFor("the refusal", 20) { try await self.messages(editor).contains("hasn't been tested") }
        try await read(editor)
    }

    private func confirmWrite(_ editor: EditorController, _ seconds: TimeInterval = 20) async throws {
        try await click(editor, "Write to Radio")
        let button = "[...document.querySelectorAll('dialog button')].find(b => b.textContent.trim() === 'Write to Radio')"
        do { try await waitFor("the write question", seconds) { try await self.js(editor, "return !!\(button)") as? Bool == true } }
        catch { throw PortError("\(error): \(try await messages(editor))") }
        _ = try await js(editor, "\(button).click()")
    }

    private func write(_ editor: EditorController, _ seconds: TimeInterval = 20) async throws {
        try await confirmWrite(editor, seconds)
        do { try await waitFor("the write", seconds) { try await self.messages(editor).contains("sent and verified") } }
        catch { throw PortError("\(error): \(try await messages(editor))") }
        XCTAssertFalse(editor.bridge.isWriting)
    }

    /// One renamed channel must change that name in the radio's flash and no other byte of the codeplug. The DM-32 has no
    /// staging area, so that is the case that matters most.
    func testWritesOneChannelAndNothingElse() async throws {
        try await writeOneChannel(["--no-staging"]) { SerialPort(path: $0) }
    }

    func testWritesOneChannelStaged() async throws {
        try await writeOneChannel([]) { SerialPort(path: $0) }
    }

    func testWritesOneChannelAsOverBluetooth() async throws {
        try await writeOneChannel(["--no-staging"]) { OneAtATime(path: $0) }
    }

    private func writeOneChannel(_ arguments: [String], _ port: @escaping (String) -> RadioPort) async throws {
        let before = temporaryFile(), after = temporaryFile()
        let untouched = try runToEnd(["--populate", "--dump", before.path] + arguments)
        XCTAssertEqual(untouched, 0)
        let path = try simulatedRadio(["--populate", "--dump", after.path] + arguments)
        let editor = try await editor()
        editor.bridge.choosePort = { port(path) }
        try await read(editor)
        let renamed = try await js(editor, """
            const td = [...document.querySelectorAll("#editor td[data-col]")].find((d) => d.textContent === "Sim 7");
            td.focus();
            td.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
            const input = document.querySelector("#editor td.editing input");
            input.value = "Changed";
            input.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
            return [...document.querySelectorAll("#editor td[data-col]")].some((d) => d.textContent === "Changed");
            """) as? Bool
        XCTAssertEqual(renamed, true)
        try await write(editor)
        try await read(editor)
        let old = [UInt8](try Data(contentsOf: before)), new = [UInt8](try await flashAfterwards(editor, after))
        let changed = (Array(0..<0x10000) + Array(0x20000..<0xE00000)).filter { old[$0] != new[$0] }
        let name = changed.first! / 16 * 16
        XCTAssertTrue(changed.count <= 7 && changed.last! - changed.first! < 7, "\(changed.count) bytes from \(hexAddress(name))")
        XCTAssertEqual(String(decoding: new[changed.first!..<(changed.first! + 7)], as: UTF8.self), "Changed")
    }

    /// The entries of the codeplug settings area (docs/spec/codeplug-settings.md): key, length, value.
    private func settings(_ image: [UInt8]) -> [Int: [UInt8]] {
        func u16(_ a: Int) -> Int { Int(image[a]) | Int(image[a + 1]) << 8 }
        var entries: [Int: [UInt8]] = [:]
        var at = 0xE000 + Int(image[0xE005])
        let end = at + u16(0xE006)
        while at + 4 <= end, end <= 0xF000 {
            entries[u16(at)] = Array(image[(at + 4)..<(at + 4 + u16(at + 2))])
            at += 4 + u16(at + 2)
        }
        return entries
    }

    private func runToEnd(_ arguments: [String]) throws -> Int32 {
        guard let simulator = ProcessInfo.processInfo.environment["CPS_SIM"] else { throw XCTSkip("CPS_SIM is not set") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: simulator)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// A backup made by `btprobe` (BACKUP=file), opened in the editor and written to a simulated radio that holds something
    /// else, as after a write gone wrong. Prints counts only.
    func testRestoresABackup() async throws {
        guard let backup = ProcessInfo.processInfo.environment["BACKUP"] else { throw XCTSkip("BACKUP is not set") }
        let wanted = try Data(contentsOf: URL(fileURLWithPath: backup)), dump = temporaryFile()
        let path = try simulatedRadio(["--populate", "--no-staging", "--dump", dump.path])
        let editor = try await editor()
        editor.bridge.choosePort = { SerialPort(path: path) }
        _ = try await editor.web.callAsyncJavaScript("""
            const files = new DataTransfer();
            files.items.add(new File([Uint8Array.from(atob(data), (c) => c.charCodeAt(0))], "backup.bin"));
            const input = [...document.querySelectorAll("input[type=file]")].find((i) => i.accept.includes(".rfcps"));
            input.files = files.files;
            input.dispatchEvent(new Event("change"));
            """, arguments: ["data": wanted.base64EncodedString()], contentWorld: .page)
        do { try await waitFor("the opened backup", 60) { try await self.messages(editor).contains("Opened") } }
        catch { return XCTFail("\(error): \(try await messages(editor))") }
        let start = Date()
        try await write(editor, 900)
        let restored = [UInt8](try await flashAfterwards(editor, dump)), want = [UInt8](wanted)
        // A compact ID database's size; what follows it in the backup is left over from older ones.
        XCTAssertEqual(Array(want[0x50000..<0x50004]), [0x49, 0x64, 0x43, 0])
        let size = (0..<4).reduce(0) { $0 | Int(want[0x5000C + $1]) << (8 * $1) }
        let databaseEnd = 0xD8000 + size - 0x40000
        // The settings area comes back with the same entries, in another order.
        XCTAssertTrue(settings(restored) == settings(want), "the settings entries differ")
        XCTAssertFalse(settings(want).isEmpty)
        // The radio's own settings block and the live VFOs stay the radio's.
        let own = [0x604B..<0x6060, 0x7590..<0x7600]
        let regions = [0x80..<0x6060, 0x7500..<0xB000, 0x20000..<0x211A0, 0x50000..<0x90000, 0x9B000..<0xAEE60, 0xD8000..<databaseEnd]
        var wrong: [Int: Int] = [:]
        for r in regions { for a in r where restored[a] != want[a] && !own.contains(where: { $0.contains(a) }) { wrong[a & ~0xFFF, default: 0] += 1 } }
        print("RESTORED in \(Int(Date().timeIntervalSince(start))) s; differing bytes by block:",
              wrong.sorted { $0.key < $1.key }.map { "\(hexAddress($0.key)): \($0.value)" })
        XCTAssertEqual(wrong, [:])
    }

    private func read(_ editor: EditorController) async throws {
        try await click(editor, "Read from Radio")
        do {
            try await waitFor("the read", 60) { try await self.messages(editor).contains("Channels: 40. Contacts: 1.") }
        } catch { XCTFail("\(error): \(try await messages(editor))") }
        if let path = ProcessInfo.processInfo.environment["SNAPSHOT"] {
            let image = try await editor.web.takeSnapshot(configuration: nil)
            try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
    }

    /// A real radio on a USB cable: RADIO_PORT=/dev/cu.... Reads only, skips the DMR ID database and prints counts.
    func testReadsARealRadio() async throws {
        guard let path = ProcessInfo.processInfo.environment["RADIO_PORT"] else { throw XCTSkip("RADIO_PORT is not set") }
        let editor = try await editor()
        editor.bridge.choosePort = { SerialPort(path: path) }
        let start = Date()
        try await click(editor, "Read from Radio")
        do {
            try await waitFor("the read", 240) {
                _ = try await self.js(editor, "[...document.querySelectorAll('dialog button')].find(b => /without|skip/i.test(b.textContent))?.click()")
                let text = try await self.messages(editor)
                if text.contains("Report a Problem") { throw PortError("the read failed") }
                return text.contains("Read from the")
            }
        } catch { XCTFail("\(error): \(try await messages(editor))") }
        print("REAL RADIO:", try await messages(editor), "in \(Int(Date().timeIntervalSince(start))) s")
    }

    func testOtherRequestsAndTheWebAreBlocked() async throws {
        let path = try simulatedRadio(["--populate"])
        let editor = try await editor()
        editor.bridge.choosePort = { SerialPort(path: path) }
        let refused = try await js(editor, """
            const p = await navigator.serial.requestPort(); await p.open({ baudRate: 115200 });
            const w = p.writable.getWriter();
            try { await w.write(new Uint8Array([0x58, 3])); return "sent"; } catch (e) { return e.message; }
            """) as? String
        XCTAssertTrue(refused?.contains("did not send") == true, refused ?? "nil")
        let web = try await js(editor, "try { await fetch('https://example.com/', { mode: 'no-cors' }); return 'reached'; } catch (e) { return 'blocked'; }") as? String
        XCTAssertEqual(web, "blocked")
    }

    func testTheProgressBarHasItsTexts() async throws {
        let editor = try await editor()
        let text = try await js(editor, """
            const app = document.querySelector('script[src*="/editor/app.js"]').src;
            const { progressBar } = await import(new URL("../flasher/dom.js", app).href);
            const bar = progressBar();
            document.body.append(bar.el);
            bar.set(1, 2);
            await new Promise((done) => setTimeout(done, 6000));
            return bar.el.textContent;
            """) as? String ?? ""
        XCTAssertTrue(text.contains("Keep the radio connected"), text)
        XCTAssertTrue(text.contains("Waiting for the radio ("), text)
        XCTAssertFalse(text.contains("flash."), text)
    }

    func testCancellingThePickerIsNotAnError() async throws {
        let editor = try await editor()
        try await click(editor, "Read from Radio")
        try await Task.sleep(for: .seconds(1))
        let text = try await messages(editor)
        XCTAssertEqual(text, "codeplug · No unsaved changes")
    }
}

/// A USB port that behaves like the Bluetooth adapter: it takes one request at a time.
@MainActor
private final class OneAtATime: RadioPort {
    private let port: SerialPort
    let oneAtATime = true
    var onData: (([UInt8]) -> Void)? { get { port.onData } set { port.onData = newValue } }
    var onLost: ((String) -> Void)? { get { port.onLost } set { port.onLost = newValue } }

    init(path: String) { port = SerialPort(path: path) }
    func open(baud: Int) async throws { try await port.open(baud: baud) }
    func close() { port.close() }
    func write(_ bytes: [UInt8]) async throws {
        XCTAssertLessThanOrEqual(DebugLink.frames(in: bytes).count, 1)
        try await port.write(bytes)
    }
}
