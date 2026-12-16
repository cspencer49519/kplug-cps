import Compression
import Foundation

public struct LinkError: Error, CustomStringConvertible {
    public let description: String
    public init(_ text: String) { description = text }
}

/// A byte stream to the radio: the Bluetooth adapter or a USB cable.
public protocol Transport: AnyObject {
    func write(_ bytes: [UInt8]) throws
    /// Whatever arrives first within `timeout` seconds; empty if nothing does.
    func read(timeout: TimeInterval) throws -> [UInt8]
}

public func crc32(_ data: some Sequence<UInt8>) -> UInt32 {
    ~data.reduce(0xFFFF_FFFF) { crc, byte in crc >> 8 ^ crcTable[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] }
}

private let crcTable: [UInt32] = (0..<256).map { n in
    (0..<8).reduce(UInt32(n)) { c, _ in c & 1 != 0 ? c >> 1 ^ 0xEDB8_8320 : c >> 1 }
}

/// Reads a RadioFoundry radio's codeplug over its fast protocol (docs/spec/cps-fast.md there). Only the three
/// operations that change nothing on the radio exist here: INFO, SUMS and READ.
public final class CodeplugReader {
    public static let blockSize = 4096
    static let blank = [UInt8](repeating: 0xFF, count: blockSize)

    private enum Operation: UInt8 { case info = 0, sums = 1, read = 2 }

    public struct Layout: Equatable {
        public let eepromSize: Int
        public let flashStart: Int
        public let end: Int
        public let blocksPerSum: Int

        /// Every block the radio serves. The gap between the two areas holds its calibration and settings.
        public var blocks: [Int] {
            [Int](stride(from: 0, to: eepromSize, by: blockSize)) + [Int](stride(from: flashStart, to: end, by: blockSize))
        }
    }

    struct Sum: Equatable { let crc: UInt32; let blank: Bool }

    private let link: Transport
    private let timeout: TimeInterval
    private var sequence: UInt8 = 0x30
    private var buffer: [UInt8] = []

    public init(_ link: Transport, timeout: TimeInterval = 3) {
        self.link = link
        self.timeout = timeout
    }

    public func layout() throws -> Layout {
        let d = try request(.info)
        guard d.count >= 26, d[0] == 1, d.u16(2) == Self.blockSize else {
            throw LinkError("This radio's codeplug protocol is a version this tool doesn't know.")
        }
        let l = Layout(eepromSize: Int(d.u32(8)), flashStart: Int(d.u32(12)), end: Int(d.u32(16)), blocksPerSum: Int(d[4]))
        guard (1...16).contains(l.blocksPerSum), l.eepromSize <= l.flashStart, l.flashStart <= l.end, l.end <= 0x100_0000,
              [l.eepromSize, l.flashStart, l.end].allSatisfy({ $0 % Self.blockSize == 0 })
        else { throw LinkError("The radio reported a codeplug layout that makes no sense.") }
        return l
    }

    /// The codeplug as a flat file: file offset = image offset, 0xFF where the radio serves nothing. The same layout
    /// as RadioFoundry's own tools use. Blocks whose checksum matches `previous`, an earlier backup, are taken from it.
    public func image(_ layout: Layout, previous: [UInt8]? = nil, progress: (Int, Int) -> Void) throws -> [UInt8] {
        if let previous, previous.count != layout.end { throw wrongSize(previous, layout) }
        var image = [UInt8](repeating: 0xFF, count: layout.end)
        let sums = try sums(layout)
        var used = layout.blocks.filter { sums[$0]?.blank == false }
        if let previous {
            used.removeAll { address in
                let block = address..<(address + Self.blockSize)
                guard crc32(previous[block]) == sums[address]?.crc else { return false }
                image.replaceSubrange(block, with: previous[block])
                return true
            }
        }
        for (n, address) in used.enumerated() {
            let data = try block(address)
            guard crc32(data) == sums[address]?.crc else {
                throw LinkError("The codeplug changed while it was being read. Leave the radio alone and try again.")
            }
            image.replaceSubrange(address..<(address + Self.blockSize), with: data)
            progress(n + 1, used.count)
        }
        return image
    }

    /// Addresses of the blocks that differ between the radio and a file, compared by the radio's own checksums.
    public func differences(_ layout: Layout, from image: [UInt8]) throws -> [Int] {
        guard image.count == layout.end else { throw wrongSize(image, layout) }
        let sums = try sums(layout)
        return layout.blocks.filter { sums[$0]?.crc != crc32(image[$0..<($0 + Self.blockSize)]) }
    }

    private func wrongSize(_ image: [UInt8], _ layout: Layout) -> LinkError {
        LinkError("The saved file is \(image.count) bytes, but this radio's codeplug is \(layout.end).")
    }

    func sums(_ layout: Layout) throws -> [Int: Sum] {
        var out: [Int: Sum] = [:]
        for area in [0..<layout.eepromSize, layout.flashStart..<layout.end] {
            for address in stride(from: area.lowerBound, to: area.upperBound, by: layout.blocksPerSum * Self.blockSize) {
                let count = min(layout.blocksPerSum, (area.upperBound - address) / Self.blockSize)
                let d = try request(.sums, le32(address) + [UInt8(count)])
                guard d.count == 7 + 4 * count, d.u32(0) == address, d[4] == count else {
                    throw LinkError("The radio's checksum answer was malformed.")
                }
                for i in 0..<count {
                    out[address + i * Self.blockSize] = Sum(crc: d.u32(7 + 4 * i), blank: d.u16(5) >> i & 1 == 1)
                }
            }
        }
        return out
    }

    func block(_ address: Int) throws -> [UInt8] {
        var stream: [UInt8] = []
        var head: [UInt8]?
        while true {
            let d = try request(.read, le32(address) + [UInt8(stream.count & 0xFF), UInt8(stream.count >> 8)])
            // address, format, stream length and CRC must stay the same from one piece to the next
            guard d.count >= 14, d.u32(0) == address, d.u16(11) == stream.count, head == nil || head == Array(d[0..<11]) else {
                throw LinkError("The radio's answer for block \(hexAddress(address)) was malformed, or the block changed.")
            }
            head = Array(d[0..<11])
            let total = d.u16(5)
            if d[4] == 2 { return Self.blank }
            guard d[4] == 1, total > 0, d.count > 14, stream.count + d.count - 14 <= total else {
                throw LinkError("The radio's answer for block \(hexAddress(address)) was malformed.")
            }
            stream += d[14...]
            guard stream.count == total else { continue }
            guard let data = Self.decompress(stream), crc32(data) == d.u32(7) else {
                throw LinkError("Block \(hexAddress(address)) arrived damaged.")
            }
            return data
        }
    }

    static func decompress(_ stream: [UInt8]) -> [UInt8]? {
        // One spare byte, so a stream that decodes to more than a block is noticed.
        var out = [UInt8](repeating: 0, count: blockSize + 1)
        let n = compression_decode_buffer(&out, out.count, stream, stream.count, nil, COMPRESSION_LZ4_RAW)
        return n == blockSize ? Array(out.prefix(n)) : nil
    }

    /// The data after the status byte. Asking again after a lost answer is safe: nothing here changes the radio.
    private func request(_ operation: Operation, _ payload: [UInt8] = []) throws -> [UInt8] {
        for _ in 0..<3 {
            sequence &+= 1
            buffer = []
            try link.write(DebugLink.frame(command: 0x1C, sequence: sequence, payload: [operation.rawValue] + payload))
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { break }
                buffer += try link.read(timeout: left)
                guard let reply = DebugLink.frames(in: buffer).first(where: { $0.command == 0x9C && $0.sequence == sequence })
                else { continue }
                switch reply.payload.first {
                case 0: return Array(reply.payload.dropFirst())
                case 1, 4: throw LinkError("This firmware doesn't have the fast codeplug protocol (CPS_FAST).")
                case 7: throw LinkError("The radio refused to be read. If it has a programming PIN, unlock programming on the radio first.")
                case 3: Thread.sleep(forTimeInterval: 0.1)
                default: throw LinkError("The radio refused the request (\(hex(reply.payload))).")
                }
                break
            }
        }
        throw LinkError("The radio stopped answering.")
    }
}

public func hexAddress(_ n: Int) -> String { String(format: "0x%05X", n) }

private func le32(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(n >> (8 * $0) & 0xFF) } }

private extension Array where Element == UInt8 {
    func u16(_ o: Int) -> Int { Int(self[o]) | Int(self[o + 1]) << 8 }
    func u32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(self[o + $1]) << (8 * UInt32($1)) } }
}

private func == (a: UInt32, b: Int) -> Bool { Int(a) == b }
