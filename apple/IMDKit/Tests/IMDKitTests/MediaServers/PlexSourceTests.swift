import Foundation
import XCTest
@testable import IMDKit

/// Port of PlexSourceTest.kt plus the plex.tv sign-in flow (PlexAddFlow in MediaServerSettings.kt).
final class PlexSourceTests: XCTestCase {
    let base = "http://plex.test:32400/"
    let pages = MSLog()
    let reports = MSLog()
    let showPageSize = MSLog()

    // Shapes as the user's server returns them (2026-11-22), trimmed.
    let sections = """
    {"MediaContainer":{"Directory":[{"key":"1","type":"movie","title":"Movies"},{"key":"28","type":"movie","title":"Adult"},
        {"key":"3","type":"show","title":"TV Shows"},{"key":"40","type":"artist","title":"Music"}]}}
    """
    func moviePage(_ start: Int) -> String {
        "{\"MediaContainer\":{\"totalSize\":3,\"Metadata\":[" + (start..<min(start + 2, 3)).map { i in
            """
            {"ratingKey":"m\(i)","title":"Movie \(i)","year":2020,"audienceRating":7.5,"addedAt":1648596575,"thumb":"/library/metadata/m\(i)/thumb/1",
               "Media":[{"videoResolution":"1080","Part":[{"key":"/library/parts/\(i)/file.mkv","container":"mkv"}]}]}
            """
        }.joined(separator: ",") + "]}}"
    }
    let shows = #"{"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"s1","title":"Show","year":2019,"addedAt":1000}]}}"#
    let show = #"{"MediaContainer":{"Metadata":[{"ratingKey":"s1","title":"Show","summary":"Plot","art":"/art/1","Genre":[{"tag":"Drama"}]}]}}"#
    let leaves = """
    {"MediaContainer":{"size":2,"Metadata":[
        {"ratingKey":"e1","title":"Pilot","parentIndex":1,"index":1,"duration":2616740,"Media":[{"Part":[{"key":"/library/parts/91/file.mkv"}]}]},
        {"ratingKey":"e2","title":"No file","parentIndex":1,"index":2}]}}
    """
    let m7 = """
    {"MediaContainer":{"Metadata":[{"ratingKey":"m7","Media":[{"Part":[{"key":"/library/parts/7/f.mp4","Stream":[
        {"streamType":1,"codec":"h264"},{"streamType":3,"codec":"srt","languageCode":"fre"},
        {"streamType":3,"key":"/library/streams/7","codec":"srt","languageCode":"eng","displayTitle":"English (SRT External)"},
        {"streamType":3,"key":"/library/streams/8","codec":"ass"},{"streamType":3,"key":"/library/streams/9","codec":"pgs"}]}]}]}]}}
    """
    let onDeck = """
    {"MediaContainer":{"Metadata":[
        {"type":"episode","ratingKey":"e2","grandparentRatingKey":"s1","viewOffset":456539,"duration":3114195,"lastViewedAt":1795383579},
        {"type":"episode","ratingKey":"e3","grandparentRatingKey":"s1","duration":437984,"lastViewedAt":1795374398},
        {"type":"movie","ratingKey":"m1","viewOffset":1627316,"duration":5800480,"lastViewedAt":1795262856}]}}
    """

    func source(skip: Set<String> = ["28"]) -> PlexSource {
        PlexSource(baseUrl: base, token: "srvtoken", clientId: "cid", skip: skip, http: MediaServerStub.http())
    }

    override func setUp() {
        MediaServerStub.reset { [self] r in
            if r.headers["X-Plex-Token"] != "srvtoken" { return (401, "") }
            let path = r.url.path
            if path.hasPrefix("/:/") { reports.add(path + "?" + r.url.encodedQuery); return (200, "") }
            switch path {
            case "/library/sections": return (200, sections)
            case "/library/sections/1/all": let s = r.url.query("X-Plex-Container-Start")!; pages.add(s); return (200, moviePage(Int(s)!))
            case "/library/sections/3/all": showPageSize.add(r.url.query("X-Plex-Container-Size")!); return (200, shows)
            case "/library/metadata/s1": return (200, show)
            case "/library/metadata/m7": return (200, m7)
            case "/library/metadata/e10", "/library/metadata/e11", "/library/metadata/e12", "/library/metadata/e13":
                if r.url.query("includeChapters") != "1" || r.url.query("includeMarkers") != "1" { return (200, show) }
                let ch: [(String, Int64, Int64)]
                switch path.split(separator: "/").last! {
                case "e10": ch = [("Part 01", 0, 339), ("Intro", 339, 397), ("Credits", 3512, 3568)]
                case "e11": ch = [("Chapter 01", 0, 5), ("Intro", 5, 64), ("Opening Credits", 292, 335)]
                case "e12": ch = [("Chapter 01", 0, 60), ("Introducing Walt", 60, 120), ("Opening", 120, 900)]
                default: return (200, #"{"MediaContainer":{"Metadata":[{"ratingKey":"e13","Marker":[{"type":"credits","startTimeOffset":1,"endTimeOffset":9},{"type":"intro","startTimeOffset":61000,"endTimeOffset":91000}],"Chapter":[{"tag":"Intro","startTimeOffset":5000,"endTimeOffset":64000}]}]}}"#)
                }
                return (200, #"{"MediaContainer":{"Metadata":[{"ratingKey":"e","Chapter":["# + ch.map { #"{"tag":"\#($0.0)","startTimeOffset":\#($0.1 * 1000),"endTimeOffset":\#($0.2 * 1000)}"# }.joined(separator: ",") + "]}]}}")
            case "/library/metadata/s1/allLeaves": return (200, leaves)
            case "/library/onDeck": return (200, onDeck)
            default: return (404, "")
            }
        }
    }

    func testLibrariesBecomeCategoriesAndSkippedOnesAreNeverFetched() async throws {
        let s = source()
        let vod = try await s.vodCategories()
        XCTAssertEqual(vod.map { [$0.remoteId, $0.name] }, [["1", "Movies"]])
        let ser = try await s.seriesCategories()
        XCTAssertEqual(ser.map(\.kind), [.series])
        let live = try await s.liveChannels()
        XCTAssertTrue(live.isEmpty)
    }

    func testMoviesArePagedAndKeepTheTokenOutOfSavedLinks() async throws {
        let movies = try await source().movies()
        XCTAssertEqual(movies.map(\.remoteId), ["m0", "m1", "m2"])
        XCTAssertEqual(pages.all, ["0", "2"]) // the server sent 2 per page
        let m = movies[0]
        XCTAssertEqual(m.categoryRemoteId, "1"); XCTAssertEqual(m.added, 1648596575000); XCTAssertEqual(m.rating, 7.5)
        XCTAssertFalse(m.streamUrl!.contains("srvtoken")); XCTAssertFalse(m.poster!.contains("srvtoken"))
        let played = withLogin(m.streamUrl!, Login(username: "cid", password: "srvtoken"))
        XCTAssertTrue(played.hasSuffix("/library/parts/0/file.mkv?X-Plex-Token=srvtoken"), played)
        XCTAssertTrue(withLogin(m.poster!, Login(username: "cid", password: "srvtoken")).contains("X-Plex-Token=srvtoken"))
    }

    func testSeriesUseSmallPages() async throws {
        let series = try await source().series()
        XCTAssertEqual(series.map(\.remoteId), ["s1"])
        XCTAssertEqual(showPageSize.all, ["500"]) // a 2000-show page passed the 60 s timeout on a busy shared server
    }

    func testSeriesDetailListsPlayableEpisodes() async throws {
        let d = try await source().seriesDetail(id: "s1")
        XCTAssertEqual(d.plot, "Plot"); XCTAssertEqual(d.genre, "Drama")
        XCTAssertEqual(d.episodes.count, 1) // the one without a file is left out
        XCTAssertEqual(d.episodes[0].season, 1); XCTAssertEqual(d.episodes[0].number, 1); XCTAssertEqual(d.episodes[0].durationSecs, 2616)
    }

    func testOnDeckPositionsBecomeResumePoints() async throws {
        let r = try await source().resumePoints()
        XCTAssertEqual(r, [ResumePoint(kind: .series, remoteId: "s1", episode: "e2", positionMs: 456539, durationMs: 3114195, at: 1795383579000), // e3 has no position
                           ResumePoint(kind: .movie, remoteId: "m1", episode: "", positionMs: 1627316, durationMs: 5800480, at: 1795262856000)])
    }

    func testProgressGoesBackToPlex() async throws {
        let s = source()
        func r(_ pos: Int64, _ watched: Bool, _ ep: String = "") -> ProgressReport {
            ProgressReport(kind: .series, remoteId: "s1", episode: ep, positionMs: pos, durationMs: 3_000_000, watched: watched, title: "Show", poster: nil)
        }
        try await s.reportProgress(r(456_000, false, "e2")); try await s.reportProgress(r(0, true, "e2")); try await s.reportProgress(r(0, false))
        XCTAssertEqual(reports.all, ["/:/progress?key=e2&identifier=com.plexapp.plugins.library&time=456000&state=stopped",
                                     "/:/scrobble?key=e2&identifier=com.plexapp.plugins.library",
                                     "/:/unscrobble?key=s1&identifier=com.plexapp.plugins.library"])
    }

    func testConnectionsDirectLocalHttpsFirst() {
        let c = [PlexConnection(uri: "https://relay", local: false, relay: true, protocol: "https"),
                 PlexConnection(uri: "http://remote:80", protocol: "http"), PlexConnection(uri: "https://remote:443", protocol: "https"),
                 PlexConnection(uri: "https://lan.plex.direct", local: true, protocol: "https")]
        XCTAssertEqual(plexOrderedUris(c), ["https://lan.plex.direct", "https://remote:443", "http://remote:80", "https://relay"])
    }

    func testAdultLibrariesStartUnticked() {
        XCTAssertTrue(plexSkipByDefault("Adult")); XCTAssertTrue(plexSkipByDefault("XXX movies")); XCTAssertFalse(plexSkipByDefault("Movies - 4K"))
    }

    func testExternalSubtitlesOnly() async throws {
        let subs = try await source().subtitles(id: "m7")
        XCTAssertEqual(subs.count, 2) // embedded (no key) and pgs left out
        let u = URL(string: subs[0].url)!
        XCTAssertEqual(u.path, "/library/streams/7"); XCTAssertEqual(u.query("X-Plex-Token"), "~iptvp~")
        XCTAssertEqual(u.query("encoding"), "utf-8")
        XCTAssertEqual(subs[0].mime, "application/x-subrip"); XCTAssertEqual(subs[0].language, "eng"); XCTAssertEqual(subs[0].label, "English (SRT External)")
        XCTAssertEqual(subs[1].mime, "text/x-ssa")
    }

    // --- beyond the Android tests: changed-only paging and errors ---

    func testIntroFromMarkersElseChapters() async throws { // #71: no markers, named chapters (MobLand)
        let s = source()
        var r = try await s.intro(id: "e10"); XCTAssertEqual(r, 339_000...397_000)
        r = try await s.intro(id: "e11"); XCTAssertEqual(r, 292_000...335_000, "the title sequence, not the cold open called Intro")
        r = try await s.intro(id: "e12"); XCTAssertNil(r, "other titles, and an opening too long for one")
        r = try await s.intro(id: "e13"); XCTAssertEqual(r, 61_000...91_000, "Plex's own marker wins over chapters")
    }

    func testChangedOnlyFetchAsksForTheTotalSeparately() async throws {
        let p = try await source().moviesIn(category: "1", since: 1_700_000_000_500) { _, _ in }!
        XCTAssertTrue(p.changesOnly); XCTAssertEqual(p.total, 3)
        let urls = MediaServerStub.seen.map(\.url).filter { $0.path == "/library/sections/1/all" }
        XCTAssertEqual(urls.first?.query("updatedAt>>"), "1700000000")
        XCTAssertTrue(urls.contains { $0.query("X-Plex-Container-Size") == "0" && $0.query("updatedAt>>") == nil })
    }

    func testAnHttpErrorNamesPlex() async {
        let s = PlexSource(baseUrl: base, token: "wrong", clientId: "cid", skip: [], http: MediaServerStub.http())
        do { _ = try await s.vodCategories(); XCTFail() } catch let e as MediaServerError {
            XCTAssertEqual(e.code, 401); XCTAssertEqual(e.errorDescription, "Plex request failed: HTTP 401"); XCTAssertFalse(e.isWrongLogin)
        } catch { XCTFail("\(error)") }
    }

    // --- plex.tv sign-in ---

    func auth() -> PlexAuth { PlexAuth(clientId: "cid", product: "House TV", http: MediaServerStub.http(), plexTV: "https://tv.test") }

    func testLinkCodeSignInMakesANewCodeWhenOneExpires() async throws {
        let polls = MSLog()
        MediaServerStub.reset { r in
            XCTAssertEqual(r.headers["X-Plex-Client-Identifier"], "cid"); XCTAssertEqual(r.headers["X-Plex-Product"], "House TV")
            switch (r.method, r.url.path) {
            case ("POST", "/api/v2/pins"):
                XCTAssertEqual(r.url.query("strong"), "false")
                return polls.all.isEmpty ? (201, #"{"id":1,"code":"ABCD"}"#) : (201, #"{"id":2,"code":"EFGH"}"#)
            case ("GET", "/api/v2/pins/1"): polls.add("1"); return (404, "") // expired
            case ("GET", "/api/v2/pins/2"):
                polls.add("2")
                return polls.all.count < 3 ? (200, #"{"id":2,"code":"EFGH","authToken":null}"#) : (200, #"{"id":2,"code":"EFGH","authToken":"acct"}"#)
            default: return (404, "")
            }
        }
        let codes = MSLog()
        let token = try await auth().linkAccount(pollEvery: .milliseconds(1)) { codes.add($0.code) }
        XCTAssertEqual(token, "acct"); XCTAssertEqual(codes.all, ["ABCD", "EFGH"]); XCTAssertEqual(polls.all, ["1", "2", "2"])
    }

    func testServersOwnedAndSharedWithTheirTokens() async throws {
        MediaServerStub.reset { r in
            XCTAssertEqual(r.headers["X-Plex-Token"], "acct")
            XCTAssertEqual(r.url.path, "/api/v2/resources"); XCTAssertEqual(r.url.query("includeRelay"), "1")
            return (200, """
            [{"name":"Home","clientIdentifier":"h1","provides":"server","owned":true,"connections":[
                {"uri":"https://1-2-3-4.x.plex.direct:32400","local":false,"relay":false,"protocol":"https"},
                {"uri":"https://10-0-0-5.x.plex.direct:32400/","local":true,"relay":false,"protocol":"https"}]},
             {"name":"Friend","clientIdentifier":"f1","provides":"server,player","accessToken":"shared","connections":[]},
             {"name":"Phone","clientIdentifier":"p1","provides":"client,player"}]
            """)
        }
        let s = try await auth().servers(accountToken: "acct")
        XCTAssertEqual(s, [PlexServer(name: "Home", clientId: "h1", token: "acct", uris: ["https://10-0-0-5.x.plex.direct:32400", "https://1-2-3-4.x.plex.direct:32400"]),
                           PlexServer(name: "Friend", clientId: "f1", token: "shared", uris: [])])
        XCTAssertEqual(plexServersToOffer(s, added: ["h1"]).map(\.name), ["Friend"])
    }

    func testFirstAnsweringAddressAndItsLibraries() async throws {
        MediaServerStub.reset { [self] r in
            if r.url.host == "lan.test" { return (503, "") }
            XCTAssertEqual(r.headers["X-Plex-Token"], "srv")
            switch r.url.path { case "/identity": return (200, "{}"); case "/library/sections": return (200, sections); default: return (404, "") }
        }
        let srv = PlexServer(name: "Home", clientId: "h1", token: "srv", uris: ["http://lan.test:32400", "http://wan.test:32400"])
        let a = try await MediaServerAccount.plex(srv, auth: auth())!
        XCTAssertEqual(a.base, "http://wan.test:32400"); XCTAssertEqual(a.user, "h1"); XCTAssertEqual(a.token, "srv")
        XCTAssertEqual(a.libraries, [MediaServerLibrary(id: "1", title: "Movies", kind: .movie), MediaServerLibrary(id: "28", title: "Adult", kind: .movie),
                                     MediaServerLibrary(id: "3", title: "TV Shows", kind: .series)])
        XCTAssertEqual(a.defaultSkip, ["28"])
        let (p, secret) = a.provider()
        XCTAssertEqual(p.type, .plex); XCTAssertEqual(p.server, "http://wan.test:32400"); XCTAssertEqual(secret.login, Login(username: "h1", password: "srv"))
        let src = try makeMediaServerSource(p, secret, skipLibraries: a.defaultSkip, device: MediaServerDevice(clientId: "cid", version: "1"))
        XCTAssertTrue(src is PlexSource)
    }
}
