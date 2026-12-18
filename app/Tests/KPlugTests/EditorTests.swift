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
    private func editor(writable: Set<Firmware> = [Firmware(board: "sim", build: "")], data: URL? = nil) async throws -> EditorController {
        let editor = EditorController(site: try site(), data: data, storage: .nonPersistent())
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
        let page = try await js(editor, "return document.documentElement.outerHTML") as? String ?? ""
        for donation in ["ko-fi", "boosty", "throne", "Buy me a coffee", "support-thanks"] {
            XCTAssertFalse(page.localizedCaseInsensitiveContains(donation), donation)
        }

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

    /// Public Safety on the channel table: the ticked channels go in receive-only and at low power, with their zones, the
    /// channels already there stay as they were, and the radio takes them.
    func testAddsPublicSafetyChannels() async throws {
        let path = try simulatedRadio(["--populate", "--no-staging"])
        let editor = try await editor()
        editor.bridge.choosePort = { SerialPort(path: path) }
        try await read(editor)
        try await watchModel(editor)
        let before = try await table(editor, "channels")
        var asked: PublicSafetyRequest?
        var plan: ChannelPlan?
        editor.safety.choose = { request in
            asked = request
            let search = PublicSafetySearch(data: PublicSafetyTests.data, request: request)
            search.zip = "80202"
            search.update()
            plan = search.plan
            return plan
        }
        try await click(editor, "Public Safety…")
        try await waitFor("the channels", 10) { try await self.messages(editor).contains("receive-only channels") }
        XCTAssertEqual(asked?.room, 1024 - 40)
        XCTAssertTrue(asked?.channels.contains("Sim 7") == true)
        let added = try XCTUnwrap(plan).channels
        XCTAssertGreaterThan(added.count, Interop.channels.count)
        let said = try await messages(editor)
        XCTAssertFalse(said.contains("problems"), said)

        let after = try await table(editor, "channels")
        XCTAssertEqual(Array(after.dropFirst().prefix(40)), Array(before.dropFirst()), "the channels already there are unchanged")
        let header = after[0], fresh = after.dropFirst(41)
        XCTAssertEqual(fresh.count, added.count)
        let name = header.firstIndex(of: "Name")!, rxOnly = header.firstIndex(of: "RX Only")!, power = header.firstIndex(of: "Power")!
        XCTAssertEqual(fresh.map { $0[name] }, added.map(\.name))
        XCTAssertTrue(fresh.allSatisfy { $0[rxOnly] == "Yes" && $0[power] == "Low" }, "receive-only at low power")
        let zones = try await table(editor, "zones").dropFirst().map { $0[0] }
        XCTAssertTrue(zones.contains("Interop") && zones.contains("Fire 80202"), zones.joined(separator: ", "))

        let zonesFirst = try await table(editor, "zones")
        // Again: everything is in the codeplug now, so nothing more goes in; the page's keys are the app's.
        var second: PublicSafetyRequest?
        var again: ChannelPlan?
        editor.safety.choose = { request in
            second = request
            let search = PublicSafetySearch(data: PublicSafetyTests.data, request: request)
            search.zip = "80202"
            search.update()
            XCTAssertTrue(search.ticked.isEmpty, "every row is in the codeplug already")
            XCTAssertTrue(search.plan.channels.isEmpty)
            search.setAllowDuplicates(true)
            again = search.plan
            return again
        }
        try await click(editor, "Public Safety…")
        try await waitFor("the copies", 10) {
            guard second != nil else { return false }
            return try await self.table(editor, "channels").count - 1 > 40 + added.count
        }
        let keys = Set(try XCTUnwrap(second).existing.map(\.key))
        XCTAssertTrue(added.allSatisfy { keys.contains($0.candidate.key) }, "the page and the app agree on what makes channels the same")
        let doubled = try await table(editor, "channels").count - 1
        let copies = try XCTUnwrap(again).channels.count
        XCTAssertGreaterThanOrEqual(copies, added.count, "Allow Duplicates adds them again, and the ones that were the same as another")
        XCTAssertEqual(doubled, 40 + added.count + copies)
        let names = try await table(editor, "channels").dropFirst().map { $0[1] }
        XCTAssertEqual(Set(names).count, doubled, "never two channels of one name")

        // Duplicates: the copies go, and each zone keeps its channels.
        let zonesBefore = try await table(editor, "zones")
        editor.safety.chooseDuplicates = { request in
            let finder = DuplicateFinder(request: request)
            XCTAssertEqual(finder.remove.count, copies)
            return (Array(finder.remove), false)
        }
        try await click(editor, "Duplicates…")
        try await waitFor("the removal", 10) { try await self.messages(editor).contains("Removed \(copies) duplicate channels") }
        let left = try await table(editor, "channels")
        XCTAssertEqual(Array(left.dropFirst()), Array(after.dropFirst()), "the first of each group stays, and only it")
        let zonesAfter = try await table(editor, "zones")
        XCTAssertEqual(Array(zonesAfter.prefix(zonesFirst.count)), zonesFirst, "the zones there before are as they were")
        XCTAssertEqual(zonesAfter.count, zonesBefore.count)
        XCTAssertFalse(zonesAfter.dropFirst().contains { $0[1].isEmpty }, "no zone is left empty: they hold the channels that stay")

        try await write(editor)
        try await read(editor, channels: 40 + added.count)
    }

    /// Repeaters on the channel table: each mode's codes and tones go in, amateur ones may transmit, and the radio takes them.
    func testAddsRepeaters() async throws {
        let path = try simulatedRadio(["--populate", "--no-staging"])
        let editor = try await editor()
        editor.bridge.choosePort = { SerialPort(path: path) }
        try await read(editor)
        try await watchModel(editor)
        let repeaters = [
            Repeater(id: "a", callsign: "N0AAA", city: "Denver", rx: 446_800_000, tx: 441_800_000, mode: .dmr, colorCode: 7, source: "t"),
            Repeater(id: "b", callsign: "N0CCC", city: "Aurora", rx: 449_125_000, tx: 444_125_000, mode: .p25, nac: "293", source: "t"),
            Repeater(id: "c", callsign: "N0DDD", city: "Boulder", rx: 446_912_500, tx: 441_912_500, mode: .nxdn96, ran: 1, source: "t"),
            Repeater(id: "d", callsign: "", name: "W0FM", rx: 146_940_000, tx: 146_340_000, mode: .wideFM, rxTone: "100.0", txTone: "100.0", source: "t"),
            Repeater(id: "e", callsign: "", name: "GMRS 20", rx: 462_675_000, tx: 467_675_000, mode: .wideFM, txTone: "D023N", source: "t"),
        ]
        var plan: ChannelPlan?
        editor.safety.chooseRepeaters = { request in
            plan = ChannelPlan(repeaters.compactMap(\.candidate), zip: "80202", takenChannels: request.channels,
                               takenZones: request.zones, room: request.room)
            return plan
        }
        try await click(editor, "Repeaters…")
        try await waitFor("the channels", 10) { try await self.messages(editor).contains("repeater channels") }
        let said = try await messages(editor)
        XCTAssertFalse(said.contains("problems"), said)
        let rows = try await table(editor, "channels"), header = rows[0]
        func value(_ name: String, _ column: String) -> String {
            rows.first { $0[header.firstIndex(of: "Name")!] == name }.map { $0[header.firstIndex(of: column)!] } ?? "missing"
        }
        XCTAssertEqual(value("N0AAA Denver", "Color Code"), "7")
        XCTAssertEqual(value("N0AAA Denver", "TX Frequency (MHz)"), "441.800")
        XCTAssertEqual(value("N0CCC Aurora", "RX NAC"), "293")
        XCTAssertEqual(value("N0DDD Boulder", "RX RAN"), "1")
        XCTAssertEqual(value("W0FM", "TX Tone"), "100.0")
        XCTAssertEqual(value("W0FM", "RX Only"), "No")
        XCTAssertEqual(value("GMRS 20", "RX Only"), "Yes")
        XCTAssertEqual(value("GMRS 20", "TX Tone"), "D023N")
        let zones = try await table(editor, "zones").dropFirst().map { $0[0] }
        XCTAssertTrue(Set(["DMR Rptrs 80202", "P25 Rptrs 80202", "NXDN Rptrs 80202", "FM Rptrs 80202", "GMRS 80202"]).isSubset(of: zones),
                      zones.joined(separator: ", "))
        var again: PublicSafetyRequest?
        editor.safety.chooseRepeaters = { again = $0; return nil }
        try await click(editor, "Repeaters…")
        try await waitFor("the request", 10) { again != nil }
        let keys = Set(try XCTUnwrap(again).existing.map(\.key))
        for c in try XCTUnwrap(plan).channels where !c.candidate.rxOnly || c.candidate.mode != .wideFM {
            XCTAssertTrue(keys.contains(c.candidate.key), "\(c.name): \(c.candidate.key) is not among \(keys.filter { $0.hasPrefix(String(c.candidate.rx)) })")
        }
        try await write(editor)
        try await read(editor, channels: 45)
    }

    /// A test-only part of the editor that keeps its interface where the test can reach it.
    private func watchModel(_ editor: EditorController) async throws {
        _ = try await js(editor, """
            const base = document.querySelector('script[src*="/editor/app.js"]').src;
            const { register } = await import(new URL("./extensions.js", base).href);
            register({ tableActions: (tab, api) => { window.__test = api; return []; } });
            document.querySelector(".ed-tabs [aria-selected=true]")?.click();
            """)
    }

    /// One of the editor's tables, as its CSV export has it.
    private func table(_ editor: EditorController, _ name: String) async throws -> [[String]] {
        let rows = try await editor.web.callAsyncJavaScript("""
            const base = document.querySelector('script[src*="/editor/app.js"]').src;
            const { exportTable, parse } = await import(new URL("../codeplug/csv.js", base).href);
            return parse(exportTable(window.__test.model, name));
            """, arguments: ["name": name], contentWorld: .page) as? [[String]]
        return try XCTUnwrap(rows)
    }

    // MARK: Pictures for the README

    /// The README's screenshots: SHOTS=/folder, with CPS_SIM. A made-up codeplug on the simulated radio, in the light and
    /// the dark appearance.
    func testScreenshots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { throw XCTSkip("SHOTS is not set") }
        for dark in [false, true] {
            try await screenshots(URL(fileURLWithPath: folder), dark: dark)
            radio?.terminate()
            Darwin.close(slave)
        }
    }

    private func screenshots(_ folder: URL, dark: Bool) async throws {
        let path = try simulatedRadio(["--populate", "--no-staging"])
        NSApplication.shared.setActivationPolicy(.accessory)
        let editor = try await editor(data: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("data"))
        let window = editor.window!
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(NSSize(width: 1180, height: 700))
        window.orderFrontRegardless()
        editor.bridge.choosePort = { SerialPort(path: path) }
        try await click(editor, "New")
        for (name, text) in Demo.files { try await openText(editor, name, text) }
        try await confirmWrite(editor)
        try await waitFor("the write", 60) { try await self.messages(editor).contains("sent and verified") }
        try await click(editor, "Read from Radio")
        try await waitFor("the read", 60) { try await self.messages(editor).contains("Contacts: 8") }
        let suffix = dark ? "-dark" : ""
        try await shoot(editor, folder, "channels" + suffix)
        _ = try await js(editor, "document.querySelectorAll('.ed-dismiss').forEach((b) => b.click())")
        for tab in ["Zones", "Contacts", "Radio"] {
            try await show(editor, tab)
            try await shoot(editor, folder, tab.lowercased() + suffix)
        }
        try await show(editor, "Channels")
        _ = try await js(editor, """
            const td = [...document.querySelectorAll("#editor td[data-col]")].find((d) => d.textContent === "Hotspot TG 91");
            td.focus();
            td.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
            const input = document.querySelector("#editor td.editing input");
            input.value = "Hotspot World";
            input.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
            """)
        try await click(editor, "Write to Radio")
        try await waitFor("the question", 20) { try await self.js(editor, "return !![...document.querySelectorAll('dialog button')].find(b => b.textContent.trim() === 'Write to Radio')") as? Bool == true }
        try await shoot(editor, folder, "write" + suffix)
        _ = try await js(editor, "[...document.querySelectorAll('dialog button')].find(b => b.textContent.trim() === 'Cancel').click()")
        // The repeater search, with made-up RadioID answers.
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: saved) }
        editor.radioID = RadioIDRepeaters(folder: saved)
        editor.radioID.fetch = { try RepeaterTests.answer($0) }
        UserDefaults.standard.set("80202", forKey: "PublicSafetyZIP")
        try await click(editor, "Repeaters…")
        try await waitFor("the search", 10) { window.attachedSheet != nil }
        try await Task.sleep(for: .seconds(1.5))
        try await shoot(editor, folder, "repeaters" + suffix)
        window.endSheet(window.attachedSheet!)
        // Duplicates: two channels copied with the editor's own Duplicate button.
        for name in ["2m Calling", "NOAA WX1"] {
            _ = try await js(editor, "[...document.querySelectorAll('#editor tbody tr')].find((r) => r.textContent.includes('\(name)'))?.querySelector('input[type=checkbox]')?.click()")
            try await click(editor, "Duplicate")
            _ = try await js(editor, "document.querySelectorAll('#editor tbody input[type=checkbox]:checked').forEach((c) => c.click())")
        }
        try await click(editor, "Duplicates…")
        try await waitFor("the duplicates", 10) { window.attachedSheet != nil }
        try await shoot(editor, folder, "duplicates" + suffix)
        window.endSheet(window.attachedSheet!)
        // The public safety search, for a ZIP code in Denver.
        UserDefaults.standard.set("80202", forKey: "PublicSafetyZIP")
        try await click(editor, "Public Safety…")
        try await waitFor("the search", 10) { window.attachedSheet != nil }
        try await shoot(editor, folder, "public-safety" + suffix)
        window.endSheet(window.attachedSheet!)
        editor.bridge.closeAll()
        window.close()
    }

    private func openText(_ editor: EditorController, _ name: String, _ text: String) async throws {
        _ = try await editor.web.callAsyncJavaScript("""
            const files = new DataTransfer();
            files.items.add(new File([text], name));
            const input = [...document.querySelectorAll("input[type=file]")].find((i) => i.accept.includes(".rfcps"));
            input.files = files.files;
            input.dispatchEvent(new Event("change"));
            """, arguments: ["name": name, "text": text], contentWorld: .page)
        try await waitFor(name, 10) { try await self.messages(editor).contains("Imported \(name)") }
    }

    private func show(_ editor: EditorController, _ tab: String) async throws {
        _ = try await js(editor, "[...document.querySelectorAll('.ed-tabs button')].find((b) => b.textContent.startsWith('\(tab)'))?.click()")
    }

    /// The window and its sheet as they are on screen, shadow included.
    private func shoot(_ editor: EditorController, _ folder: URL, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(600))
        typealias Make = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let make = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"), to: Make.self)
        let mine = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }
        var ids = mine.compactMap { ($0[kCGWindowNumber as String] as? Int).map { UnsafeRawPointer(bitPattern: $0) } }
        let list = CFArrayCreate(nil, &ids, ids.count, nil)!
        guard let image = make(.null, list, 1 << 3)?.takeRetainedValue() else { throw PortError("no picture of \(name)") }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent(name + ".png"))
    }

    private func read(_ editor: EditorController, channels: Int = 40) async throws {
        try await click(editor, "Read from Radio")
        do {
            try await waitFor("the read", 60) { try await self.messages(editor).contains("Channels: \(channels). Contacts: 1.") }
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

/// A made-up codeplug for the README's pictures: simplex, repeaters, a hotspot and receive-only channels.
private enum Demo {
    static let files: [(String, String)] = [
        ("contacts.csv", """
            Number,Name,ID,Call Type
            1,Worldwide,91,Group
            2,Europe,92,Group
            3,North America,93,Group
            4,USA Nationwide,3100,Group
            5,Local,9,Group
            6,TAC 310,310,Group
            7,Simplex,99,Group
            8,Parrot,9990,Private

            """),
        ("channels.csv", """
            Number,Name,Mode,RX Frequency (MHz),TX Frequency (MHz),Power,Bandwidth (kHz),RX Tone,TX Tone,Color Code,Timeslot,TX Contact,RX Only
            1,2m Calling,FM,146.52,146.52,High,25,,,,,,No
            2,70cm Calling,FM,446,446,High,25,,,,,,No
            3,2m Repeater,FM,146.94,146.34,High,25,,100.0,,,,No
            4,70cm Repeater,FM,442.1,447.1,High,25,100.0,100.0,,,,No
            5,Hotspot TG 91,DMR,433.55,433.55,Low,12.5,,,1,2,Worldwide,No
            6,Hotspot TG 93,DMR,433.55,433.55,Low,12.5,,,1,2,North America,No
            7,Hotspot Parrot,DMR,433.55,433.55,Low,12.5,,,1,2,Parrot,No
            8,Repeater Local,DMR,443.45,448.45,High,12.5,,,1,2,Local,No
            9,Repeater USA,DMR,443.45,448.45,High,12.5,,,1,1,USA Nationwide,No
            10,Repeater TAC,DMR,443.45,448.45,High,12.5,,,1,1,TAC 310,No
            11,DMR Simplex,DMR,441,441,High,12.5,,,1,1,Simplex,No
            12,ISS Downlink,FM,145.8,145.8,Low,25,,,,,,Yes
            13,NOAA WX1,FM,162.55,162.55,Low,25,,,,,,Yes
            14,NOAA WX2,FM,162.4,162.4,Low,25,,,,,,Yes
            15,NOAA WX3,FM,162.475,162.475,Low,25,,,,,,Yes
            16,Marine 16,FM,156.8,156.8,Low,25,,,,,,Yes

            """),
        ("zones.csv", """
            Name,Channels
            Simplex,2m Calling|70cm Calling|DMR Simplex
            Repeaters,2m Repeater|70cm Repeater|Repeater Local|Repeater USA|Repeater TAC
            Hotspot,Hotspot TG 91|Hotspot TG 93|Hotspot Parrot
            Listen,ISS Downlink|NOAA WX1|NOAA WX2|NOAA WX3|Marine 16

            """),
    ]
}
