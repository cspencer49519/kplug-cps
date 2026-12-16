import XCTest
@testable import ProbeCore

final class ProbeCoreTests: XCTestCase {
    func testCrcCheckValue() {
        XCTAssertEqual(DebugLink.crc16("123456789".utf8), 0x29B1)
    }

    func testRequestsFitTheSmallestBluetoothPacket() {
        for request in Request.allCases { XCTAssertLessThanOrEqual(request.bytes.count, 20) }
    }

    func testRequestsAreReadOnly() {
        XCTAssertEqual(Request.version.bytes[2], 0x02)
        XCTAssertEqual(Array(Request.radioInfo.bytes.prefix(2)), [0x52, 0x09])
    }

    func testVersionReplySurvivesNoiseAndWaitsForTheRest() {
        let reply = DebugLink.frame(command: 0x82, sequence: 1, payload: [0] + Array("proto=1\nboard=dm32\n".utf8))
        let stream = [0xFC, 0xFE, 0xA5] + reply
        XCTAssertNil(Request.version.answer(in: Array(stream.dropLast())))
        XCTAssertEqual(Request.version.answer(in: stream), "proto=1\nboard=dm32\n")
    }

    func testCorruptReplyIsRejected() {
        var reply = DebugLink.frame(command: 0x82, sequence: 1, payload: [0] + Array("board=dm32".utf8))
        reply[9] ^= 0x80
        XCTAssertNil(Request.version.answer(in: reply))
    }

    func testAnEchoOfTheRequestIsNotAnAnswer() {
        XCTAssertNil(Request.version.answer(in: Request.version.bytes))
        XCTAssertNil(Request.radioInfo.answer(in: Request.radioInfo.bytes))
    }

    func testRadioInfo() {
        func field(_ s: String) -> [UInt8] { Array(s.utf8) + Array(repeating: 0, count: 16 - s.utf8.count) }
        let record: [UInt8] = [3, 0, 0, 0, 6, 0, 0, 0] + field("0123abcd") + field("20261201174055") + [0x18, 0x40, 0, 0, 0, 0]
        let reply: [UInt8] = [0x52, 0, 46] + record
        XCTAssertNil(RadioInfo(reply: Array(reply.dropLast())))
        let info = RadioInfo(reply: [0xFE] + reply)
        XCTAssertEqual(info?.git, "0123abcd")
        XCTAssertEqual(info?.build, "20261201174055")
        XCTAssertEqual(info?.radioType, 6)
    }

    func testFirmwareUpdateServiceIsNeverOffered() {
        let found = Services.channels([
            Characteristic(service: "AE00", id: "AE01", writable: true, notifies: false),
            Characteristic(service: "AE00", id: "AE02", writable: false, notifies: true),
            Characteristic(service: "1801", id: "2A05", writable: true, notifies: true),
            Characteristic(service: "ae30", id: "ae01", writable: true, notifies: false),
            Characteristic(service: "AE30", id: "AE02", writable: false, notifies: true),
        ])
        XCTAssertEqual(found, [Channel(service: "AE30", write: "AE01", replies: ["AE02"])])
        XCTAssertEqual(Services.preferred(found), found[0])
    }

    /// The layout read from a BT-A1D.
    func testAdapterDataChannel() {
        func c(_ service: String, _ id: String, _ writable: Bool, _ notifies: Bool) -> Characteristic {
            Characteristic(service: service, id: id, writable: writable, notifies: notifies)
        }
        let found = Services.channels([
            c("FF00", "AE01", true, false), c("FF00", "AE02", false, true), c("FF00", "FF02", true, false),
            c("FF00", "AE04", false, true), c("FF00", "FF01", false, true), c("FF00", "AE10", true, false),
            c("AE3A", "AE3B", true, false), c("AE3A", "AE3C", false, true),
        ])
        XCTAssertEqual(found.map(\.write), ["AE01", "FF02", "AE10", "AE3B"])
        XCTAssertEqual(Services.preferred(found), Channel(service: "FF00", write: "FF02", replies: ["AE02", "AE04", "FF01"]))
        XCTAssertNil(Services.preferred(found.filter { $0.write != "FF02" }))
    }
}
