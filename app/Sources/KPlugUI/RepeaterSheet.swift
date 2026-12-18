import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The repeaters near a ZIP code: RadioID's digital ones, downloaded to this Mac when needed, and those in files the user
/// opens. Every repeater is a row with a checkbox; the mode presets tick or untick theirs.
@MainActor
final class RepeaterSearch: ObservableObject {
    typealias ModeGroup = PublicSafety.ModeGroup

    let data: PublicSafety?
    let places: Places?
    let radioID: RadioIDRepeaters
    let request: PublicSafetyRequest
    @Published var zip = UserDefaults.standard.string(forKey: "PublicSafetyZIP") ?? ""
    @Published var miles = 25.0
    @Published var filter = ""
    @Published var modes: Set<ModeGroup> = [.fm, .dmr, .p25, .nxdn]
    @Published var gmrs = false
    @Published var ticked: Set<String> = []
    @Published private(set) var allowDuplicates = false
    /// Why a row is a duplicate: in the codeplug already, or the same as another row.
    @Published private(set) var notes: [String: String] = [:]
    @Published var sortOrder = [KeyPathComparator(\Repeater.sortMiles)]
    @Published private(set) var found: [Repeater] = []
    @Published private(set) var files: [(name: String, repeaters: [Repeater])] = []
    @Published private(set) var states: [String] = []
    @Published private(set) var busy: String?
    @Published private(set) var problem: String?
    private var downloads: Task<Void, Never>?

    init(data: PublicSafety?, places: Places?, radioID: RadioIDRepeaters, request: PublicSafetyRequest) {
        self.data = data
        self.places = places
        self.radioID = radioID
        self.request = request
        update()
    }

    private var centre: (lat: Double, lon: Double)? {
        let zip = zip.trimmingCharacters(in: .whitespaces)
        return zip.count == 5 ? data?.zips[zip] : nil
    }

    /// A new place or radius: the states it touches are downloaded if this Mac doesn't have them yet.
    func update(refresh: Bool = false) {
        problem = nil
        let zip = zip.trimmingCharacters(in: .whitespaces)
        guard let places, data != nil else { return problem = "The place data is missing from the app." }
        guard let centre else {
            states = []
            found = []
            if !zip.isEmpty { problem = zip.count == 5 && zip.allSatisfy(\.isNumber) ? "\(zip) isn't a ZIP code in the Census list." : "Type a 5-digit ZIP code." }
            return relist()
        }
        UserDefaults.standard.set(zip, forKey: "PublicSafetyZIP")
        states = places.states(near: centre, miles: miles)
        let missing = refresh ? states : states.filter { radioID.saved($0) == nil }
        relist()
        guard !missing.isEmpty else { return }
        downloads?.cancel()
        downloads = Task {
            for state in missing {
                guard !Task.isCancelled else { return }
                busy = "Downloading \(USStates.names[state] ?? state) from RadioID…"
                do { try await radioID.update(state) } catch {
                    problem = "RadioID couldn't be reached: \(error.localizedDescription)"
                    break
                }
                relist()
            }
            busy = nil
        }
    }

    /// The list again from what is saved and opened, with distances, and the presets' ticks for new rows.
    private func relist() {
        let before = Set(found.map(\.id))
        let fromRadioID = states.flatMap { radioID.repeaters($0) }
        let byFrequency = Dictionary(fromRadioID.map { ($0.rx, $0) }, uniquingKeysWith: { a, _ in a })
        var list = fromRadioID + files.flatMap(\.repeaters).map { r in
            // RepeaterBook's DIG: RadioID's repeater on the same frequency says which mode, and its codes.
            guard r.unknownDigital, let known = byFrequency[r.rx] else { return r }
            var r = r
            (r.mode, r.tx, r.colorCode, r.nac, r.ran, r.unknownDigital) = (known.mode, known.tx, known.colorCode, known.nac, known.ran, false)
            r.rxTone = ""
            r.txTone = ""
            return r
        }
        for i in list.indices {
            guard let centre, let places else { break }
            // A city without a state: the nearest place of that name in the states around the ZIP code.
            let at = list[i].state.isEmpty
                ? states.compactMap { places.locate(list[i].city, $0) }.min { PublicSafety.miles(centre, $0) < PublicSafety.miles(centre, $1) }
                : places.locate(list[i].city, list[i].state)
            if let at { list[i].miles = PublicSafety.miles(centre, at) }
        }
        // Within the radius; a file's repeaters whose place is unknown are kept: the user chose that file.
        found = list.filter { r in r.candidate != nil && (r.miles.map { $0 <= miles } ?? (r.source != "RadioID")) }
        // RadioID's entries first (they carry the codes), then the nearest.
        let order = found.sorted { ($0.source == "RadioID" ? 0 : 1, $0.sortMiles) < ($1.source == "RadioID" ? 0 : 1, $1.sortMiles) }
        notes = Duplicates.notes(order.map { ($0.id, $0.candidate!.key, $0.label) }, existing: request.existingKeys)
        for r in found where !may(r) { ticked.remove(r.id) }
        for r in found where !before.contains(r.id) && preset(r) { ticked.insert(r.id) }
    }

    func open(_ url: URL) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let (list, skipped) = try ChirpFile.read(text, source: url.lastPathComponent)
            files.removeAll { $0.name == url.lastPathComponent }
            files.append((url.lastPathComponent, list))
            relist()
            let mine = list.filter { r in !found.contains { $0.id == r.id } }
            let digital = mine.filter { r in r.unknownDigital && !found.contains { $0.rx == r.rx && $0.source == "RadioID" } }.count
            let outOfBand = mine.filter { !Repeater.inBand($0.rx) || !Repeater.inBand($0.tx) }.count
            let notes = [
                skipped > 0 ? "\(skipped) in a mode the radio has no channel for (AM, D-STAR, Fusion)" : nil,
                digital > 0 ? "\(digital) digital \(digital == 1 ? "entry" : "entries") whose mode RadioID doesn't know" : nil,
                outOfBand > 0 ? "\(outOfBand) outside the radio's bands" : nil,
            ].compactMap { $0 }
            if !notes.isEmpty { problem = "\(url.lastPathComponent): left out \(notes.joined(separator: "; "))." }
        } catch {
            problem = "\(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func preset(_ r: Repeater) -> Bool {
        may(r) && (r.isGMRS ? gmrs && modes.contains(r.mode.group) : modes.contains(r.mode.group))
    }

    /// Whether the row can be ticked: a duplicate only with Allow Duplicates.
    func may(_ r: Repeater) -> Bool { allowDuplicates || notes[r.id] == nil }

    func setAllowDuplicates(_ on: Bool) {
        allowDuplicates = on
        for r in found where notes[r.id] != nil { if preset(r) { ticked.insert(r.id) } else { ticked.remove(r.id) } }
    }

    func set(_ mode: ModeGroup, _ on: Bool) {
        if on { modes.insert(mode) } else { modes.remove(mode) }
        for r in found where r.mode.group == mode { if preset(r) { ticked.insert(r.id) } else { ticked.remove(r.id) } }
    }

    func setGMRS(_ on: Bool) {
        gmrs = on
        for r in found where r.isGMRS { if preset(r) { ticked.insert(r.id) } else { ticked.remove(r.id) } }
    }

    func tickShown(_ on: Bool) { for r in shown where !on || may(r) { if on { ticked.insert(r.id) } else { ticked.remove(r.id) } } }

    func count(_ mode: ModeGroup) -> Int { found.filter { $0.mode.group == mode && !$0.isGMRS }.count }
    var gmrsCount: Int { found.filter(\.isGMRS).count }

    var shown: [Repeater] {
        let words = filter.lowercased().split(separator: " ")
        return found.filter { r in
            words.allSatisfy { w in [r.callsign, r.name, r.place, r.megahertz, r.source].contains { $0.lowercased().contains(w) } }
        }.sorted(using: sortOrder)
    }

    var chosen: [Repeater] { found.filter { ticked.contains($0.id) }.sorted { ($0.sortMiles, $0.rx) < ($1.sortMiles, $1.rx) } }

    var plan: ChannelPlan {
        ChannelPlan(chosen.compactMap(\.candidate), zip: zip.trimmingCharacters(in: .whitespaces), takenChannels: request.channels,
                    takenZones: request.zones, room: request.room, existing: Set(request.existingKeys.keys), duplicates: allowDuplicates)
    }

    var status: String {
        if let busy { return busy }
        guard !states.isEmpty else { return "" }
        let dates = states.compactMap { radioID.saved($0) }
        let oldest = dates.min().map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "not yet"
        return "RadioID: \(states.joined(separator: ", ")), saved \(oldest)"
    }
}

extension Repeater {
    /// What the list calls it.
    var label: String { name.isEmpty ? [callsign, city].filter { !$0.isEmpty }.joined(separator: " ") : name }
    /// Unknown distances sort last.
    var sortMiles: Double { miles ?? .greatestFiniteMagnitude }
}

struct RepeaterView: View {
    @ObservedObject var search: RepeaterSearch
    let done: (ChannelPlan?) -> Void
    @State private var opening = false

    private static let radii: [Double] = [10, 25, 50, 75, 100]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add Repeaters").font(.headline)
                Text("DMR, P25 and NXDN repeaters from RadioID.net near a ZIP code, and FM repeaters from a CHIRP file you download from RepeaterBook or another directory. Tick the ones you want.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                TextField("ZIP code", text: $search.zip).frame(width: 84).textFieldStyle(.roundedBorder)
                Picker("Within", selection: $search.miles) {
                    ForEach(Self.radii, id: \.self) { Text("\(Int($0)) miles").tag($0) }
                }.fixedSize()
                Button("Update from RadioID") { search.update(refresh: true) }
                    .disabled(search.states.isEmpty || search.busy != nil)
                    .help("Downloads these states' repeaters again. Only the state's name is sent to RadioID.net.")
                Button("Open CHIRP File…") { opening = true }
                    .help("A CHIRP CSV export, from RepeaterBook or elsewhere. Its repeaters are added to the list.")
                Spacer()
                TextField("Filter", text: $search.filter).frame(width: 150).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 12) {
                Text("Modes").foregroundStyle(.secondary)
                ForEach(PublicSafety.ModeGroup.allCases) { m in
                    Toggle("\(m.rawValue) (\(search.count(m)))", isOn: Binding(get: { search.modes.contains(m) }, set: { search.set(m, $0) }))
                }
                Toggle("GMRS, receive only (\(search.gmrsCount))", isOn: Binding(get: { search.gmrs }, set: { search.setGMRS($0) }))
                    .help("The DM-32UV isn't certified for GMRS, so these channels can't transmit.")
                Spacer()
                Toggle("Allow duplicates", isOn: Binding(get: { search.allowDuplicates }, set: { search.setAllowDuplicates($0) }))
                    .help("Lets you add a repeater that is already in the codeplug, or the same as another one here.")
                Button("Select All") { search.tickShown(true) }.controlSize(.small)
                Button("Select None") { search.tickShown(false) }.controlSize(.small)
            }
            .font(.callout)
            Table(search.shown, sortOrder: $search.sortOrder) {
                TableColumn("") { (r: Repeater) in
                    Toggle("", isOn: Binding(get: { search.ticked.contains(r.id) },
                                             set: { if $0 { search.ticked.insert(r.id) } else { search.ticked.remove(r.id) } }))
                        .labelsHidden()
                        .disabled(!search.may(r))
                }.width(20)
                TableColumn("Repeater", value: \.callsign) { r in Text(r.name.isEmpty ? r.callsign : r.name).lineLimit(1) }.width(min: 70, ideal: 100)
                TableColumn("Location", value: \.place) { Text($0.place).lineLimit(1) }.width(min: 90, ideal: 140)
                TableColumn("MHz", value: \.rx) { Text($0.megahertz).monospacedDigit() }.width(min: 70, ideal: 76)
                TableColumn("Offset") { (r: Repeater) in Text(r.offset).monospacedDigit() }.width(min: 56, ideal: 64)
                TableColumn("Mode", value: \.mode.title) { (r: Repeater) in Text(r.isGMRS ? "GMRS" : r.mode.title) }.width(min: 60, ideal: 84)
                TableColumn("Code / tone") { (r: Repeater) in Text(r.detail).lineLimit(1) }.width(min: 60, ideal: 90)
                TableColumn("Miles", value: \.sortMiles) { Text($0.miles.map { String(format: "%.1f", $0) } ?? "—").monospacedDigit() }.width(min: 46, ideal: 52)
                TableColumn("Source", value: \.source) { Text($0.source).lineLimit(1) }.width(min: 56, ideal: 70)
                TableColumn("Note") { (r: Repeater) in
                    Text(search.notes[r.id] ?? "").foregroundStyle(.secondary).lineLimit(1).help(search.notes[r.id] ?? "")
                }.width(min: 60, ideal: 120)
            }
            .overlay {
                if search.found.isEmpty {
                    Text(search.problem ?? search.busy ?? (search.zip.isEmpty ? "Type a ZIP code." : "No repeaters within \(Int(search.miles)) miles."))
                        .foregroundStyle(.secondary).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            Text("Repeater data courtesy of RadioID.net, downloaded to this Mac for your own use. Transmit is on only where both frequencies are in the amateur bands; others are receive-only. DMR channels get timeslot 1 and need a talkgroup (TX Contact) before you transmit. Distances are between town centres.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let problem = search.problem, !search.found.isEmpty { Text(problem).font(.callout).foregroundStyle(.orange).lineLimit(1) }
                else { Text(search.status).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Text("\(search.ticked.intersection(search.found.map(\.id)).count) ticked").font(.callout).foregroundStyle(.secondary)
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Add Channels") { done(search.plan) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(search.chosen.isEmpty || search.request.room == 0)
            }
        }
        .padding(16)
        .frame(width: 980, height: 600)
        .onChange(of: search.zip) { search.update() }
        .onChange(of: search.miles) { search.update() }
        .fileImporter(isPresented: $opening, allowedContentTypes: [.commaSeparatedText, .plainText], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] {
                let access = url.startAccessingSecurityScopedResource()
                search.open(url)
                if access { url.stopAccessingSecurityScopedResource() }
            }
        }
    }
}

extension EditorController {
    /// The repeater sheet over the editor window; nil when the user cancels.
    func chooseRepeaters(_ request: PublicSafetyRequest) async -> ChannelPlan? {
        guard let window else { return nil }
        let search = RepeaterSearch(data: publicSafety, places: places, radioID: radioID, request: request)
        return await withCheckedContinuation { continuation in
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.contentViewController = NSHostingController(rootView: RepeaterView(search: search) { plan in
                window.endSheet(sheet)
                continuation.resume(returning: plan)
            })
            window.beginSheet(sheet)
        }
    }
}
