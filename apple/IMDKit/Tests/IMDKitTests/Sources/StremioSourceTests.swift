import XCTest
@testable import IMDKit

/// Port of StremioSourceTest.kt, plus the House TV add-on-list mode and 429 retry.
final class StremioSourceTests: XCTestCase {
    static let host = "http://stremio.test"

    // Shapes as api.strem.io and Cinemeta returned them (2026-11-22), trimmed. Cinemeta pages by 50.
    static func manifest(_ id: String, _ extra: String) -> String {
        #"{"id":"\#(id)","name":"\#(id.uppercased())","types":["movie","series"],"idPrefixes":["tt"],\#(extra)}"#
    }
    static let cinemeta = manifest("cinemeta", #"""
        "resources":["catalog","meta"],"catalogs":[
        {"type":"movie","id":"top","name":"Popular","extra":[{"name":"genre"},{"name":"skip"}]},
        {"type":"movie","id":"year","name":"New","extra":[{"name":"genre","isRequired":true}]},
        {"type":"series","id":"top","name":"Popular","extra":[]},
        {"type":"series","id":"last-videos","extraRequired":["lastVideosIds"]}]
        """#)
    static let torrents = manifest("torrents", #""resources":[{"name":"stream","types":["movie"],"idPrefixes":["tt"]}],"catalogs":[]"#)
    static let direct = manifest("direct", #""resources":["stream"],"catalogs":[]"#)
    static let addons = #"""
        {"result":{"addons":[
        {"transportUrl":"\#(host)/cm/manifest.json","manifest":\#(cinemeta)},
        {"transportUrl":"\#(host)/tor/manifest.json","manifest":\#(torrents)},
        {"transportUrl":"\#(host)/dir/manifest.json","manifest":\#(direct)}]}}
        """#
    static func metas(_ from: Int, _ n: Int) -> String {
        #"{"metas":["# + (from..<from + n).map { #"{"id":"tt\#($0)","type":"movie","name":"Film \#($0)","releaseInfo":"2024","imdbRating":"7.5","poster":"https://p/\#($0)"}"# }
            .joined(separator: ",") + "]}"
    }

    final class Server: @unchecked Sendable {
        let lock = NSLock()
        var paths: [String] = []
        var puts: [String] = []
        var limited = 0 // answer this many requests for catalog pages with 429 first

        static func body(_ r: URLRequest) -> String {
            if let d = r.httpBody { return String(decoding: d, as: UTF8.self) }
            guard let s = r.httpBodyStream else { return "" }
            s.open(); defer { s.close() }
            var out = Data(), buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; out.append(buf, count: n) }
            return String(decoding: out, as: UTF8.self)
        }

        func answer(_ r: URLRequest) -> (Int, Data) {
            lock.lock(); defer { lock.unlock() }
            let (c, b) = dispatch(r)
            return (c, Data(b.utf8))
        }

        private func dispatch(_ r: URLRequest) -> (Int, String) {
            let p = r.url!.path
            paths.append(p)
            let body = Self.body(r)
            if p.contains("/catalog/"), limited > 0 { limited -= 1; return (429, "") }
            switch p {
            case "/api/login":
                return (200, body.contains(#""password":"good""#) ? #"{"result":{"authKey":"KEY"}}"# : #"{"error":{"code":3,"message":"Wrong passphrase","wrongPass":true}}"#)
            case "/api/addonCollectionGet": return (200, StremioSourceTests.addons)
            case "/api/datastorePut": puts.append(body); return (200, #"{"result":{"success":true}}"#)
            case "/api/datastoreGet" where body.contains(#""all":false"#):
                if body.contains("tt1") {
                    return (200, #"{"result":[{"_id":"tt1","type":"movie","name":"Film","removed":false,"temp":false,"_mtime":"x","myField":7,"state":{"timeOffset":600000,"duration":5400000,"timesWatched":2,"flaggedWatched":0,"timeWatched":5,"overallTimeWatched":9,"noNotif":false}}]}"#)
                }
                return (200, #"{"result":[]}"#)
            // Library items as stremio-core stores them: in progress, finished (offset 0), removed, removed but temp.
            case "/api/datastoreGet": return (200, #"""
                {"result":[
                {"_id":"tt1","type":"movie","name":"Film","removed":false,"temp":false,"state":{"timeOffset":600000,"duration":5400000,"lastWatched":"2026-11-20T21:00:00.000Z"}},
                {"_id":"tt2","type":"movie","removed":false,"temp":false,"state":{"timeOffset":0,"duration":5400000}},
                {"_id":"tt3","type":"movie","removed":true,"temp":false,"state":{"timeOffset":5000,"duration":5400000}},
                {"_id":"tt9","type":"series","removed":true,"temp":true,"state":{"timeOffset":1200000,"duration":3400000,"video_id":"tt9:1:2","lastWatched":"2026-11-21T20:00:00.000Z"}}]}
                """#)
            case "/cm/manifest.json": return (200, StremioSourceTests.cinemeta)
            case "/dir/manifest.json": return (200, StremioSourceTests.direct)
            case "/cm/catalog/movie/top.json": return (200, StremioSourceTests.metas(0, 50))
            case "/cm/catalog/movie/top/skip=50.json": return (200, StremioSourceTests.metas(50, 3)) // short: the last page
            case "/cm/catalog/series/top.json": return (200, #"{"metas":[{"id":"tt9","type":"series","name":"Show","releaseInfo":"2011–2019"}]}"#)
            case "/cm/meta/series/tt9.json": return (200, #"""
                {"meta":{"id":"tt9","name":"Show","runtime":"57 min","genres":["Drama"],"background":"https://b","videos":[
                {"id":"tt9:1:2","name":"Two","season":1,"episode":2},{"id":"tt9:0:1","name":"Preview","season":0,"episode":1},{"id":"tt9:1:1","name":"One","season":1,"episode":1}]}}
                """#)
            case "/cm/meta/movie/tt1.json": return (200, #"{"meta":{"id":"tt1","name":"Film","runtime":"120 min","genres":["Drama","War"],"director":["A"],"cast":["X","Y"],"description":"Plot"}}"#)
            case "/tor/stream/movie/tt1.json": return (200, #"{"streams":[{"name":"1080p","infoHash":"abc","fileIdx":0}]}"#)
            case "/dir/stream/movie/tt1.json":
                return (200, #"{"streams":[{"ytId":"x"},{"name":"HD","url":"https://cdn/film.mp4"},{"name":"Dir\n4K","title":"Film.2160p\n20 GB","url":"https://cdn/film-4k.mp4"}]}"#)
            case "/dir/stream/series/tt9:1:1.json": return (200, #"{"streams":[{"infoHash":"def"}]}"#)
            default: return (404, "")
            }
        }
    }

    var server = Server()

    override func setUp() {
        server = Server()
        let s = server
        StubProtocol.handler = { s.answer($0) }
    }
    override func tearDown() { StubProtocol.handler = nil }

    private func auth() -> StremioAuth { StremioAuth(session: StubProtocol.session(), api: Self.host, link: Self.host + "/link") }
    private func object(_ s: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

    func testProgressKeepsTheLibraryItemAndAddsATempOneWhenNew() async throws {
        let t = ms("2026-11-22T22:00:00Z")
        try await auth().saveProgress("KEY", ProgressReport(kind: .movie, remoteId: "tt1", episode: "", positionMs: 900_000, durationMs: 5_400_000, watched: false, title: "Film", poster: nil), now: t)
        try await auth().saveProgress("KEY", ProgressReport(kind: .series, remoteId: "tt9", episode: "tt9:1:2", positionMs: 0, durationMs: 3_400_000, watched: true, title: "Show", poster: "https://p"), now: t)
        let changes = server.puts.map { object($0)["changes"]!.array![0] }
        XCTAssertEqual(2, changes.count)
        let kept = changes[0], made = changes[1]
        XCTAssertEqual(.number(7), kept["myField"]); XCTAssertEqual(.bool(false), kept["temp"]) // existing item: only state and _mtime change
        let ks = kept["state"]!
        XCTAssertEqual(900000, ks["timeOffset"]?.int); XCTAssertEqual(2, ks["timesWatched"]?.int); XCTAssertEqual(5, ks["timeWatched"]?.int)
        XCTAssertEqual(.string("2026-11-22T22:00:00Z"), kept["_mtime"])
        XCTAssertEqual(.bool(true), made["temp"]); XCTAssertEqual(.bool(true), made["removed"]); XCTAssertEqual(.string("series"), made["type"])
        let mst = made["state"]!
        XCTAssertEqual(0, mst["timeOffset"]?.int); XCTAssertEqual(1, mst["flaggedWatched"]?.int); XCTAssertEqual(.string("tt9:1:2"), mst["video_id"])
        XCTAssertNotNil(made["behaviorHints"]?["hasScheduledVideos"])
    }

    func testContinueWatchingFollowsStremiosRule() async throws {
        let r = try await auth().continueWatching("KEY")
        XCTAssertEqual([ResumePoint(kind: .movie, remoteId: "tt1", episode: "", positionMs: 600_000, durationMs: 5_400_000, at: ms("2026-11-20T21:00:00Z")),
                        ResumePoint(kind: .series, remoteId: "tt9", episode: "tt9:1:2", positionMs: 1_200_000, durationMs: 3_400_000, at: ms("2026-11-21T20:00:00Z"))], r)
    }

    func testSignInAndCatalogs() async throws {
        let a = auth()
        let key = try await a.withPassword(email: "me@x", password: "good")
        XCTAssertEqual("KEY", key)
        do { _ = try await a.withPassword(email: "me@x", password: "bad"); XCTFail() } catch {
            XCTAssertEqual(3, (error as? StremioError)?.code)
        }
        // A catalog needing a genre or ids can't be listed; the others can.
        let cats = a.catalogs(try await a.addons("KEY"))
        XCTAssertEqual(["cinemeta/movie/top", "cinemeta/series/top"], cats.map(\.key))
        XCTAssertEqual([.movie, .series], cats.map(\.kind))
        XCTAssertEqual("Popular · CINEMETA", cats[0].name)
    }

    func testSyncDetailAndStreams() async throws {
        let src = StremioSource(authKey: "KEY", skip: [], auth: auth())
        let movies = try await src.movies()
        XCTAssertEqual(53, movies.count)
        XCTAssertEqual("Film 0", movies[0].name); XCTAssertEqual(2024, movies[0].year); XCTAssertEqual(7.5, movies[0].rating)
        XCTAssertEqual("\(STREMIO_PLAY)movie/tt0", movies[0].streamUrl)
        XCTAssertEqual("cinemeta/movie/top", movies[0].categoryRemoteId)
        let series = try await src.series()
        XCTAssertEqual(["Show"], series.map(\.name)); XCTAssertEqual(2011, series[0].year)
        // Specials (season 0) left out, the rest in order.
        let detail = try await src.seriesDetail(id: "tt9")
        XCTAssertEqual(["One", "Two"], detail.episodes.map(\.title))
        XCTAssertEqual("Drama", detail.genre); XCTAssertEqual("https://b", detail.backdrop)
        // The torrent add-on comes first but only the direct link plays; a torrent-only title has nothing.
        let s1 = try await src.stream("\(STREMIO_PLAY)movie/tt1")
        XCTAssertEqual("https://cdn/film.mp4", s1)
        let none = try await src.stream("\(STREMIO_PLAY)series/tt9:1:1")
        XCTAssertNil(none)
        // Choose source: every direct link, in add-on order, labelled by the add-on's name and title lines.
        let all = try await src.streams("\(STREMIO_PLAY)movie/tt1")
        XCTAssertEqual(["HD", "Dir 4K · Film.2160p 20 GB"], all.map(\.label))
        XCTAssertEqual(["https://cdn/film.mp4", "https://cdn/film-4k.mp4"], all.map(\.url))
        let empty = try await src.streams("\(STREMIO_PLAY)series/tt9:1:1")
        XCTAssertTrue(empty.isEmpty)
        // Unticked catalogs aren't fetched.
        server.paths.removeAll()
        let skipped = try await StremioSource(authKey: "KEY", skip: ["cinemeta/movie/top"], auth: auth()).movies()
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertFalse(server.paths.contains { $0.contains("catalog") })
    }

    func testMovieDetailAndLibraryPage() async throws {
        let src = StremioSource(authKey: "KEY", auth: auth())
        let d = try await src.movieDetail(id: "tt1")
        XCTAssertEqual("Film", d.movie.name); XCTAssertEqual(7200, d.durationSecs); XCTAssertEqual("Drama, War", d.genre)
        XCTAssertEqual("A", d.director); XCTAssertEqual("X, Y", d.cast); XCTAssertEqual("Plot", d.plot)
        let page = try await src.moviesIn(category: "cinemeta/movie/top", since: nil) { _, _ in }
        XCTAssertEqual(53, page?.items.count); XCTAssertEqual(53, page?.total); XCTAssertEqual(false, page?.changesOnly)
        let vc = try await src.vodCategories()
        XCTAssertEqual(["cinemeta/movie/top"], vc.map(\.remoteId))
        let live = try await src.liveChannels()
        XCTAssertTrue(live.isEmpty)
    }

    // House TV: a pasted add-on manifest link instead of an account (04e9219), and 429 retries for catalog pages (76de9cc).
    func testAddonListWithoutAccountAndRateLimitRetry() async throws {
        XCTAssertTrue(isStremioAddonList("  https://aio.example/abc/manifest.json"))
        XCTAssertFalse(isStremioAddonList("KEY"))
        XCTAssertEqual(["https://a/manifest.json", "http://b"], stremioAddonUrls("https://a/manifest.json\n  http://b junk"))
        server.limited = 2
        let list = "\(Self.host)/cm/manifest.json \(Self.host)/dir/"
        let src = StremioSource(authKey: list, auth: auth(), retryDelayMs: 1)
        let movies = try await src.movies()
        XCTAssertEqual(53, movies.count) // two 429s retried, nothing lost
        XCTAssertFalse(server.paths.contains { $0.hasPrefix("/api/") }) // no account calls
        XCTAssertTrue(server.paths.contains("/dir/manifest.json"))
        let s1 = try await src.stream("\(STREMIO_PLAY)movie/tt1")
        XCTAssertEqual("https://cdn/film.mp4", s1)
        let resume = try await src.resumePoints()
        XCTAssertTrue(resume.isEmpty)
        try await src.reportProgress(ProgressReport(kind: .movie, remoteId: "tt1", episode: "", positionMs: 1, durationMs: 2, watched: false, title: "F", poster: nil))
        XCTAssertTrue(server.puts.isEmpty)
    }

    // #42: Android 1.1.0's "addons:" key (newline-joined manifest links); one that doesn't answer is left out.
    func testAddonsByUrlInAndroidsForm() async throws {
        let urls = ["/cm/manifest.json", "/dir/manifest.json", "/gone/manifest.json"].map { Self.host + $0 }
        let key = stremioAddonsKey(urls)
        XCTAssertEqual(key, "addons:" + urls.joined(separator: "\n"))
        XCTAssertTrue(isStremioAddonList(key))
        XCTAssertEqual(urls, stremioAddonUrls(key))
        let got = try await auth().addons(key)
        XCTAssertEqual(["cinemeta", "direct"], got.map(\.id))
        let src = StremioSource(authKey: key, auth: auth(), retryDelayMs: 1)
        let movies = try await src.movies()
        XCTAssertEqual(53, movies.count)
        let resume = try await src.resumePoints()
        XCTAssertTrue(resume.isEmpty)
        try await src.reportProgress(ProgressReport(kind: .movie, remoteId: "tt1", episode: "", positionMs: 900_000, durationMs: 5_400_000, watched: false, title: "Film", poster: nil))
        XCTAssertTrue(server.puts.isEmpty && !server.paths.contains { $0.hasPrefix("/api/") })
        do { _ = try await auth().addons(stremioAddonsKey([urls[2]])); XCTFail() } catch {}
        // Another add-on joins the key; a legacy raw list becomes Android's form.
        XCTAssertEqual(stremioAddonsKey(key, adding: "https://x/manifest.json"), key + "\nhttps://x/manifest.json")
        XCTAssertEqual(stremioAddonsKey(key, adding: urls[0]), key)
        XCTAssertEqual(stremioAddonsKey("https://a/manifest.json", adding: "https://b/manifest.json"), "addons:https://a/manifest.json\nhttps://b/manifest.json")
    }

    func testAddonAddressesAsPeopleTypeThem() { // StremioSourceTest.kt addOnAddressesAsPeopleTypeThem (#42)
        XCTAssertEqual("https://a.b/manifest.json", stremioAddonManifest("a.b"))
        XCTAssertEqual("https://a.b/k=1/manifest.json", stremioAddonManifest("stremio://a.b/k=1/manifest.json"))
        XCTAssertEqual("http://10.0.0.2:7000/manifest.json", stremioAddonManifest(" http://10.0.0.2:7000/ "))
        XCTAssertEqual("https://a.b/c/manifest.json", stremioAddonManifest("https://a.b/c/configure"))
        XCTAssertNil(stremioAddonManifest("not an address"))
    }

    func testBadAddonLinkIsAnError() async {
        do { _ = try await auth().addonsAt("\(Self.host)/missing"); XCTFail() } catch {
            XCTAssertEqual(404, (error as? StremioError)?.code)
        }
    }

    /// AIOStreams rate-limits with a 200 and a fake meta (seen 2026-11-28); it must count as a 429, not a title.
    func testAioStreamsInBandRateLimitIsAnError() throws {
        let err = #"{"metas":[{"id":"aiostreamserror.%7B%22errorDescription%22%3A%22Rate%20Limit%20Exceeded%22%7D","type":"series","name":"[❌] Rate Limit Exceeded"}]}"#
        let ok = #"{"metas":[{"id":"tt0903747","type":"series","name":"Breaking Bad"}]}"#
        XCTAssertTrue(StremioSource.isAddonError(try JSONDecoder().decode(JSONValue.self, from: Data(err.utf8))))
        XCTAssertFalse(StremioSource.isAddonError(try JSONDecoder().decode(JSONValue.self, from: Data(ok.utf8))))
    }
}
