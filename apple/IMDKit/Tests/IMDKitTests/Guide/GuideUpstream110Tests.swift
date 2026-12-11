import XCTest
@testable import IMDKit

/// Upstream IMD TV 1.1.0's guide and catch-up changes (EpgRefreshWorkerTest, NameGuideTest, ServerZoneTest, LogoScaleTest
/// and the importer's catch-up window).
final class GuideUpstream110Tests: XCTestCase {
    // MARK: refresh rules (EpgRefreshWorkerTest)

    func testRetriesOnlyWhenEverySourceFailed() {
        XCTAssertTrue(GuideRefresh.shouldRetry(attempted: 2, failed: 2))
        XCTAssertFalse(GuideRefresh.shouldRetry(attempted: 3, failed: 1)) // one dead feed mustn't re-import the good ones
        XCTAssertFalse(GuideRefresh.shouldRetry(attempted: 0, failed: 0))
    }

    func testRestartedRunSkipsGuidesTheStoppedRunImported() {
        let start: Int64 = 10 * 3_600_000
        XCTAssertFalse(GuideRefresh.importedThisRun(lastFetched: start + 60_000, firstStart: nil)) // a fresh run imports everything
        XCTAssertTrue(GuideRefresh.importedThisRun(lastFetched: start + 60_000, firstStart: start)) // the stopped run got this one
        XCTAssertFalse(GuideRefresh.importedThisRun(lastFetched: start - 60_000, firstStart: start)) // an earlier run did
        XCTAssertFalse(GuideRefresh.importedThisRun(lastFetched: nil, firstStart: start))            // never imported
    }

    func testOnlyAGuideOlderThanItsIntervalIsOverdue() {
        let now: Int64 = 100 * 3_600_000
        func hoursAgo(_ h: Int64) -> Int64 { now - h * 3_600_000 }
        XCTAssertTrue(GuideRefresh.overdue(lastFetched: hoursAgo(14), now: now, intervalHours: 12))
        XCTAssertFalse(GuideRefresh.overdue(lastFetched: hoursAgo(12), now: now, intervalHours: 12)) // the periodic run is about to
        XCTAssertFalse(GuideRefresh.overdue(lastFetched: hoursAgo(1), now: now, intervalHours: 12))
        XCTAssertTrue(GuideRefresh.overdue(lastFetched: nil, now: now, intervalHours: 12))
    }

    func testAnOverdueRunGivesUpOnADeadFeed() {
        XCTAssertTrue(GuideRefresh.retryOverdue(failed: 1, attempt: 0))
        XCTAssertFalse(GuideRefresh.retryOverdue(failed: 0, attempt: 0))
        XCTAssertFalse(GuideRefresh.retryOverdue(failed: 1, attempt: 4))
    }

    func testAQueuedRunSkipsWhatAnotherRunImportedSince() {
        XCTAssertTrue(GuideRefresh.importedSince(lastFetched: 2_000, queued: 1_000, sameDays: true))
        XCTAssertFalse(GuideRefresh.importedSince(lastFetched: 2_000, queued: 1_000, sameDays: false)) // other days: import again
        XCTAssertFalse(GuideRefresh.importedSince(lastFetched: 500, queued: 1_000, sameDays: true))
        XCTAssertFalse(GuideRefresh.importedSince(lastFetched: nil, queued: 1_000, sameDays: true))
    }

    // MARK: name as guide (NameGuideTest)

    func testEventNamesGiveTheirEvent() {
        XCTAssertEqual("Duke vs UNC 7:00 PM", eventTitle("ESPN+ 07: Duke vs UNC 7:00 PM"))
        XCTAssertEqual("16:30 Arsenal v Spurs", eventTitle("EPL 03: 16:30 Arsenal v Spurs"))
        XCTAssertEqual("Ohio State @ Michigan 12/6", eventTitle("Big Ten+ 2 | Ohio State @ Michigan 12/6"))
        XCTAssertEqual("DAZN PPV 1", eventTitle("DAZN PPV 1"))
        XCTAssertEqual("Sky Sports+ Event 3", eventTitle("Sky Sports+ Event 3"))
    }

    func testOrdinaryNamesAreNotEvents() {
        XCTAssertNil(eventTitle("BBC One HD"))
        XCTAssertNil(eventTitle("EPL 04"))
        XCTAssertNil(eventTitle("ESPN+ 07:"))
        XCTAssertNil(eventTitle("Eventide TV"))
    }

    func testByHandTakesThePartAfterTheSeparatorOrTheWholeName() {
        XCTAssertEqual("Sky Sports Main Event", nameGuideTitle("UK: Sky Sports Main Event"))
        XCTAssertEqual("EPL 04", nameGuideTitle("EPL 04"))
        XCTAssertEqual("ESPN+ 07:", nameGuideTitle("ESPN+ 07:"))
    }

    func testNameGuideByHandOrEventSetting() {
        var s = AppSettings()
        XCTAssertNil(nameGuide(s, provider: "p", remoteId: "1", name: "ESPN+ 07: Duke vs UNC"))
        s.nameGuideAuto = true
        XCTAssertEqual("Duke vs UNC", nameGuide(s, provider: "p", remoteId: "1", name: "ESPN+ 07: Duke vs UNC"))
        XCTAssertNil(nameGuide(s, provider: "p", remoteId: "2", name: "UK: BBC One HD"))
        s.nameGuideChannels = [nameGuideKey(provider: "p", remoteId: "2")]
        XCTAssertEqual("BBC One HD", nameGuide(s, provider: "p", remoteId: "2", name: "UK: BBC One HD"))
    }

    func testNameGuideIsOneProgrammePerLocalDay() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let from = ms("2026-12-08T10:00:00Z"), to = ms("2026-12-09T02:00:00Z")
        let days = nameGuideDays("X", from: from, to: to, calendar: cal)
        XCTAssertEqual([ms("2026-12-08T00:00:00Z"), ms("2026-12-09T00:00:00Z")], days.map(\.start))
        XCTAssertEqual(ms("2026-12-10T00:00:00Z"), days.last?.stop)
    }

    // MARK: catch-up on the panel's clock (ServerZoneTest)

    private let at: Int64 = 1_796_685_611 // 2026-12-07 23:20:11 UTC

    func testNamedZoneAgreeingIsKept() {
        XCTAssertEqual("Europe/London", serverZone(name: "Europe/London", timeNow: "2026-12-07 23:20:11", timestampNow: at)?.identifier)
    }
    func testClockAheadOfNameWins() {
        XCTAssertEqual(3_600, serverZone(name: "Europe/London", timeNow: "2026-12-08 00:20:11", timestampNow: at)?.secondsFromGMT())
    }
    func testNoClockFallsBackToName() {
        XCTAssertEqual("Europe/Paris", serverZone(name: "Europe/Paris", timeNow: nil, timestampNow: nil)?.identifier)
    }
    func testNoNameUsesClock() {
        XCTAssertEqual(-18_000, serverZone(name: nil, timeNow: "2026-12-07 18:20:11", timestampNow: at)?.secondsFromGMT())
    }

    // MARK: logo size (LogoScaleTest)

    func testEverySizeIsBiggerThanTheLastWhereTheHeaderHasRoom() {
        func sizes(_ room: Double) -> [Double] { LogoSize.allCases.map { logoScale($0.scale, room: room) } }
        for room in [Double.greatestFiniteMagnitude, 1.35] {
            let s = sizes(room)
            for i in 1..<s.count { XCTAssertGreaterThan(s[i], s[i - 1], "\(room)") }
        }
        XCTAssertEqual([1, 1.35, 1.8], sizes(.greatestFiniteMagnitude))
        XCTAssertEqual(1.35, sizes(1.35).last!, accuracy: 1e-6) // never past the room
        XCTAssertEqual([1, 1, 1], sizes(1))                       // the small header has none
    }

    // MARK: settings sync carries the new settings under Android's names

    func testNewSettingsRoundTripThroughBackup() throws {
        var s = AppSettings()
        s.descScrollSec = 5; s.logoSize = .XLARGE; s.playlistInPlayer = true; s.playlistInGuide = true; s.railDocked = true
        s.okFullScreen = true; s.nameGuideAuto = true; s.nameGuideChannels = ["p:1"]
        let json = String(data: try JSONEncoder().encode(BSettings.of(s)), encoding: .utf8)!
        for k in ["\"descScrollSec\":5", "\"logoSize\":\"XLARGE\"", "\"playlistInPlayer\":true", "\"playlistInGuide\":true",
                  "\"railDocked\":true", "\"okFullScreen\":true", "\"nameGuideAuto\":true"] { XCTAssertTrue(json.contains(k), k) }
        var local = AppSettings(); local.nameGuideChannels = ["p:9"]
        let back = try JSONDecoder().decode(BSettings.self, from: Data(json.utf8)).toAppSettings(keeping: local)
        XCTAssertEqual(5, back.descScrollSec); XCTAssertEqual(.XLARGE, back.logoSize); XCTAssertTrue(back.railDocked)
        XCTAssertTrue(back.okFullScreen); XCTAssertTrue(back.nameGuideAuto); XCTAssertTrue(back.playlistInGuide)
        XCTAssertEqual(["p:9"], back.nameGuideChannels) // not in a backup: this box's own
    }
}

/// The importer's 1.1.0 changes: catch-up keeps the guide as far back as the archive (#75), no-cache and the
/// playlist's user agent on its own server (#76), and catch-up search.
final class EpgImporterUpstream110Tests: XCTestCase {
    var store: GuideStore!
    let now = ms("2026-11-08T18:15:00Z")
    let day: Int64 = 86_400_000
    var bodies: [Data] = []

    override func setUp() {
        store = GuideTest.store()
        bodies = []
        StubProtocol.requests = []
        StubProtocol.handler = { [unowned self] _ in bodies.isEmpty ? (404, Data()) : (200, bodies.removeFirst()) }
    }
    override func tearDown() { StubProtocol.handler = nil }

    func importer() -> EpgImporter {
        let now = self.now
        return EpgImporter(store: store, http: HTTP(session: StubProtocol.session()), now: { now })
    }

    func testCatchUpChannelsKeepTheirArchive() async throws {
        let src = try store.addSource(provider: "p", url: "http://e/g.xml", priority: 0)
        bodies = [Data(GuideTest.generated(2, now - 3 * day).utf8), Data(GuideTest.generated(2, now - 3 * day).utf8)]
        let plain = try await importer().importSource(src, pastDays: 1)
        XCTAssertEqual(0, plain)                                                                  // older than the past day
        let kept = try await importer().importSource(src, pastDays: 1, archive: ["c": 5])
        XCTAssertEqual(2, kept)                                                                   // the archive keeps it
    }

    func testArchiveDaysFollowTheLinks() throws {
        let src = try store.addSource(provider: "p", url: "http://e/g.xml", priority: 0)
        try store.setManualLink(provider: "p", channel: "1", sourceId: src.id, xmltvId: "c")
        try store.setManualLink(provider: "p", channel: "2", sourceId: src.id, xmltvId: "c")
        try store.setManualLink(provider: "p", channel: "3", sourceId: src.id, xmltvId: "d")
        XCTAssertEqual(["c": 3], try store.archiveDays(provider: "p", sourceId: src.id, channelDays: ["1": 2, "2": 3]))
    }

    func testImportAllKeepsTheArchiveWhenPruning() async throws {
        let src = try store.addSource(provider: "p", url: "http://e/g.xml", priority: 0)
        try store.setManualLink(provider: "p", channel: "1", sourceId: src.id, xmltvId: "c")
        bodies = [Data(GuideTest.generated(2, now - 3 * day).utf8)]
        let got = await importer().importAll(provider: "p", pastDays: 1, catchUpDays: ["1": 7])
        XCTAssertEqual([src.id: 2], got)
        XCTAssertEqual(2, try store.programmeCount())
        let hits = try store.searchPast(provider: "p", channels: ["1"], text: "P1", from: now - 7 * day, now: now)
        XCTAssertEqual(["P1"], hits.map(\.programme.title))
    }

    func testSkippedSourcesArentImported() async throws {
        _ = try store.addSource(provider: "p", url: "http://e/g.xml", priority: 0)
        bodies = [fixture("xmltv/guide.xml")]
        let got = await importer().importAll(provider: "p", skip: { _ in true })
        XCTAssertTrue(got.isEmpty)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    /// An error or block page sent as 200 lists no files: it must not remove the open-source guides.
    func testEpgShareOddPageChangesNothing() async throws {
        let kept = try store.addSource(provider: "p", url: EPGSHARE_BASE + "epg_ripper_UK1.xml.gz", priority: 0, origin: EpgSource.originEpgShare)
        do { try await EpgShareSources(store: store) { _ in "<html>Blocked</html>" }.sync(provider: "p", countries: ["GB"]); XCTFail() } catch {}
        XCTAssertEqual([kept.id], try store.sources(provider: "p").map(\.id))
    }

    func testGuideAskedForFreshWithThePlaylistsAgentOnItsOwnServer() async throws {
        let src = try store.addSource(provider: "p", url: "http://panel:8080/xmltv.php", priority: 0)
        bodies = [fixture("xmltv/guide.xml")]
        _ = await importer().importAll(provider: "p", playlistUrl: "http://panel:8080", userAgent: "Box/1")
        XCTAssertEqual("no-cache", StubProtocol.requests.last?.value(forHTTPHeaderField: "Cache-Control"))
        XCTAssertEqual("Box/1", StubProtocol.requests.last?.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNil(EpgImporter.agent(sourceUrl: "http://epgshare01.online/x.xml.gz", playlistUrl: "http://panel:8080", userAgent: "Box/1"))
        XCTAssertNil(EpgImporter.agent(sourceUrl: src.url, playlistUrl: "http://panel:8080", userAgent: nil))
    }
}
