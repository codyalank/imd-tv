import Foundation
import XCTest
@testable import IMDKit

/// Port of JellyfinSourceTest.kt and EmbySourceTest.kt, plus the sign-in flow (JellyfinAddFlow in MediaServerSettings.kt).
final class JellyfinSourceTests: XCTestCase {
    let auth = #"MediaBrowser Client="IMD TV", Device="TV", DeviceId="dev", Version="1""#
    let pages = MSLog()
    let writes = MSLog()
    let base = "http://jf.test:8096/jf/"

    // Shapes as Jellyfin's demo server (12.4) returns them (2026-11-22), trimmed.
    let views = """
    {"Items":[{"Id":"mv","Name":"Movies","CollectionType":"movies"},{"Id":"xx","Name":"Adult","CollectionType":"movies"},
        {"Id":"mu","Name":"Music","CollectionType":"music"},{"Id":"tv","Name":"Shows","CollectionType":"tvshows"}],"TotalRecordCount":4}
    """
    func moviePage(_ start: Int) -> String {
        "{\"TotalRecordCount\":3,\"StartIndex\":\(start),\"Items\":[" + (start..<min(start + 2, 3)).map { i in
            """
            {"Name":"Movie \(i)","Id":"m\(i)","DateCreated":"2019-11-04T03:08:41.0000000Z","CommunityRating":5.7,"ProductionYear":1976,
               "Type":"Movie","ImageTags":\(i == 2 ? "{}" : #"{"Primary":"a1"}"#)}
            """
        }.joined(separator: ",") + "]}"
    }
    let shows = #"{"TotalRecordCount":1,"Items":[{"Name":"Pioneer One","Id":"s1","ProductionYear":2010,"ImageTags":{"Primary":"b2"}}]}"#
    let show = #"{"Name":"Pioneer One","Id":"s1","Overview":"Plot","Genres":["Drama","Sci-Fi"],"BackdropImageTags":["bd"],"ImageTags":{}}"#
    let episodes = """
    {"TotalRecordCount":2,"Items":[
        {"Id":"e1","Name":"Earthfall","ParentIndexNumber":1,"IndexNumber":1,"RunTimeTicks":18963580000,"Overview":"Space","ImageTags":{"Primary":"x"},"LocationType":"FileSystem"},
        {"Id":"e2","Name":"Missing","ParentIndexNumber":1,"IndexNumber":2,"LocationType":"Virtual"}]}
    """
    let movie = """
    {"Name":"Movie 0","Id":"m0","Overview":"Bubble","Genres":["Drama"],"RunTimeTicks":55842000000,"Height":480,
        "People":[{"Name":"Randal Kleiser","Type":"Director"},{"Name":"John Travolta","Type":"Actor"}],"BackdropImageTags":[],"ImageTags":{}}
    """
    // As the demo answered: an in-progress movie and episode, and a played one with no position.
    let resume = """
    {"Items":[
        {"Id":"m0","Type":"Movie","RunTimeTicks":55842000000,"UserData":{"PlaybackPositionTicks":3000000000,"LastPlayedDate":"2026-11-22T21:00:00.0000000Z"}},
        {"Id":"e1","Type":"Episode","SeriesId":"s1","RunTimeTicks":18963580000,"UserData":{"PlaybackPositionTicks":600000000,"LastPlayedDate":"2026-11-21T20:00:00Z"}},
        {"Id":"m1","Type":"Movie","UserData":{"PlaybackPositionTicks":0}}]}
    """

    func source(skip: Set<String> = ["xx"]) -> JellyfinSource {
        JellyfinSource(baseUrl: base, token: "tok", userId: "uid", header: auth, skip: skip, http: MediaServerStub.http())
    }

    override func setUp() {
        MediaServerStub.reset { [self] r in
            if r.headers["Authorization"] != "\(auth), Token=\"tok\"" { return (401, "") }
            if r.method != "GET" { writes.add("\(r.method) \(r.url.path) \(r.body)".trimmingCharacters(in: .whitespaces)); return (204, "") }
            switch r.url.path {
            case "/jf/Users/uid/Views": return (200, views)
            case "/jf/Users/uid/Items/Resume": return (200, resume)
            case "/jf/Users/uid/Items":
                switch r.url.query("ParentId") {
                case "mv"?:
                    XCTAssertEqual(r.url.query("IncludeItemTypes"), "Movie")
                    let s = r.url.query("StartIndex") ?? "0"; pages.add(s); return (200, moviePage(Int(s)!))
                case "tv"?: return (200, shows)
                default: return (404, "")
                }
            case "/jf/Users/uid/Items/s1": return (200, show)
            case "/jf/Users/uid/Items/m0": return (200, movie)
            case "/jf/Shows/s1/Episodes": return (200, episodes)
            default: return (404, "")
            }
        }
    }

    func testMoviesAndShowLibrariesBecomeCategoriesAndSkippedOnesAreNeverFetched() async throws {
        let s = source()
        let vod = try await s.vodCategories()
        XCTAssertEqual(vod.map { [$0.remoteId, $0.name] }, [["mv", "Movies"]])
        let ser = try await s.seriesCategories()
        XCTAssertEqual(ser.map(\.remoteId), ["tv"]); XCTAssertEqual(ser.map(\.kind), [.series])
        let live = try await s.liveChannels()
        XCTAssertTrue(live.isEmpty)
    }

    func testMoviesArePagedAndKeepTheTokenOutOfSavedLinks() async throws {
        let movies = try await source().movies()
        XCTAssertEqual(movies.map(\.remoteId), ["m0", "m1", "m2"])
        XCTAssertEqual(pages.all, ["0", "2"]) // the server sent 2 per page
        let m = movies[0]
        XCTAssertEqual(m.categoryRemoteId, "mv"); XCTAssertEqual(m.added, 1572836921000); XCTAssertEqual(m.rating, 5.7); XCTAssertEqual(m.year, 1976)
        XCTAssertFalse(m.streamUrl!.contains("tok"))
        XCTAssertEqual(withLogin(m.streamUrl!, Login(username: "uid", password: "tok")), "\(base)Videos/m0/stream?static=true&api_key=tok")
        XCTAssertEqual(m.poster, "\(base)Items/m0/Images/Primary?maxWidth=600")
        XCTAssertNil(movies[2].poster) // no Primary image
    }

    func testSeriesDetailListsPlayableEpisodes() async throws {
        let d = try await source().seriesDetail(id: "s1")
        XCTAssertEqual(d.plot, "Plot"); XCTAssertEqual(d.genre, "Drama, Sci-Fi"); XCTAssertEqual(d.backdrop, "\(base)Items/s1/Images/Backdrop?maxWidth=1280")
        XCTAssertEqual(d.episodes.count, 1) // the missing (Virtual) one is left out
        let e = d.episodes[0]
        XCTAssertEqual(e.season, 1); XCTAssertEqual(e.number, 1); XCTAssertEqual(e.durationSecs, 1896); XCTAssertEqual(e.plot, "Space")
        XCTAssertTrue(withLogin(e.streamUrl, Login(username: "uid", password: "tok")).hasSuffix("/Videos/e1/stream?static=true&api_key=tok"))
    }

    func testMovieDetailHasPeopleAndRuntime() async throws {
        let d = try await source().movieDetail(id: "m0")
        XCTAssertEqual(d.director, "Randal Kleiser"); XCTAssertEqual(d.cast, "John Travolta")
        XCTAssertEqual(d.durationSecs, 5584); XCTAssertEqual(d.height, 480); XCTAssertNil(d.backdrop)
    }

    func testContinueWatchingBothWays() async throws {
        let s = source()
        let points = try await s.resumePoints()
        XCTAssertEqual(points, [ResumePoint(kind: .movie, remoteId: "m0", episode: "", positionMs: 300_000, durationMs: 5_584_200, at: ms("2026-11-22T21:00:00Z")),
                                ResumePoint(kind: .series, remoteId: "s1", episode: "e1", positionMs: 60_000, durationMs: 1_896_358, at: ms("2026-11-21T20:00:00Z"))])
        func r(_ pos: Int64, _ watched: Bool) -> ProgressReport {
            ProgressReport(kind: .series, remoteId: "s1", episode: "e1", positionMs: pos, durationMs: 1_896_358, watched: watched, title: "Pioneer One", poster: nil)
        }
        try await s.reportProgress(r(60_000, false)); try await s.reportProgress(r(0, true)); try await s.reportProgress(r(0, false))
        XCTAssertEqual(writes.all, [#"POST /jf/Sessions/Playing/Stopped {"ItemId":"e1","PositionTicks":600000000}"#,
                                    "POST /jf/Users/uid/PlayedItems/e1", "DELETE /jf/Users/uid/PlayedItems/e1"])
    }

    func testTypedAddressesAreTidied() {
        XCTAssertEqual(jellyfinBase("192.168.1.10:8096"), "http://192.168.1.10:8096")
        XCTAssertEqual(jellyfinBase(" https://demo.jellyfin.org/stable/web/#/home.html "), "https://demo.jellyfin.org/stable")
        XCTAssertEqual(jellyfinBase("http://nas:8096/jf/"), "http://nas:8096/jf")
    }

    // --- beyond the Android tests ---

    func testChangedOnlyFetchFiltersByDateAndCountsTheLibrary() async throws {
        let p = try await source().moviesIn(category: "mv", since: ms("2026-11-20T00:00:00Z") + 250) { _, _ in }!
        XCTAssertTrue(p.changesOnly); XCTAssertEqual(p.total, 3)
        let urls = MediaServerStub.seen.map(\.url).filter { $0.path == "/jf/Users/uid/Items" }
        XCTAssertEqual(urls.first?.query("MinDateLastSaved"), "2026-11-20T00:00:00.250Z")
        XCTAssertTrue(urls.contains { $0.query("Limit") == "0" && $0.query("MinDateLastSaved") == nil })
        XCTAssertEqual(mediaServerISO(ms("2026-11-20T00:00:00Z")), "2026-11-20T00:00:00Z")
    }

    func testDates() {
        XCTAssertEqual(mediaServerMillis("2019-11-04T03:08:41.1239999Z"), 1572836921123)
        XCTAssertEqual(mediaServerMillis("2019-11-04T04:08:41+01:00"), 1572836921000)
        XCTAssertNil(mediaServerMillis("yesterday"))
    }

    func testAuthHeaderDropsQuotesFromTheDeviceName() {
        XCTAssertEqual(jellyfinAuthHeader(device: "Cody's \"TV\"", deviceId: "dev", version: "1"),
                       #"MediaBrowser Client="IMD TV", Device="Cody's TV", DeviceId="dev", Version="1""#)
    }

    // --- sign-in ---

    func testQuickConnectSignInThenLibraries() async throws {
        let polls = MSLog()
        MediaServerStub.reset { [self] r in
            let tokenOK = r.headers["Authorization"] == "\(auth), Token=\"tok\""
            if !tokenOK { XCTAssertEqual(r.headers["Authorization"], auth) }
            switch (r.method, r.url.path) {
            case ("GET", "/System/Info/Public"): return (200, #"{"ServerName":"Den","Version":"10.10"}"#)
            case ("GET", "/QuickConnect/Enabled"): return (200, "true")
            case ("POST", "/QuickConnect/Initiate"):
                return polls.all.isEmpty ? (200, #"{"Code":"111111","Secret":"s1"}"#) : (200, #"{"Code":"222222","Secret":"s2"}"#)
            case ("GET", "/QuickConnect/Connect"):
                let secret = r.url.query("secret")!; polls.add(secret)
                if secret == "s1" { return (404, "") } // expired
                return (200, "{\"Authenticated\":\(polls.all.count >= 3)}")
            case ("POST", "/Users/AuthenticateWithQuickConnect"):
                XCTAssertEqual(r.body, #"{"Secret":"s2"}"#)
                return (200, #"{"AccessToken":"tok","User":{"Id":"uid"}}"#)
            case ("GET", "/Users/uid/Views"): return tokenOK ? (200, views) : (401, "")
            default: return (404, "")
            }
        }
        let a = JellyfinAuth(header: auth, http: MediaServerStub.http())
        let (b, name) = try await a.resolve(jellyfinBase("jf.test:8096"))
        XCTAssertEqual(b, "http://jf.test:8096"); XCTAssertEqual(name, "Den")
        let enabled = await a.quickConnectEnabled(b)
        XCTAssertTrue(enabled)
        let codes = MSLog()
        let c = try await a.quickConnect(b, pollEvery: .milliseconds(1)) { codes.add($0.code) }
        XCTAssertEqual(c, JellyfinCredentials(token: "tok", userId: "uid"))
        XCTAssertEqual(codes.all, ["111111", "222222"]); XCTAssertEqual(polls.all, ["s1", "s2", "s2"])
        let acct = try await MediaServerAccount.jellyfin(base: b, name: name, credentials: c, auth: a)
        XCTAssertEqual(acct.type, .jellyfin)
        XCTAssertEqual(acct.libraries.map(\.id), ["mv", "xx", "tv"]); XCTAssertEqual(acct.defaultSkip, ["xx"])
        let (p, secret) = acct.provider()
        XCTAssertEqual(secret.login, Login(username: "uid", password: "tok"))
        XCTAssertTrue(try makeMediaServerSource(p, secret, skipLibraries: [], device: MediaServerDevice(clientId: "dev", version: "1")) is JellyfinSource)
    }

    func testPasswordSignInAndAWrongPassword() async throws {
        MediaServerStub.reset { r in
            guard r.method == "POST", r.url.path == "/Users/AuthenticateByName" else { return (404, "") }
            let body = try! JSONSerialization.jsonObject(with: Data(r.body.utf8)) as! [String: String]
            return body == ["Username": "cody", "Pw": "pw"] ? (200, #"{"AccessToken":"tok","User":{"Id":"uid","Name":"cody"}}"#) : (401, "")
        }
        let a = JellyfinAuth(header: auth, http: MediaServerStub.http())
        let c = try await a.withPassword("http://jf.test", user: "cody", password: "pw")
        XCTAssertEqual(c, JellyfinCredentials(token: "tok", userId: "uid"))
        do { _ = try await a.withPassword("http://jf.test", user: "cody", password: "nope"); XCTFail() } catch let e as MediaServerError {
            XCTAssertTrue(e.isWrongLogin); XCTAssertEqual(e.errorDescription, "Wrong username or password")
        }
    }

    func testQuickConnectOffMeansPassword() async {
        MediaServerStub.reset { _ in (200, "false") }
        let off = await JellyfinAuth(header: auth, http: MediaServerStub.http()).quickConnectEnabled("http://jf.test")
        XCTAssertFalse(off)
        MediaServerStub.reset { _ in (404, "") } // old servers without the endpoint
        let missing = await JellyfinAuth(header: auth, http: MediaServerStub.http()).quickConnectEnabled("http://jf.test")
        XCTAssertFalse(missing)
    }
}

/// Port of EmbySourceTest.kt: Jellyfin's client with Emby's headers and /emby paths.
final class EmbySourceTests: XCTestCase {
    let auth = #"MediaBrowser Client="IMD TV", Device="TV", DeviceId="dev", Version="1""#

    func testAddressGetsOneEmbyPrefix() {
        XCTAssertEqual(embyBase("nas:8096"), "http://nas:8096/emby")
        XCTAssertEqual(embyBase("http://nas:8096/emby/"), "http://nas:8096/emby")
        XCTAssertEqual(embyBase("https://e.example/web/index.html#!/home"), "https://e.example/emby")
    }

    func testCallsCarryEmbyHeadersNotAuthorization() async throws {
        MediaServerStub.reset { _ in (200, #"{"Items":[{"Id":"mv","Name":"Films","CollectionType":"movies"}]}"#) }
        let s = JellyfinSource(baseUrl: "http://emby.test/emby", token: "tok", userId: "uid", header: auth, skip: [], emby: true, http: MediaServerStub.http())
        let cats = try await s.vodCategories()
        XCTAssertEqual(cats.map(\.remoteId), ["mv"])
        let r = MediaServerStub.seen[0]
        XCTAssertEqual(r.url.path, "/emby/Users/uid/Views")
        XCTAssertEqual(r.headers["X-Emby-Authorization"], auth)
        XCTAssertEqual(r.headers["X-Emby-Token"], "tok")
        XCTAssertNil(r.headers["Authorization"])
    }

    func testNoQuickConnectAndAFailureNamesEmby() async {
        MediaServerStub.reset { _ in (200, "true") }
        let enabled = await JellyfinAuth(header: auth, emby: true, http: MediaServerStub.http()).quickConnectEnabled("http://emby.test/emby")
        XCTAssertFalse(enabled)
        XCTAssertEqual(MediaServerStub.seen.count, 0)
        XCTAssertEqual(MediaServerError(.emby, code: 500).errorDescription, "Emby request failed: HTTP 500")
        XCTAssertEqual(MediaServerError(.jellyfin, code: 500).errorDescription, "Jellyfin request failed: HTTP 500")
    }

    func testIntroFromSegmentsOnJellyfinAndChaptersOnEmby() async throws { // #71
        MediaServerStub.reset { r in
            switch r.url.path {
            case "/jf/MediaSegments/e1":
                XCTAssertEqual(r.url.query("includeSegmentTypes"), "Intro")
                return (200, #"{"Items":[{"Type":"Intro","StartTicks":0,"EndTicks":0},{"Type":"Intro","StartTicks":600000000,"EndTicks":1500000000}]}"#)
            case "/jf/MediaSegments/e2": return (200, #"{"Items":[]}"#)
            case "/emby/Users/uid/Items/e1":
                XCTAssertEqual(r.url.query("Fields"), "Chapters")
                return (200, #"{"Id":"e1","Chapters":[{"StartPositionTicks":0},{"StartPositionTicks":300000000,"MarkerType":"IntroStart"},{"StartPositionTicks":900000000,"MarkerType":"IntroEnd"}]}"#)
            case "/emby/Users/uid/Items/e2": return (200, #"{"Id":"e2","Chapters":[{"StartPositionTicks":300000000,"MarkerType":"IntroStart"}]}"#)
            default: return (404, "")
            }
        }
        let jf = JellyfinSource(baseUrl: "http://jf.test/jf", token: "tok", userId: "uid", header: auth, skip: [], http: MediaServerStub.http())
        var r = try await jf.intro(id: "e1"); XCTAssertEqual(r, 60_000...150_000)
        r = try await jf.intro(id: "e2"); XCTAssertNil(r)
        let emby = JellyfinSource(baseUrl: "http://emby.test/emby", token: "tok", userId: "uid", header: auth, skip: [], emby: true, http: MediaServerStub.http())
        r = try await emby.intro(id: "e1"); XCTAssertEqual(r, 30_000...90_000)
        r = try await emby.intro(id: "e2"); XCTAssertNil(r, "no IntroEnd")
    }

    func testProviderForEmbyIsAnEmbySource() async throws {
        MediaServerStub.reset { _ in (200, #"{"Items":[]}"#) }
        let p = Provider(name: "Emby", type: .emby, server: "http://emby.test/emby")
        let src = try makeMediaServerSource(p, ProviderSecret(login: Login(username: "uid", password: "tok")), skipLibraries: [],
                                            device: MediaServerDevice(clientId: "dev", version: "1"), session: MediaServerStub.http().session)
        _ = try await src.vodCategories()
        XCTAssertEqual(MediaServerStub.seen.first?.headers["X-Emby-Token"], "tok")
        XCTAssertThrowsError(try makeMediaServerSource(Provider(name: "x", type: .emby, server: ""), ProviderSecret(), skipLibraries: [],
                                                      device: MediaServerDevice(clientId: "dev", version: "1")))
    }
}
