import AppKit
import SwiftUI

/// Channels that are the same as another one: by frequency and mode (Candidate.key), or by name. The first of each group
/// is kept, the others are ticked for removal, and any tick can be changed.
@MainActor
final class DuplicateFinder: ObservableObject {
    enum Match: String, CaseIterable, Identifiable {
        case settings = "Same frequencies and mode", name = "Same name"
        var id: String { rawValue }
    }
    typealias Channel = PublicSafetyRequest.Existing

    let request: PublicSafetyRequest
    @Published var match: Match = .settings { didSet { regroup() } }
    @Published var remove: Set<Int> = []
    @Published private(set) var groups: [[Channel]] = []

    init(request: PublicSafetyRequest) {
        self.request = request
        regroup()
    }

    private func regroup() {
        let key: (Channel) -> String = match == .settings ? { $0.exact }
            : { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }
        var order: [String] = [], byKey: [String: [Channel]] = [:]
        for c in request.existing.sorted(by: { ($0.number ?? .max, $0.index) < ($1.number ?? .max, $1.index) }) {
            let k = key(c)
            if byKey[k] == nil { order.append(k) }
            byKey[k, default: []].append(c)
        }
        groups = order.compactMap { byKey[$0]!.count > 1 ? byKey[$0] : nil }
        remove = Set(groups.flatMap { $0.dropFirst().map(\.index) })
    }

    /// The groups whose every copy is ticked: removing them all leaves none.
    var emptied: Int { groups.filter { $0.allSatisfy { remove.contains($0.index) } }.count }

    static func frequencies(_ key: String) -> String {
        let f = key.split(separator: "|")
        guard f.count >= 2, let rx = Double(f[0]), let tx = Double(f[1]) else { return "" }
        return rx == tx ? String(format: "%.4f", rx / 1e6) : String(format: "%.4f / %.4f", rx / 1e6, tx / 1e6)
    }
}

struct DuplicatesView: View {
    @ObservedObject var finder: DuplicateFinder
    let done: ([Int]?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Remove Duplicate Channels").font(.headline)
                Text("Channels with the same receive and transmit frequencies and mode (and the same colour code, NAC or RAN, timeslot and talk group), or with the same name. The first of each group stays; untick any you want to keep.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Find", selection: $finder.match) {
                ForEach(DuplicateFinder.Match.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
            List {
                ForEach(Array(finder.groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group, id: \.index) { c in
                            HStack(spacing: 10) {
                                Toggle("Remove", isOn: Binding(get: { finder.remove.contains(c.index) },
                                                               set: { if $0 { finder.remove.insert(c.index) } else { finder.remove.remove(c.index) } }))
                                    .toggleStyle(.checkbox)
                                Text(c.number.map { "#\($0)" } ?? "new").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                                Text(c.name).frame(width: 150, alignment: .leading).lineLimit(1)
                                Text(DuplicateFinder.frequencies(c.key)).monospacedDigit().frame(width: 150, alignment: .leading)
                                Text(c.mode).frame(width: 50, alignment: .leading)
                                Text(c.zones.isEmpty ? "No zone" : c.zones.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    } header: {
                        Text(finder.match == .settings ? "\(DuplicateFinder.frequencies(group[0].key)) MHz · \(group[0].mode)" : group[0].name)
                    }
                }
            }
            .overlay {
                if finder.groups.isEmpty {
                    Text(finder.match == .settings ? "No two channels have the same frequencies and mode." : "No two channels have the same name.")
                        .foregroundStyle(.secondary)
                }
            }
            Text("A zone that held a removed channel gets the one that stays instead. Undo puts everything back.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if finder.emptied > 0 {
                    Text("\(finder.emptied) \(finder.emptied == 1 ? "group has" : "groups have") every copy ticked: none of it will be left.")
                        .font(.callout).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Remove \(finder.remove.count) Channels") { done(Array(finder.remove).sorted()) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(finder.remove.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 760, height: 520)
    }
}

extension EditorController {
    /// The duplicates sheet over the editor window: the channels to remove, and whether they were matched by name; nil when
    /// the user cancels.
    func chooseDuplicates(_ request: PublicSafetyRequest) async -> (remove: [Int], byName: Bool)? {
        guard let window else { return nil }
        let finder = DuplicateFinder(request: request)
        let remove: [Int]? = await withCheckedContinuation { continuation in
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.contentViewController = NSHostingController(rootView: DuplicatesView(finder: finder) { remove in
                window.endSheet(sheet)
                continuation.resume(returning: remove)
            })
            window.beginSheet(sheet)
        }
        return remove.map { ($0, finder.match == .name) }
    }
}
