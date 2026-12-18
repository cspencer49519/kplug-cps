import Foundation

/// A repeater from RadioID.net or from a file the user opened.
struct Repeater: Identifiable, Hashable, Sendable {
    var id: String
    var callsign: String
    /// The name the file gave it, if any.
    var name = ""
    var city = ""
    var state = ""
    var rx: Int
    var tx: Int
    var mode: PublicSafety.Mode
    var rxTone = ""
    var txTone = ""
    var colorCode: Int?
    var nac: String?
    var ran: Int?
    var source: String
    var miles: Double?
    /// A digital repeater whose file doesn't say which mode (RepeaterBook's "DIG"): no channel until RadioID tells.
    var unknownDigital = false

    var megahertz: String { String(format: "%.4f", Double(rx) / 1_000_000) }
    var offset: String {
        let d = Double(tx - rx) / 1_000_000
        return d == 0 ? "simplex" : String(format: "%+.3f", d)
    }
    var place: String { [city, state].filter { !$0.isEmpty }.joined(separator: ", ") }
    var detail: String {
        switch mode {
        case .dmr: colorCode.map { "CC \($0)" } ?? ""
        case .p25: nac.map { "NAC \($0)" } ?? ""
        case .nxdn48, .nxdn96: ran.map { "RAN \($0)" } ?? ""
        case .narrowFM, .wideFM: [txTone, rxTone == txTone ? "" : rxTone].filter { !$0.isEmpty }.joined(separator: " / ")
        }
    }

    /// GMRS and FRS channels: the DM-32UV isn't certified for them, so they are receive-only.
    var isGMRS: Bool { (462_550_000...462_725_000).contains(rx) || (467_550_000...467_725_000).contains(rx) }

    static func inBand(_ hz: Int) -> Bool { (136_000_000...174_000_000).contains(hz) || (400_000_000...480_000_000).contains(hz) }
    /// US amateur bands the DM-32UV covers: the only places it may transmit.
    static func amateur(_ hz: Int) -> Bool { (144_000_000...148_000_000).contains(hz) || (420_000_000...450_000_000).contains(hz) }

    /// The channel; nil when the radio can't receive it. Transmit is on only when both frequencies are amateur ones.
    var candidate: Candidate? {
        guard Self.inBand(rx), Self.inBand(tx), !unknownDigital else { return nil }
        let base = name.isEmpty ? ([callsign, city].filter { !$0.isEmpty }.joined(separator: " ")) : name
        let zone = isGMRS ? "GMRS" : "\(mode.group.rawValue) Rptrs"
        return Candidate(id: id, name: base.isEmpty ? megahertz : base, zone: zone, rx: rx, tx: tx, mode: mode,
                         rxOnly: !(Self.amateur(rx) && Self.amateur(tx)) || isGMRS, rxTone: rxTone, txTone: txTone,
                         colorCode: mode == .dmr ? colorCode ?? 1 : nil, timeslot: mode == .dmr ? 1 : nil, nac: nac, ran: ran)
    }
}

// MARK: Places

/// US cities, towns and census places (the Census Bureau's gazetteer), for repeaters listed by city.
struct Places: Sendable {
    private let byState: [String: [String: (lat: Double, lon: Double)]]

    static func load(from folder: URL) throws -> Places {
        let data = try NSData(contentsOf: folder.appendingPathComponent("places.dat")).decompressed(using: .zlib) as Data
        var byState: [String: [String: (Double, Double)]] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: " ", maxSplits: 3)
            guard f.count == 4, let lat = Double(f[1]), let lon = Double(f[2]) else { continue }
            byState[String(f[0]), default: [:]][f[3].lowercased()] = (lat / 10_000, lon / 10_000)
        }
        return Places(byState: byState)
    }

    func locate(_ city: String, _ state: String) -> (lat: Double, lon: Double)? {
        let st = USStates.code(state) ?? state.uppercased()
        let name = city.lowercased().trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let places = byState[st] else { return nil }
        return places[name] ?? places[name.replacingOccurrences(of: "saint ", with: "st. ")]
            ?? places[name.replacingOccurrences(of: "st ", with: "st. ")]
    }

    /// The states with a place within the radius: the ones to look for repeaters in.
    func states(near centre: (lat: Double, lon: Double), miles: Double) -> [String] {
        byState.filter { $0.value.values.contains { PublicSafety.miles(centre, $0) <= miles } }.keys.sorted()
    }
}

enum USStates {
    static let names: [String: String] = [
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California", "CO": "Colorado",
        "CT": "Connecticut", "DE": "Delaware", "DC": "District of Columbia", "FL": "Florida", "GA": "Georgia", "HI": "Hawaii",
        "ID": "Idaho", "IL": "Illinois", "IN": "Indiana", "IA": "Iowa", "KS": "Kansas", "KY": "Kentucky", "LA": "Louisiana",
        "ME": "Maine", "MD": "Maryland", "MA": "Massachusetts", "MI": "Michigan", "MN": "Minnesota", "MS": "Mississippi",
        "MO": "Missouri", "MT": "Montana", "NE": "Nebraska", "NV": "Nevada", "NH": "New Hampshire", "NJ": "New Jersey",
        "NM": "New Mexico", "NY": "New York", "NC": "North Carolina", "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma",
        "OR": "Oregon", "PA": "Pennsylvania", "RI": "Rhode Island", "SC": "South Carolina", "SD": "South Dakota",
        "TN": "Tennessee", "TX": "Texas", "UT": "Utah", "VT": "Vermont", "VA": "Virginia", "WA": "Washington",
        "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming", "PR": "Puerto Rico",
    ]
    static func code(_ state: String) -> String? {
        let s = state.trimmingCharacters(in: .whitespaces)
        if names[s.uppercased()] != nil { return s.uppercased() }
        return names.first { $0.value.caseInsensitiveCompare(s) == .orderedSame }?.key
    }
}

// MARK: RadioID

/// RadioID.net's DMR, NXDN and P25 repeaters, fetched a state at a time when the user searches and kept in files on this
/// Mac. Nothing is sent but the state's name. RadioID's data is for personal use: the files stay with the user.
@MainActor
final class RadioIDRepeaters {
    static let kinds = ["dmr", "nxdn", "p25"]
    let folder: URL
    /// Gets one URL; replaced in the tests.
    var fetch: (URL) async throws -> Data = RadioIDRepeaters.download

    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KPlug CPS/RadioID")) {
        self.folder = folder
    }

    private func file(_ kind: String, _ state: String) -> URL { folder.appendingPathComponent("\(kind)-\(state).json") }

    /// When the state's files were made; nil if there are none.
    func saved(_ state: String) -> Date? {
        Self.kinds.compactMap { try? file($0, state).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.min()
    }

    /// Downloads the state's repeaters, every kind, and replaces its files.
    func update(_ state: String) async throws {
        guard let name = USStates.names[state] else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for kind in Self.kinds {
            var all: [Any] = [], page = 1, pages = 1
            repeat {
                var url = URLComponents(string: "https://radioid.net/api/\(kind)/repeater/")!
                url.queryItems = [URLQueryItem(name: "state", value: name), URLQueryItem(name: "page", value: String(page))]
                let data = try await fetch(url.url!)
                guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PortError("RadioID sent something unexpected.") }
                all += reply["results"] as? [Any] ?? []
                pages = reply["pages"] as? Int ?? 1
                page += 1
                if page <= pages { try await Task.sleep(for: .milliseconds(300)) }   // gently
            } while page <= pages && page <= 50
            try JSONSerialization.data(withJSONObject: all).write(to: file(kind, state), options: .atomic)
        }
    }

    /// The repeaters saved for the state.
    func repeaters(_ state: String) -> [Repeater] {
        Self.kinds.flatMap { kind -> [Repeater] in
            guard let data = try? Data(contentsOf: file(kind, state)),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
            return list.compactMap { Self.repeater($0, kind) }
        }
    }

    static func repeater(_ r: [String: Any], _ kind: String) -> Repeater? {
        func text(_ key: String) -> String { (r[key] as? String ?? (r[key] as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespaces) }
        guard let mhz = Double(text("frequency")), (r["status"] as? String ?? "on-air") != "off-air",
              text("country").isEmpty || text("country") == "United States" else { return nil }
        let rx = Int((mhz * 1_000_000).rounded()), tx = rx + Int(((Double(text("offset")) ?? 0) * 1_000_000).rounded())
        let mode: PublicSafety.Mode
        switch kind {
        case "dmr": mode = .dmr
        case "p25": mode = .p25
        default: mode = text("channel_spacing") == "6.25" ? .nxdn48 : .nxdn96
        }
        let id = "radioid-\(kind)-\(text("identity_id").isEmpty ? "\(text("callsign"))-\(rx)" : text("identity_id"))"
        let nac = text("nac").uppercased()
        return Repeater(id: id, callsign: text("callsign"), city: text("city"), state: text("state"), rx: rx, tx: tx, mode: mode,
                        colorCode: (r["color_code"] as? Int).flatMap { (0...15).contains($0) ? $0 : nil },
                        nac: kind == "p25" && nac.range(of: #"^[0-9A-F]{1,3}$"#, options: .regularExpression) != nil ? nac : nil,
                        ran: kind == "nxdn" ? (r["ran"] as? Int).flatMap { (0...63).contains($0) ? $0 : nil } : nil,
                        source: "RadioID")
    }

    nonisolated static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return "KPlug-CPS/\(version) (+https://github.com/cspencer49519/kplug-cps)"
    }()

    nonisolated static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PortError("RadioID answered \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return data
    }
}

// MARK: CHIRP files

/// CHIRP's memory CSV, as RepeaterBook, CHIRP and many directories export it.
enum ChirpFile {
    /// The repeaters, and how many rows had a mode this adds no channel for (AM, D-STAR, Fusion). RepeaterBook's "DIG"
    /// rows are kept, marked `unknownDigital`.
    static func read(_ text: String, source: String) throws -> (repeaters: [Repeater], skipped: Int) {
        let rows = parse(text).filter { !($0.first ?? "").hasPrefix("#") }
        guard let head = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }),
              head.contains("frequency"), head.contains("duplex") || head.contains("offset")
        else { throw PortError("This isn't a CHIRP file: it has no Frequency and Duplex columns.") }
        func col(_ name: String) -> Int? { head.firstIndex(of: name) }
        var out: [Repeater] = [], skipped = 0
        for (n, row) in rows.dropFirst().enumerated() {
            func cell(_ name: String) -> String { col(name).flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : nil } ?? "" }
            guard let mhz = Double(cell("frequency")) else { continue }
            let rx = Int((mhz * 1_000_000).rounded())
            let offset = Int(((Double(cell("offset")) ?? 0) * 1_000_000).rounded())
            let tx: Int
            switch cell("duplex").lowercased() {
            case "+": tx = rx + offset
            case "-": tx = rx - offset
            case "split": tx = offset
            case "off": tx = rx
            default: tx = rx
            }
            let mode: PublicSafety.Mode
            switch cell("mode").uppercased() {
            case "FM", "": mode = .wideFM
            case "NFM": mode = .narrowFM
            case "DMR": mode = .dmr
            case "P25": mode = .p25
            case "NXDN": mode = .nxdn96
            case "DIG": mode = .dmr
            default: skipped += 1; continue
            }
            var rxTone = "", txTone = ""
            let ctcss = { (s: String) in Double(s).map { String(format: "%.1f", $0) } ?? "" }
            let dcs = { (code: String, pol: Character) in code.isEmpty ? "" : "D\(String(repeating: "0", count: max(0, 3 - code.count)))\(code)\(pol == "R" ? "I" : "N")" }
            let pol = Array(cell("dtcspolarity").uppercased())
            switch cell("tone") {
            case "Tone": txTone = ctcss(cell("rtonefreq"))
            case "TSQL": txTone = ctcss(cell("ctonefreq")); rxTone = txTone
            case "DTCS":
                txTone = dcs(cell("dtcscode"), pol.first ?? "N")
                rxTone = dcs(cell("rxdtcscode").isEmpty ? cell("dtcscode") : cell("rxdtcscode"), pol.count > 1 ? pol[1] : "N")
            default: break
            }
            let comment = cell("comment")
            let (city, state) = placeIn(comment)
            out.append(Repeater(id: "\(source)-\(n)-\(rx)", callsign: "", name: cell("name"), city: city, state: state, rx: rx, tx: tx,
                                mode: mode, rxTone: rxTone, txTone: txTone, source: source,
                                unknownDigital: cell("mode").uppercased() == "DIG"))
        }
        return (out, skipped)
    }

    /// The place a comment names: "City, ST" or "City, State", or a city alone, as RepeaterBook writes it (its state is
    /// then found near the ZIP code searched).
    static func placeIn(_ comment: String) -> (String, String) {
        let parts = comment.split(separator: ",", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return (parts.first ?? "", "") }
        let stateWords = parts[1].split(separator: " ")
        for n in stride(from: min(3, stateWords.count), through: 1, by: -1) {
            let candidate = stateWords.prefix(n).joined(separator: " ")
            if let code = USStates.code(candidate) { return (parts[0], code) }
        }
        return ("", "")
    }

    /// RFC 4180 rows.
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var chars = Array(text.replacingOccurrences(of: "\u{FEFF}", with: "")).makeIterator()
        var pending: Character? = nil
        while let c = pending ?? chars.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let next = chars.next() {
                        if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                    } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                row.append(field); field = ""
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []
            } else {
                field.append(c)
            }
        }
        row.append(field)
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}
