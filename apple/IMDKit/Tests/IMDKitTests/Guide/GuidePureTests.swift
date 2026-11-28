import XCTest
@testable import IMDKit

final class NameNormaliserTests: XCTestCase {
    func builtins(disabled: Set<BuiltinRule> = [], firstOrder: Int = 0) -> [NameRule] {
        BuiltinRule.allCases.enumerated().map { i, r in
            NameRule(provider: "1", order: firstOrder + i, enabled: !disabled.contains(r), type: .builtin, pattern: r.rawValue)
        }
    }
    lazy var all = NameNormaliser(builtins())

    func testBuiltInRules() {
        XCTAssertEqual("bbc one", all.normalise("UK: BBC One FHD"))
        XCTAssertEqual("itv 1", all.normalise("|UK| ITV 1 HD"))
        XCTAssertEqual("channel 4", all.normalise("[UK] Channel 4 +1"))
        XCTAssertEqual("sky sports", all.normalise("Sky Sports (Backup) 4K"))
        XCTAssertEqual("dave", all.normalise("[VIP] Dave"))
        XCTAssertEqual("film4", all.normalise("UK - Film4"))
    }

    func testDisabledRuleNotApplied() {
        XCTAssertEqual("bbc one hd", NameNormaliser(builtins(disabled: [.qualitySuffix])).normalise("BBC One HD"))
    }

    func testCustomRegexRuleRunsInOrder() {
        let rules = builtins(firstOrder: 1) + [NameRule(provider: "1", order: 0, enabled: true, type: .regex, pattern: "^SKY ", replacement: "")]
        XCTAssertEqual("atlantic", NameNormaliser(rules).normalise("SKY Atlantic"))
    }

    func testFindReplaceRule() {
        let rules = [NameRule(provider: "1", order: 0, enabled: true, type: .findReplace, pattern: "&", replacement: "and")]
        XCTAssertEqual("tom and jerry", NameNormaliser(rules).normalise("Tom & Jerry"))
    }

    func testInvalidRegexIgnored() {
        let rules = builtins() + [NameRule(provider: "1", order: 9, enabled: true, type: .regex, pattern: "([", replacement: "")]
        XCTAssertEqual("bbc one", NameNormaliser(rules).normalise("BBC One HD"))
    }

    func testSuffixRuleOnlyStripsTrailingTokens() {
        XCTAssertEqual("hdtv channel", all.normalise("HDTV Channel"))
        XCTAssertEqual("shd news", all.normalise("SHD News"))
    }

    func testQualityTagBeforeOtherNoise() {
        XCTAssertEqual("bbc one", all.normalise("BBC One HD (Backup)"))
        XCTAssertEqual("sky sports f1", all.normalise("Sky Sports F1 HD [Multi-Audio]"))
        XCTAssertEqual("itv1", all.normalise("ITV1 HD +1"))
        XCTAssertEqual("channel 4", all.normalise("Channel 4 HD+1"))
    }

    func testNonBreakingSpaces() { XCTAssertEqual("bbc one", all.normalise("BBC\u{00A0}One\u{00A0}HD")) }

    func testCollapsesWhitespace() { XCTAssertEqual("bbc one", NameNormaliser([]).normalise("  BBC   One ")) }
}

final class LogoKeyTests: XCTestCase {
    func testSpec() { XCTAssertEqual(LogoKey("sky-sports-main-event", "uhd"), logoKey("UK: Sky Sports Main Event ᵁᴴᴰ")) }

    func testEncodingVariantsShareAKey() {
        XCTAssertEqual(LogoKey("sport", nil), logoKey("Sport hevc")); XCTAssertEqual(logoKey("Sport hevc"), logoKey("Sport RAW"))
        XCTAssertEqual(LogoKey("sky-cinema", "uhd"), logoKey("Sky Cinema 4K HEVC 60fps"))
    }

    func testQualityHints() {
        XCTAssertEqual(LogoKey("bbc-1", "hd"), logoKey("|UK| BBC One FHD")); XCTAssertEqual(LogoKey("bbc-1", "hd"), logoKey("BBC One HD"))
        XCTAssertEqual(LogoKey("bbc-1", nil), logoKey("BBC One SD"))
    }

    func testAccentsBracketsVip() { XCTAssertEqual("canal-cinema", logoKey("FR: Canal+ Cinéma (Backup) [VIP]")?.key) }

    /// tv-logos names +1 channels "-plus" (channel-4-plus-uk.png); still distinct from the main channel.
    func testPlusOneStaysDistinct() {
        XCTAssertEqual("channel-4-plus", logoKey("Channel 4 +1")?.key)
        XCTAssertEqual("itv-1-plus", logoKey("UK: ITV 1 +1 HD")?.key)
    }

    func testNumberWordsAsDigits() {
        XCTAssertEqual(LogoKey("bbc-2", "hd"), logoKey("UK: BBC 2 HD")); XCTAssertEqual(LogoKey("bbc-2", "hd"), logoKey("BBC Two HD"))
    }

    func testHdInsideAWordIsKept() { XCTAssertEqual("hdtv-plus", logoKey("HDTV Plus")?.key) }

    func testNothingLeft() { XCTAssertNil(logoKey("HD")); XCTAssertNil(logoKey("  ")); XCTAssertNil(logoKey("UK: ")) }

    func testTrailingSymbolDoesNotKeepTags() { XCTAssertEqual(LogoKey("itv-1", "hd"), logoKey("UK: ITV 1 HD ◉")) }

    /// Small-letter tags from providers: "³⁸⁴⁰ᴾ", "ᴿᴬᵂ", "⁶⁰ᶠᵖˢ", and plain resolutions.
    func testResolutionAndSmallLetterTags() {
        XCTAssertEqual(LogoKey("sky-cinema-action", "uhd"), logoKey("UK: SKY CINEMA ACTION ³⁸⁴⁰ᴾ"))
        XCTAssertEqual(LogoKey("sky-cinema-action", "uhd"), logoKey("UK: SKY CINEMA ACTION 2160p"))
        XCTAssertEqual(LogoKey("bbc-news", "hd"), logoKey("UK: BBC NEWS 1080P ᴿᴬᵂ"))
        XCTAssertEqual(LogoKey("prime-baywatch", nil), logoKey("PRIME: BAYWATCH ᴿᴬᵂ ⁶⁰ᶠᵖˢ"))
    }

    func testCountrySuffixIsDropped() {
        XCTAssertEqual(compactKey("BBC News HD"), compactKey("BBC News UK HD"))
        XCTAssertEqual("dunya-news", logoKey("Dunya News UK")?.key)
        XCTAssertEqual("hd", logoKey("BBC News UK HD")?.quality)
        XCTAssertEqual("5usa", logoKey("5USA")?.key) // a country inside a word stays
        XCTAssertEqual("uk", logoKey("UK")?.key) // nothing else left: keep it
    }

    func testNearKeysOneLetterOnly() {
        let n = NearKeys(["skycinemapremiere": 1, "skysportsnews": 2, "skysports1": 3, "skysports2": 4, "channel4": 5, "sportsone": 6, "sportstwo": 7])
        XCTAssertEqual(1, n.find("skycinemapremier")) // a letter dropped
        XCTAssertEqual(2, n.find("skysportnews")) // a letter dropped in the middle
        XCTAssertEqual(1, n.find("skycinemapremiire")) // a letter changed
        XCTAssertNil(n.find("skysports3")) // a digit never counts
        XCTAssertNil(n.find("channel5")) // nor here
        XCTAssertNil(n.find("sky")) // too short
        XCTAssertNil(n.find("skycinemapremieres1")) // two apart
        XCTAssertNil(NearKeys(["sportsone": 1, "sportsona": 2]).find("sportsonx")) // two keys equally near: none
    }

    func testAmpersandIsAnd() { XCTAssertEqual(logoKey("Sky Cinema Sci-Fi and Horror"), logoKey("UK: Sky Cinema Sci-Fi & Horror")) }
}

final class TvLogosTests: XCTestCase {
    let paths = parseTvLogosTree(fixture("guide/tvlogos-tree.json"))
    lazy var index = TvLogoIndex(paths)

    func testParsesOnlyCountryPngBlobs() { XCTAssertEqual(10, paths.count) }

    func testPrefersQualityThenPlain() {
        let uk = ["united-kingdom"]
        XCTAssertEqual("countries/united-kingdom/hd/sky-sports-main-event-uhd-uk.png", index.match(LogoKey("sky-sports-main-event", "uhd"), folders: uk))
        XCTAssertEqual("countries/united-kingdom/sky-sports-main-event-uk.png", index.match(LogoKey("sky-sports-main-event", nil), folders: uk))
        XCTAssertEqual("countries/united-kingdom/bbc-one-uk.png", index.match(LogoKey("bbc-one", "uhd"), folders: uk)) // no uhd → plain
        XCTAssertEqual("countries/united-kingdom/sky-cinema-hd-uk.png", index.match(LogoKey("sky-cinema", nil), folders: uk)) // no plain → any
    }

    func testFileWithoutCountrySuffixKeepsItsName() {
        XCTAssertEqual("countries/united-kingdom/sky-news.png", index.match(LogoKey("sky-news", nil), folders: ["united-kingdom"]))
    }

    func testOnlyTheCountryFolder() { XCTAssertNil(index.match(LogoKey("cnn", nil), folders: countryFolders("GB", index: index))) }

    func testCountryFolders() {
        XCTAssertEqual(["united-kingdom"], countryFolders("GB", index: index)); XCTAssertEqual(["germany"], countryFolders("DE", index: index))
        let fallback = ["united-kingdom", "united-states", "international"]
        XCTAssertEqual(fallback, countryFolders(nil, index: index)); XCTAssertEqual(fallback, countryFolders("script:Arab", index: index))
        XCTAssertEqual(fallback, countryFolders("ZZ", index: index))
    }

    /// Real tree: nordic/<country>/ sub-folders, each with its own country suffix (-dk, -se, …).
    func testSubFolderSuffixesAreDropped() {
        let nordic = TvLogoIndex([
            "countries/nordic/denmark/tv-2-dk.png", "countries/nordic/denmark/dr1-dk.png",
            "countries/nordic/norway/nrk1-no.png", "countries/nordic/norway/nrk2-no.png", "countries/nordic/norway/tv-2-no.png",
        ])
        XCTAssertEqual("countries/nordic/denmark/dr1-dk.png", nordic.match(LogoKey("dr1", nil), folders: ["nordic"]))
        XCTAssertEqual(["nordic"], countryFolders("DK", index: nordic))
    }

    func testCandidatesKeyFirstThenAllWords() {
        XCTAssertEqual(["countries/united-kingdom/sky-sports-main-event-uk.png", "countries/united-kingdom/hd/sky-sports-main-event-uhd-uk.png"],
                       index.candidates(LogoKey("sky-sports-main-event", nil), folders: ["united-kingdom"]))
        XCTAssertEqual(Set(["countries/united-kingdom/sky-sports-main-event-uk.png", "countries/united-kingdom/hd/sky-sports-main-event-uhd-uk.png",
                            "countries/united-kingdom/sky-cinema-hd-uk.png", "countries/united-kingdom/sky-news.png"]),
                       Set(index.candidates(LogoKey("sky", nil), folders: ["germany"])))
        // Exact key outside the channel's country comes before word matches.
        XCTAssertEqual("countries/united-states/cnn-us.png", index.candidates(LogoKey("cnn", nil), folders: ["united-kingdom"]).first)
    }

    /// "BBC 2 HD" and "ITV +1" channels found no open-source logo.
    func testNumberWordsSpacingAndPlusOne() {
        let uk = TvLogoIndex(["bbc-two-hd-uk.png", "bbc-two-uk.png", "itv-1-plus-uk.png", "itv-1-uk.png", "e4-uk.png"].map { "countries/united-kingdom/\($0)" })
        let f = ["united-kingdom"]
        XCTAssertEqual("countries/united-kingdom/bbc-two-hd-uk.png", uk.match(logoKey("UK: BBC 2 HD")!, folders: f))
        XCTAssertEqual("countries/united-kingdom/itv-1-plus-uk.png", uk.match(logoKey("UK: ITV1 +1")!, folders: f))
        XCTAssertEqual("countries/united-kingdom/itv-1-uk.png", uk.match(logoKey("UK: ITV1 HD")!, folders: f))
        XCTAssertEqual("countries/united-kingdom/e4-uk.png", uk.match(logoKey("UK: E 4")!, folders: f))
    }
}

final class ShownLogoTests: XCTestCase {
    func ch(_ builtin: String?, _ pack: String?, custom: String? = nil) -> ChannelLogos { ChannelLogos(customLogo: custom, builtinLogo: builtin, packLogo: pack) }
    let P = LogoSourceKind.playlist, O = LogoSourceKind.openSource, K = LogoSourceKind.pack

    func testFirstAvailableInOrder() {
        let all = ch("b.png", "/p.png")
        let url = TV_LOGOS_RAW + "b.png"
        XCTAssertEqual("l", shownLogo(playlistLogo: "l", all, order: [P, O])); XCTAssertEqual(url, shownLogo(playlistLogo: "l", all, order: [O, P]))
        XCTAssertEqual("/p.png", shownLogo(playlistLogo: "l", all, order: [K, O, P]))
        let noPack = ch("b.png", nil)
        XCTAssertEqual(url, shownLogo(playlistLogo: "l", noPack, order: [K, O, P])); XCTAssertEqual("l", shownLogo(playlistLogo: "l", noPack, order: [K, P, O]))
        XCTAssertNil(shownLogo(playlistLogo: nil, noPack, order: [P])); XCTAssertEqual(url, shownLogo(playlistLogo: nil, noPack, order: [P, O]))
        // Open-source only: no playlist fallback.
        XCTAssertNil(shownLogo(playlistLogo: "l", ch(nil, nil), order: [O]))
    }

    func testCustomAlwaysWins() {
        for order in [[P], [O, P], [K, O, P]] { XCTAssertEqual("c", shownLogo(playlistLogo: "l", ch("b", "p", custom: "c"), order: order)) }
    }

    func testNothingAtAll() { XCTAssertNil(shownLogo(playlistLogo: nil, ch(nil, nil), order: [K, O, P])) }

    func testFallbacksInOrderForFailedLoads() {
        XCTAssertEqual(["c", TV_LOGOS_RAW + "b.png", "l"], shownLogos(playlistLogo: "l", ch("b.png", nil, custom: "c"), order: [K, O, P]))
    }

    func testEpgLogoKind() {
        let c = GuideTest.channel("1", "x", logo: nil)
        XCTAssertEqual(["http://i/e.png"], shownLogos(c, ChannelLogos(epgLogo: "http://i/e.png"), order: [.playlist, .epg]))
    }

    func testSettingsBridge() {
        XCTAssertEqual([.playlist, .user, .openSource], GuideSourceKind.order([.PLAYLIST, .USER, .OPEN_SOURCE]))
        XCTAssertEqual([.pack, .epg], LogoSourceKind.order([.PACK, .EPG]))
    }
}

final class SiblingsTests: XCTestCase {
    func ch(_ id: Int, _ name: String) -> Channel { GuideTest.channel("\(id)", name) }
    func link(_ channel: Int, _ xmltvId: String, manual: Bool = false) -> EpgLink { EpgLink(channelId: "\(channel)", sourceId: 1, xmltvId: xmltvId, manual: manual) }

    func testEncodingVariantBorrowsFromPlain() {
        let chs = [ch(1, "Sport"), ch(2, "Sport hevc"), ch(3, "Sport RAW")]
        XCTAssertEqual(Set(["2", "3"]), Set(borrowSiblings(chs, countryOf: { _ in "GB" }, links: [link(1, "s.uk")]).map(\.channelId)))
    }

    func testNeverOverwritesExistingLinks() {
        XCTAssertEqual([], borrowSiblings([ch(1, "Sport"), ch(2, "Sport HD")], countryOf: { _ in "GB" }, links: [link(1, "a"), link(2, "b", manual: true)]))
    }

    func testPrefersManualDonorThenLowestId() {
        let chs = [ch(5, "News"), ch(7, "News HD"), ch(9, "News RAW")]
        XCTAssertEqual(["m"], borrowSiblings(chs, countryOf: { _ in "GB" }, links: [link(5, "a"), link(7, "m", manual: true)]).map(\.xmltvId))
        XCTAssertEqual(["a"], borrowSiblings(chs, countryOf: { _ in "GB" }, links: [link(5, "a"), link(7, "b")]).map(\.xmltvId))
    }

    /// #54: "No guide" on one channel stays on that channel; its HD/RAW siblings keep matching.
    func testNoGuideLinkIsNotADonor() {
        let chs = [ch(1, "Sport"), ch(2, "Sport HD"), ch(3, "Sport RAW")]
        let out = borrowSiblings(chs, countryOf: { _ in "GB" }, links: [.noGuide("1"), link(2, "s.uk")])
        XCTAssertEqual(["3|s.uk"], out.map { "\($0.channelId)|\($0.xmltvId)" })
    }

    func testDifferentCountryDoesNotBorrow() {
        XCTAssertEqual([], borrowSiblings([ch(1, "UK: Sport"), ch(2, "DE: Sport")], countryOf: { $0.remoteId == "1" ? "GB" : "DE" }, links: [link(1, "s.uk")]))
    }

    /// A mixed category ("SPORTS") has no country, so the name's own prefix decides.
    func testNoCategoryCountryUsesNamePrefix() {
        XCTAssertEqual([], borrowSiblings([ch(1, "UK: Sport"), ch(2, "DE: Sport")], countryOf: { _ in nil }, links: [link(1, "s.uk")]))
        XCTAssertEqual(["2"], borrowSiblings([ch(1, "UK: Sport"), ch(2, "UK: Sport HD")], countryOf: { _ in nil }, links: [link(1, "s.uk")]).map(\.channelId))
    }

    func testNoChainBorrowing() {
        let chs = [ch(1, "Sport"), ch(2, "Sport hevc"), ch(3, "Other RAW"), ch(4, "Other")]
        XCTAssertEqual(["2"], borrowSiblings(chs, countryOf: { _ in "GB" }, links: [link(1, "s.uk")]).map(\.channelId))
    }

    func testBorrowedLinksAreAutomatic() {
        XCTAssertEqual([false], borrowSiblings([ch(1, "A"), ch(2, "A HD")], countryOf: { _ in nil }, links: [link(1, "a", manual: true)]).map(\.manual))
    }

    /// Swift channels have no row id: `withGuide` is given in playlist (id) order, which ranks the siblings.
    func testDonorsSiblingsFirstThenSearch() {
        let target = ch(1, "Sport RAW")
        let withGuide = [target, ch(2, "Sport"), ch(3, "Sport HD"), ch(4, "Sky Sports"), ch(5, "News")]
        XCTAssertEqual(["Sport", "Sport HD"], guideDonors(target, withGuide: withGuide, query: "").map(\.name))
        XCTAssertEqual(["Sport", "Sport HD", "Sky Sports"], guideDonors(target, withGuide: withGuide, query: "sky sp").map(\.name))
        XCTAssertEqual(["Sport", "Sport HD"], guideDonors(target, withGuide: withGuide, query: "sport raw").map(\.name))
    }

    func testDetectCountry() {
        XCTAssertEqual("GB", GuideCountries.detect("UK: Sport")); XCTAssertEqual("GB", GuideCountries.detect("|UK| News"))
        XCTAssertNil(GuideCountries.detect("USA Network")); XCTAssertEqual("US", GuideCountries.detect("4K-USA Network"))
        XCTAssertEqual("lang:English", GuideCountries.detect("ENGLISH SERIES")); XCTAssertEqual("script:Arab", GuideCountries.detect("قنوات عربية"))
    }
}

final class SourceChannelChoicesTests: XCTestCase {
    func row(_ source: Int64, _ id: String, _ name: String) -> EpgChannelRow { EpgChannelRow(sourceId: source, xmltvId: id, displayName: name, normalisedName: name.lowercased(), icon: nil) }
    let labels: [Int64: String] = [1: "Mine", 2: "Other"]
    lazy var rows = [row(1, "bbc1.uk", "BBC One"), row(1, "bbc1.uk", "BBC 1 London"), row(2, "bbc1.alt", "BBC 1 HD"), row(1, "bbc2.uk", "BBC Two"), row(2, "itv.uk", "ITV")]

    func testBlankQueryOffersSameNameChannels() {
        XCTAssertEqual([EpgSourceChannel(sourceId: 1, xmltvId: "bbc1.uk", name: "BBC One", source: "Mine"), EpgSourceChannel(sourceId: 2, xmltvId: "bbc1.alt", name: "BBC 1 HD", source: "Other")],
                       sourceChannelChoices(target: "UK: BBC One HD", rows: rows, labels: labels, query: " "))
    }

    func testQueryNeedsEveryWordAndSortsByName() {
        XCTAssertEqual(["bbc1.alt", "bbc1.uk"], sourceChannelChoices(target: "x", rows: rows, labels: labels, query: "bbc 1").map(\.xmltvId))
        XCTAssertEqual(["BBC 1 HD", "BBC 1 London", "BBC Two"], sourceChannelChoices(target: "x", rows: rows, labels: labels, query: "BBC").map(\.name))
    }

    func testOneRowPerSourceAndXmltvIdAndLimitApplies() {
        XCTAssertEqual(1, sourceChannelChoices(target: "x", rows: rows, labels: labels, query: "london").count)
        XCTAssertEqual(2, sourceChannelChoices(target: "x", rows: rows, labels: labels, query: "bbc", limit: 2).count)
        XCTAssertEqual("", sourceChannelChoices(target: "x", rows: [row(9, "a", "A")], labels: labels, query: "a").first?.source)
    }
}

final class EpgStatusTests: XCTestCase {
    struct Bare: Error {}
    struct Msg: LocalizedError { let m: String; var errorDescription: String? { m } }

    func testOkStatusFormats() {
        let zone = TimeZone(identifier: "Europe/London")!
        var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 10; c.hour = 12; c.minute = 4
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let at = Int64(cal.date(from: c)!.timeIntervalSince1970 * 1000)
        XCTAssertEqual("OK · 12:04 · 229k programmes", epgOkStatus(at: at, programmes: 229_097, zone: zone))
        XCTAssertEqual("OK · 12:04 · 512 programmes", epgOkStatus(at: at, programmes: 512, zone: zone))
    }

    func testErrorStatusTruncates() {
        XCTAssertEqual("HTTP 404", epgErrorStatus(Msg(m: "HTTP 404")))
        XCTAssertEqual("Bare", epgErrorStatus(Bare()))
        XCTAssertEqual(120, epgErrorStatus(Msg(m: String(repeating: "x", count: 500))).count)
    }

    func testOffsetFormatAndSteps() {
        XCTAssertEqual("+1:30", formatOffset(90)); XCTAssertEqual("-0:15", formatOffset(-15)); XCTAssertEqual("0:00", formatOffset(0))
        XCTAssertEqual("-12:00", formatOffset(-720)); XCTAssertEqual(97, epgOffsetSteps.count)
    }

    func testClearGuideKeepsManualLinks() throws {
        let store = GuideTest.store()
        let s = try store.addSource(provider: "p", url: "http://e/x.xml", priority: 0)
        var src = s; src.lastFetched = 5; src.lastStatus = "OK"; try store.updateSource(src)
        try store.insertEpgChannels([EpgChannelRow(sourceId: s.id, xmltvId: "a", displayName: "A", normalisedName: "a", icon: nil)])
        try store.insertProgrammes([EpgProgrammeRow(sourceId: s.id, channelKey: epgChannelKey(s.id, "a"), start: 0, stop: 1, title: "t")])
        try store.upsertLinks(provider: "p", [EpgLink(channelId: "1", sourceId: s.id, xmltvId: "a", manual: true),
                                              EpgLink(channelId: "2", sourceId: s.id, xmltvId: "a", manual: false)])
        try store.clearGuide()
        XCTAssertEqual(0, try store.programmeCount())
        XCTAssertTrue(try store.epgChannels(sourceId: s.id).isEmpty)
        XCTAssertEqual(["1"], try store.links(provider: "p").map(\.channelId))
        let after = try store.source(id: s.id)!
        XCTAssertNil(after.lastStatus); XCTAssertNil(after.lastFetched)
    }
}
