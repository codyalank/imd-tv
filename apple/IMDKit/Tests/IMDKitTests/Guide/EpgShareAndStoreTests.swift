import XCTest
@testable import IMDKit

final class EpgShareTests: XCTestCase {
    let html = String(decoding: fixture("guide/epgshare-index.html"), as: UTF8.self)

    func src(_ id: Int64, _ origin: String, _ priority: Int) -> EpgSource { EpgSource(id: id, provider: "1", url: "u\(id)", priority: priority, origin: origin) }

    func testParsesIndex() {
        XCTAssertEqual(["UK": ["epg_ripper_UK1.xml.gz", "epg_ripper_UK2.xml.gz"], "US": ["epg_ripper_US1.xml.gz"], "DE": ["epg_ripper_DE1.xml.gz"]],
                       parseEpgShareIndex(html))
    }

    func testCodes() {
        XCTAssertEqual("UK", epgShareCode("GB")); XCTAssertEqual("DE", epgShareCode("DE"))
        for c in [nil, "SA", "script:Arab", "lang:Arabic"] { XCTAssertNil(epgShareCode(c)) }
    }

    func testSelectsSourcesPerMode() {
        let p0 = src(1, EpgSource.originPlaylist, 0), p9 = src(2, EpgSource.originPlaylist, 9), e0 = src(3, EpgSource.originEpgShare, 0)
        let all = [e0, p9, p0]
        XCTAssertEqual([1, 2], selectSources(all, order: [.playlist]).map(\.id))
        XCTAssertEqual([1, 2, 3], selectSources(all, order: [.playlist, .openSource]).map(\.id))
        XCTAssertEqual([3], selectSources(all, order: [.openSource]).map(\.id))
        XCTAssertEqual([3, 1, 2], selectSources(all, order: [.openSource, .playlist]).map(\.id))
        XCTAssertEqual([1, 2], selectSources(all, order: [.playlist, .openSource], off: [e0.url]).map(\.id)) // turned off
    }

    func testUserSourcesAreToldApartByOwnUrls() {
        let pl = src(1, EpgSource.originPlaylist, 0), hand = src(2, EpgSource.originPlaylist, 1), e = src(3, EpgSource.originEpgShare, 0)
        let own: Set<String> = ["u1"]
        XCTAssertEqual(.playlist, guideKindOf(pl, own: own)); XCTAssertEqual(.user, guideKindOf(hand, own: own))
        XCTAssertEqual(.openSource, guideKindOf(e, own: own))
        XCTAssertEqual(.playlist, guideKindOf(hand, own: nil)) // unknown own urls: the old behaviour
        let all = [e, hand, pl]
        XCTAssertEqual([2, 1], selectSources(all, order: [.user, .playlist], own: own).map(\.id))
        XCTAssertEqual([1, 2, 3], selectSources(all, order: [.playlist, .user, .openSource], own: own).map(\.id))
        XCTAssertEqual([1, 3], selectSources(all, order: [.playlist, .openSource], own: own).map(\.id))
        XCTAssertEqual([1, 2], selectSources(all, order: [.playlist], own: nil).map(\.id))
    }

    func shareUrls(_ store: GuideStore, _ p: String) throws -> [String] {
        try store.sources(provider: p).filter { $0.origin == EpgSource.originEpgShare }.map { String($0.url.dropFirst(EPGSHARE_BASE.count)) }
    }

    func share(_ store: GuideStore) -> EpgShareSources { let html = self.html; return EpgShareSources(store: store) { _ in html } }

    /// The countries of the shown categories decide (the caller passes them; hidden ones are left out).
    func testSyncFollowsVisibleCountries() async throws {
        let store = GuideTest.store()
        let got = try await share(store).sync(provider: "p", countries: ["GB", "SA"])
        XCTAssertEqual(2, got)
        XCTAssertEqual(["epg_ripper_UK1.xml.gz", "epg_ripper_UK2.xml.gz"], try shareUrls(store, "p"))
        let uk1 = try store.sources(provider: "p").first { $0.url.hasSuffix("UK1.xml.gz") }!
        XCTAssertEqual("Open-source UK1", uk1.name)
        try store.insertProgrammes([EpgProgrammeRow(sourceId: uk1.id, channelKey: epgChannelKey(uk1.id, "x"), start: 0, stop: 1, title: "t")])
        let got2 = try await share(store).sync(provider: "p", countries: ["DE"])
        XCTAssertEqual(1, got2)
        XCTAssertEqual(["epg_ripper_DE1.xml.gz"], try shareUrls(store, "p"))
        XCTAssertTrue(try store.window(keys: [epgChannelKey(uk1.id, "x")], from: 0, to: 2).isEmpty)
        XCTAssertEqual(0, try store.programmeCount())
    }

    /// The TV language's countries can replace the categories'.
    func testLanguageCountries() async throws {
        let store = GuideTest.store()
        let got = try await share(store).sync(provider: "p", countries: ["GB", "US"])
        XCTAssertEqual(3, got)
        XCTAssertEqual(["epg_ripper_UK1.xml.gz", "epg_ripper_UK2.xml.gz", "epg_ripper_US1.xml.gz"], try shareUrls(store, "p"))
    }

    func testFetchFailureChangesNothing() async throws {
        let store = GuideTest.store()
        try await share(store).sync(provider: "p", countries: ["GB"])
        struct Offline: Error {}
        do { try await EpgShareSources(store: store) { _ in throw Offline() }.sync(provider: "p", countries: []); XCTFail() } catch { XCTAssertTrue(error is Offline) }
        XCTAssertEqual(["epg_ripper_UK1.xml.gz", "epg_ripper_UK2.xml.gz"], try shareUrls(store, "p"))
    }

    func testPlaylistSourcesUntouched() async throws {
        let store = GuideTest.store()
        try store.addSource(provider: "p", url: "http://own/epg.xml", priority: 0)
        try await share(store).sync(provider: "p", countries: [])
        XCTAssertEqual(["http://own/epg.xml"], try store.sources(provider: "p").map(\.url))
    }
}

final class GuideStoreTests: XCTestCase {
    var store: GuideStore!
    let p = "prov"
    let min: Int64 = 60_000
    override func setUp() { store = GuideTest.store() }

    func add(_ s: Int64, _ x: String, _ start: Int64, _ stop: Int64, _ title: String, desc: String? = nil) throws {
        try store.insertProgrammes([EpgProgrammeRow(sourceId: s, channelKey: epgChannelKey(s, x), start: start, stop: stop, title: title, desc: desc)])
    }

    func testSourcesCrud() throws {
        let a = try store.addSource(provider: p, url: "http://a")
        let b = try store.addSource(provider: p, url: "http://b", name: "B")
        XCTAssertEqual([0, 1], [a.priority, b.priority])
        try store.renameSource(id: a.id, name: "A"); try store.setSourceOffset(id: a.id, minutes: 30); try store.setSourceUrl(id: a.id, url: "http://a2")
        try store.reorderSources([b.id, a.id])
        let got = try store.sources(provider: p)
        XCTAssertEqual(["http://b", "http://a2"], got.map(\.url))
        XCTAssertEqual("A", got[1].name); XCTAssertEqual(30, got[1].offsetMinutes)
        try store.insertEpgChannels([EpgChannelRow(sourceId: a.id, xmltvId: "x", displayName: "X", normalisedName: "x", icon: nil)])
        try add(a.id, "x", 0, 10, "t")
        try store.upsertLinks(provider: p, [EpgLink(channelId: "1", sourceId: a.id, xmltvId: "x", manual: true)])
        try store.removeSource(id: a.id)
        XCTAssertEqual([b.id], try store.sources(provider: p).map(\.id))
        XCTAssertEqual(0, try store.programmeCount()); XCTAssertTrue(try store.links(provider: p).isEmpty)
        XCTAssertTrue(try store.epgChannels(sourceId: a.id).isEmpty)
        XCTAssertNotNil(try GuideStore(path: store.path).source(id: b.id)) // reopens with the same schema
    }

    func testProgrammesWindowWithOffsetsAndNowNext() throws {
        let s = try store.addSource(provider: p, url: "http://a", offsetMinutes: 60)
        try add(s.id, "x", 0, 30 * min, "A"); try add(s.id, "x", 30 * min, 60 * min, "B"); try add(s.id, "x", 60 * min, 90 * min, "C")
        try store.upsertLinks(provider: p, [EpgLink(channelId: "1", sourceId: s.id, xmltvId: "x", manual: false),
                                            EpgLink(channelId: "2", sourceId: s.id, xmltvId: "x", manual: false), .noGuide("3")])
        try store.setChannelOffset(provider: p, channel: "2", minutes: 0)
        let g = try store.programmes(provider: p, channels: ["1", "2", "3", "4"], from: 60 * min, to: 120 * min)
        XCTAssertEqual(["A", "B"], g["1"]?.map(\.title)) // +1:00: A runs 1:00–1:30
        XCTAssertEqual(60 * min, g["1"]?.first?.start)
        XCTAssertEqual(["C"], g["2"]?.map(\.title)) // its own 0:00 override
        XCTAssertNil(g["3"]); XCTAssertNil(g["4"]) // no guide / unlinked
        let nn = try store.nowNext(provider: p, channel: "1", at: 70 * min)
        XCTAssertEqual("A", nn.now?.title); XCTAssertEqual("B", nn.next?.title)
        XCTAssertEqual(GuideNowNext(now: nil, next: nil), try store.nowNext(provider: p, channel: "4", at: 0))
    }

    func testOnlyTheShownGenerationIsShown() throws {
        let s = try store.addSource(provider: p, url: "http://a")
        try store.insertProgrammes([EpgProgrammeRow(sourceId: s.id, channelKey: epgChannelKey(s.id, "x"), start: 0, stop: 10, title: "next gen", gen: 1)])
        try add(s.id, "x", 0, 10, "shown")
        XCTAssertEqual(["shown"], try store.window(keys: [epgChannelKey(s.id, "x")], from: 0, to: 10).map(\.title))
    }

    func testSearch() throws {
        let s = try store.addSource(provider: p, url: "http://a")
        try add(s.id, "x", 0, 10, "Old News"); try add(s.id, "x", 100, 200, "Evening News"); try add(s.id, "y", 50, 300, "Football", desc: "Live news 100%")
        try add(s.id, "z", 100, 200, "News Elsewhere")
        try store.upsertLinks(provider: p, [EpgLink(channelId: "1", sourceId: s.id, xmltvId: "x", manual: false),
                                            EpgLink(channelId: "2", sourceId: s.id, xmltvId: "y", manual: false)])
        XCTAssertEqual(["Evening News"], try store.search(provider: p, channels: ["1", "2"], text: "news", now: 50).map(\.programme.title))
        let withDesc = try store.search(provider: p, channels: ["1", "2"], text: "news", now: 50, includeDescription: true)
        XCTAssertEqual(["Football", "Evening News"], withDesc.map(\.programme.title))
        XCTAssertEqual(["2", "1"], withDesc.map(\.channelId))
        XCTAssertEqual(["Football"], try store.search(provider: p, channels: ["2"], text: "100%", now: 0, includeDescription: true).map(\.programme.title))
        XCTAssertEqual([], try store.search(provider: p, channels: ["2"], text: "_", now: 0, includeDescription: true))
        XCTAssertEqual(["Evening News"], try store.search(provider: p, channels: ["1", "2"], text: "news", now: 0, includeDescription: true, startingBetween: 60...150).map(\.programme.title))
    }

    func testPruneAndLiveKeys() throws {
        let s = try store.addSource(provider: p, url: "http://a")
        try add(s.id, "x", 0, 10, "a"); try add(s.id, "y", 0, 100, "b")
        XCTAssertEqual([epgChannelKey(s.id, "y")], try store.liveKeys(now: 50))
        try store.pruneProgrammes(before: 50)
        XCTAssertEqual(1, try store.programmeCount())
    }

    func testNameRules() throws {
        XCTAssertTrue(try store.installDefaultNameRules(provider: p))
        XCTAssertFalse(try store.installDefaultNameRules(provider: p))
        XCTAssertEqual(BuiltinRule.allCases.map(\.rawValue), try store.nameRules(provider: p).map(\.pattern))
        try store.replaceNameRules(provider: p, [NameRule(provider: p, order: 0, enabled: false, type: .regex, pattern: "x", replacement: "y")])
        XCTAssertEqual([NameRule(id: try store.nameRules(provider: p)[0].id, provider: p, order: 0, enabled: false, type: .regex, pattern: "x", replacement: "y")],
                       try store.nameRules(provider: p))
    }

    func testEpgLogosFollowTheLink() throws {
        let s = try store.addSource(provider: p, url: "http://a")
        try store.insertEpgChannels([EpgChannelRow(sourceId: s.id, xmltvId: "x", displayName: "X", normalisedName: "x", icon: "http://i/x.png"),
                                     EpgChannelRow(sourceId: s.id, xmltvId: "y", displayName: "Y", normalisedName: "y", icon: "")])
        try store.upsertLinks(provider: p, [EpgLink(channelId: "1", sourceId: s.id, xmltvId: "x", manual: false),
                                            EpgLink(channelId: "2", sourceId: s.id, xmltvId: "y", manual: false)])
        try store.setPackLogo(provider: p, channel: "2", path: "/p.png")
        let logos = try store.channelLogos(provider: p)
        XCTAssertEqual("http://i/x.png", logos["1"]?.epgLogo)
        XCTAssertEqual(ChannelLogos(packLogo: "/p.png"), logos["2"])
    }

    func testRemoveProvider() throws {
        let s = try store.addSource(provider: p, url: "http://a")
        try add(s.id, "x", 0, 10, "a")
        try store.installDefaultNameRules(provider: p)
        try store.setChannelOffset(provider: p, channel: "1", minutes: 15)
        try store.removeProvider(p)
        XCTAssertEqual(0, try store.programmeCount()); XCTAssertTrue(try store.sources(provider: p).isEmpty)
        XCTAssertTrue(try store.nameRules(provider: p).isEmpty); XCTAssertTrue(try store.channelOffsets(provider: p).isEmpty)
    }
}
