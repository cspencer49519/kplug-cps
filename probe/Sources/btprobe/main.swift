import CoreBluetooth
import Foundation
import ProbeCore

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
btprobe talks to a radio through a Bluetooth programming adapter or a USB cable.
It only reads: it can't change anything on the radio.

  btprobe scan                   list nearby Bluetooth LE devices (10 seconds)
  btprobe services DEVICE        connect and list the adapter's services; sends nothing
  btprobe ask DEVICE [WRITE]     ask the radio for its firmware version
  btprobe backup DEVICE FILE [PREVIOUS]
                                 save the radio's codeplug (RadioFoundry-based firmware);
                                 with an earlier backup, only what changed since is read
  btprobe compare DEVICE FILE    compare the radio's codeplug with a saved one

DEVICE is part of the adapter's name (the BT-A1D shows up as BF_Writer_...), the long ID that
scan shows, or a USB cable's port such as /dev/cu.usbserial-1410.
WRITE is a characteristic ID from services, to use instead of the suggested one.
"""

func ask(_ link: Transport) throws {
    var answered = false
    for request in Request.allCases {
        print("\nAsking for \(request.title)\n  > \(dump(request.bytes))")
        try link.write(request.bytes)
        var received: [UInt8] = []
        var answer: String?
        let deadline = Date().addingTimeInterval(3)
        while answer == nil, deadline.timeIntervalSinceNow > 0 {
            let bytes = try link.read(timeout: deadline.timeIntervalSinceNow)
            if !bytes.isEmpty { print("  < \(dump(bytes))") }
            received += bytes
            answer = request.answer(in: received)
        }
        if let answer {
            answered = true
            print(answer.split(separator: "\n").map { "    \($0)" }.joined(separator: "\n"))
        } else {
            print("  no valid answer within 3 seconds")
        }
        Thread.sleep(forTimeInterval: 0.2)
    }
    guard answered else {
        throw ProbeError("The radio didn't answer. Check that it's on at its normal screen and the plug is fully seated.")
    }
    print("\nThe radio answered.")
}

func backup(_ link: Transport, to path: String, previous: String?) throws {
    let file = URL(fileURLWithPath: path)
    guard !FileManager.default.fileExists(atPath: file.path) else {
        throw ProbeError("\(path) already exists. Choose another name; backups are never overwritten.")
    }
    let old = try previous.map { [UInt8](try Data(contentsOf: URL(fileURLWithPath: $0))) }
    let reader = CodeplugReader(link)
    let layout = try reader.layout()
    let start = Date()
    print("Reading checksums...")
    var readStart: Date?
    let image = try reader.image(layout, previous: old) { done, total in
        let began = readStart ?? Date()
        readStart = began
        guard done % 10 == 0 || done == total else { return }
        let left = done > 1 ? Date().timeIntervalSince(began) / Double(done - 1) * Double(total - done) : 0
        print("  \(done) of \(total) blocks" + (left >= 60 ? ", about \(Int((left / 60).rounded(.up))) minutes left" : ""))
    }
    // Only for this user: a codeplug can hold encryption keys. O_EXCL: never over a file made meanwhile.
    let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw ProbeError("Couldn't create \(path): \(String(cString: strerror(errno)))") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
        try handle.write(contentsOf: Data(image))
        try handle.synchronize()
        try handle.close()
    } catch {
        try? FileManager.default.removeItem(at: file)
        throw error
    }
    print("Saved \(image.count) bytes to \(path) in \(Int(Date().timeIntervalSince(start).rounded())) seconds. Every block passed its checksum.")
}

func compare(_ link: Transport, with path: String) throws {
    let image = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
    let reader = CodeplugReader(link)
    let layout = try reader.layout()
    let different = try reader.differences(layout, from: image)
    guard different.isEmpty else {
        throw ProbeError("\(different.count) of \(layout.blocks.count) blocks differ: \(different.map(hexAddress).joined(separator: ", "))"
            + (different == [0x7000] ? "\nThat block holds the live VFO, which changes whenever the radio is tuned." : ""))
    }
    print("All \(layout.blocks.count) blocks on the radio match \(path).")
}

func describe(_ bluetooth: Bluetooth) -> [Channel] {
    for service in bluetooth.services {
        let id = service.uuid.uuidString
        print("\nService \(id)\(Services.note(id).map { "  (\($0))" } ?? "")")
        for c in service.characteristics ?? [] {
            let names: [(CBCharacteristicProperties, String)] = [
                (.read, "read"), (.write, "write"), (.writeWithoutResponse, "write without response"),
                (.notify, "notify"), (.indicate, "indicate"),
            ]
            print("  \(c.uuid.uuidString)  \(names.filter { c.properties.contains($0.0) }.map(\.1).joined(separator: ", "))")
        }
    }
    let channels = Services.channels(bluetooth.characteristics)
    print("\nPossible data channels:\(channels.isEmpty ? " none" : "")")
    for c in channels { print("  service \(c.service)  write \(c.write)  replies \(c.replies.joined(separator: ", "))") }
    return channels
}

func connect(_ device: String) throws -> Bluetooth {
    let bluetooth = Bluetooth()
    try bluetooth.start()
    print("Looking for \(device)...")
    let found = try bluetooth.find(device)
    print("Connecting to \(found.name.isEmpty ? found.peripheral.identifier.uuidString : found.name)...")
    try bluetooth.connect(found)
    return bluetooth
}

/// Opens the cable or the adapter, runs `body` and closes it again.
func withRadio(_ device: String, write: String? = nil, _ body: (Transport) throws -> Void) throws {
    if device.hasPrefix("/dev/") { return try body(Cable(device)) }
    let bluetooth = try connect(device)
    defer { bluetooth.disconnect() }
    let channels = Services.channels(bluetooth.characteristics)
    let wanted = write.map { id in channels.first { $0.write == id.uppercased() } } ?? Services.preferred(channels)
    guard let channel = wanted else {
        throw ProbeError(write.map { "There is no data channel \($0) on this device." }
            ?? "It isn't clear which channel carries data, so nothing was sent. Look at: btprobe services \(device)")
    }
    print("Using write \(channel.write), listening on \(channel.replies.joined(separator: ", "))")
    try bluetooth.open(channel)
    try body(bluetooth)
}

func run(_ args: [String]) throws {
    switch (args.first, args.count) {
    case ("scan", 1):
        let bluetooth = Bluetooth()
        try bluetooth.start()
        print("Scanning for 10 seconds...")
        bluetooth.scan(10)
        let devices = bluetooth.seen.values.sorted { $0.rssi > $1.rssi }
        for d in devices where !d.name.isEmpty || !d.services.isEmpty {
            print("\(String(format: "%4d", d.rssi)) dBm  \(d.peripheral.identifier)  \(d.name.isEmpty ? "(no name)" : d.name)"
                + (d.services.isEmpty ? "" : "  services: \(d.services.joined(separator: ", "))")
                + (d.connectable ? "" : "  [not connectable]"))
        }
        let hidden = devices.filter { $0.name.isEmpty && $0.services.isEmpty }.count
        print("\(devices.count) devices found, \(hidden) of them without a name or services (not listed).")

    case ("services", 2):
        let bluetooth = try connect(args[1])
        defer { bluetooth.disconnect() }
        _ = describe(bluetooth)

    case ("ask", 2), ("ask", 3):
        try withRadio(args[1], write: args.count == 3 ? args[2] : nil, ask)

    case ("backup", 3), ("backup", 4):
        try withRadio(args[1]) { try backup($0, to: args[2], previous: args.count == 4 ? args[3] : nil) }

    case ("compare", 3):
        try withRadio(args[1]) { try compare($0, with: args[2]) }

    default:
        print(usage)
        exit(args.isEmpty || args[0] == "help" || args[0] == "--help" ? 0 : 2)
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    print("\n\(error)")
    exit(1)
}
