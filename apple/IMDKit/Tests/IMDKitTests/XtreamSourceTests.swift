import XCTest
@testable import IMDKit

final class XtreamSourceTests: XCTestCase {
    var authFixture = "auth_ok.json"
    var authCode = 200
    let base = "http://xc.test:8080"

    override func setUp() {
        StubProtocol.requests = []
        StubProtocol.handler = { [unowned self] req in
            let c = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
            guard c.path == "/player_api.php" else { return (404, Data()) }
            switch c.queryItems?.first(where: { $0.name == "action" })?.value {
            case nil: return (self.authCode, fixture("xtream/" + self.authFixture))
            case "get_live_categories": return (200, fixture("xtream/live_categories.json"))
            case "get_live_streams": return (200, fixture("xtream/live_streams.json"))
            case "get_vod_streams": return (200, fixture("xtream/vod_streams.json"))
            case "get_series_info": return (200, fixture("xtream/series_info.json"))
            default: return (200, Data("[]".utf8))
            }
        }
    }

    func source(_ f: StreamFormat = .ts, _ login: Login = Login(username: "u", password: "p")) -> XtreamSource {
        XtreamSource(baseUrl: base + "/", login: login, format: f, http: HTTP(session: StubProtocol.session()))
    }

    func channel(_ id: String, _ f: StreamFormat = .ts) async throws -> Channel {
        try await source(f).liveChannels().first { $0.remoteId == id }!
    }

    func testMapsLiveStreams() async throws {
        let c = try await channel("101")
        XCTAssertEqual(c.categoryRemoteId, "5"); XCTAssertEqual(c.number, 1); XCTAssertEqual(c.tvgId, "bbc1.uk")
        XCTAssertEqual(c.name, "BBC One HD"); XCTAssertEqual(c.logo, "http://l/101.png")
        XCTAssertTrue(c.streamUrl.hasSuffix("/live/~iptvu~/~iptvp~/101.ts"), c.streamUrl)
    }

    func testLenientFields() async throws {
        let c = try await channel("102")
        XCTAssertNil(c.logo); XCTAssertNil(c.number); XCTAssertNil(c.tvgId)
        let m = try await source().movies().first { $0.remoteId == "502" }!
        XCTAssertNil(m.rating); XCTAssertNil(m.poster); XCTAssertNil(m.categoryRemoteId)
    }

    func testCategoryIdsAsNumbersOrStrings() async throws {
        let cats = try await source().liveCategories()
        XCTAssertEqual(cats.map(\.remoteId), ["5", "6"])
    }

    func testMapsMovies() async throws {
        let m = try await source().movies().first { $0.remoteId == "501" }!
        XCTAssertEqual(m.rating!, 7.4, accuracy: 0.001); XCTAssertEqual(m.year, 2021)
        XCTAssertTrue(m.streamUrl!.hasSuffix("/movie/~iptvu~/~iptvp~/501.mkv"))
    }

    func testHlsFormat() async throws {
        let c = try await channel("101", .hls)
        XCTAssertTrue(c.streamUrl.hasSuffix("/live/~iptvu~/~iptvp~/101.m3u8"))
    }

    func testSeriesInfo() async throws {
        let d = try await source().seriesDetail(id: "77")
        XCTAssertEqual(d.episodes.count, 5)
        let s2e1 = d.episodes.first { $0.season == 2 && $0.number == 1 }!
        XCTAssertTrue(s2e1.streamUrl.hasSuffix("/series/~iptvu~/~iptvp~/9001.mkv"))
        XCTAssertEqual(s2e1.durationSecs, 2800)
        XCTAssertEqual(d.backdrop, "http://b/1.jpg")
        XCTAssertEqual(d.series.name, "Harbour Lights"); XCTAssertEqual(d.series.year, 2019)
        XCTAssertEqual(d.episodes.first { $0.remoteId == "8002" }!.number, 2)
    }

    func testCredentialsAreUrlEncoded() async throws {
        let login = Login(username: "u ser", password: "p&s/1#")
        let src = source(.ts, login)
        let c = try await src.liveChannels().first { $0.remoteId == "101" }!
        let played = withLogin(c.streamUrl, login)
        XCTAssertTrue(played.hasSuffix("/live/u%20ser/p&s%2F1%23/101.ts"), played)
        XCTAssertEqual(URL(string: played)!.pathComponents[3], "p&s/1#")
        let epg = URLComponents(string: withLogin(src.epgUrls()[0], login))!
        XCTAssertEqual(epg.queryItems?.first { $0.name == "password" }?.value, "p&s/1#")
        XCTAssertEqual(epg.queryItems?.first { $0.name == "username" }?.value, "u ser")
        // the login request itself carries the real login, encoded
        let q = URLComponents(url: StubProtocol.requests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(q.first { $0.name == "password" }?.value, "p&s/1#")
    }

    func testAuthFailure() async {
        authFixture = "auth_fail.json"
        do { _ = try await source().liveCategories(); XCTFail("expected an error") }
        catch let e as SourceError { XCTAssertNotEqual(e.code, .http(200)) } catch { XCTFail("\(error)") }
    }

    func testHttp401IsAuthFailure() async {
        authCode = 401
        do { _ = try await source().liveChannels(); XCTFail("expected an error") }
        catch let e as SourceError { XCTAssertEqual(e.code, .authRejected(401)) } catch { XCTFail("\(error)") }
    }

    func testMaxConnections() async {
        authFixture = "auth_limit2.json"
        var n = await source().maxConnections(); XCTAssertEqual(n, 2)
        authFixture = "auth_limit0.json"
        n = await source().maxConnections(); XCTAssertNil(n)
        authCode = 500
        n = await source().maxConnections(); XCTAssertNil(n)
        authFixture = "auth_ok.json"; authCode = 200
        n = await source().maxConnections(); XCTAssertNil(n)
    }
}
