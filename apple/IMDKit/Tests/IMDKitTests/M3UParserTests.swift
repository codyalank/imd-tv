import XCTest
@testable import IMDKit

final class M3UParserTests: XCTestCase {
    func parse(_ t: String) -> M3UParseResult { M3UParser.parse(t) }

    func testParsesAttributes() {
        let e = parse("#EXTM3U\n#EXTINF:-1 tvg-id=\"bbc1.uk\" tvg-logo=\"http://x/l.png\" group-title=\"UK, News\",BBC One HD\nhttp://h/u/p/1\n").entries.first!
        XCTAssertEqual(e.attrs["group-title"], "UK, News")
        XCTAssertEqual(e.attrs["tvg-id"], "bbc1.uk")
        XCTAssertEqual(e.attrs["tvg-logo"], "http://x/l.png")
        XCTAssertEqual(e.name, "BBC One HD")
        XCTAssertEqual(e.url, "http://h/u/p/1")
    }

    func testHandlesBomAndCrlf() {
        let r = parse(String(decoding: fixture("m3u/bom_crlf.m3u"), as: UTF8.self))
        XCTAssertEqual(r.entries.count, 2)
        XCTAssertEqual(r.entries[0].name, "Alpha")
        XCTAssertEqual(r.entries[1].url, "http://h/u/p/2")
        XCTAssertEqual(r.skipped, 0)
    }

    func testDisplayNameMayContainCommas() {
        let e = parse("#EXTM3U\n#EXTINF:-1 group-title=\"Films, UK\",Lock, Stock and Two Smoking Barrels\nhttp://h/movie/u/p/7.mkv\n").entries[0]
        XCTAssertEqual(e.attrs["group-title"], "Films, UK")
        XCTAssertEqual(e.name, "Lock, Stock and Two Smoking Barrels")
    }

    func testMissingAttributesOk() {
        let e = parse("#EXTM3U\n#EXTINF:-1,Plain Name\nhttp://h/u/p/9\n").entries[0]
        XCTAssertTrue(e.attrs.isEmpty); XCTAssertEqual(e.name, "Plain Name")
    }

    func testSkipsMalformed() {
        let r = parse("#EXTM3U\n#EXTINF:-1,No Url\n#EXTINF:-1,Good\nhttp://h/u/p/2\n")
        XCTAssertEqual(r.skipped, 1); XCTAssertEqual(r.entries.map(\.name), ["Good"])
        let t = parse("#EXTM3U\n#EXTINF:-1,Good\nhttp://h/u/p/2\n#EXTINF:-1,Dangling\n")
        XCTAssertEqual(t.skipped, 1); XCTAssertEqual(t.entries.count, 1)
    }

    func testClassify() {
        func k(_ u: String) -> Kind { M3UParser.classify(M3UEntry(name: "x", attrs: [:], url: u, drm: nil)) }
        XCTAssertEqual(k("http://h/movie/u/p/1.mkv"), .movie)
        XCTAssertEqual(k("http://h/series/u/p/2.mp4"), .series)
        XCTAssertEqual(k("http://h/u/p/3"), .live)
        XCTAssertEqual(k("http://h/x/film.mp4"), .movie)
        XCTAssertEqual(k("http://h/live/u/p/4.ts"), .live)
        XCTAssertEqual(k("http://h/u/p/5.m3u8?token=a.mp4x"), .live)
    }

    func testSeasonEpisode() {
        XCTAssertEqual(M3UParser.seasonEpisode("Harbour Lights S02E04").map { [$0.0, $0.1] }, [2, 4])
        XCTAssertEqual(M3UParser.seasonEpisode("s1 e12").map { [$0.0, $0.1] }, [1, 12])
        XCTAssertNil(M3UParser.seasonEpisode("News"))
        XCTAssertEqual(M3UParser.seriesTitle("Harbour Lights - S02E04"), "Harbour Lights")
    }

    func testExtvlcoptHeadersRideOnTheUrl() {
        let m3u = "#EXTM3U\n#EXTINF:-1 group-title=\"News\",A\n#EXTVLCOPT:http-user-agent=Mozilla/5.0\n#EXTVLCOPT:http-referrer=https://site/\nhttp://h/a.m3u8\n#EXTINF:-1,B\nhttp://h/b.m3u8"
        let e = parse(m3u).entries
        let a = splitStreamHeaders(e[0].url)
        XCTAssertEqual(a.url, "http://h/a.m3u8")
        XCTAssertEqual(a.headers, ["User-Agent": "Mozilla/5.0", "Referer": "https://site/"])
        XCTAssertEqual(e[1].url, "http://h/b.m3u8")
    }

    func testExtinfHeaderAttributesRideOnTheUrl() {
        let e = parse("#EXTM3U\n#EXTINF:-1 http-user-agent=\"Mozilla/5.0 (X11, Linux)\" http-referrer=\"https://s/\" group-title=\"Sports\",C\nhttp://h/c.m3u8").entries[0]
        let a = splitStreamHeaders(e.url)
        XCTAssertEqual(a.url, "http://h/c.m3u8")
        XCTAssertEqual(a.headers, ["User-Agent": "Mozilla/5.0 (X11, Linux)", "Referer": "https://s/"])
        XCTAssertEqual(e.name, "C")
    }

    func cu(_ t: String) -> [String] { let r = M3UParser.catchUp(parse(t).entries[0]); return [r.0.map(String.init) ?? "nil", r.1 ?? "nil"] }

    func testCatchUp() {
        XCTAssertEqual(cu("#EXTM3U\n#EXTINF:-1 CATCHUP=\"append\" catchup-source=\"?utc={utc}\" catchup-days=\"3\",A\nhttp://h/1\n"), ["3", "append|?utc={utc}"])
        XCTAssertEqual(cu("#EXTM3U\n#EXTINF:-1 tvg-rec=\"5\",A\nhttp://h/1\n"), ["5", "nil"])
        XCTAssertEqual(cu("#EXTM3U\n#EXTINF:-1 timeshift=\"2\",A\nhttp://h/1\n"), ["2", "nil"])
        XCTAssertEqual(cu("#EXTM3U\n#EXTINF:-1 catchup=\"shift\",A\nhttp://h/1\n"), ["7", "shift|"])
        XCTAssertEqual(cu("#EXTM3U\n#EXTINF:-1 tvg-id=\"x\",A\nhttp://h/1\n"), ["nil", "nil"])
        let es = parse("#EXTM3U catchup=\"shift\" catchup-days=\"4\"\n#EXTINF:-1,A\nhttp://h/1\n#EXTINF:-1 catchup=\"flussonic\" catchup-days=\"1\",B\nhttp://h/2\n").entries
        XCTAssertEqual(M3UParser.catchUp(es[0]).0, 4); XCTAssertEqual(M3UParser.catchUp(es[0]).1, "shift|")
        XCTAssertEqual(M3UParser.catchUp(es[1]).0, 1); XCTAssertEqual(M3UParser.catchUp(es[1]).1, "flussonic|")
    }

    func testSourceSplitsLiveMoviesSeries() async throws {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="a" tvg-chno="7" group-title="News",A
        http://h/live/1.ts
        #EXTINF:-1 group-title="Films",Film
        http://h/x/film.mkv
        #EXTINF:-1 group-title="Shows",Harbour Lights S01E02
        http://h/s/2.mp4
        #EXTINF:-1 group-title="Shows",Harbour Lights S01E01
        http://h/s/1.mp4
        """
        let s = M3USource(text: m3u)
        let live = try await s.liveChannels()
        XCTAssertEqual(live.map(\.name), ["A"]); XCTAssertEqual(live[0].number, 7); XCTAssertEqual(live[0].tvgId, "a")
        let cats = try await s.liveCategories(); XCTAssertEqual(cats.map(\.name), ["News"])
        let movies = try await s.movies(); XCTAssertEqual(movies.map(\.name), ["Film"])
        let series = try await s.series()
        XCTAssertEqual(series.map(\.name), ["Harbour Lights"])
        let d = try await s.seriesDetail(id: series[0].remoteId); XCTAssertEqual(d.episodes.map(\.number), [1, 2])
    }
}
