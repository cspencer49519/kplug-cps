import CoreBluetooth
import Foundation
import ProbeCore

/// Finds programming adapters and keeps the one Bluetooth central the app needs.
@MainActor
final class BluetoothAdapters: NSObject, @preconcurrency CBCentralManagerDelegate {
    private(set) var found: [(peripheral: CBPeripheral, name: String)] = []
    /// Called when an adapter appears or Bluetooth changes state.
    var onChange: (() -> Void)?

    private var central: CBCentralManager?
    private var scanning = false
    fileprivate weak var active: BluetoothPort?

    /// Why no adapter can be found, if there is a reason.
    var problem: String? {
        switch central?.state {
        case .poweredOff: return "Bluetooth is turned off."
        case .unauthorized: return "Allow Bluetooth for this app in System Settings > Privacy & Security > Bluetooth."
        case .unsupported: return "This Mac has no Bluetooth."
        default: return nil
        }
    }

    func startScan() {
        found = []
        scanning = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { scanIfReady() }
    }

    func stopScan() {
        scanning = false
        if central?.state == .poweredOn { central?.stopScan() }
    }

    private func scanIfReady() {
        if scanning, central?.state == .poweredOn { central?.scanForPeripherals(withServices: nil) }
    }

    func port(_ peripheral: CBPeripheral) -> BluetoothPort { BluetoothPort(peripheral, adapters: self) }

    fileprivate func connect(_ port: BluetoothPort) throws {
        guard let central, central.state == .poweredOn else { throw PortError(problem ?? "Bluetooth isn't ready.") }
        active?.close()
        active = port
        central.connect(port.peripheral)
    }

    fileprivate func disconnect(_ port: BluetoothPort) {
        if active === port { active = nil }
        if central?.state == .poweredOn { central?.cancelPeripheralConnection(port.peripheral) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { scanIfReady() } else { active?.lost("Bluetooth was turned off.") }
        onChange?()
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? ""
        guard name.hasPrefix("BF_Writer"), !found.contains(where: { $0.peripheral.identifier == p.identifier }) else { return }
        found.append((p, name))
        onChange?()
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        if active?.peripheral === p { p.discoverServices(nil) }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if active?.peripheral === p { active?.lost("Couldn't connect to the adapter: \(error?.localizedDescription ?? "refused").") }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if active?.peripheral === p { active?.lost("The Bluetooth adapter disconnected.") }
    }
}

/// The BT-A1D's data channel. It runs at 115200 baud towards the radio; no way to set another rate is known.
@MainActor
final class BluetoothPort: NSObject, RadioPort, @preconcurrency CBPeripheralDelegate {
    var onData: (([UInt8]) -> Void)?
    var onLost: ((String) -> Void)?
    let oneAtATime = true

    fileprivate let peripheral: CBPeripheral
    private let adapters: BluetoothAdapters
    private var opening: CheckedContinuation<Void, Error>?
    private var sending: CheckedContinuation<Void, Never>?
    private var undiscovered = 0
    private var target: CBCharacteristic?
    private var replies: CBCharacteristic?
    private var isOpen = false

    fileprivate init(_ peripheral: CBPeripheral, adapters: BluetoothAdapters) {
        self.peripheral = peripheral
        self.adapters = adapters
        super.init()
    }

    func open(baud: Int) async throws {
        guard baud == 115_200 else { throw PortError("The Bluetooth adapter is only known to work at 115200 baud.") }
        peripheral.delegate = self
        // The editor gives up after 10 seconds, with a less helpful message.
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(9))
            self?.lost("The Bluetooth adapter didn't answer. Check that it is blinking and that no phone is connected to it.")
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            opening = c
            do { try adapters.connect(self) } catch {
                opening = nil
                c.resume(throwing: error)
            }
        }
    }

    func write(_ bytes: [UInt8]) async throws {
        let size = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        for start in stride(from: 0, to: bytes.count, by: size) {
            while isOpen, !peripheral.canSendWriteWithoutResponse {
                await withCheckedContinuation { sending = $0 }
            }
            guard isOpen, let target else { throw PortError("The Bluetooth adapter is no longer connected.") }
            peripheral.writeValue(Data(bytes[start..<min(start + size, bytes.count)]), for: target, type: .withoutResponse)
        }
    }

    func close() {
        end()
        adapters.disconnect(self)
    }

    private func end() {
        isOpen = false
        target = nil
        sending?.resume()
        sending = nil
    }

    fileprivate func lost(_ reason: String) {
        let wasOpen = isOpen
        close()
        if let opening {
            self.opening = nil
            opening.resume(throwing: PortError(reason))
        } else if wasOpen {
            onLost?(reason)
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        undiscovered = p.services?.count ?? 0
        guard error == nil, undiscovered > 0 else { return lost("Couldn't read the adapter's services.") }
        p.services?.forEach { p.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        undiscovered -= 1
        guard undiscovered == 0, opening != nil else { return }
        let all = (p.services ?? []).flatMap { s in (s.characteristics ?? []).map { (s.uuid.uuidString, $0) } }
        target = all.first { $0.0 == "FF00" && $0.1.uuid.uuidString == "FF02" }?.1
        replies = all.first { $0.0 == "FF00" && $0.1.uuid.uuidString == "FF01" }?.1
        guard target != nil, let replies else { return lost("This adapter doesn't have the BT-A1D's data channel.") }
        p.setNotifyValue(true, for: replies)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard c === replies, let opening else { return }
        guard error == nil, c.isNotifying else { return lost("Couldn't listen to the adapter: \(error?.localizedDescription ?? "refused").") }
        self.opening = nil
        isOpen = true
        opening.resume()
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        sending?.resume()
        sending = nil
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if c === replies, let value = c.value { onData?([UInt8](value)) }
    }
}
