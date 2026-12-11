import XCTest
@testable import IMDKit

/// 1.1.0 port (setup): LoadStateTest.kt, CatalogueSyncTest.stagesAreReportedInOrder, LanguageOptionsTest.kt,
/// PopularChannelsTest.kt, the web-page checks of a8211e9, ProviderRepositoryTest's next playlist in use.
final class LoadStateTests: XCTestCase {
    func testRowsFollowTheImporter() {
        var s = LoadState.of().after(.connecting, 1_000)
        XCTAssertEqual(1_000, s[.connect]?.startedAt); XCTAssertNil(s[.channels]?.startedAt)
        s = s.after(.loading(.live), 3_000)
        XCTAssertTrue(s[.connect]!.finished); XCTAssertFalse(s[.channels]!.finished)
        s = s.after(.loading(.live, done: 2_000, total: 5_000), 4_000)
        XCTAssertEqual(3_000, s[.channels]?.startedAt) // its timer isn't restarted
        XCTAssertEqual(2_000, s[.channels]?.done); XCTAssertEqual(5_000, s[.channels]?.total)
        s = s.after(.loaded(.live, items: 5_000), 5_000).after(.loading(.movie), 5_000)
        XCTAssertTrue(s[.channels]!.finished); XCTAssertEqual(5_000, s[.channels]?.count)
        s = s.after(.loaded(.movie, items: 0), 6_000).after(.loaded(.series, items: nil), 6_000)
        XCTAssertEqual(0, s[.movies]?.count)
        XCTAssertNil(s[.series]) // switched off for this playlist
    }

    func testWellKnownChannelsAreAStepOfTheirOwn() { XCTAssertEqual([.popular], LoadState.popular(1).steps.map(\.row)) }

    func testTheImportHasNoFavouritesStep() { XCTAssertNil(LoadState.of()[.popular]) }

    /// Live off: what the provider answers first is still the connection.
    func testWithLiveOff() {
        let s = LoadState.of().after(.connecting, 1).after(.loaded(.live, items: nil), 2)
        XCTAssertFalse(s[.connect]!.finished)
        XCTAssertTrue(s.after(.loading(.movie), 3)[.connect]!.finished)
    }

    func testStagesAreReportedInOrder() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("imd-\(UUID().uuidString).db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try CatalogueStore(path: path)
        let src = M3USource(text: "#EXTM3U\n#EXTINF:-1 group-title=\"UK\",A\nhttp://h/a.ts\n#EXTINF:-1 group-title=\"UK\",B\nhttp://h/b.ts\n")
        let box = SyncTestBox<[SyncStage]>()
        box.value = []
        let lock = NSLock()
        let st = SyncStageReporter { s in lock.withLock { box.value!.append(s) } }
        try await store.syncLive(provider: "p", from: src, stages: st)
        try await store.syncMovies(provider: "p", from: src, stages: st)
        st.off(.series)
        XCTAssertEqual([.connecting, .loading(.live), .loading(.live, done: 2, total: 2), .loaded(.live, items: 2),
                        .loading(.movie), .loaded(.movie, items: 0), .loaded(.series, items: nil)], box.value)
    }
}

final class LanguageOptionsTests: XCTestCase {
    let all = [CountryCount(nil, 900, false), CountryCount("DE", 500, false), CountryCount("GB", 100, false), CountryCount("US", 50, false),
               CountryCount("FR", 200, false)]

    func testTheTvsLanguageFirstOtherLast() {
        XCTAssertEqual(["English", "German", "French", "Other"], languageOptions(all, tv: "English").map(\.language))
        XCTAssertEqual("German", languageOptions(all, tv: "German").first?.language)
        XCTAssertEqual(150, languageOptions(all, tv: "English").first?.channels)
    }

    func testALanguageTogglesAllItsCountries() {
        let english = languageOptions(all, tv: "English")[0].countries
        XCTAssertEqual(["GB", "US"], toggled(["GB"], english)) // partly: the rest too
        XCTAssertEqual([], toggled(["GB", "US"], english))
    }

    /// BackupTest.countryCountsAreLiveChannelsPerCountry: every kind's categories, live channels counted, hidden = all are.
    func testCountryCounts() {
        let c = countryCounts([(name: "UK | News", channels: 3, hidden: false), (name: "UK: Films", channels: 0, hidden: true),
                               (name: "DE: Sport", channels: 2, hidden: true), (name: "Kids", channels: 1, hidden: false)])
        XCTAssertEqual([CountryCount("GB", 3, false), CountryCount("DE", 2, true), CountryCount(nil, 1, false)], c)
    }

    func testTvCountry() {
        XCTAssertEqual("IE", tvCountry(Locale(identifier: "en_IE")))
        XCTAssertEqual("DE", tvCountry(Locale(identifier: "de")))
    }

    func testDeletingTheOneInUseSkipsMediaServers() {
        let plex = Provider(name: "Plex", type: .plex), a = Provider(name: "A", type: .xtream)
        XCTAssertEqual(a.id, nextInUse([plex, a])?.id)
        XCTAssertEqual(plex.id, nextInUse([plex])?.id)
        XCTAssertNil(nextInUse([]))
    }
}

final class PopularChannelsTests: XCTestCase {
    /// The app's copy of the Android asset.
    static let table: [PopularChannel] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../HouseTV/Resources/popular_channels.txt")
        return parsePopular(try! String(contentsOf: url.standardizedFileURL, encoding: .utf8))
    }()
    var table: [PopularChannel] { Self.table }
    var id = 0
    func rows(_ names: (String, String?)...) -> [PopularRow] { names.map { id += 1; return PopularRow(id: "\(id)", name: $0.0, country: $0.1) } }

    func testTableIsSound() {
        for (country, cs) in Dictionary(grouping: table, by: \.country) {
            XCTAssertNotNil(logoFolderOf(country), country)
            let keys = cs.flatMap(\.keys)
            XCTAssertEqual(keys.count, Set(keys).count, country) // no channel twice
        }
        let logo = try! NSRegularExpression(pattern: #"^countries/[a-z-]+/.+\.png$"#)
        XCTAssertTrue(table.allSatisfy { c in !c.keys.isEmpty && (c.logo.map { logo.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil } ?? true) })
        XCTAssertTrue(["GB", "US", "IE", "CA", "AU", "FR", "ES", "PL", "NL", "DE", "IT", "PT", "TR", "RO", "GR", "SE", "AL"].allSatisfy { c in table.contains { $0.country == c } })
    }

    func testOneGoodCopyOfEach() {
        let r = rows(("UK: BBC ONE FHD", "GB"), ("UK: BBC One 4K", "GB"), ("UK: BBC ONE LONDON HD", "GB"), ("UK: BBC One SD", "GB"), ("##### BBC One #####", "GB"))
        let picks = findPopular(r, table: table, tvCountry: "GB").first!.picks
        XCTAssertEqual(["BBC One"], picks.map(\.name))
        XCTAssertEqual("1", picks[0].channelId) // the first HD one
        let only4k = rows(("UK: Sky Sports F1 UHD", "GB"))
        XCTAssertEqual(only4k[0].id, findPopular(only4k, table: table, tvCountry: "GB").first?.picks.first?.channelId)
    }

    func testPlusOneIsNotTheChannel() { XCTAssertTrue(findPopular(rows(("UK: Channel 4 +1", "GB")), table: table, tvCountry: "GB").isEmpty) }

    func testByCountryTheTvsFirst() {
        let r = rows(("DE: ZDF HD", "DE"), ("DE: RTL", "DE"), ("Das Erste", "DE"), ("UK: ITV 1", "GB"), ("PK: Some Channel", "PK"))
        XCTAssertEqual(["DE", "GB"], findPopular(r, table: table, tvCountry: nil).map(\.country))
        XCTAssertEqual(["GB", "DE"], findPopular(r, table: table, tvCountry: "GB").map(\.country))
        XCTAssertEqual(["Das Erste", "ZDF", "RTL"], findPopular(r, table: table, tvCountry: "GB").last!.picks.map(\.name)) // the table's order
    }

    /// The channel's own prefix counts before its category's country; another country's channel of the same name isn't taken.
    func testCountryOfAChannel() {
        XCTAssertEqual(["IE"], findPopular(rows(("IE: TG4", "GB")), table: table, tvCountry: "GB").map(\.country))
        XCTAssertTrue(findPopular(rows(("BBC One", "FR")), table: table, tvCountry: "GB").isEmpty)
    }

    func testNoCountryAtAll() {
        XCTAssertEqual(["GB"], findPopular(rows(("BBC One", nil)), table: table, tvCountry: "GB").map(\.country))
        XCTAssertEqual(["GB"], findPopular(rows(("BBC One", "lang:English")), table: table, tvCountry: "US").map(\.country)) // only the UK has one
        XCTAssertTrue(findPopular(rows(("5", nil)), table: table, tvCountry: "DE").isEmpty) // too short to tell
        XCTAssertTrue(findPopular(rows(("MTV", nil)), table: table, tvCountry: "ZZ").isEmpty) // every country has one
    }
}

/// a8211e9 (#113): a web page instead of a playlist gets a clear message, and an M3U is no longer saved empty.
final class WebPageTests: XCTestCase {
    override func tearDown() { StubProtocol.handler = nil }

    func testWebPageStart() {
        XCTAssertTrue(looksLikeWebPage("\u{FEFF}  \n<!DOCTYPE html><html>"))
        XCTAssertFalse(looksLikeWebPage("#EXTM3U\n"))
        XCTAssertFalse(looksLikeWebPage(Data("[{\"category_id\":\"1\"}]".utf8)))
    }

    func testM3uWebPageIsRefused() async {
        StubProtocol.handler = { _ in (200, Data("\n\n<html><body>Blocked</body></html>".utf8)) }
        let src = M3USource(url: URL(string: "http://m3u.test/get.php")!, epgUrls: [], http: HTTP(session: StubProtocol.session()))
        do { _ = try await src.liveChannels(); XCTFail("parsed a web page") } catch { XCTAssertEqual(.webPage, (error as? SourceError)?.code) }
        do { _ = try await M3USource(text: "<html></html>").liveChannels(); XCTFail("parsed a web page") } catch { XCTAssertEqual(.webPage, (error as? SourceError)?.code) }
    }

    func testXtreamWebPageIsRefused() async {
        StubProtocol.handler = { _ in (200, Data("<!doctype html><title>Sign in</title>".utf8)) }
        let src = XtreamSource(baseUrl: "http://xc.test", login: Login(username: "u", password: "p"), format: .ts, http: HTTP(session: StubProtocol.session()))
        do { _ = try await src.liveCategories(); XCTFail("parsed a web page") } catch { XCTAssertEqual(.webPage, (error as? SourceError)?.code) }
    }
}

/// LogoCountries.kt / TvLogosTest.kt additions (f34e811).
final class LogoCountriesTests: XCTestCase {
    func testEveryCountryHasOneFolder() {
        let all = LOGO_FOLDERS.values.flatMap { $0 }
        XCTAssertEqual(all.count, Set(all).count)
    }

    func testAutomatic() {
        XCTAssertEqual(["germany", "spain", "international"], automaticFolders(["DE", "lang:English", "script:Arab"], tvCountry: "ES", upgraded: false))
        XCTAssertEqual(["international", "united-kingdom", "united-states"], automaticFolders([], tvCountry: nil, upgraded: true))
    }

    func testCountryFoldersOfChosenOnes() {
        let index = TvLogoIndex(parseTvLogosTree(fixture("guide/tvlogos-tree.json")))
        let fallback = ["united-kingdom", "united-states", "international"]
        // The TV's country first; every chosen one only for playlists that name no country.
        XCTAssertEqual(["germany"] + fallback, countryFolders(nil, index: index, tvCountry: "DE"))
        XCTAssertEqual(fallback + ["germany"], countryFolders(nil, index: index, all: true))
        XCTAssertEqual([], countryFolders("ES", index: index)) // known, but not chosen
    }

    func testFolderPathsGetTheirPrefix() {
        XCTAssertEqual(["countries/spain/la-1-es.png"],
                       parseTvLogosTree(Data(#"{"tree":[{"path":"la-1-es.png","type":"blob"},{"path":"x.md","type":"blob"}]}"#.utf8), prefix: "countries/spain/"))
    }

    func testLogoCountriesRoundTripAndGoBackToAutomatic() throws {
        var s = AppSettings()
        XCTAssertNil(s.logoCountries)
        s.logoCountries = ["spain"]
        XCTAssertEqual(["spain"], try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).logoCountries)
        XCTAssertEqual(["spain"], try decodeBackup(encodeBackup(Backup(playlists: [], settings: .of(s)))).settings.toAppSettings().logoCountries)
        s.logoCountries = []
        XCTAssertEqual([], try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).logoCountries)
        s.logoCountries = nil
        XCTAssertNil(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).logoCountries)
        XCTAssertNil(try decodeBackup(encodeBackup(Backup(playlists: [], settings: .of(s)))).settings.toAppSettings().logoCountries)
    }
}

/// PhoneFormTest.servesTheFormInTheAppsLookWithoutSecrets (03d1422, ebce117).
final class PhoneFormLookTests: XCTestCase {
    func testTheFormInTheAppsLookWithoutSecrets() {
        let s = PhoneFormServer(host: "127.0.0.1", path: "addplaylist", title: "Add playlist", types: PHONE_FORM_TYPES, type: "XTREAM",
                                fields: [PhoneField(key: "user", label: "Username", value: "me"), PhoneField(key: "pass", label: "Password", value: "hunter2", secret: true)]) { _ in }
        let html = s.page()
        XCTAssertTrue(html.contains("<main>") && html.contains("backdrop-filter") && html.contains("value=\"me\""))
        XCTAssertTrue(html.contains("select{padding-right:40px")) // the picker keeps its arrow
        XCTAssertFalse(html.contains("hunter2"))
    }
}
