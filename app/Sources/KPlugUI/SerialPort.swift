import Darwin
import Foundation

@MainActor
final class SerialPort: RadioPort {
    var onData: (([UInt8]) -> Void)?
    var onLost: ((String) -> Void)?
    let oneAtATime = false

    private let path: String
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    init(path: String) { self.path = path }

    /// USB programming cables and radios with their own USB port. Other serial devices (a paired Bluetooth radio, the
    /// Mac's own debug ports) are left out: the editor sends to whatever is chosen.
    static func available() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.filter { $0.hasPrefix("cu.") && $0.range(of: "usb", options: .caseInsensitive) != nil }
            .sorted().map { "/dev/" + $0 }
    }

    func open(baud: Int) async throws {
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw PortError("Couldn't open \(path): \(String(cString: strerror(errno)))") }
        var t = termios()
        guard ioctl(fd, TIOCEXCL) == 0, tcgetattr(fd, &t) == 0 else {
            Darwin.close(fd)
            throw PortError("\(path) is in use by another app or isn't a serial port.")
        }
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~tcflag_t(CRTSCTS)
        cfsetspeed(&t, speed_t(baud))
        guard tcsetattr(fd, TCSANOW, &t) == 0 else {
            Darwin.close(fd)
            throw PortError("Couldn't set \(path) to \(baud) baud.")
        }
        // The cable's power-up noise settles before the radio is asked anything.
        try? await Task.sleep(for: .milliseconds(300))
        tcflush(fd, TCIOFLUSH)
        self.fd = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.receive() } }
        source.setCancelHandler { Darwin.close(fd) }
        self.source = source
        source.resume()
    }

    private func receive() {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(fd, &buffer, buffer.count)
        if n > 0 { onData?(Array(buffer[..<n])); return }
        if n < 0, errno == EAGAIN || errno == EINTR { return }
        close()
        onLost?("The cable was disconnected.")
    }

    func write(_ bytes: [UInt8]) async throws {
        var rest = bytes[...]
        let deadline = Date().addingTimeInterval(5)
        while !rest.isEmpty {
            guard fd >= 0 else { throw PortError("The cable is no longer connected.") }
            let n = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n > 0 { rest = rest.dropFirst(n); continue }
            guard n < 0, errno == EAGAIN || errno == EINTR else { throw PortError("The cable was disconnected.") }
            guard Date() < deadline else { throw PortError("The cable stopped taking data.") }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func close() {
        fd = -1
        source?.cancel()
        source = nil
    }
}
