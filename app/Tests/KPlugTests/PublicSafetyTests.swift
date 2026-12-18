import XCTest
@testable import KPlugUI

/// The public safety data the app ships with (app/data), and the channels made from it.
final class PublicSafetyTests: XCTestCase {
    static let data: PublicSafety = {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("data")
        return try! PublicSafety.load(from: folder)
    }()
    private var data: PublicSafety { Self.data }

    func testTheDataLoads() {
        XCTAssertTrue(data.source.contains("FCC ULS"), data.source)
        XCTAssertGreaterThan(data.agencies.count, 50_000)
        XCTAssertGreaterThan(data.transmitters.count, 150_000)
        XCTAssertGreaterThan(data.zips.count, 30_000)
        XCTAssertTrue(data.transmitters.allSatisfy { (136_000_000...174_000_000).contains($0.hertz) || (400_000_000...480_000_000).contains($0.hertz) })
        XCTAssertTrue(data.transmitters.allSatisfy { Int($0.agency) < data.agencies.count })
    }

    func testFindsLicenceesNearAZIPCode() throws {
        let all = Set(PublicSafety.Category.allCases)
        let hits = try XCTUnwrap(data.search(zip: "80202", miles: 15, categories: all, digital: true, mobile: true))
        XCTAssertGreaterThan(hits.count, 50)
        XCTAssertTrue(hits.allSatisfy { $0.miles <= 15 })
        XCTAssertEqual(hits.map(\.miles), hits.map(\.miles).sorted())
        XCTAssertEqual(Set(hits.map(\.id)).count, hits.count, "one hit per licensee and frequency")
        // 154.280 MHz, a 12.5 kHz step that whole kilohertz would lose.
        XCTAssertTrue(hits.contains { $0.agency.localizedCaseInsensitiveContains("fire") && $0.hertz == 154_280_000 })
        let narrower = try XCTUnwrap(data.search(zip: "80202", miles: 15, categories: [.fire], digital: false, mobile: false))
        XCTAssertTrue(narrower.allSatisfy { $0.category == .fire && $0.base && !$0.mode.isDigital })
        XCTAssertLessThan(narrower.count, hits.count)
        XCTAssertNil(data.search(zip: "00000", miles: 15, categories: all, digital: true, mobile: true))
    }

    func testShortNames() {
        XCTAssertEqual(ChannelPlan.shortName("DENVER, CITY AND COUNTY OF"), "Denver")
        XCTAssertEqual(ChannelPlan.shortName("FAIRMOUNT FIRE PROTECTION DISTRICT"), "Fairmount FPD")
        XCTAssertEqual(ChannelPlan.shortName("Cabarrus County Sheriff's Office"), "Cabarrus Co SO")
        XCTAssertEqual(ChannelPlan.shortName("ILLINOIS STATE POLICE"), "Illinois SP")
        XCTAssertEqual(ChannelPlan.shortName("ROSSVILLE, CITY OF"), "Rossville")
        XCTAssertEqual(ChannelPlan.shortName("Harris County ESD #17"), "Harris Co ESD 17")
        let long = ChannelPlan.shortName("NORTHWEST MISSISSIPPI REGIONAL COMMUNICATIONS FIRE DEPARTMENT")
        XCTAssertLessThanOrEqual(long.count, 16)
        XCTAssertTrue(long.hasSuffix(" FD"), long)
    }

    func testTheChannelsFitTheCodeplug() throws {
        let hits = try XCTUnwrap(data.search(zip: "80202", miles: 60, categories: Set(PublicSafety.Category.allCases), digital: true, mobile: false))
        XCTAssertGreaterThan(hits.count, 200)
        let plan = ChannelPlan(hits: hits + Interop.hits, zip: "80202", takenChannels: ["Denver"], takenZones: ["Fire 80202"], room: 300)
        XCTAssertEqual(plan.channels.count, 300, "no more than there is room for")
        let names = plan.channels.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "unique names")
        XCTAssertFalse(names.contains("Denver"), "a name already in the codeplug isn't reused")
        XCTAssertTrue(names.allSatisfy { $0.count <= 16 && !$0.isEmpty })
        XCTAssertTrue(plan.zones.allSatisfy { $0.channels.count <= 80 && $0.name.count <= 16 })
        XCTAssertFalse(plan.zones.map(\.name).contains("Fire 80202"))
        XCTAssertEqual(plan.zones.flatMap(\.channels).sorted(), names.sorted(), "every channel is in exactly one zone")
        let csv = plan.channelsCSV.split(separator: "\r\n")
        XCTAssertEqual(csv.count, 301)
        XCTAssertTrue(csv.dropFirst().allSatisfy { ($0.contains(",Low,12.5,") || $0.contains(",Low,25,")) && $0.hasSuffix(",Yes") }, "receive-only, low power")
    }

    func testTheInteropChannels() {
        let plan = ChannelPlan(hits: Interop.hits, zip: "80202", takenChannels: [], takenZones: [], room: 1024)
        XCTAssertEqual(plan.channels.count, Interop.channels.count)
        XCTAssertEqual(plan.zones.map(\.name), ["Interop"])
        XCTAssertTrue(plan.channelsCSV.contains("VCALL10,FM,155.75250,155.75250,Low,12.5,,,,,,,,,Yes"), plan.channelsCSV)
        XCTAssertTrue(plan.channelsCSV.contains("UTAC43,FM,453.86250,453.86250,Low,12.5,,,,,,,,,Yes"))
    }

    /// The presets tick and untick their rows; a row changed by hand stays until its preset changes.
    @MainActor
    func testThePresetsTickRows() {
        let search = PublicSafetySearch(data: data, request: PublicSafetyRequest(channels: [], zones: [], room: 1024))
        search.zip = "80202"
        search.miles = 25
        search.update()
        let hits = search.hits
        XCTAssertTrue(hits.contains { $0.mode.group == .dmr } && hits.contains { $0.mode.group == .fm })
        func ticked(_ f: (PublicSafety.Hit) -> Bool) -> [Bool] { hits.filter(f).map { search.ticked.contains($0.id) } }
        XCTAssertTrue(ticked { $0.category == .fire && $0.mode.group == .fm && search.notes[$0.id] == nil }.allSatisfy { $0 })
        XCTAssertTrue(ticked { search.notes[$0.id] != nil }.allSatisfy { !$0 }, "duplicates aren't ticked")
        XCTAssertTrue(ticked { $0.mode.group == .dmr }.allSatisfy { !$0 }, "DMR is off at first")
        XCTAssertTrue(ticked { $0.category == .other }.allSatisfy { !$0 }, "other agencies are off at first")
        XCTAssertTrue(ticked { $0.category == .interop }.allSatisfy { $0 })
        let one = hits.first { $0.category == .police && $0.mode.group == .fm }!
        search.ticked.remove(one.id)
        search.set(.fire, false)
        XCTAssertTrue(ticked { $0.category == .fire }.allSatisfy { !$0 })
        XCTAssertFalse(search.ticked.contains(one.id), "a row unticked by hand stays unticked")
        search.set(.dmr, true)
        XCTAssertTrue(ticked { $0.mode.group == .dmr && search.categories.contains($0.category) }.allSatisfy { $0 })
        XCTAssertTrue(ticked { $0.mode.group == .dmr && $0.category == .fire }.allSatisfy { !$0 }, "fire is still off")
        search.filter = "interop"
        XCTAssertEqual(search.shown.count, Interop.channels.count)
        search.tickShown(false)
        XCTAssertTrue(ticked { $0.category == .interop }.allSatisfy { !$0 })
        XCTAssertTrue(search.ticked.contains { id in hits.contains { $0.id == id && $0.category == .police } }, "Select None touches only the rows shown")
        XCTAssertEqual(search.plan.channels.count, search.ticked.count)
    }

    func testKeys() {
        let p25 = Candidate(id: "a", name: "A", zone: "Z", rx: 449_125_000, tx: 444_125_000, mode: .p25, rxOnly: false, nac: "0293")
        XCTAssertEqual(p25.key, "449125000|444125000|P25|293")
        var defaultNAC = p25
        defaultNAC.nac = nil
        XCTAssertEqual(defaultNAC.key, p25.key, "no NAC is the editor's default, 293")
        let fm = Candidate(id: "b", name: "B", zone: "Z", rx: 146_520_000, tx: 146_520_000, mode: .narrowFM, rxOnly: true, txTone: "100.0")
        var wide = fm
        wide.mode = .wideFM
        wide.txTone = ""
        XCTAssertEqual(fm.key, wide.key, "FM is FM, whatever the width or tone")
        let dmr = Candidate(id: "c", name: "C", zone: "Z", rx: 446_800_000, tx: 441_800_000, mode: .dmr, rxOnly: false, colorCode: 7)
        var otherCC = dmr
        otherCC.colorCode = 3
        XCTAssertNotEqual(dmr.key, otherCC.key, "another colour code is another channel")
    }

    func testThePlanLeavesOutDuplicates() {
        let a = Candidate(id: "a", name: "Fire", zone: "Fire", rx: 154_280_000, tx: 154_280_000, mode: .narrowFM, rxOnly: true)
        var b = a
        b.id = "b"
        b.name = "VFIRE21"
        var c = a
        c.id = "c"
        c.rx = 154_265_000
        c.tx = 154_265_000
        let plain = ChannelPlan([a, b, c], zip: "80202", takenChannels: ["Fire"], takenZones: [], room: 100)
        XCTAssertEqual(plain.channels.map(\.name), ["Fire 2", "Fire 3"], "b is the same as a")
        let known = ChannelPlan([a, b, c], zip: "80202", takenChannels: ["Fire"], takenZones: [], room: 100, existing: [c.key])
        XCTAssertEqual(known.channels.map(\.candidate.id), ["a"], "c is in the codeplug already")
        let allowed = ChannelPlan([a, b, c], zip: "80202", takenChannels: ["Fire"], takenZones: [], room: 100, existing: [c.key], duplicates: true)
        XCTAssertEqual(allowed.channels.count, 3)
        XCTAssertEqual(Set(allowed.channels.map(\.name)).count, 3, "never two channels of one name")
    }

    @MainActor
    func testTheSearchMarksDuplicates() throws {
        let hits = try XCTUnwrap(data.search(zip: "80202", miles: 15, categories: [.fire], digital: false, mobile: false))
        let interop = Set(Interop.hits.map(\.candidate.key))
        let first = try XCTUnwrap(hits.first { !interop.contains($0.candidate.key) })
        let request = PublicSafetyRequest(channels: ["Mine"], zones: [], room: 1024,
                                          existing: [.init(index: 0, number: 1, name: "Mine", key: first.candidate.key, exact: first.candidate.key, mode: "FM", zones: [])])
        let search = PublicSafetySearch(data: data, request: request)
        search.zip = "80202"
        search.update()
        XCTAssertEqual(search.notes[first.id], "In codeplug as Mine")
        XCTAssertFalse(search.ticked.contains(first.id))
        XCTAssertFalse(search.may(first))
        // VFIRE21 and a fire district's 154.2800: the interop name wins, the other is marked.
        let vfire = try XCTUnwrap(search.hits.first { $0.label == "VFIRE21" })
        let same = search.hits.filter { $0.id != vfire.id && $0.candidate.key == vfire.candidate.key }
        XCTAssertFalse(same.isEmpty)
        XCTAssertNil(search.notes[vfire.id])
        XCTAssertTrue(same.allSatisfy { search.notes[$0.id] == "Same as VFIRE21" && !search.ticked.contains($0.id) })
        search.tickShown(true)
        XCTAssertFalse(search.ticked.contains(first.id), "Select All leaves duplicates alone")
        search.setAllowDuplicates(true)
        XCTAssertTrue(search.ticked.contains(first.id))
        XCTAssertTrue(search.plan.channels.contains { $0.candidate.id == first.id })
    }

    @MainActor
    func testFindsDuplicateChannels() {
        func ch(_ i: Int, _ name: String, _ key: String) -> PublicSafetyRequest.Existing {
            .init(index: i, number: i + 1, name: name, key: key, exact: key, mode: "FM", zones: [])
        }
        let request = PublicSafetyRequest(channels: [], zones: [], room: 0, existing: [
            ch(0, "A", "1|1|FM|"), ch(1, "B", "2|2|FM|"), ch(2, "A copy", "1|1|FM|"), ch(3, "B", "3|3|FM|"), ch(4, "A again", "1|1|FM|"),
        ])
        let finder = DuplicateFinder(request: request)
        XCTAssertEqual(finder.groups.map { $0.map(\.index) }, [[0, 2, 4]])
        XCTAssertEqual(finder.remove, [2, 4], "the first stays")
        finder.match = .name
        XCTAssertEqual(finder.groups.map { $0.map(\.index) }, [[1, 3]])
        XCTAssertEqual(finder.remove, [3])
        finder.remove.insert(1)
        XCTAssertEqual(finder.emptied, 1)
        XCTAssertEqual(DuplicateFinder.frequencies("146520000|146520000|FM|"), "146.5200")
        // One hotspot, two talk groups: the same for an import, not duplicates of each other.
        let hotspot = PublicSafetyRequest(channels: [], zones: [], room: 0, existing: [
            .init(index: 0, number: 1, name: "TG 91", key: "433550000|433550000|DMR|1", exact: "433550000|433550000|DMR|1|2|group91", mode: "DMR", zones: []),
            .init(index: 1, number: 2, name: "TG 93", key: "433550000|433550000|DMR|1", exact: "433550000|433550000|DMR|1|2|group93", mode: "DMR", zones: []),
        ])
        XCTAssertTrue(DuplicateFinder(request: hotspot).groups.isEmpty)
    }

    func testQuotesCells() {
        XCTAssertEqual(ChannelPlan.cell("A, B"), "\"A, B\"")
        XCTAssertEqual(ChannelPlan.cell("Say \"hi\""), "\"Say \"\"hi\"\"\"")
        XCTAssertEqual(ChannelPlan.cell("Plain"), "Plain")
    }
}
