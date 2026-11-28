import XCTest
@testable import IMDKit

final class EpgMatcherTests: XCTestCase {
    var store: GuideStore!
    let p = "prov"
    var channels: [Channel] = []

    override func setUp() {
        store = GuideTest.store()
        channels = []
        try! store.insertNameRules(NameRule.defaults(provider: p))
    }

    @discardableResult
    func source(_ priority: Int, offset: Int = 0, origin: String = EpgSource.originPlaylist, url: String? = nil) throws -> Int64 {
        try store.addSource(provider: p, url: url ?? "http://e/\(priority).xml", priority: priority, offsetMinutes: offset, origin: origin).id
    }

    func xmltv(_ sourceId: Int64, _ id: String, _ names: String...) throws {
        try store.insertEpgChannels(names.map { EpgChannelRow(sourceId: sourceId, xmltvId: id, displayName: $0, normalisedName: $0.lowercased(), icon: nil) })
    }

    @discardableResult
    func channel(_ remoteId: String, _ name: String, tvgId: String? = nil) -> String {
        channels.append(GuideTest.channel(remoteId, name, tvgId: tvgId))
        return remoteId
    }

    func link(_ c: String) throws -> EpgLink? { try store.link(provider: p, channel: c) }

    @discardableResult
    func rematch(_ order: [GuideSourceKind] = GuideSourceKind.defaultOrder, borrow: Bool = true, now: Int64? = nil) async throws -> EpgMatchResult {
        let m = now.map { n in EpgMatcher(store: store, now: { n }) } ?? EpgMatcher(store: store)
        return try await m.rematch(provider: p, channels: channels, order: order, borrow: borrow)
    }

    func testManualWins() async throws {
        let a = try source(0), b = try source(1)
        try xmltv(a, "bbc1.uk", "BBC One"); try xmltv(b, "other", "Other")
        let c = channel("1", "BBC One", tvgId: "bbc1.uk")
        try store.upsertLinks(provider: p, [EpgLink(channelId: c, sourceId: b, xmltvId: "other", manual: true)])
        try await rematch()
        XCTAssertEqual(EpgLink(channelId: c, sourceId: b, xmltvId: "other", manual: true), try link(c))
    }

    func testTvgIdBeforeName() async throws {
        let a = try source(0)
        try xmltv(a, "bbc1.uk", "Something Else"); try xmltv(a, "bbc1.alt", "BBC One")
        let c = channel("1", "BBC One", tvgId: "bbc1.uk")
        try await rematch()
        XCTAssertEqual(EpgLink(channelId: c, sourceId: a, xmltvId: "bbc1.uk", manual: false), try link(c))
    }

    func testSourcePriority() async throws {
        let low = try source(1), high = try source(0)
        try xmltv(low, "x", "X"); try xmltv(high, "x", "X")
        let c = channel("1", "Whatever", tvgId: "x")
        try await rematch()
        XCTAssertEqual(high, try link(c)?.sourceId)
    }

    func testNameFallback() async throws {
        let a = try source(0)
        try xmltv(a, "bbc2.uk", "BBC2", "BBC Two")
        let c = channel("1", "UK: BBC Two HD")
        let r = try await rematch()
        XCTAssertEqual(EpgLink(channelId: c, sourceId: a, xmltvId: "bbc2.uk", manual: false), try link(c))
        XCTAssertEqual(EpgMatchResult(matched: 1, unmatched: 0), r)
    }

    func testNamePriorityAcrossSources() async throws {
        let low = try source(1), high = try source(0)
        try xmltv(low, "low.id", "Film4"); try xmltv(high, "high.id", "Film4 HD")
        let c = channel("1", "UK - Film4")
        try await rematch()
        XCTAssertEqual("high.id", try link(c)?.xmltvId)
    }

    func testPlusOneGuideNotUsedForMainChannel() async throws {
        let a = try source(0)
        // +1 rows first, so insertion order would favour them.
        try xmltv(a, "Channel4+1.uk", "Channel 4 +1"); try xmltv(a, "Channel4.uk", "Channel 4")
        try xmltv(a, "E4+1.uk", "E4 +1"); try xmltv(a, "E4.uk", "E4")
        let main = channel("1", "UK: Channel 4 HD"), plus = channel("2", "UK: Channel 4 +1 HD")
        let e4 = channel("3", "UK: E4"), e4plus = channel("4", "E4 +1")
        try await rematch()
        XCTAssertEqual("Channel4.uk", try link(main)?.xmltvId); XCTAssertEqual("Channel4+1.uk", try link(plus)?.xmltvId)
        XCTAssertEqual("E4.uk", try link(e4)?.xmltvId); XCTAssertEqual("E4+1.uk", try link(e4plus)?.xmltvId)
    }

    func testPlusOneChannelFallsBackToMainGuide() async throws {
        let a = try source(0)
        try xmltv(a, "Dave.uk", "Dave")
        let c = channel("1", "Dave +1")
        try await rematch()
        XCTAssertEqual("Dave.uk", try link(c)?.xmltvId)
    }

    func testAutoLinksRewrittenAndUnmatchedCounted() async throws {
        let a = try source(0)
        try xmltv(a, "gone.id", "Gone")
        let c = channel("1", "Mystery", tvgId: "gone.id"), d = channel("2", "Nothing")
        try await rematch()
        XCTAssertEqual("gone.id", try link(c)?.xmltvId)
        try store.deleteEpgChannels(sourceId: a)
        let r = try await rematch()
        XCTAssertNil(try link(c)); XCTAssertNil(try link(d))
        XCTAssertEqual(EpgMatchResult(matched: 0, unmatched: 2), r)
    }

    func testOffsetResolution() {
        let src = EpgSource(id: 1, provider: p, url: "u", priority: 0, offsetMinutes: -30)
        XCTAssertEqual(60, effectiveOffsetMinutes(channelOverride: 60, source: src))
        XCTAssertEqual(-30, effectiveOffsetMinutes(channelOverride: nil, source: src))
    }

    func testModeDecidesWhichSourcesMatch() async throws {
        let pl = try source(0)
        let share = try source(0, origin: EpgSource.originEpgShare, url: "http://share/uk.xml.gz")
        try xmltv(pl, "a.uk", "A"); try xmltv(share, "a.uk", "A"); try xmltv(share, "b.uk", "B")
        let a = channel("1", "A", tvgId: "a.uk"), b = channel("2", "B", tvgId: "b.uk")
        try await rematch([.playlist])
        XCTAssertEqual(pl, try link(a)?.sourceId); XCTAssertNil(try link(b))
        try await rematch([.playlist, .openSource])
        XCTAssertEqual(pl, try link(a)?.sourceId); XCTAssertEqual(share, try link(b)?.sourceId)
        try await rematch([.openSource])
        XCTAssertEqual(share, try link(a)?.sourceId); XCTAssertEqual(share, try link(b)?.sourceId)
        try await rematch([.openSource, .playlist]) // reverse: open-source first, playlist fills
        XCTAssertEqual(share, try link(a)?.sourceId); XCTAssertEqual(share, try link(b)?.sourceId)
    }

    func testBorrowedRecomputedOnRematch() async throws {
        let s = try source(0)
        try xmltv(s, "sport.uk", "Sport Channel") // donor links by tvg-id; the guide's name differs
        let plain = channel("1", "Sport", tvgId: "sport.uk"), hevc = channel("2", "Sport hevc")
        let r = try await rematch()
        XCTAssertEqual("sport.uk", try link(plain)?.xmltvId); XCTAssertEqual("sport.uk", try link(hevc)?.xmltvId)
        XCTAssertEqual(1, r.borrowed); XCTAssertEqual(2, r.matched)
        try store.deleteEpgChannels(sourceId: s)
        try await rematch()
        XCTAssertNil(try link(plain)); XCTAssertNil(try link(hevc))
    }

    func testBorrowOffLeavesSiblingsUnlinked() async throws {
        let s = try source(0)
        try xmltv(s, "sport.uk", "Sport Channel")
        channel("1", "Sport", tvgId: "sport.uk"); let hevc = channel("2", "Sport hevc")
        try await rematch(borrow: false)
        XCTAssertNil(try link(hevc))
    }

    func testManualUseGuideFromSurvivesRematchAndBorrow() async throws {
        let s = try source(0)
        try xmltv(s, "sport.uk", "Sport"); try xmltv(s, "news.uk", "News")
        channel("1", "Sport"); let hevc = channel("2", "Sport hevc"); let news = channel("3", "News")
        try await rematch()
        let donor = try link(news)!
        try store.setManualLink(provider: p, channel: hevc, sourceId: donor.sourceId, xmltvId: donor.xmltvId)
        for _ in 0..<2 { try await rematch(borrow: true) }
        XCTAssertEqual("news.uk", try link(hevc)?.xmltvId); XCTAssertEqual(true, try link(hevc)?.manual)
    }

    func testUseAutomaticGuideRematches() async throws {
        let s = try source(0)
        try xmltv(s, "sport.uk", "Sport"); try xmltv(s, "news.uk", "News")
        let sport = channel("1", "Sport")
        try store.setManualLink(provider: p, channel: sport, sourceId: s, xmltvId: "news.uk")
        try await rematch()
        XCTAssertEqual("news.uk", try link(sport)?.xmltvId)
        try store.deleteLink(provider: p, channel: sport)
        try await rematch()
        XCTAssertEqual("sport.uk", try link(sport)?.xmltvId); XCTAssertEqual(false, try link(sport)?.manual)
    }

    func testNoGuideStaysAndCountsAsMatched() async throws {
        let s = try source(0)
        try xmltv(s, "sport.uk", "Sport")
        let sport = channel("1", "Sport"); let hd = channel("2", "Sport HD")
        try store.setNoGuide(provider: p, channel: sport)
        let r = try await rematch()
        XCTAssertEqual(true, try link(sport)?.isNoGuide)
        XCTAssertEqual("sport.uk", try link(hd)?.xmltvId) // matched by name, not borrowed from the no-guide channel
        XCTAssertEqual(2, r.matched)
    }

    /// Open-source files say "BBC Two HD" / "ITV1 HD"; providers say "UK: BBC 2 HEVC HD" / "UK: ITV 1 4K ◉".
    func testCompactNamesMatch() async throws {
        let s = try source(0)
        try xmltv(s, "BBC.Two.HD.uk", "BBC Two HD"); try xmltv(s, "ITV1.HD.uk", "ITV1 HD"); try xmltv(s, "Sky.Sports.10.uk", "Sky Sports 10")
        let bbc2 = channel("1", "UK: BBC 2 HEVC HD"), itv = channel("2", "UK: ITV 1 4K ◉"), ss1 = channel("3", "UK: Sky Sports 1 HD")
        try await rematch(borrow: false)
        XCTAssertEqual("BBC.Two.HD.uk", try link(bbc2)?.xmltvId); XCTAssertEqual("ITV1.HD.uk", try link(itv)?.xmltvId); XCTAssertNil(try link(ss1))
    }

    /// #19: the playlist's "Sky Cinema Premier" finds the guide's "Sky Cinema Premiere"; a digit apart never does.
    func testOneLetterSpellingMatchesLast() async throws {
        let s = try source(0)
        try xmltv(s, "SkyPremiere.uk", "Sky Cinema Premiere HD"); try xmltv(s, "SkySports1.uk", "Sky Sports 1")
        let prem = channel("1", "UK: Sky Cinema Premier"), ss2 = channel("2", "UK: Sky Sports 2")
        try await rematch(borrow: false)
        XCTAssertEqual("SkyPremiere.uk", try link(prem)?.xmltvId); XCTAssertNil(try link(ss2))
    }

    func programme(_ sourceId: Int64, _ xmltvId: String, _ start: Int64, _ stop: Int64) throws {
        try store.insertProgrammes([EpgProgrammeRow(sourceId: sourceId, channelKey: epgChannelKey(sourceId, xmltvId), start: start, stop: stop, title: "t")])
    }

    /// "+ open-source" also fills a channel whose playlist guide has run out.
    func testRunOutPlaylistGuideFilledFromOpenSource() async throws {
        let now: Int64 = 1_000_000_000, hour: Int64 = 3_600_000
        let pl = try source(0)
        let share = try source(0, origin: EpgSource.originEpgShare, url: "http://share/uk.xml.gz")
        try xmltv(pl, "cc.uk", "Comedy Central"); try xmltv(share, "ComedyCentral.uk", "Comedy Central")
        try xmltv(pl, "e4.uk", "E4"); try xmltv(share, "E4.uk", "E4")
        try programme(pl, "cc.uk", now - 5 * hour, now - 4 * hour) // ran out
        try programme(share, "ComedyCentral.uk", now - hour, now + hour)
        try programme(pl, "e4.uk", now - hour, now + hour) // still running: playlist stays first
        try programme(share, "E4.uk", now - hour, now + hour)
        let cc = channel("1", "Comedy Central", tvgId: "cc.uk"), e4 = channel("2", "E4", tvgId: "e4.uk")
        try await rematch([.playlist, .openSource], now: now)
        XCTAssertEqual(share, try link(cc)?.sourceId); XCTAssertEqual(pl, try link(e4)?.sourceId)
        try await rematch([.playlist], now: now) // nothing to fill from: keep the playlist link
        XCTAssertEqual(pl, try link(cc)?.sourceId)
    }

    func testCountryWordOnlyDroppedOnTheChannelSide() async throws {
        let a = try source(0)
        try xmltv(a, "cc.us", "Comedy Central US") // only the US feed in this guide
        try xmltv(a, "dunya.uk", "Dunya News")
        let uk = channel("1", "UK: Comedy Central HD"), dunya = channel("2", "Dunya News UK")
        try await rematch()
        XCTAssertNil(try link(uk)) // unmatched beats another country's schedule
        XCTAssertEqual("dunya.uk", try link(dunya)?.xmltvId) // the channel's own country word still falls away
    }

    func testUserSourcesFollowOwnUrls() async throws {
        let pl = try source(0), mine = try source(1, url: "http://mine/epg.xml")
        try xmltv(pl, "a", "A"); try xmltv(mine, "a", "A")
        let a = channel("1", "A", tvgId: "a")
        try await EpgMatcher(store: store).rematch(provider: p, channels: channels, order: [.user, .playlist], ownUrls: ["http://e/0.xml"])
        XCTAssertEqual(mine, try link(a)?.sourceId)
        try await EpgMatcher(store: store).rematch(provider: p, channels: channels, order: [.user, .playlist], off: ["http://mine/epg.xml"], ownUrls: ["http://e/0.xml"])
        XCTAssertEqual(pl, try link(a)?.sourceId)
    }
}
