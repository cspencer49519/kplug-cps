import Compression
import XCTest
@testable import ProbeCore

/// A radio in memory: two EEPROM blocks, two flash blocks after a gap.
private final class FakeRadio: Transport {
    var image: [UInt8]
    var operations: Set<UInt8> = []
    var dropNext = 0
    var damage: ((inout [UInt8]) -> Void)?
    private var out: [UInt8] = []

    init() {
        image = [UInt8](repeating: 0xFF, count: 5 * 4096)
        for i in 0..<4096 { image[i] = UInt8(i / 56 & 0xFF) }
        var x: UInt32 = 1
        for i in (3 * 4096)..<(4 * 4096) { x = x &* 1_664_525 &+ 1_013_904_223; image[i] = UInt8(x >> 24) }
    }

    func write(_ bytes: [UInt8]) throws {
        guard let f = DebugLink.frames(in: bytes).first else { return XCTFail("bad frame") }
        XCTAssertEqual(f.command, 0x1C)
        operations.insert(f.payload[0])
        if dropNext > 0 { dropNext -= 1; return }
        func le(_ n: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(n >> (8 * $0) & 0xFF) } }
        let p = f.payload.map(Int.init)
        let address = p.count > 4 ? p[1] | p[2] << 8 | p[3] << 16 | p[4] << 24 : 0
        var reply: [UInt8] = [0]
        switch f.payload[0] {
        case 0:
            reply += [1, 3] + le(4096, 2) + [16, 61] + le(1000, 2) + le(2 * 4096, 4) + le(3 * 4096, 4)
            reply += le(5 * 4096, 4) + le(0x700000, 4) + le(0, 2)
        case 1:
            let blocks = (0..<p[5]).map { Array(image[(address + $0 * 4096)..<(address + ($0 + 1) * 4096)]) }
            let mask = blocks.enumerated().reduce(0) { $0 | ($1.element.allSatisfy { $0 == 0xFF } ? 1 << $1.offset : 0) }
            reply += le(address, 4) + [f.payload[5]] + le(mask, 2) + blocks.flatMap { le(Int(crc32($0)), 4) }
        case 2:
            let block = Array(image[address..<(address + 4096)]), offset = p[5] | p[6] << 8
            var stream = [UInt8](repeating: 0, count: 8192)
            let size = compression_encode_buffer(&stream, 8192, block, 4096, nil, COMPRESSION_LZ4_RAW)
            stream.removeLast(8192 - size)
            reply += le(address, 4) + [1] + le(stream.count, 2) + le(Int(crc32(block)), 4) + le(offset, 2) + [0]
            reply += stream[offset..<min(offset + 1000, stream.count)]
            damage?(&reply)
        default: reply = [1]
        }
        out += DebugLink.frame(command: 0x9C, sequence: f.sequence, payload: reply)
    }

    // 20 bytes at a time, as a slow adapter would deliver them
    func read(timeout: TimeInterval) throws -> [UInt8] {
        if out.isEmpty { Thread.sleep(forTimeInterval: timeout) }
        defer { out.removeFirst(min(20, out.count)) }
        return Array(out.prefix(20))
    }
}

final class CodeplugTests: XCTestCase {
    func testCrc32CheckValue() {
        XCTAssertEqual(crc32("123456789".utf8), 0xCBF4_3926)
        XCTAssertEqual(crc32(CodeplugReader.blank), 0xF154_670A)
    }

    func testBackupMatchesTheRadioAndOnlyReads() throws {
        let radio = FakeRadio(), reader = CodeplugReader(radio)
        let image = try reader.image(reader.layout()) { _, _ in }
        XCTAssertEqual(image, radio.image)
        XCTAssertEqual(try reader.differences(reader.layout(), from: image), [])
        XCTAssertEqual(radio.operations, [0, 1, 2])
    }

    func testDifferenceIsFound() throws {
        let radio = FakeRadio(), reader = CodeplugReader(radio)
        let image = try reader.image(reader.layout()) { _, _ in }
        radio.image[3 * 4096 + 7] ^= 1
        XCTAssertEqual(try reader.differences(reader.layout(), from: image), [3 * 4096])
        XCTAssertThrowsError(try reader.differences(reader.layout(), from: [1, 2, 3]))
    }

    func testPreviousBackupSavesReading() throws {
        let radio = FakeRadio(), reader = CodeplugReader(radio)
        let old = try reader.image(reader.layout()) { _, _ in }
        radio.operations = []
        XCTAssertEqual(try reader.image(reader.layout(), previous: old) { _, _ in XCTFail("nothing to read") }, radio.image)
        XCTAssertEqual(radio.operations, [0, 1])
        radio.image[5] ^= 1                                                     // changed
        radio.image.replaceSubrange(3 * 4096..<4 * 4096, with: CodeplugReader.blank)    // erased
        radio.image[4 * 4096] = 7                                               // was blank
        var read = 0
        XCTAssertEqual(try reader.image(reader.layout(), previous: old) { _, total in read = total }, radio.image)
        XCTAssertEqual(read, 2)
        XCTAssertThrowsError(try reader.image(reader.layout(), previous: [1]) { _, _ in })
    }

    func testLostAnswerIsAskedForAgain() throws {
        let radio = FakeRadio(), reader = CodeplugReader(radio, timeout: 0.05)
        radio.dropNext = 2
        XCTAssertEqual(try reader.layout().blocks, [0, 4096, 3 * 4096, 4 * 4096])
        radio.dropNext = 3
        XCTAssertThrowsError(try reader.layout())
    }

    func testDamagedBlockIsRejected() throws {
        let radio = FakeRadio(), reader = CodeplugReader(radio)
        let layout = try reader.layout()
        radio.damage = { $0[$0.count - 1] ^= 1 }
        XCTAssertThrowsError(try reader.image(layout) { _, _ in })
    }
}
