import ProbeCore
import XCTest
@testable import KPlugUI

final class RadioGuardTests: XCTestCase {
    private func frame(_ command: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
        DebugLink.frame(command: command, sequence: 7, payload: payload)
    }

    private func block(_ address: Int) -> [UInt8] {
        frame(0x1C, [4] + (0..<4).map { UInt8(address >> (8 * $0) & 0xFF) } + [2, 0, 0, 1, 2, 3, 4])
    }

    private func kinds(_ bytes: [UInt8]) -> [RadioGuard.Request.Kind]? { try? RadioGuard.requests(in: bytes).map(\.kind) }

    func testReadsAreNotWrites() throws {
        let reads: [[UInt8]] = [
            frame(0x02), frame(0x0B), frame(0x0F, [0]), frame(0x1C, [8]),
            frame(0x1C, [0]), frame(0x1C, [1, 0, 0, 0, 0, 16]), frame(0x1C, [2, 0, 0, 2, 0, 0, 0]),
            [0x52, 9, 0, 0, 0, 0, 0, 46], [0x52, 1, 0, 0x70, 0, 0, 0x10, 0],
            frame(0x02) + frame(0x0B),
        ]
        for r in reads { XCTAssertFalse(try RadioGuard.requests(in: r).contains(where: \.writes), hex(r)) }
    }

    func testEveryCodeplugWriteCountsAsOne() {
        XCTAssertEqual(kinds(frame(0x1C, [3, 0])), [.begin])
        XCTAssertEqual(kinds(block(0x3000)), [.otherWrite])
        XCTAssertEqual(kinds(frame(0x1C, [5, 0, 0, 1]) + frame(0x1C, [5, 1, 0, 1])), [.data, .data])
        XCTAssertEqual(kinds(frame(0x1C, [6])), [.otherWrite])
        XCTAssertEqual(kinds(frame(0x1C, [7])), [.otherWrite])
        XCTAssertEqual(kinds(frame(0x1C, [9])), [.end])
        XCTAssertEqual(kinds([0x43, 5]), [.end])
        for kind in [RadioGuard.Request.Kind.begin, .data, .end, .otherWrite] {
            XCTAssertTrue(RadioGuard.Request(bytes: [], kind: kind).writes)
        }
    }

    func testBlocksOutsideTheCodeplugAreRefused() {
        for a in [0, 0x6000, 0xF000, 0x20000, 0x21000, 0x50000, 0x9B000, 0xAE000, 0xD8000, 0x7FF000] {
            XCTAssertNotNil(kinds(block(a)), hexAddress(a))
        }
        for a in [0x10000, 0x11000, 0x1F000, 0x22000, 0x4F000, 0x90000, 0xAF000, 0xD7000, 0x800000, 0xFFFFF000, 0x3001] {
            XCTAssertNil(kinds(block(a)), hexAddress(a))
        }
    }

    func testOnlyTheKnownCommandsPass() {
        XCTAssertEqual((UInt8(0)...255).filter { kinds(frame($0, [0])) != nil }, [0x01, 0x02, 0x0B, 0x0F, 0x1C])
        // Operation 4 needs its block; 10 is the read behind a PIN, which can hide any other.
        XCTAssertEqual((UInt8(0)...255).filter { kinds(frame(0x1C, [$0])) != nil }, [0, 1, 2, 3, 5, 6, 7, 8, 9])
        XCTAssertNil(kinds(frame(0x1C)))
    }

    func testOtherWaysToChangeTheRadioAreRefused() {
        let writes: [[UInt8]] = [
            [], [0x58, 1, 0, 7, 0], [0x58, 3], [0x43], [0x43, 6, 0], [0x57, 1, 0, 0, 0, 0, 0, 0],
            frame(0x0F, [2, 1, 2, 3, 4]),                       // claim the storage
            frame(0x02) + [0x43, 6, 0],                         // hidden behind a permitted request
            [0x52, 9, 0, 0, 0, 0, 0, 46, 0x58, 3],
            [0x52, 9, 0, 0], Array(frame(0x02).dropLast()),     // cut short
            [0x52, 10, 0, 0, 0, 0, 0, 46],
        ]
        for w in writes { XCTAssertNil(kinds(w), hex(w)) }
        var damaged = frame(0x1C, [2, 0, 0, 2, 0, 0, 0])
        damaged[6] = 4
        XCTAssertNil(kinds(damaged))
    }

    func testFirmwareFromItsVersionAnswer() {
        XCTAssertEqual(Firmware(version: "proto=1\nboard=DM-32UV\ngit=11fd0ff8-p25p2\nfeatures=FM,DMR\n\0"),
                       Firmware(board: "DM-32UV", build: "11fd0ff8-p25p2"))
        XCTAssertNil(Firmware(version: "git=11fd0ff8-p25p2\n"))
    }
}

/// A port without a radio: records what is sent and answers as told.
@MainActor
private final class FakePort: RadioPort {
    var onData: (([UInt8]) -> Void)?
    var onLost: ((String) -> Void)?
    let oneAtATime: Bool
    var sent: [[UInt8]] = []
    var respond: ([UInt8]) -> [UInt8]? = { _ in nil }

    init(oneAtATime: Bool) { self.oneAtATime = oneAtATime }
    func open(baud: Int) async throws {}
    func close() {}
    func write(_ bytes: [UInt8]) async throws {
        sent.append(bytes)
        if let answer = respond(bytes) { DispatchQueue.main.async { MainActor.assumeIsolated { self.onData?(answer) } } }
    }
}

@MainActor
final class RadioSessionTests: XCTestCase {
    private let firmware = Firmware(board: "DM-32UV", build: "good")
    private let begin = DebugLink.frame(command: 0x1C, sequence: 9, payload: [3, 0])

    private func session(_ port: FakePort, version: String?) async throws -> RadioSession {
        let session = RadioSession(port, writable: [firmware])
        port.onData = { session.arrived($0) }
        try await session.open(baud: 115_200)
        if let version {
            try await session.send(DebugLink.frame(command: 0x02, sequence: 1))
            session.arrived(DebugLink.frame(command: 0x82, sequence: 1, payload: [0] + Array(version.utf8)))
        }
        port.sent = []
        return session
    }

    private func failure(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? PortError)?.message }
    }

    func testOnlyTestedFirmwareIsWrittenTo() async throws {
        for version in [nil, "board=DM-32UV\ngit=other\n", "board=DM-1702\ngit=good\n", "git=good\n"] {
            let port = FakePort(oneAtATime: false)
            let s = try await session(port, version: version)
            let message = await failure { try await s.send(self.begin) }
            XCTAssertTrue(message?.contains("hasn't been tested") == true, version ?? "nil")
            XCTAssertEqual(port.sent, [])
            XCTAssertFalse(s.isWriting)
        }
    }

    func testAWriteLastsFromBeginToTheReload() async throws {
        let port = FakePort(oneAtATime: false)
        let s = try await session(port, version: "board=DM-32UV\ngit=good\n")
        try await s.send(begin)
        XCTAssertTrue(s.isWriting)
        try await s.send(DebugLink.frame(command: 0x1C, sequence: 10, payload: [7]))
        XCTAssertTrue(s.isWriting)
        try await s.send([0x43, 5])
        XCTAssertFalse(s.isWriting)
    }

    func testAskingAgainForgetsTheFirmware() async throws {
        let port = FakePort(oneAtATime: false)
        let s = try await session(port, version: "board=DM-32UV\ngit=good\n")
        try await s.send(DebugLink.frame(command: 0x02, sequence: 2))
        let message = await failure { try await s.send(self.begin) }
        XCTAssertNotNil(message)
    }

    func testBluetoothSendsABurstOneAtATimeAndRepeatsWhatGotLost() async throws {
        let port = FakePort(oneAtATime: true)
        let s = try await session(port, version: "board=DM-32UV\ngit=good\n")
        let burst = (UInt8(20)..<24).map { DebugLink.frame(command: 0x1C, sequence: $0, payload: [5, $0, 0, 1]) }
        var lost = true
        port.respond = { bytes in
            let f = DebugLink.frames(in: bytes)[0]
            if f.sequence == 21, lost { lost = false; return nil }
            return DebugLink.frame(command: 0x9C, sequence: f.sequence, payload: [0, 1, 0])
        }
        try await s.send(Array(burst.joined()))
        XCTAssertEqual(port.sent, [burst[0], burst[1], burst[1], burst[2], burst[3]])
        port.respond = { _ in nil }
        let message = await failure { try await s.send(Array(burst.joined())) }
        XCTAssertEqual(message, "The radio stopped answering.")
    }
}
