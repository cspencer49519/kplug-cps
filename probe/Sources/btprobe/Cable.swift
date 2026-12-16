import Darwin
import Foundation
import ProbeCore

/// The same questions over a USB programming cable, to tell an adapter problem from a radio problem.
final class Cable: Transport {
    private let fd: Int32

    init(_ path: String) throws {
        fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw ProbeError("Couldn't open \(path): \(String(cString: strerror(errno)))") }
        var t = termios()
        guard ioctl(fd, TIOCEXCL) == 0, tcgetattr(fd, &t) == 0 else {
            close(fd)
            throw ProbeError("\(path) is in use or isn't a serial port.")
        }
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~tcflag_t(CRTSCTS)
        cfsetspeed(&t, speed_t(B115200))
        guard tcsetattr(fd, TCSANOW, &t) == 0 else {
            close(fd)
            throw ProbeError("Couldn't set \(path) to 115200 baud.")
        }
        usleep(300_000)
        tcflush(fd, TCIOFLUSH)
    }

    deinit { close(fd) }

    func write(_ bytes: [UInt8]) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, 5000) > 0 else { throw ProbeError("The cable stopped taking data.") }
            let n = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard n > 0 else { throw ProbeError("The cable was disconnected.") }
            rest = rest.dropFirst(n)
        }
    }

    func read(timeout: TimeInterval) throws -> [UInt8] {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, Int32(max(1, timeout * 1000))) > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(fd, &buffer, buffer.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return [] }
        guard n > 0 else { throw ProbeError("The cable was disconnected.") }
        return Array(buffer[..<n])
    }
}
