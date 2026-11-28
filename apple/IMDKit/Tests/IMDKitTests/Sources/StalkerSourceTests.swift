import XCTest
@testable import IMDKit

/// Port of StalkerSourceTest.kt: a fake Ministra portal at /stalker_portal/server/load.php;
/// /portal.php is missing and /server/load.php is a web page.
final class StalkerSourceTests: XCTestCase {
    final class Portal: @unchecked Sendable {
        let lock = NSLock()
        var tokens = 0
        var expireOnce = false
        var profile = #"{"js":{"id":"77","name":"box","status":0}}"#
        var allChannels = #"""
        {"js":{"data":[
            {"id":"1","name":"BBC One","number":"101","cmd":"ffmpeg http://localhost/ch/1_","logo":"/stalker_portal/misc/logos/1.png","tv_genre_id":"10","xmltv_id":"bbc1.uk"},
            {"id":"2","name":"No cmd"}]}}
        """#
        var requests: [URLRequest] = []

        func answer(_ r: URLRequest) -> (Int, Data) {
            lock.lock(); defer { lock.unlock() }
            requests.append(r)
            let (code, body) = dispatch(r)
            return (code, Data(body.utf8))
        }

        private func dispatch(_ r: URLRequest) -> (Int, String) {
            let c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!
            func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
            switch c.path {
            case "/portal.php": return (404, "")
            case "/server/load.php": return (200, "<html>not here</html>")
            case "/stalker_portal/server/load.php": break
            default: return (404, "")
            }
            let action = q("action") ?? ""
            if action == "handshake" { tokens += 1; return (200, #"{"js":{"token":"T\#(tokens)"}}"#) }
            if r.value(forHTTPHeaderField: "Authorization") != "Bearer T\(tokens)" { return (401, "") }
            if expireOnce && action != "get_profile" { expireOnce = false; return (200, "Authorization failed.") }
            switch "\(q("type") ?? "")/\(action)" {
            case "stb/get_profile": return (200, profile)
            case "itv/get_genres": return (200, #"{"js":[{"id":"*","title":"All"},{"id":"10","title":"UK News"}]}"#)
            case "itv/get_all_channels": return (200, allChannels)
            case "itv/get_ordered_list": return (200, #"{"js":{"total_items":1,"max_page_items":14,"data":[{"id":"9","name":"Paged","cmd":"ffrt http://localhost/ch/9_"}]}}"#)
            case "vod/get_categories": return (200, #"{"js":[{"id":"*","title":"All"},{"id":"5","title":"Films"}]}"#)
            case "vod/get_ordered_list":
                if q("movie_id") == "300" {
                    return (200, #"{"js":{"total_items":2,"max_page_items":14,"data":[{"id":"300:1","name":"Season 1","cmd":"eyJ0eX...zIn0=","series":[1,2,3]},{"id":"300:2","name":"Season 2","cmd":"eyJzIjoyfQ==","series":[1]}]}}"#)
                }
                switch q("p") {
                case "1": return (200, #"{"js":{"total_items":3,"max_page_items":2,"data":[{"id":"100","name":"Film A","cmd":"/media/100.mpg","year":"2019-01-01","rating_imdb":"7.1","screenshot_uri":"http://img/a.jpg"},{"id":"300","name":"Old Show","is_series":"1","cmd":"x"}]}}"#)
                case "2": return (200, #"{"js":{"total_items":3,"max_page_items":2,"data":[{"id":"101","name":"Film B","cmd":"/media/101.mpg"}]}}"#)
                default: return (200, #"{"js":{"data":[]}}"#)
                }
            case "vod/create_link":
                let cmd = q("cmd")!
                if cmd == "broken" || cmd.hasPrefix("http://direct") { return (200, #"{"js":{"cmd":""}}"#) }
                let last = cmd.split(separator: "/").last.map(String.init) ?? cmd
                return (200, #"{"js":{"cmd":"ffmpeg http://cdn/vod/\#(last)?s=\#(q("series") ?? "")&play_token=abc"}}"#)
            case "itv/create_link": return (200, #"{"js":{"cmd":"ffmpeg http://cdn/live/1.ts?play_token=xyz"}}"#)
            case "series/get_categories": return (200, #"{"js":[{"id":"20","title":"Drama"}]}"#)
            case "series/get_ordered_list":
                if q("season_id") == "s1" {
                    return (200, #"{"js":{"total_items":2,"max_page_items":14,"data":[{"id":"e1","name":"Pilot","series_number":"1","cmd":"/media/e1.mkv"},{"id":"e2","name":"Two","series_number":"2","cmd":"/media/e2.mkv"}]}}"#)
                }
                if q("movie_id") == "400" { return (200, #"{"js":{"total_items":1,"max_page_items":14,"data":[{"id":"s1","name":"Season 3","season_number":"3"}]}}"#) }
                return (200, #"{"js":{"total_items":1,"max_page_items":14,"data":[{"id":"400","name":"New Show","year":"2021"}]}}"#)
            default: return (200, #"{"js":[]}"#)
            }
        }
    }

    var portal = Portal()
    let server = "http://portal.test:8080"
    let login = StalkerLogin(mac: "00:1A:79:AA:BB:CC", serial: "SN1", deviceId: "DEV")

    override func setUp() {
        portal = Portal()
        let p = portal
        StubProtocol.handler = { p.answer($0) }
    }
    override func tearDown() { StubProtocol.handler = nil }

    private func client(_ url: String? = nil) -> StalkerClient {
        StalkerClient(portalUrl: url ?? server + "/c/", login: login, session: StubProtocol.session(), userAgent: nil)
    }
    private func source() -> StalkerSource { StalkerSource(providerId: "7", client: client()) }
    private func q(_ r: URLRequest, _ n: String) -> String? {
        URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == n }?.value
    }

    func testFindsEndpointAndSendsBoxIdentity() async throws {
        let cats = try await source().liveCategories()
        XCTAssertEqual(["10"], cats.map(\.remoteId)); XCTAssertEqual(["UK News"], cats.map(\.name))
        let profileReq = portal.requests.first { q($0, "action") == "get_profile" }!
        XCTAssertEqual("SN1", q(profileReq, "sn"))
        XCTAssertEqual("DEV", q(profileReq, "device_id"))
        XCTAssertTrue(profileReq.value(forHTTPHeaderField: "Cookie")!.hasPrefix("mac=00%3A1A%3A79%3AAA%3ABB%3ACC;"))
        XCTAssertTrue(profileReq.value(forHTTPHeaderField: "User-Agent")!.contains("MAG200"))
    }

    func testChannelsKeepCmdInLinkNotAToken() async throws {
        let all = try await source().liveChannels()
        XCTAssertEqual(1, all.count)
        let ch = all[0]
        XCTAssertEqual("BBC One", ch.name); XCTAssertEqual(101, ch.number); XCTAssertEqual("10", ch.categoryRemoteId); XCTAssertEqual("bbc1.uk", ch.tvgId)
        XCTAssertEqual(server + "/stalker_portal/misc/logos/1.png", ch.logo)
        XCTAssertEqual(StalkerLink(providerId: "7", module: "itv", cmd: "ffmpeg http://localhost/ch/1_"), StalkerLink.parse(ch.streamUrl))
        XCTAssertFalse(ch.streamUrl.contains("T1") || ch.streamUrl.contains("00:1A"))
    }

    func testChannelsFallBackToPagedGenres() async throws {
        portal.allChannels = #"{"js":{"data":[]}}"#
        let names = try await source().liveChannels().map(\.name)
        XCTAssertEqual(["Paged"], names)
    }

    func testVodPagesAndSplitsOldStyleSeries() async throws {
        let s = source()
        let movies = try await s.movies()
        XCTAssertEqual(["Film A", "Film B"], movies.map(\.name))
        let a = movies[0]
        XCTAssertEqual(2019, a.year); XCTAssertEqual(7.1, a.rating); XCTAssertEqual("5", a.categoryRemoteId)
        let series = try await s.series()
        XCTAssertEqual(Set(["vod:300|Old Show", "400|New Show"]), Set(series.map { "\($0.remoteId)|\($0.name)" }))
        let cats = try await s.seriesCategories()
        XCTAssertEqual(Set(["20", "vod:5"]), Set(cats.map(\.remoteId)))
    }

    func testOldStyleSeasonsListEpisodeNumbers() async throws {
        let d = try await source().seriesDetail(id: "vod:300")
        XCTAssertEqual(["1x1", "1x2", "1x3", "2x1"], d.episodes.map { "\($0.season)x\($0.number)" })
        XCTAssertEqual(StalkerLink(providerId: "7", module: "vod", cmd: "eyJ0eX...zIn0=", series: 2), StalkerLink.parse(d.episodes[1].streamUrl))
    }

    func testNewStyleSeasonsListEpisodeRows() async throws {
        let d = try await source().seriesDetail(id: "400")
        XCTAssertEqual(["Pilot", "Two"], d.episodes.map(\.title))
        XCTAssertEqual(3, d.episodes.first?.season)
        XCTAssertEqual(StalkerLink(providerId: "7", module: "vod", cmd: "/media/e1.mkv"), StalkerLink.parse(d.episodes[0].streamUrl))
    }

    func testCreateLinkStripsPrefixAndFallsBack() async throws {
        let c = client()
        let live = try await c.createLink(StalkerLink(providerId: "7", module: "itv", cmd: "ffmpeg http://localhost/ch/1_"))
        XCTAssertEqual("http://cdn/live/1.ts?play_token=xyz", live)
        let ep = try await c.createLink(StalkerLink(providerId: "7", module: "vod", cmd: "x", series: 2))
        XCTAssertEqual("http://cdn/vod/x?s=2&play_token=abc", ep)
        let direct = try await c.createLink(StalkerLink(providerId: "7", module: "vod", cmd: "http://direct/stream.ts"))
        XCTAssertEqual("http://direct/stream.ts", direct)
        do { _ = try await c.createLink(StalkerLink(providerId: "7", module: "vod", cmd: "broken")); XCTFail() } catch let e as StalkerError {
            XCTAssertEqual("The portal didn't give a stream link for this item", e.message)
        }
    }

    func testExpiredTokenHandshakesOnceAgain() async throws {
        let c = client()
        _ = try await c.call(("type", "itv"), ("action", "get_genres"))
        portal.expireOnce = true
        let js = try await c.call(("type", "itv"), ("action", "get_genres"))
        XCTAssertEqual("UK News", js.array?.last?["title"]?.text)
        XCTAssertEqual(2, portal.tokens)
    }

    func testBlockedMacIsExplained() async {
        portal.profile = #"{"js":{"id":null,"block_msg":"Your STB is blocked"}}"#
        do { _ = try await source().liveCategories(); XCTFail() } catch { XCTAssertEqual("Portal: Your STB is blocked", (error as? StalkerError)?.message) }
    }

    func testNoPortalIsExplained() async {
        do { _ = try await StalkerSource(providerId: "7", client: client(server + "/nothing/")).liveCategories(); XCTFail() } catch {
            let m = (error as? StalkerError)?.message ?? "\(error)"
            XCTAssertTrue(m.hasPrefix("No Stalker portal found"), m)
        }
    }

    func testResolverAddsAgentAndRejectsGonePlaylist() async throws {
        let p = Provider(id: "7", name: "p", type: .stalker, server: server + "/stalker_portal/c/", userAgent: "MyBox")
        let secret = ProviderSecret(login: Login(username: "00:1a:79:aa:bb:cc", password: "***"))
        let links = StalkerLinks(session: StubProtocol.session()) { $0 == "7" ? (p, secret) : nil }
        let (url, headers) = splitStreamHeaders(try await links.resolve(StalkerLink(providerId: "7", module: "itv", cmd: "ffmpeg http://localhost/ch/1_").description))
        XCTAssertEqual("http://cdn/live/1.ts?play_token=xyz", url)
        XCTAssertEqual("MyBox", headers["User-Agent"])
        let plain = try await links.resolve("http://plain/a.ts")
        XCTAssertEqual("http://plain/a.ts", plain)
        do { _ = try await links.resolve(StalkerLink(providerId: "8", module: "itv", cmd: "x").description); XCTFail() } catch {
            XCTAssertEqual("This playlist was removed", (error as? StalkerError)?.message)
        }
    }

    func testHelpers() {
        XCTAssertEqual("http://p.example.com", portalBase("http://p.example.com/c/"))
        XCTAssertEqual("http://p.example.com", portalBase("http://p.example.com/stalker_portal/c/"))
        XCTAssertEqual("http://p.example.com:8080", portalBase("http://p.example.com:8080/portal.php"))
        XCTAssertEqual("http://p.example.com", portalBase("http://p.example.com/stalker_portal/server/load.php"))
        XCTAssertTrue(isValidMac("00:1a:79:aa:bb:cc")); XCTAssertFalse(isValidMac("00:1A:79:AA:BB")); XCTAssertFalse(isValidMac("00-1A-79-AA-BB-CC"))
        XCTAssertEqual("http://x/1.ts", stalkerCmdUrl("ffmpeg http://x/1.ts")); XCTAssertEqual("http://x/1.ts", stalkerCmdUrl("http://x/1.ts"))
        XCTAssertNil(stalkerCmdUrl("/media/1.mpg"))
        let l = StalkerLink(providerId: "3", module: "vod", cmd: "a b&c=d/é", series: 4)
        XCTAssertEqual(l, StalkerLink.parse(l.description))
        XCTAssertEqual(StalkerLogin(mac: "00:1A:79:AA:BB:CC", serial: "SN"), StalkerLogin.from(username: "00:1a:79:aa:bb:cc", password: "SN"))
        XCTAssertEqual("SN\nDEV", StalkerLogin(mac: "m", serial: "SN", deviceId: "DEV").packed())
        XCTAssertNil(StalkerLogin(mac: "m", serial: " ").packed())
        XCTAssertEqual(StalkerLogin(mac: "M", deviceId: "DEV"), StalkerLogin.from(username: "m", password: StalkerLogin(mac: "m", deviceId: "DEV").packed()))
    }

    func testStalkerLoginPackingIsBackwardCompatible() {
        XCTAssertEqual(StalkerLogin(mac: "M", serial: "SN"), StalkerLogin.from(username: "m", password: "SN"))
        XCTAssertEqual(StalkerLogin(mac: "M", serial: "SN", deviceId: "DEV"), StalkerLogin.from(username: "m", password: "SN\nDEV"))
        XCTAssertEqual(StalkerLogin(mac: "M", serial: "SN", deviceId: "DEV", deviceId2: "DEV2", model: "MAG322"),
                       StalkerLogin.from(username: "m", password: "SN\nDEV\nDEV2\nMAG322"))
        XCTAssertEqual(StalkerLogin(mac: "M", model: "MAG322"), StalkerLogin.from(username: "m", password: "\n\n\nMAG322"))
        let l = StalkerLogin(mac: "M", serial: "SN", deviceId2: "D2", model: "MAG322")
        XCTAssertEqual("SN\n\nD2\nMAG322", l.packed()); XCTAssertEqual(l, StalkerLogin.from(username: "M", password: l.packed()))
        XCTAssertEqual("SN\nDEV", StalkerLogin(mac: "M", serial: "SN", deviceId: "DEV", deviceId2: " ", model: "").packed())
        XCTAssertEqual("SN", StalkerLogin(mac: "M", serial: "SN").packed())
    }

    func testAddedDates() {
        XCTAssertEqual(ms("2024-05-01T18:30:00Z"), stalkerAddedMs("2024-05-01 18:30:00"))
        XCTAssertNil(stalkerAddedMs("soon")); XCTAssertNil(stalkerAddedMs(nil))
    }
}
