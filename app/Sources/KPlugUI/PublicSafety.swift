import Foundation

/// Fire, police, EMS and local government frequencies near a ZIP code, from the FCC licence records the app ships with
/// (tools/build-public-safety.py makes them). Everything here is offline: the search reads only those files.
struct PublicSafety {
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case fire = "F", police = "P", ems = "E", government = "G", other = "O", interop = "I"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fire: "Fire"
            case .police: "Police"
            case .ems: "EMS"
            case .government: "Local government"
            case .other: "Other"
            case .interop: "Interop"
            }
        }
        /// The zone the channels go into.
        var zone: String {
            switch self {
            case .fire: "Fire"
            case .police: "Police"
            case .ems: "EMS"
            case .government: "Government"
            case .other: "Public Safety"
            case .interop: "Interop"
            }
        }
    }

    enum Mode: Character, Sendable {
        case narrowFM = "N", wideFM = "W", p25 = "P", dmr = "D", nxdn48 = "X", nxdn96 = "Y"
        var title: String {
            switch self {
            case .narrowFM: "FM"
            case .wideFM: "FM wide"
            case .p25: "P25"
            case .dmr: "DMR"
            case .nxdn48: "NXDN 4800"
            case .nxdn96: "NXDN 9600"
            }
        }
        var isDigital: Bool { self != .narrowFM && self != .wideFM }
        var group: ModeGroup {
            switch self {
            case .narrowFM, .wideFM: .fm
            case .p25: .p25
            case .dmr: .dmr
            case .nxdn48, .nxdn96: .nxdn
            }
        }
    }

    /// The modes as the search window offers them.
    enum ModeGroup: String, CaseIterable, Identifiable, Sendable {
        case fm = "FM", p25 = "P25", dmr = "DMR", nxdn = "NXDN"
        var id: String { rawValue }
    }

    struct Agency: Sendable {
        let name: String
        let category: Category
    }

    struct Transmitter: Sendable {
        let hertz: Int32
        let lat: Float
        let lon: Float
        let agency: Int32
        let mode: Mode
        let base: Bool
    }

    /// One frequency of one licensee, at its nearest transmitter.
    struct Hit: Identifiable, Hashable, Sendable {
        let agency: String
        let category: Category
        let hertz: Int
        let mode: Mode
        let miles: Double
        let base: Bool
        /// The channel's name, when it has one of its own (the interop channels).
        var label: String? = nil
        var id: String { "\(agency)|\(hertz)" }
        var megahertz: String { String(format: "%.4f", Double(hertz) / 1_000_000) }
        /// The licensee's name, in normal capitals when the licence has it all in capitals.
        var displayName: String {
            guard agency == agency.uppercased() else { return agency }
            let small: Set<String> = ["of", "and", "the", "for", "at", "in"]
            return agency.capitalized.split(separator: " ").enumerated()
                .map { $0.offset > 0 && small.contains($0.element.lowercased()) ? $0.element.lowercased() : String($0.element) }
                .joined(separator: " ")
        }
    }

    let source: String
    let agencies: [Agency]
    let transmitters: [Transmitter]
    let zips: [String: (lat: Double, lon: Double)]

    /// The files in the app's Resources/data.
    static func load(from folder: URL) throws -> PublicSafety {
        func text(_ name: String) throws -> String {
            let data = try NSData(contentsOf: folder.appendingPathComponent(name)).decompressed(using: .zlib) as Data
            return String(decoding: data, as: UTF8.self)
        }
        var source = "", agencies: [Agency] = [], transmitters: [Transmitter] = []
        for line in try text("public-safety.dat").split(separator: "\n") {
            if line.hasPrefix("# ") { source = String(line.dropFirst(2)); continue }
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            switch f.first {
            case "A" where f.count >= 3:
                agencies.append(Agency(name: String(f[1]), category: Category(rawValue: String(f[2])) ?? .other))
            case "S" where f.count >= 8:
                guard let hertz = Int32(f[1]), let lat = Int32(f[2]), let lon = Int32(f[3]), let agency = Int32(f[4]),
                      let mode = f[5].first.flatMap(Mode.init(rawValue:)) else { continue }
                transmitters.append(Transmitter(hertz: hertz, lat: Float(lat) / 10_000, lon: Float(lon) / 10_000, agency: agency,
                                                mode: mode, base: f[6] == "B"))
            default: continue
            }
        }
        var zips: [String: (Double, Double)] = [:]
        for line in try text("zip-codes.dat").split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: " ")
            if f.count == 3, let lat = Double(f[1]), let lon = Double(f[2]) { zips[String(f[0])] = (lat / 10_000, lon / 10_000) }
        }
        return PublicSafety(source: source, agencies: agencies, transmitters: transmitters, zips: zips)
    }

    /// Every licensee's frequencies within the radius, nearest first. Digital channels and mobile-only frequencies (which
    /// are often repeater inputs) only when asked for.
    func search(zip: String, miles: Double, categories: Set<Category>, digital: Bool, mobile: Bool) -> [Hit]? {
        guard let centre = zips[zip.trimmingCharacters(in: .whitespaces)] else { return nil }
        var nearest: [String: Hit] = [:]
        // A cheap box first: a degree of latitude is 69 miles everywhere.
        let dLat = miles / 69, dLon = miles / (69 * max(cos(centre.lat * .pi / 180), 0.05))
        for t in transmitters {
            guard abs(Double(t.lat) - centre.lat) <= dLat, abs(Double(t.lon) - centre.lon) <= dLon,
                  t.base || mobile, digital || !t.mode.isDigital else { continue }
            let agency = agencies[Int(t.agency)]
            guard categories.contains(agency.category) else { continue }
            let d = Self.miles(centre, (Double(t.lat), Double(t.lon)))
            guard d <= miles else { continue }
            let hit = Hit(agency: agency.name, category: agency.category, hertz: Int(t.hertz), mode: t.mode, miles: d, base: t.base)
            if let old = nearest[hit.id], old.miles <= d { continue }
            nearest[hit.id] = hit
        }
        return nearest.values.sorted { ($0.miles, $0.agency, $0.hertz) < ($1.miles, $1.agency, $1.hertz) }
    }

    static func miles(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
        let r = Double.pi / 180
        let h = pow(sin((b.lat - a.lat) * r / 2), 2) + cos(a.lat * r) * cos(b.lat * r) * pow(sin((b.lon - a.lon) * r / 2), 2)
        return 3958.8 * 2 * asin(min(1, sqrt(h)))
    }
}

// MARK: Channels for the codeplug

/// The national interoperability channels in the DM-32UV's bands (the FCC's and NTIA's VHF and UHF ones), which any agency
/// may use for mutual aid. Narrowband FM.
enum Interop {
    static var hits: [PublicSafety.Hit] {
        channels.map { PublicSafety.Hit(agency: "National interoperability", category: .interop, hertz: $0.hertz, mode: .narrowFM,
                                        miles: .greatestFiniteMagnitude, base: true, label: $0.name) }
    }

    static let channels: [(name: String, hertz: Int)] = [
        ("VCALL10", 155_752_500), ("VTAC11", 151_137_500), ("VTAC12", 154_452_500), ("VTAC13", 158_737_500),
        ("VTAC14", 159_472_500), ("VFIRE21", 154_280_000), ("VFIRE22", 154_265_000), ("VFIRE23", 154_295_000),
        ("VFIRE24", 154_272_500), ("VFIRE25", 154_287_500), ("VFIRE26", 154_302_500), ("VMED28", 155_340_000),
        ("VMED29", 155_347_500), ("VLAW31", 155_475_000), ("VLAW32", 155_482_500), ("UCALL40", 453_212_500),
        ("UTAC41", 453_462_500), ("UTAC42", 453_712_500), ("UTAC43", 453_862_500),
    ]
}

/// A channel that can be added: a public safety frequency or a repeater.
struct Candidate: Identifiable, Hashable, Sendable {
    var id: String
    /// The channel's name before it is made unique and cut to 16 characters.
    var name: String
    /// The zone it goes in; with the ZIP code added unless `zoneOwnName`.
    var zone: String
    var zoneOwnName = false
    var rx: Int
    var tx: Int
    var mode: PublicSafety.Mode
    var rxOnly: Bool
    var power = "Low"
    var rxTone = ""
    var txTone = ""
    var colorCode: Int?
    var timeslot: Int?
    var nac: String?
    var ran: Int?

    /// What makes two channels the same: both frequencies and the mode, and the colour code, NAC or RAN of a digital one.
    /// The editor page works it out the same way for the channels already there (PublicSafetyBridge.script).
    var key: String { Self.key(rx: rx, tx: tx, group: mode.group.rawValue, colorCode: colorCode, nac: nac, ran: ran) }

    static func key(rx: Int, tx: Int, group: String, colorCode: Int?, nac: String?, ran: Int?) -> String {
        let code: String
        switch group {
        case "DMR": code = String(colorCode ?? 1)
        case "P25": code = String(Int(nac ?? "293", radix: 16) ?? 0x293, radix: 16).uppercased()
        case "NXDN": code = String(ran ?? 0)
        default: code = ""
        }
        return "\(rx)|\(tx)|\(group)|\(code)"
    }
}

enum Duplicates {
    /// For each item that is already in the codeplug, or the same as an item before it, why it is a duplicate.
    static func notes(_ items: [(id: String, key: String, label: String)], existing: [String: String]) -> [String: String] {
        var notes: [String: String] = [:], seen: [String: String] = [:]
        for item in items {
            if let name = existing[item.key] { notes[item.id] = "In codeplug as \(name)" }
            else if let first = seen[item.key] { notes[item.id] = "Same as \(first)" }
            else { seen[item.key] = item.label }
        }
        return notes
    }
}

/// Rows for the editor's channels.csv and zones.csv: names cut to 16 characters and made unique, and a zone for each
/// kind of channel, split at 80 channels.
struct ChannelPlan: Equatable {
    struct Channel: Equatable {
        var name: String
        var candidate: Candidate
        var hertz: Int { candidate.rx }
    }
    struct Zone: Equatable {
        var name: String
        var channels: [String]
    }
    var channels: [Channel] = []
    var zones: [Zone] = []

    static let nameLength = 16, zoneSize = 80

    /// Unless `duplicates`, a candidate the same as a channel in `existing` (keys) or as one before it is left out.
    init(_ candidates: [Candidate], zip: String, takenChannels: Set<String>, takenZones: Set<String>, room: Int,
         existing: Set<String> = [], duplicates: Bool = false) {
        var taken = takenChannels, takenZones = takenZones, seen = existing
        var grouped: [(zone: String, own: Bool, names: [String])] = []
        let wanted = duplicates ? candidates : candidates.filter { seen.insert($0.key).inserted }
        for c in wanted.prefix(max(room, 0)) {
            let name = Self.unique(c.name, &taken)
            channels.append(Channel(name: name, candidate: c))
            if let i = grouped.firstIndex(where: { $0.zone == c.zone }) { grouped[i].names.append(name) }
            else { grouped.append((c.zone, c.zoneOwnName, [name])) }
        }
        for group in grouped {
            let parts = stride(from: 0, to: group.names.count, by: Self.zoneSize)
                .map { Array(group.names[$0..<min($0 + Self.zoneSize, group.names.count)]) }
            for (i, part) in parts.enumerated() {
                let base = group.own ? group.zone : "\(group.zone) \(zip)"
                zones.append(Zone(name: Self.unique(parts.count > 1 ? "\(base) \(i + 1)" : base, &takenZones), channels: part))
            }
        }
    }

    var channelsCSV: String {
        var rows = ["Name,Mode,RX Frequency (MHz),TX Frequency (MHz),Power,Bandwidth (kHz),RX Tone,TX Tone,Color Code,Timeslot,RX NAC,TX NAC,RX RAN,TX RAN,RX Only"]
        for ch in channels {
            let c = ch.candidate
            let mhz = { (hz: Int) in String(format: "%.5f", Double(hz) / 1_000_000) }
            let digital = c.mode.isDigital
            rows.append([
                Self.cell(ch.name), Self.csvMode(c.mode), mhz(c.rx), mhz(c.tx), c.power, c.mode == .wideFM ? "25" : "12.5",
                digital ? "" : c.rxTone, digital ? "" : c.txTone,
                c.colorCode.map(String.init) ?? "", c.timeslot.map(String.init) ?? "",
                c.mode == .p25 ? c.nac ?? "" : "", c.mode == .p25 ? c.nac ?? "" : "",
                c.ran.map(String.init) ?? "", c.ran.map(String.init) ?? "",
                c.rxOnly ? "Yes" : "No",
            ].joined(separator: ","))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    var zonesCSV: String {
        (["Name,Channels"] + zones.map { Self.cell($0.name) + "," + Self.cell($0.channels.joined(separator: "|")) })
            .joined(separator: "\r\n") + "\r\n"
    }

    static func cell(_ s: String) -> String {
        s.contains(where: { ",\"\r\n|".contains($0) }) || s.first == " " || s.last == " "
            ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    static func csvMode(_ mode: PublicSafety.Mode) -> String {
        switch mode {
        case .narrowFM, .wideFM: "FM"
        case .p25: "P25"
        case .dmr: "DMR"
        case .nxdn48: "NXDN 4800"
        case .nxdn96: "NXDN 9600"
        }
    }

    /// The name with a number added until it is free, cut to fit.
    static func unique(_ name: String, _ taken: inout Set<String>) -> String {
        var candidate = String(name.prefix(nameLength)).trimmingCharacters(in: .whitespaces)
        var n = 2
        while taken.contains(candidate) {
            let suffix = " \(n)"
            candidate = String(name.prefix(nameLength - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            n += 1
        }
        taken.insert(candidate)
        return candidate
    }

    /// A licensee's name, short: "DENVER, CITY AND COUNTY OF" is "Denver", "Fairmount Fire Protection District" is
    /// "Fairmount FPD", "Cabarrus County Sheriff's Office" is "Cabarrus Co SO".
    static func shortName(_ name: String) -> String {
        var s = " " + name.uppercased().replacingOccurrences(of: "&", with: " AND ") + " "
        s = s.replacingOccurrences(of: #"[.'’]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[,()/#-]"#, with: " ", options: .regularExpression)
        let phrases: [(String, String)] = [
            ("CITY AND COUNTY OF", ""), ("CITY OF", ""), ("TOWN OF", ""), ("VILLAGE OF", ""), ("COUNTY OF", "CO"),
            ("TOWNSHIP OF", "TWP"), ("BOROUGH OF", ""), ("STATE OF", ""), ("COMMONWEALTH OF", ""), ("THE", ""),
            ("FIRE PROTECTION DISTRICT", "FPD"), ("FIRE PROTECTION DIST", "FPD"), ("FIRE DISTRICT", "FD"),
            ("FIRE DEPARTMENT", "FD"), ("FIRE DEPT", "FD"), ("FIRE AND RESCUE", "FR"), ("FIRE RESCUE", "FR"),
            ("VOLUNTEER FIRE COMPANY", "VFC"), ("VOLUNTEER FIRE DEPARTMENT", "VFD"), ("EMERGENCY SERVICES DISTRICT", "ESD"),
            ("SHERIFFS OFFICE", "SO"), ("SHERIFFS DEPARTMENT", "SO"), ("SHERIFF OFFICE", "SO"), ("SHERIFF", "SO"),
            ("POLICE DEPARTMENT", "PD"), ("POLICE DEPT", "PD"), ("STATE POLICE", "SP"), ("HIGHWAY PATROL", "HP"),
            ("DEPARTMENT OF PUBLIC SAFETY", "DPS"), ("PUBLIC SAFETY", "PS"), ("EMERGENCY MEDICAL SERVICES", "EMS"),
            ("AMBULANCE", "AMB"), ("RESCUE SQUAD", "RS"), ("MEDICAL CENTER", "MC"), ("HOSPITAL", "HOSP"),
            ("COMMUNICATIONS", "COMM"), ("EMERGENCY MANAGEMENT", "EM"), ("DEPARTMENT", "DEPT"), ("DISTRICT", "DIST"),
            ("COUNTY", "CO"), ("TOWNSHIP", "TWP"), ("INCORPORATED", ""), ("INC", ""), ("LLC", ""), ("CORPORATION", ""),
            ("AUTHORITY", "AUTH"), ("REGIONAL", "REG"), ("NATIONAL", "NATL"), ("UNIVERSITY", "UNIV"), ("SAINT", "ST"),
            ("MOUNT", "MT"), ("NORTH", "N"), ("SOUTH", "S"), ("EAST", "E"), ("WEST", "W"), ("AND", ""),
        ]
        for (long, short) in phrases {
            s = s.replacingOccurrences(of: " \(long) ", with: short.isEmpty ? " " : " \(short) ")
            s = s.replacingOccurrences(of: " \(long) ", with: short.isEmpty ? " " : " \(short) ")
        }
        let keepUpper: Set<String> = ["FD", "FPD", "FR", "VFC", "VFD", "ESD", "SO", "PD", "SP", "HP", "DPS", "PS", "EMS", "RS",
                                      "MC", "EM", "N", "S", "E", "W", "II", "III", "IV"]
        let words = s.split(separator: " ").map { w -> String in
            let word = String(w)
            if keepUpper.contains(word) || word.contains(where: \.isNumber) { return word }
            return word.prefix(1) + word.dropFirst().lowercased()
        }
        var out = words.joined(separator: " ")
        // Keep the ending that says what it is (FD, SO, ...) and cut the place name instead.
        if out.count > nameLength, let last = words.last, keepUpper.contains(last), words.count > 1 {
            let head = words.dropLast().joined(separator: " ")
            out = String(head.prefix(nameLength - last.count - 1)).trimmingCharacters(in: .whitespaces) + " " + last
        }
        return out.isEmpty ? "Public Safety" : out
    }
}

extension PublicSafety.Hit {
    /// Receive-only at low power, in a zone for its kind of agency.
    var candidate: Candidate {
        Candidate(id: id, name: label ?? ChannelPlan.shortName(agency), zone: category.zone, zoneOwnName: category == .interop,
                  rx: hertz, tx: hertz, mode: mode, rxOnly: true)
    }
}

extension ChannelPlan {
    init(hits: [PublicSafety.Hit], zip: String, takenChannels: Set<String>, takenZones: Set<String>, room: Int,
         existing: Set<String> = [], duplicates: Bool = false) {
        let order = PublicSafety.Category.allCases
        let sorted = hits.enumerated().sorted { (order.firstIndex(of: $0.element.category)!, $0.offset) < (order.firstIndex(of: $1.element.category)!, $1.offset) }
        self.init(sorted.map(\.element.candidate), zip: zip, takenChannels: takenChannels, takenZones: takenZones, room: room,
                  existing: existing, duplicates: duplicates)
    }
}
