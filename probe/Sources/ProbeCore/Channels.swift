import Foundation

/// What the tool knows about a characteristic, without CoreBluetooth, so the choice of channel can be tested.
public struct Characteristic: Equatable {
    public let service: String
    public let id: String
    public let writable: Bool
    public let notifies: Bool

    public init(service: String, id: String, writable: Bool, notifies: Bool) {
        self.service = service.uppercased()
        self.id = id.uppercased()
        self.writable = writable
        self.notifies = notifies
    }
}

/// One characteristic to write to, and every one in the same service that could carry the reply.
public struct Channel: Equatable {
    public let service: String
    public let write: String
    public let replies: [String]
}

public enum Services {
    /// JieLi's firmware update service. Never offered as a data channel and never written to.
    public static let firmwareUpdate = "AE00"

    public static func note(_ service: String) -> String? {
        switch service.uppercased() {
        case firmwareUpdate: return "JieLi firmware update, never written to"
        case "AE30": return "JieLi serial data (candidate from the Ola app)"
        case "FF00", "FFF0", "FFE0", "AF30": return "common serial data service"
        case "180A": return "device information"
        case "1800", "1801": return "standard Bluetooth service"
        case "180F": return "battery"
        default: return nil
        }
    }

    static func isOffLimits(_ service: String) -> Bool {
        let s = service.uppercased()
        return s == firmwareUpdate || s.hasPrefix("18") && s.count == 4
    }

    /// Characteristics that could carry serial data.
    public static func channels(_ all: [Characteristic]) -> [Channel] {
        all.filter { $0.writable && !isOffLimits($0.service) }.compactMap { w in
            let replies = all.filter { $0.notifies && $0.service == w.service }.map(\.id)
            return replies.isEmpty ? nil : Channel(service: w.service, write: w.id, replies: replies)
        }
    }

    /// The channel to use unasked: FF02 in FF00, the data channel of the BT-A1D's layout ("BF_Writer_..."), or the only
    /// one there is.
    public static func preferred(_ channels: [Channel]) -> Channel? {
        channels.first { $0.service == "FF00" && $0.write == "FF02" && $0.replies.contains("FF01") }
            ?? (channels.count == 1 ? channels[0] : nil)
    }
}
