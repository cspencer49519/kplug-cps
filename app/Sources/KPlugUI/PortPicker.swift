import AppKit
import CoreBluetooth

/// "Which adapter or cable?", updated while the question is open.
@MainActor
final class PortPicker {
    private enum Choice { case bluetooth(CBPeripheral), serial(String) }

    private let adapters = BluetoothAdapters()

    func choose(in window: NSWindow) async -> RadioPort? {
        let alert = NSAlert()
        alert.messageText = "Connect to the radio"
        alert.informativeText = "Turn the radio on and plug in the Bluetooth adapter or USB cable. "
            + "Programming can key the transmitter, so use a dummy load or the lowest power."
        let connect = alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 24, width: 300, height: 26))
        let status = NSTextField(wrappingLabelWithString: "")
        status.frame = NSRect(x: 0, y: 0, width: 300, height: 20)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 52))
        box.addSubview(popup)
        box.addSubview(status)
        alert.accessoryView = box

        var choices: [Choice] = []
        let update = { [adapters] in
            let selected = popup.titleOfSelectedItem
            let rows = adapters.found.map { ($0.name + " (Bluetooth)", Choice.bluetooth($0.peripheral)) }
                + SerialPort.available().map { (String($0.dropFirst("/dev/cu.".count)) + " (USB)", Choice.serial($0)) }
            popup.removeAllItems()
            rows.forEach { popup.menu?.addItem(withTitle: $0.0, action: nil, keyEquivalent: "") }
            choices = rows.map(\.1)
            if let selected { popup.selectItem(withTitle: selected) }
            if popup.indexOfSelectedItem < 0, !rows.isEmpty { popup.selectItem(at: 0) }
            popup.isEnabled = !rows.isEmpty
            connect.isEnabled = !rows.isEmpty
            status.stringValue = adapters.problem ?? "Looking for Bluetooth adapters…"
        }
        adapters.onChange = update
        adapters.startScan()
        update()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { update() } }
        RunLoop.main.add(timer, forMode: .common)
        let answer = await alert.beginSheetModal(for: window)
        timer.invalidate()
        adapters.onChange = nil
        adapters.stopScan()

        guard answer == .alertFirstButtonReturn, choices.indices.contains(popup.indexOfSelectedItem) else { return nil }
        switch choices[popup.indexOfSelectedItem] {
        case .bluetooth(let peripheral): return adapters.port(peripheral)
        case .serial(let path): return SerialPort(path: path)
        }
    }
}
