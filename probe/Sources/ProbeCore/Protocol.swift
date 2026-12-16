import Foundation

/// The only two requests this tool can send. Both ask a RadioFoundry-based radio who it is; neither enters
/// programming mode nor changes anything on the radio.
public enum Request: CaseIterable {
    /// Debug link VERSION (command 0x02): key=value text, CRC-checked both ways.
    case version
    /// Open-firmware CPS read of area 9, the radio info record.
    case radioInfo

    public var title: String {
        switch self {
        case .version: return "firmware version (debug link)"
        case .radioInfo: return "radio info (CPS read, area 9)"
        }
    }

    public var bytes: [UInt8] {
        switch self {
        case .version: return DebugLink.frame(command: 0x02, sequence: 1)
        case .radioInfo: return [0x52, 0x09, 0, 0, 0, 0, 0x00, 0x20]
        }
    }

    /// The decoded answer once `buffer` holds a complete one, or nil while it doesn't.
    public func answer(in buffer: [UInt8]) -> String? {
        switch self {
        case .version:
            guard let reply = DebugLink.frames(in: buffer).first(where: {
                ($0.command == 0x82 && $0.sequence == 1) || $0.command == 0xFF
            }) else { return nil }
            guard reply.command == 0x82, reply.payload.first == 0 else {
                return "The radio answered with an error frame: \(hex(reply.payload))"
            }
            return String(decoding: reply.payload.dropFirst().filter { $0 != 0 }, as: UTF8.self)
        case .radioInfo:
            return RadioInfo(reply: buffer)?.description
        }
    }
}

public enum DebugLink {
    public struct Frame: Equatable {
        public let command: UInt8
        public let sequence: UInt8
        public let payload: [UInt8]
    }

    static let maxReply = 1024

    /// CRC-16/CCITT-FALSE
    public static func crc16(_ data: some Sequence<UInt8>) -> UInt16 {
        data.reduce(0xFFFF) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte) << 8) { c, _ in c & 0x8000 != 0 ? c << 1 ^ 0x1021 : c << 1 }
        }
    }

    public static func frame(command: UInt8, sequence: UInt8, payload: [UInt8] = []) -> [UInt8] {
        let body = [command, sequence, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)] + payload
        let crc = crc16(body)
        return [0xA5, 0x5A] + body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    /// Every complete frame with a good CRC, skipping whatever else is in the stream.
    public static func frames(in buffer: [UInt8]) -> [Frame] {
        var found: [Frame] = []
        var i = 0
        while i + 8 <= buffer.count {
            let length = Int(buffer[i + 4]) | Int(buffer[i + 5]) << 8
            let end = i + 8 + length
            guard buffer[i] == 0xA5, buffer[i + 1] == 0x5A, length <= maxReply, end <= buffer.count,
                  crc16(buffer[(i + 2)..<(end - 2)]) == UInt16(buffer[end - 2]) | UInt16(buffer[end - 1]) << 8
            else { i += 1; continue }
            found.append(Frame(command: buffer[i + 2], sequence: buffer[i + 3], payload: Array(buffer[(i + 6)..<(end - 2)])))
            i = end
        }
        return found
    }
}

/// The 46-byte radio info record. The radio type is shown but never to be used as an identity: boards that set none
/// report 6, the MD-UV380's number.
public struct RadioInfo: CustomStringConvertible {
    public let radioType: UInt32
    public let git: String
    public let build: String

    public init?(reply: [UInt8]) {
        // 'R', length (big endian), record. The structure version is a small little-endian number.
        for start in reply.indices where reply[start] == 0x52 && reply.count >= start + 3 {
            let length = Int(reply[start + 1]) << 8 | Int(reply[start + 2])
            guard (44...256).contains(length), reply.count >= start + 3 + length else { continue }
            let d = Array(reply[(start + 3)..<(start + 3 + length)])
            func u32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(d[o + $1]) << (8 * UInt32($1)) } }
            func text(_ r: Range<Int>) -> String { String(decoding: d[r].prefix { $0 != 0 }, as: UTF8.self) }
            guard (1...16).contains(u32(0)) else { continue }
            radioType = u32(4); git = text(8..<24); build = text(24..<40)
            return
        }
        return nil
    }

    public var description: String {
        "git=\(git)\nbuild=\(build)\nradio_type=\(radioType) (6 is also the value for \"not set\")"
    }
}

public func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

/// Hex with the printable characters beside it.
public func dump(_ bytes: [UInt8]) -> String {
    hex(bytes) + "  |" + String(bytes.map { (32..<127).contains($0) ? Character(UnicodeScalar($0)) : "." }) + "|"
}
