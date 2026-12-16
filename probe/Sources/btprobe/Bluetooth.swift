import CoreBluetooth
import Foundation
import ProbeCore

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// Runs the main loop, where every CoreBluetooth callback arrives, until `done` or the time is up.
func wait(_ seconds: TimeInterval, until done: () -> Bool = { false }) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() {
        guard Date() < deadline else { return false }
        RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
    }
    return true
}

final class Bluetooth: NSObject, Transport, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Seen {
        let peripheral: CBPeripheral
        var name: String
        var rssi: Int
        var services: [String]
        var connectable: Bool
    }

    private var central: CBCentralManager!
    private(set) var seen: [UUID: Seen] = [:]
    private var connected: CBPeripheral?
    private var failure: String?
    private var pendingServices = -1
    private var listening: Set<String> = []
    private var written = false
    private var target: CBCharacteristic?
    private var received: [UInt8] = []

    func start() throws {
        central = CBCentralManager(delegate: self, queue: .main)
        _ = wait(5) { self.central.state != .unknown && self.central.state != .resetting }
        switch central.state {
        case .poweredOn: return
        case .unauthorized:
            throw ProbeError("macOS is blocking Bluetooth for your terminal app. Allow it in System Settings > Privacy & Security > Bluetooth, then run this again.")
        case .poweredOff: throw ProbeError("Bluetooth is turned off.")
        default: throw ProbeError("Bluetooth isn't ready (state \(central.state.rawValue)). If macOS is asking for permission, allow it and run this again.")
        }
    }

    func scan(_ seconds: TimeInterval, until match: ((Seen) -> Bool)? = nil) {
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        _ = wait(seconds) { match.map { m in self.seen.values.contains(where: m) } ?? false }
        central.stopScan()
    }

    func find(_ wanted: String) throws -> Seen {
        let matches: (Seen) -> Bool = {
            $0.peripheral.identifier.uuidString.caseInsensitiveCompare(wanted) == .orderedSame
                || $0.name.range(of: wanted, options: .caseInsensitive) != nil
        }
        scan(15, until: matches)
        _ = wait(0.5)
        let found = seen.values.filter(matches)
        guard let first = found.first else {
            throw ProbeError("No device matching \"\(wanted)\" was found. Check that the adapter is blinking blue and no phone is connected to it, then try: btprobe scan")
        }
        guard found.count == 1 else {
            throw ProbeError("\(found.count) devices match \"\(wanted)\". Use the long ID from: btprobe scan")
        }
        return first
    }

    func connect(_ device: Seen) throws {
        let p = device.peripheral
        p.delegate = self
        central.connect(p)
        let ok = wait(15) { self.connected != nil || self.failure != nil }
        guard ok, failure == nil else {
            central.cancelPeripheralConnection(p)
            throw ProbeError("Couldn't connect: \(failure ?? "timed out")")
        }
        p.discoverServices(nil)
        guard wait(15, until: { self.pendingServices == 0 || self.failure != nil }), failure == nil else {
            throw ProbeError("Couldn't read the adapter's services: \(failure ?? "timed out")")
        }
    }

    func disconnect() {
        guard let p = connected else { return }
        central.cancelPeripheralConnection(p)
        _ = wait(2) { self.connected == nil }
    }

    var services: [CBService] { connected?.services ?? [] }

    var characteristics: [Characteristic] {
        services.flatMap { s in
            (s.characteristics ?? []).map {
                Characteristic(service: s.uuid.uuidString, id: $0.uuid.uuidString,
                               writable: !$0.properties.isDisjoint(with: [.write, .writeWithoutResponse]),
                               notifies: !$0.properties.isDisjoint(with: [.notify, .indicate]))
            }
        }
    }

    private func characteristic(_ service: String, _ id: String) -> CBCharacteristic? {
        services.first { $0.uuid.uuidString == service }?.characteristics?.first { $0.uuid.uuidString == id }
    }

    func open(_ channel: Channel) throws {
        guard let p = connected else { throw ProbeError("The adapter is no longer connected.") }
        for id in channel.replies {
            characteristic(channel.service, id).map { p.setNotifyValue(true, for: $0) }
        }
        guard wait(5, until: { self.listening.isSuperset(of: channel.replies) || self.failure != nil }), failure == nil else {
            throw ProbeError("Couldn't listen for replies: \(failure ?? "timed out")")
        }
        target = characteristic(channel.service, channel.write)
    }

    func write(_ bytes: [UInt8]) throws {
        guard let p = connected, let target else { throw lost }
        let type: CBCharacteristicWriteType = target.properties.contains(.write) ? .withResponse : .withoutResponse
        let size = max(20, p.maximumWriteValueLength(for: type))
        for start in stride(from: 0, to: bytes.count, by: size) {
            written = false
            let ready = { type == .withResponse || p.canSendWriteWithoutResponse || self.connected == nil }
            guard wait(5, until: ready), connected != nil else { throw lost }
            p.writeValue(Data(bytes[start..<min(start + size, bytes.count)]), for: target, type: type)
            if type == .withResponse, !wait(5, until: { self.written || self.failure != nil }) {
                throw ProbeError("The adapter didn't confirm the write.")
            }
            if let failure { throw ProbeError(failure) }
        }
    }

    func read(timeout: TimeInterval) throws -> [UInt8] {
        _ = wait(timeout) { !self.received.isEmpty || self.failure != nil || self.connected == nil }
        defer { received = [] }
        if received.isEmpty, failure != nil || connected == nil { throw lost }
        return received
    }

    private var lost: ProbeError { ProbeError(failure ?? "The adapter is no longer connected.") }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {}

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? ""
        let services = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        var entry = seen[p.identifier] ?? Seen(peripheral: p, name: name, rssi: -127, services: [], connectable: false)
        if !name.isEmpty { entry.name = name }
        if rssi.intValue != 127 { entry.rssi = rssi.intValue }
        entry.services = Array(Set(entry.services + services)).sorted()
        entry.connectable = entry.connectable || (ad[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        seen[p.identifier] = entry
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) { connected = p }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        failure = error?.localizedDescription ?? "connection refused"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        connected = nil
        if let error { failure = "The adapter disconnected: \(error.localizedDescription)" }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { failure = error.localizedDescription; return }
        pendingServices = p.services?.count ?? 0
        p.services?.forEach { p.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { print("  (couldn't list \(service.uuid.uuidString): \(error.localizedDescription))") }
        pendingServices -= 1
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let error { failure = error.localizedDescription } else if c.isNotifying { listening.insert(c.uuid.uuidString) }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let error { failure = "The adapter refused the write: \(error.localizedDescription)" }
        written = true
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let value = c.value else { return }
        received += value
    }
}
