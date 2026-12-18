import AppKit
import SwiftUI
import WebKit

/// What the editor page tells the app when one of its buttons is clicked: the names in use, how many channels still
/// fit, and each channel there is.
struct PublicSafetyRequest: Sendable {
    struct Existing: Sendable, Hashable {
        var index: Int
        var number: Int?
        var name: String
        /// The channel's Candidate.key: what an import must not add again.
        var key: String
        /// The key with a digital channel's timeslot and talk group too: what Duplicates… compares, so channels to
        /// different talk groups on one repeater aren't duplicates.
        var exact: String
        var mode: String
        var zones: [String]
    }
    var channels: Set<String>
    var zones: Set<String>
    var room: Int
    var existing: [Existing] = []

    /// The key of each channel there, with its name.
    var existingKeys: [String: String] { Dictionary(existing.map { ($0.key, $0.name) }, uniquingKeysWith: { a, _ in a }) }
}

/// The page's "Public Safety…", "Repeaters…" and "Duplicates…" buttons: they ask the app, and get back the rows to import
/// or the channels to remove. Only the editor page itself may ask.
@MainActor
final class PublicSafetyBridge: NSObject, WKScriptMessageHandlerWithReply {
    var choose: (PublicSafetyRequest) async -> ChannelPlan? = { _ in nil }
    var chooseRepeaters: (PublicSafetyRequest) async -> ChannelPlan? = { _ in nil }
    /// The channels (indexes into the request's list) to remove, and whether they were matched by name.
    var chooseDuplicates: (PublicSafetyRequest) async -> (remove: [Int], byName: Bool)? = { _ in nil }

    /// Adds the buttons to the channel table's actions, and does what the app sends back. The key of a channel is worked
    /// out as Candidate.key does it.
    static let script = """
    document.addEventListener('DOMContentLoaded', () => {
        const app = document.querySelector('script[src*="/editor/app.js"]');
        if (!app) return;
        const s = document.createElement('script');
        s.type = 'module';
        s.textContent = `
            const base = ${JSON.stringify(app.src)};
            const { register } = await import(new URL("./extensions.js", base).href);
            const { parse, stringify, exportTable, importTable } = await import(new URL("../codeplug/csv.js", base).href);
            const { LIMITS } = await import(new URL("../codeplug/records.js", base).href);
            const { remove } = await import(new URL("../codeplug/model.js", base).href);
            const group = (c) => c.kind === 0 ? (c.mode === "dmr" ? "DMR" : c.mode === "fm" ? "FM" : String(c.mode))
                : c.kind === 2 ? "P25" : c.kind === 4 ? "NXDN" : "K" + c.kind;
            const key = (c) => {
                const g = group(c);
                const code = g === "DMR" ? String(c.colorCode ?? 1)
                    : g === "P25" ? (c.params?.rxNac ?? 0x293).toString(16).toUpperCase()
                    : g === "NXDN" ? String(c.params?.rxRan ?? 0) : "";
                return c.rxHz + "|" + c.txHz + "|" + g + "|" + code;
            };
            const exact = (c) => group(c) === "FM" ? key(c)
                : key(c) + "|" + (c.timeslot ?? 1) + "|" + (c.contact && typeof c.contact === "object" ? c.contact.type + c.contact.id : "none");
            const request = (m, op) => ({ op, channels: m.channels.map((c) => c.name), zones: m.zones.map((z) => z.name),
                room: LIMITS.channels - m.channels.length,
                existing: m.channels.map((c, index) => ({ index, number: c.number ?? null, name: c.name, key: key(c), exact: exact(c), mode: group(c),
                    zones: m.zones.filter((z) => z.channels.includes(c)).map((z) => z.name) })) });
            // The table as it is, with the new rows added under the same columns: an import replaces a whole table.
            const merged = (m, table, extra) => {
                const rows = parse(exportTable(m, table)), add = parse(extra), header = rows[0];
                const at = add[0].map((h) => header.indexOf(h));
                for (const row of add.slice(1)) {
                    const out = header.map(() => "");
                    at.forEach((j, k) => { if (j >= 0) out[j] = row[k]; });
                    rows.push(out);
                }
                return stringify(rows);
            };
            async function add(api, op) {
                const m = api.model;
                const plan = await webkit.messageHandlers.publicSafety.postMessage(request(m, op));
                if (!plan) return;
                const results = [];
                api.change(op === "repeaters" ? "Add Repeaters" : "Add Public Safety Channels", () => {
                    results.push(importTable(m, merged(m, "channels", plan.channels), "channels"));
                    results.push(importTable(m, merged(m, "zones", plan.zones), "zones"));
                });
                const problems = results.flatMap((r) => r.problems);
                const added = results[0]?.added ?? 0, zones = results[1]?.added ?? 0;
                const what = op === "repeaters" ? " repeater channels" : " receive-only channels";
                api.say(problems.length
                    ? "Added " + added + what + ", with " + problems.length + " problems. Undo takes them all out again."
                    : "Added " + added + what + " in " + zones + " new zones. Undo takes them out again.",
                    problems.length ? "warn" : "ok");
            }
            // Removes the chosen channels. A zone that held one gets the copy that stays (the first of its group not
            // removed), so no zone loses a channel.
            async function dedupe(api) {
                const m = api.model;
                const asked = request(m, "duplicates");
                const reply = await webkit.messageHandlers.publicSafety.postMessage(asked);
                if (!reply || !reply.remove.length) return;
                const gone = new Set(reply.remove.map((i) => m.channels[i]));
                const keep = new Map();
                for (const c of m.channels) if (!gone.has(c) && !keep.has(exact(c))) keep.set(exact(c), c);
                const sameName = new Map();
                for (const c of m.channels) if (!gone.has(c) && !sameName.has(c.name)) sameName.set(c.name, c);
                api.change("Remove Duplicate Channels", () => {
                    for (const z of m.zones) {
                        z.channels = z.channels.flatMap((c) => {
                            if (!gone.has(c)) return [c];
                            const other = keep.get(exact(c)) ?? (reply.byName ? sameName.get(c.name) : null);
                            return other && !z.channels.includes(other) ? [other] : [];
                        }).filter((c, i, list) => list.indexOf(c) === i);
                    }
                    remove(m, "channels", [...gone]);
                });
                api.say("Removed " + gone.size + " duplicate channels. Undo puts them back.", "ok");
            }
            register({ tableActions: (tab, api) => {
                if (tab !== "channels") return [];
                const full = LIMITS.channels <= api.model.channels.length;
                return [api.button("Public Safety…", () => add(api, "publicSafety"), { disabled: full }),
                    api.button("Repeaters…", () => add(api, "repeaters"), { disabled: full }),
                    api.button("Duplicates…", () => dedupe(api), { disabled: api.model.channels.length < 2 })];
            } });
            document.querySelector(".ed-tabs [aria-selected=true]")?.click();
        `;
        document.head.append(s);
    });
    """

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == SiteHandler.scheme,
              let body = message.body as? [String: Any]
        else { return (nil, "Not allowed.") }
        let existing = (body["existing"] as? [[String: Any]] ?? []).compactMap { e -> PublicSafetyRequest.Existing? in
            guard let index = e["index"] as? Int, let key = e["key"] as? String else { return nil }
            return .init(index: index, number: e["number"] as? Int, name: e["name"] as? String ?? "", key: key,
                         exact: e["exact"] as? String ?? key, mode: e["mode"] as? String ?? "", zones: e["zones"] as? [String] ?? [])
        }
        let request = PublicSafetyRequest(channels: Set(body["channels"] as? [String] ?? []), zones: Set(body["zones"] as? [String] ?? []),
                                          room: body["room"] as? Int ?? 0, existing: existing)
        switch body["op"] as? String {
        case "duplicates":
            guard let answer = await chooseDuplicates(request), !answer.remove.isEmpty else { return (nil, nil) }
            return (["remove": answer.remove, "byName": answer.byName], nil)
        case let op:
            let ask = op == "repeaters" ? chooseRepeaters : choose
            guard let plan = await ask(request), !plan.channels.isEmpty else { return (nil, nil) }
            return (["channels": plan.channelsCSV, "zones": plan.zonesCSV], nil)
        }
    }
}

// MARK: The sheet

/// The search and what is ticked. Every frequency found is a row with its own checkbox; the presets for kinds of agency
/// and modes tick or untick all their rows at once, and single rows can be changed after.
@MainActor
final class PublicSafetySearch: ObservableObject {
    typealias Category = PublicSafety.Category
    typealias ModeGroup = PublicSafety.ModeGroup

    let data: PublicSafety?
    let request: PublicSafetyRequest
    @Published var zip = UserDefaults.standard.string(forKey: "PublicSafetyZIP") ?? ""
    @Published var miles = 15.0
    @Published var mobile = false
    @Published var filter = ""
    @Published var categories: Set<Category> = [.fire, .police, .ems, .government, .interop]
    @Published var modes: Set<ModeGroup> = [.fm, .p25]
    @Published var ticked: Set<String> = []
    @Published private(set) var allowDuplicates = false
    /// Why a row is a duplicate: in the codeplug already, or the same as another row.
    @Published private(set) var notes: [String: String] = [:]
    @Published var sortOrder = [KeyPathComparator(\PublicSafety.Hit.miles)]
    @Published private(set) var hits: [PublicSafety.Hit] = []
    @Published private(set) var problem: String?

    init(data: PublicSafety?, request: PublicSafetyRequest) {
        self.data = data
        self.request = request
        update()
    }

    /// A new search: the rows the presets choose are ticked.
    func update() {
        var found: [PublicSafety.Hit] = []
        problem = nil
        let zip = zip.trimmingCharacters(in: .whitespaces)
        if data == nil {
            problem = "The public safety data is missing from the app."
        } else if zip.isEmpty {
        } else if zip.count != 5 || !zip.allSatisfy(\.isNumber) {
            problem = "Type a 5-digit ZIP code."
        } else if let list = data!.search(zip: zip, miles: miles, categories: Set(Category.allCases), digital: true, mobile: mobile) {
            found = list
            UserDefaults.standard.set(zip, forKey: "PublicSafetyZIP")
        } else {
            problem = "\(zip) isn't a ZIP code in the Census list."
        }
        hits = found + Interop.hits
        // The interop channels' own names win over a licensee's, then the nearest.
        let order = hits.sorted { ($0.category == .interop ? 0 : 1, $0.miles) < ($1.category == .interop ? 0 : 1, $1.miles) }
        notes = Duplicates.notes(order.map { ($0.id, $0.candidate.key, $0.label ?? $0.displayName) }, existing: request.existingKeys)
        ticked = Set(hits.filter(preset).map(\.id))
    }

    private func preset(_ hit: PublicSafety.Hit) -> Bool {
        categories.contains(hit.category) && modes.contains(hit.mode.group) && may(hit)
    }

    /// Whether the row can be ticked: a duplicate only with Allow Duplicates.
    func may(_ hit: PublicSafety.Hit) -> Bool { allowDuplicates || notes[hit.id] == nil }

    func setAllowDuplicates(_ on: Bool) {
        allowDuplicates = on
        retick { notes[$0.id] != nil }
    }

    func set(_ category: Category, _ on: Bool) {
        if on { categories.insert(category) } else { categories.remove(category) }
        retick { $0.category == category }
    }

    func set(_ mode: ModeGroup, _ on: Bool) {
        if on { modes.insert(mode) } else { modes.remove(mode) }
        retick { $0.mode.group == mode }
    }

    private func retick(_ affected: (PublicSafety.Hit) -> Bool) {
        for hit in hits where affected(hit) {
            if preset(hit) { ticked.insert(hit.id) } else { ticked.remove(hit.id) }
        }
    }

    func tickShown(_ on: Bool) {
        for hit in shown where !on || may(hit) { if on { ticked.insert(hit.id) } else { ticked.remove(hit.id) } }
    }

    func count(_ category: Category) -> Int { hits.filter { $0.category == category }.count }
    func count(_ mode: ModeGroup) -> Int { hits.filter { $0.mode.group == mode }.count }

    var shown: [PublicSafety.Hit] {
        let words = filter.lowercased().split(separator: " ")
        return hits.filter { hit in
            words.allSatisfy { hit.agency.lowercased().contains($0) || hit.megahertz.contains($0) || (hit.label?.lowercased().contains($0) ?? false) }
        }.sorted(using: sortOrder)
    }

    var chosen: [PublicSafety.Hit] { hits.filter { ticked.contains($0.id) } }

    var plan: ChannelPlan {
        ChannelPlan(hits: chosen.sorted { ($0.miles, $0.agency, $0.hertz) < ($1.miles, $1.agency, $1.hertz) }, zip: zip,
                         takenChannels: request.channels, takenZones: request.zones, room: request.room,
                         existing: Set(request.existingKeys.keys), duplicates: allowDuplicates)
    }
}

struct PublicSafetyView: View {
    @ObservedObject var search: PublicSafetySearch
    let done: (ChannelPlan?) -> Void

    private static let radii: [Double] = [5, 10, 15, 25, 40, 60]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add Public Safety Channels").font(.headline)
                Text("Fire, police, EMS and local government frequencies licensed near a ZIP code, and the national interoperability channels. Tick the ones you want: they're added receive-only, at low power.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                TextField("ZIP code", text: $search.zip).frame(width: 84).textFieldStyle(.roundedBorder)
                Picker("Within", selection: $search.miles) {
                    ForEach(Self.radii, id: \.self) { Text("\(Int($0)) miles").tag($0) }
                }.fixedSize()
                Toggle("Mobile-only frequencies", isOn: $search.mobile)
                    .help("Often repeater inputs, which you only hear near a mobile radio. Fireground and tactical channels are listed this way too.")
                Spacer()
                TextField("Filter by name or MHz", text: $search.filter).frame(width: 190).textFieldStyle(.roundedBorder)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Agencies").foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        ForEach(PublicSafety.Category.allCases) { c in
                            Toggle("\(c.title) (\(search.count(c)))", isOn: Binding(get: { search.categories.contains(c) }, set: { search.set(c, $0) }))
                        }
                    }
                }
                GridRow {
                    Text("Modes").foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        ForEach(PublicSafety.ModeGroup.allCases) { m in
                            Toggle("\(m.rawValue) (\(search.count(m)))", isOn: Binding(get: { search.modes.contains(m) }, set: { search.set(m, $0) }))
                                .help(m == .dmr ? "DMR colour codes aren't in the FCC data: these are set to colour code 1." : m == .fm ? "Analog FM." : "Your firmware must have this mode.")
                        }
                        Spacer()
                        Toggle("Allow duplicates", isOn: Binding(get: { search.allowDuplicates }, set: { search.setAllowDuplicates($0) }))
                            .help("Lets you add a channel that is already in the codeplug, or the same as another one here.")
                        Button("Select All") { search.tickShown(true) }.controlSize(.small)
                        Button("Select None") { search.tickShown(false) }.controlSize(.small)
                    }
                }
            }
            .font(.callout)
            Table(search.shown, sortOrder: $search.sortOrder) {
                TableColumn("") { (hit: PublicSafety.Hit) in
                    Toggle("", isOn: Binding(get: { search.ticked.contains(hit.id) },
                                             set: { if $0 { search.ticked.insert(hit.id) } else { search.ticked.remove(hit.id) } }))
                        .labelsHidden()
                        .disabled(!search.may(hit))
                }.width(20)
                TableColumn("Licensee", value: \.agency) { hit in
                    Text(hit.label.map { "\($0) · \(hit.agency)" } ?? hit.displayName).lineLimit(1).help(hit.displayName)
                }.width(min: 180, ideal: 230)
                TableColumn("Type", value: \.category.title).width(min: 60, ideal: 100)
                TableColumn("MHz", value: \.hertz) { Text($0.megahertz).monospacedDigit() }.width(min: 70, ideal: 76)
                TableColumn("Mode", value: \.mode.title) { Text($0.mode.title + ($0.base ? "" : " · mobile")) }.width(min: 60, ideal: 90)
                TableColumn("Miles", value: \.miles) { Text($0.category == .interop ? "—" : String(format: "%.1f", $0.miles)).monospacedDigit() }.width(min: 50, ideal: 56)
                TableColumn("Note") { (hit: PublicSafety.Hit) in
                    Text(search.notes[hit.id] ?? "").foregroundStyle(.secondary).lineLimit(1).help(search.notes[hit.id] ?? "")
                }.width(min: 60, ideal: 130)
            }
            .overlay {
                if search.hits.count == Interop.channels.count {
                    Text(search.problem ?? (search.zip.isEmpty ? "Type a ZIP code to find local agencies." : "Nothing licensed within \(Int(search.miles)) miles.")).foregroundStyle(.secondary).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            Text(footnote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(count).font(.callout).foregroundStyle(search.ticked.count > search.request.room ? .orange : .secondary)
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Add \(min(search.ticked.count, search.request.room)) Channels") { done(search.plan) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(search.ticked.isEmpty || search.request.room == 0)
            }
        }
        .padding(16)
        .frame(width: 920, height: 600)
        .onChange(of: search.zip) { search.update() }
        .onChange(of: search.miles) { search.update() }
        .onChange(of: search.mobile) { search.update() }
    }

    private var footnote: String {
        let date = search.data?.source.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression)
            .map { " of \(search.data!.source[$0])" } ?? ""
        return "From the FCC's licence records\(date). A licence lists the frequencies an agency may use, not what it uses today, "
            + "so some will be quiet. 700/800 MHz is outside the DM-32UV's bands, and trunked systems aren't listed: "
            + "they need a control channel and system IDs the FCC data doesn't have. "
            + "Distances are to the ZIP code's centre."
    }

    private var count: String {
        let ticked = search.ticked.count, room = search.request.room
        if ticked > room { return "\(ticked) ticked, but only \(room) fit in the codeplug: the nearest are added." }
        return "\(ticked) of \(search.hits.count) ticked" + (search.filter.isEmpty ? "" : ", \(search.shown.count) shown")
    }
}

extension EditorController {
    /// The sheet over the editor window; nil when the user cancels.
    func choosePublicSafety(_ request: PublicSafetyRequest) async -> ChannelPlan? {
        guard let window else { return nil }
        let search = PublicSafetySearch(data: publicSafety, request: request)
        return await withCheckedContinuation { continuation in
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.contentViewController = NSHostingController(rootView: PublicSafetyView(search: search) { plan in
                window.endSheet(sheet)
                continuation.resume(returning: plan)
            })
            window.beginSheet(sheet)
        }
    }
}
