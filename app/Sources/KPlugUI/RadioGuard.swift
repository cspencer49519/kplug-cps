import ProbeCore

/// What a radio runs, from its VERSION answer.
struct Firmware: Hashable {
    let board: String
    let build: String

    init(board: String, build: String) {
        self.board = board
        self.build = build
    }

    /// `text` is key=value lines. Nil without a board name.
    init?(version text: String) {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\0" }) {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        guard let board = values["board"] else { return nil }
        self.init(board: board, build: values["git"] ?? "")
    }
}

/// Decides which of the editor's requests may leave the app: reads for any radio, codeplug writes only for firmware
/// they were tried with. Everything else the page can send (claiming the radio's storage, hardware options, the older
/// sector writes, restarts) is refused.
enum RadioGuard {
    struct Request: Equatable {
        enum Kind { case version, read, data, begin, end, otherWrite }
        let bytes: [UInt8]
        let kind: Kind
        /// Of a debug link frame.
        var sequence: UInt8?

        var writes: Bool { kind != .version && kind != .read }
    }

    struct Refusal: Error, Equatable { let what: String }

    /// The codeplug as the editor knows it: settings, channels, zones and lists, contacts, and the DMR ID database.
    /// Offsets in the radio's codeplug image. What lies between them is the radio's own.
    static let blocks = [0..<0x10000, 0x20000..<0x22000, 0x50000..<0x90000, 0x9B000..<0xAF000, 0xD8000..<0x800000]

    /// `bytes` as single requests; throws unless every byte belongs to a permitted one.
    static func requests(in bytes: [UInt8]) throws -> [Request] {
        var rest = bytes[...]
        var found: [Request] = []
        guard !rest.isEmpty else { throw Refusal(what: "an empty request") }
        while let first = rest.first {
            let size: Int
            if first == 0x52 {
                // Open-firmware CPS: 'R', area, address (4), length (2). Area 1 is the codeplug, 9 the radio info.
                size = 8
                guard rest.count >= size, [1, 9].contains(rest[rest.startIndex + 1]) else { throw Refusal(what: "an unknown read") }
                found.append(Request(bytes: Array(rest.prefix(size)), kind: .read))
            } else if first == 0x43 {
                // 'C' 5: the radio loads the codeplug it now holds.
                size = 2
                guard rest.prefix(size) == [0x43, 5] else { throw Refusal(what: "an unknown control request") }
                found.append(Request(bytes: Array(rest.prefix(size)), kind: .end))
            } else {
                guard rest.count >= 8, rest.starts(with: [0xA5, 0x5A]) else { throw Refusal(what: "an unknown request") }
                size = 8 + Int(rest[rest.startIndex + 4]) + Int(rest[rest.startIndex + 5]) << 8
                let whole = Array(rest.prefix(size))
                guard whole.count == size, let frame = DebugLink.frames(in: whole).first, frame.payload.count == size - 8
                else { throw Refusal(what: "a damaged request") }
                found.append(Request(bytes: whole, kind: try kind(frame), sequence: frame.sequence))
            }
            rest = rest.dropFirst(size)
        }
        return found
    }

    private static func kind(_ frame: DebugLink.Frame) throws -> Request.Kind {
        let p = frame.payload
        switch (frame.command, p.first) {
        case (0x02, _): return .version
        case (0x01, _), (0x0B, _): return .read                             // PING, INFO_CHIP
        case (0x0F, 0) where p.count == 1: return .read                     // STORAGE: INFO, never CLAIM
        case (0x1C, let operation?):
            switch operation {
            case 0, 1, 2, 8: return .read                                   // INFO, SUMS, READ, STATUS
            case 3: return .begin
            case 4:
                guard p.count == 12 else { throw Refusal(what: "a damaged block request") }
                let address = (0..<4).reduce(0) { $0 | Int(p[1 + $1]) << (8 * $1) }
                guard address % 0x1000 == 0, blocks.contains(where: { $0.contains(address) }) else {
                    throw Refusal(what: "a write outside the codeplug (\(hexAddress(address)))")
                }
                return .otherWrite
            case 5: return .data
            case 6, 7: return .otherWrite                                   // END (of a block), COMMIT
            case 9: return .end                                             // ABORT
            default: break
            }
        default: break
        }
        throw Refusal(what: "command 0x\(hex([frame.command])) \(hex(p.prefix(1)))")
    }
}
