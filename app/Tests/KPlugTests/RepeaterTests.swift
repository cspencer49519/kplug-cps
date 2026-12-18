import XCTest
@testable import KPlugUI

/// Repeaters from RadioID (made-up answers, no network) and from CHIRP files, and the channels made from them.
@MainActor
final class RepeaterTests: XCTestCase {
    static let places: Places = {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("data")
        return try! Places.load(from: folder)
    }()

    /// Answers like RadioID's, made up: two pages of DMR in Colorado, one P25 and one NXDN.
    static func answer(_ url: URL) throws -> Data {
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let state = q.first { $0.name == "state" }!.value!, page = Int(q.first { $0.name == "page" }!.value!)!
        let kind = url.pathComponents[2]
        var results: [[String: Any]] = []
        if state == "Colorado" {
            switch (kind, page) {
            case ("dmr", 1): results = [["callsign": "N0AAA", "city": "Denver", "state": "Colorado", "country": "United States", "frequency": "446.80000",
                                         "offset": "-5.000", "color_code": 7, "identity_id": 1, "status": "on-air"]]
            case ("dmr", 2): results = [["callsign": "N0BBB", "city": "Golden", "state": "Colorado", "country": "United States", "frequency": "145.25000",
                                         "offset": "-0.600", "color_code": 3, "identity_id": 2, "status": "on-air"],
                                        ["callsign": "N0OFF", "city": "Denver", "state": "Colorado", "frequency": "441.00000", "offset": "+5.000",
                                         "color_code": 1, "identity_id": 3, "status": "off-air"]]
            case ("p25", 1): results = [["callsign": "N0CCC", "city": "Aurora", "state": "Colorado", "frequency": "449.12500", "offset": "-5.0",
                                         "nac": "293", "identity_id": 4],
                                        ["callsign": "N0FAR", "city": "Golden", "state": "Colorado", "frequency": "927.83750", "offset": "-25.0",
                                         "nac": "293", "identity_id": 5]]
            case ("nxdn", 1): results = [["callsign": "N0DDD", "city": "Boulder", "state": "Colorado", "frequency": "446.91250", "offset": "-5.00",
                                          "ran": 1, "channel_spacing": "12.5", "identity_id": 6]]
            default: break
            }
        }
        let pages = kind == "dmr" && state == "Colorado" ? 2 : 1
        return try JSONSerialization.data(withJSONObject: ["count": results.count, "page": page, "pages": pages, "results": results])
    }

    private func radioID() -> (RadioIDRepeaters, () -> [URL]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let r = RadioIDRepeaters(folder: folder)
        var asked: [URL] = []
        r.fetch = { asked.append($0); return try Self.answer($0) }
        return (r, { asked })
    }

    func testDownloadsAStateAndKeepsIt() async throws {
        let (r, asked) = radioID()
        XCTAssertNil(r.saved("CO"))
        try await r.update("CO")
        XCTAssertNotNil(r.saved("CO"))
        XCTAssertEqual(asked().count, 4, "two pages of DMR, one of NXDN, one of P25")
        XCTAssertTrue(asked().allSatisfy { $0.host == "radioid.net" && $0.query?.contains("state=Colorado") == true })
        let list = r.repeaters("CO")
        XCTAssertEqual(Set(list.map(\.callsign)), ["N0AAA", "N0BBB", "N0CCC", "N0FAR", "N0DDD"], "the off-air one is left out")
        let dmr = try XCTUnwrap(list.first { $0.callsign == "N0AAA" })
        XCTAssertEqual(dmr.rx, 446_800_000)
        XCTAssertEqual(dmr.tx, 441_800_000)
        XCTAssertEqual(dmr.colorCode, 7)
        XCTAssertEqual(list.first { $0.callsign == "N0CCC" }?.nac, "293")
        XCTAssertEqual(list.first { $0.callsign == "N0DDD" }?.mode, .nxdn96)
        XCTAssertEqual(list.first { $0.callsign == "N0DDD" }?.ran, 1)
        XCTAssertTrue(RadioIDRepeaters.userAgent.hasPrefix("KPlug-CPS/"))
    }

    func testTheChannelRules() throws {
        let (r, _) = radioID()
        _ = r
        let ham = Repeater(id: "1", callsign: "N0AAA", city: "Denver", state: "Colorado", rx: 446_800_000, tx: 441_800_000, mode: .dmr,
                           colorCode: 7, source: "RadioID")
        let c = try XCTUnwrap(ham.candidate)
        XCTAssertFalse(c.rxOnly, "both frequencies are amateur")
        XCTAssertEqual(c.colorCode, 7)
        XCTAssertEqual(c.timeslot, 1)
        XCTAssertEqual(c.zone, "DMR Rptrs")
        let gmrs = Repeater(id: "2", callsign: "", name: "GMRS 20", rx: 462_675_000, tx: 467_675_000, mode: .wideFM, txTone: "141.3", source: "f")
        XCTAssertTrue(try XCTUnwrap(gmrs.candidate).rxOnly)
        XCTAssertEqual(gmrs.candidate?.zone, "GMRS")
        let commercial = Repeater(id: "3", callsign: "", rx: 451_000_000, tx: 456_000_000, mode: .narrowFM, source: "f")
        XCTAssertTrue(try XCTUnwrap(commercial.candidate).rxOnly)
        let far = Repeater(id: "4", callsign: "", rx: 927_837_500, tx: 902_837_500, mode: .p25, source: "f")
        XCTAssertNil(far.candidate, "outside the radio's bands")
        let split = Repeater(id: "5", callsign: "", rx: 147_000_000, tx: 451_000_000, mode: .narrowFM, source: "f")
        XCTAssertTrue(try XCTUnwrap(split.candidate).rxOnly, "transmit outside the amateur bands")
    }

    func testPlacesAndStates() throws {
        let p = Self.places
        let denver = try XCTUnwrap(p.locate("Denver", "Colorado"))
        XCTAssertEqual(denver.lat, 39.76, accuracy: 0.1)
        XCTAssertNotNil(p.locate("golden", "CO"))
        XCTAssertNil(p.locate("Nowhere At All", "CO"))
        XCTAssertEqual(p.states(near: denver, miles: 25), ["CO"])
        XCTAssertTrue(Set(p.states(near: denver, miles: 140)).isSuperset(of: ["CO", "WY"]))
        XCTAssertEqual(USStates.code("colorado"), "CO")
        XCTAssertEqual(USStates.code("co"), "CO")
    }

    func testReadsAChirpFile() throws {
        let csv = """
            Location,Name,Frequency,Duplex,Offset,Tone,rToneFreq,cToneFreq,DtcsCode,DtcsPolarity,RxDtcsCode,CrossMode,Mode,TStep,Skip,Power,Comment,URCALL,RPT1CALL,RPT2CALL,DVCODE
            1,W0AAA,146.940000,-,0.600000,Tone,100.0,88.5,023,NN,023,Tone->Tone,FM,5.00,,50W,"Denver, Colorado  Open",,,,
            2,K0BBB,447.175000,-,5.000000,TSQL,88.5,107.2,023,NN,023,Tone->Tone,NFM,5.00,,50W,"Golden, CO",,,,
            3,DCS RPT,442.500000,+,5.000000,DTCS,88.5,88.5,047,NR,047,Tone->Tone,FM,5.00,,50W,,,,,
            4,GMRS 20,462.675000,+,5.000000,Tone,141.3,141.3,023,NN,023,Tone->Tone,FM,5.00,,50W,,,,,
            5,DSTAR,145.150000,-,0.600000,,88.5,88.5,023,NN,023,Tone->Tone,DV,5.00,,50W,,,,,
            6,N0AAA,446.800000,-,5.000000,,88.5,88.5,023,NN,023,Tone->Tone,DIG,5.00,,50W,Denver,,,,

            """
        let (list, skipped) = try ChirpFile.read(csv, source: "export.csv")
        XCTAssertEqual(list.count, 5, "D-STAR isn't added")
        XCTAssertEqual(skipped, 1)
        XCTAssertTrue(list[4].unknownDigital, "RepeaterBook's DIG doesn't say which mode")
        XCTAssertNil(list[4].candidate)
        XCTAssertEqual(list[0].tx, 146_340_000)
        XCTAssertEqual(list[0].txTone, "100.0")
        XCTAssertEqual(list[0].rxTone, "")
        XCTAssertEqual(list[0].mode, .wideFM)
        XCTAssertEqual(list[0].place, "Denver, CO")
        XCTAssertEqual(list[1].mode, .narrowFM)
        XCTAssertEqual([list[1].txTone, list[1].rxTone], ["107.2", "107.2"])
        XCTAssertEqual(list[1].place, "Golden, CO")
        XCTAssertEqual([list[2].txTone, list[2].rxTone], ["D047N", "D047I"])
        XCTAssertEqual(list[2].tx, 447_500_000)
        XCTAssertTrue(list[3].isGMRS)
        XCTAssertThrowsError(try ChirpFile.read("Name,Channels\nA,B\n", source: "zones.csv"))
        XCTAssertEqual(ChirpFile.placeIn("Golden").0, "Golden", "a city alone, as RepeaterBook writes it")
    }

    /// A file's DIG entry takes RadioID's mode and codes when RadioID has a repeater on its frequency.
    func testDigitalEntriesTakeRadioIDsMode() async throws {
        let (r, _) = radioID()
        try await r.update("CO")
        let search = RepeaterSearch(data: PublicSafetyTests.data, places: Self.places, radioID: r,
                                    request: PublicSafetyRequest(channels: [], zones: [], room: 1024))
        search.zip = "80202"
        search.update()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rb-\(UUID().uuidString).csv")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try """
            Location,Name,Frequency,Duplex,Offset,Tone,rToneFreq,cToneFreq,DtcsCode,DtcsPolarity,Mode,TStep,Comment,RxDtcsCode,CrossMode
            1,N0AAA,446.80000,-,5.00000,,88.5,88.5,023,NN,DIG,5,Denver,023,Tone->Tone
            2,N0ZZZ,447.90000,-,5.00000,,88.5,88.5,023,NN,DIG,5,Denver,023,Tone->Tone
            3,W0FM,146.94000,-,0.60000,Tone,100.0,100.0,023,NN,FM,5,Golden,023,Tone->Tone

            """.write(to: file, atomically: true, encoding: .utf8)
        search.open(file)
        let fromFile = search.found.filter { $0.source == file.lastPathComponent }
        XCTAssertEqual(fromFile.map(\.name).sorted(), ["N0AAA", "W0FM"])
        let matched = try XCTUnwrap(fromFile.first { $0.name == "N0AAA" })
        XCTAssertEqual(matched.mode, .dmr)
        XCTAssertEqual(matched.colorCode, 7)
        XCTAssertNotNil(fromFile.first { $0.name == "W0FM" }?.miles, "a city alone is found near the ZIP code")
        XCTAssertTrue(search.problem?.contains("1 digital entry") == true, search.problem ?? "")
    }

    /// RadioID itself: RADIOID_LIVE=CO (a state's code). One state, a few requests. Prints counts only.
    func testDownloadsFromRadioID() async throws {
        guard let state = ProcessInfo.processInfo.environment["RADIOID_LIVE"] else { throw XCTSkip("RADIOID_LIVE is not set") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let r = RadioIDRepeaters(folder: folder)
        try await r.update(state)
        let list = r.repeaters(state)
        let modes = Dictionary(grouping: list, by: \.mode.title).mapValues(\.count)
        print("RADIOID \(state): \(list.count) repeaters, \(modes.sorted { $0.key < $1.key }),",
              "\(list.filter { Self.places.locate($0.city, $0.state) != nil }.count) placed by city, \(list.compactMap(\.candidate).count) usable")
        XCTAssertFalse(list.isEmpty)
    }

    /// A real export: CHIRP_FILE=/path/to/file.csv. Prints counts only.
    func testReadsAUserFile() throws {
        guard let path = ProcessInfo.processInfo.environment["CHIRP_FILE"] else { throw XCTSkip("CHIRP_FILE is not set") }
        let (list, skipped) = try ChirpFile.read(String(contentsOfFile: path, encoding: .utf8), source: "file")
        let modes = Dictionary(grouping: list, by: { $0.unknownDigital ? "DIG" : $0.mode.title }).mapValues(\.count)
        print("CHIRP FILE: \(list.count) read, \(skipped) skipped, modes \(modes.sorted { $0.key < $1.key }),",
              "\(list.filter { $0.candidate != nil }.count) usable now,",
              "\(list.filter { !Repeater.inBand($0.rx) || !Repeater.inBand($0.tx) }.count) outside the bands,",
              "\(list.filter { !$0.city.isEmpty }.count) with a city, \(list.filter { !$0.txTone.isEmpty }.count) with a tone,",
              "\(list.compactMap(\.candidate).filter { !$0.rxOnly }.count) may transmit")
    }

    func testTheSearchTicksByMode() async throws {
        let (r, _) = radioID()
        try await r.update("CO")
        let search = RepeaterSearch(data: PublicSafetyTests.data, places: Self.places, radioID: r,
                                    request: PublicSafetyRequest(channels: ["N0AAA Denver"], zones: [], room: 1024))
        search.zip = "80202"
        search.miles = 25
        search.update()
        XCTAssertEqual(Set(search.found.map(\.callsign)), ["N0AAA", "N0BBB", "N0CCC", "N0DDD"], "in the radius and the radio's bands")
        XCTAssertEqual(search.ticked.count, 4)
        search.set(.dmr, false)
        XCTAssertEqual(Set(search.chosen.map(\.callsign)), ["N0CCC", "N0DDD"])
        search.miles = 20
        search.update()
        XCTAssertFalse(search.found.contains { $0.callsign == "N0DDD" }, "Boulder is further than 20 miles")
        let plan = search.plan
        XCTAssertEqual(plan.channels.map(\.candidate.mode), [.p25])
        XCTAssertEqual(plan.zones.map(\.name), ["P25 Rptrs 80202"])
        let row = try XCTUnwrap(plan.channelsCSV.split(separator: "\r\n").dropFirst().first)
        XCTAssertTrue(row.hasPrefix("N0CCC Aurora,P25,449.12500,444.12500,Low,12.5,,,,,293,293,,,No"), String(row))
    }
}
