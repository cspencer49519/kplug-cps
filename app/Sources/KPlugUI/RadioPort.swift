import Foundation

struct PortError: Error {
    /// The DOMException name the page sees; it picks its own wording for some of them.
    var name = "NetworkError"
    let message: String

    init(_ message: String, name: String = "NetworkError") {
        self.message = message
        self.name = name
    }
}

/// A byte stream to a radio: the Bluetooth adapter or a USB cable.
@MainActor
protocol RadioPort: AnyObject {
    var onData: (([UInt8]) -> Void)? { get set }
    /// The connection was lost. Not called for `close()`.
    var onLost: ((String) -> Void)? { get set }
    /// Each request must be answered before the next one is sent.
    var oneAtATime: Bool { get }
    func open(baud: Int) async throws
    func write(_ bytes: [UInt8]) async throws
    func close()
}
