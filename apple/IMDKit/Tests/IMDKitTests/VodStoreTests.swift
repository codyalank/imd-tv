import XCTest
@testable import IMDKit

final class VodStoreTests: XCTestCase {
    private func store() throws -> (CatalogueStore, String) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("imd-vod-\(UUID().uuidString).db").path
        return (try CatalogueStore(path: path), path)
    }

    private func movie(_ id: String, _ cat: String?, _ name: String, added: Int64? = nil) -> VodTitle {
        VodTitle(kind: .movie, remoteId: id, categoryRemoteId: cat ?? "", name: name, poster: "http://p/\(id).jpg", year: 2010, rating: 7.5,
                 streamUrl: "http://h/movie/~iptvu~/~iptvp~/\(id).mp4", added: added)
    }

    func testReplaceAndRead() throws {
        let (s, path) = try store(); defer { try? FileManager.default.removeItem(atPath: path) }
        let cats = [Category(remoteId: "1", name: "Action", kind: .movie), Category(remoteId: "2", name: "Drama", kind: .movie),
                    Category(remoteId: "3", name: "Empty", kind: .movie)]
        let n = try s.replaceVod(provider: "p", kind: .movie, categories: cats, titles: [
            movie("10", "1", "Zulu", added: 100), movie("11", "1", "alpha", added: 300), movie("12", "2", "Mid", added: 200),
            movie("13", "9", "Lost"), movie("14", nil, "Nowhere"), movie("10", "2", "Duplicate"),
        ])
        XCTAssertEqual(n, 5)
        // Empty categories are left out; unknown and missing categories land in Uncategorised, listed last.
        XCTAssertEqual(try s.vodCategories(provider: "p", kind: .movie),
                       [VodCategory(remoteId: "1", name: "Action", count: 2), VodCategory(remoteId: "2", name: "Drama", count: 1),
                        VodCategory(remoteId: "", name: "Uncategorised", count: 2)])
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .movie, category: "1").map(\.name), ["Zulu", "alpha"])
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .movie, category: "1", sort: .AZ).map(\.name), ["alpha", "Zulu"])
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .movie, category: nil, sort: .ADDED, limit: 2).map(\.name), ["alpha", "Mid"])
        let first = try s.vodTitles(provider: "p", kind: .movie, category: "1")[0]
        XCTAssertEqual(first.streamUrl, "http://h/movie/~iptvu~/~iptvp~/10.mp4")
        XCTAssertEqual(first.rating, 7.5); XCTAssertEqual(first.year, 2010); XCTAssertEqual(first.added, 100)
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .movie, ids: ["12", "nope", "10"]).map(\.name), ["Mid", "Zulu"])
        XCTAssertEqual(try s.searchVod(provider: "p", kind: .movie, category: nil, "WHERE no").map(\.name), ["Nowhere"])
        XCTAssertEqual(try s.searchVod(provider: "p", kind: .movie, category: "1", "a").map(\.name), ["alpha"])
        XCTAssertEqual(try s.searchVod(provider: "p", kind: .movie, category: nil, "  ").count, 0)
        XCTAssertNotNil(try s.lastVodSync(provider: "p", kind: .movie))
        XCTAssertNil(try s.lastVodSync(provider: "p", kind: .series))
    }

    func testResyncReplacesAndKeepsLiveAndOtherKinds() async throws {
        let (s, path) = try store(); defer { try? FileManager.default.removeItem(atPath: path) }
        let src = M3USource(text: """
        #EXTM3U
        #EXTINF:-1 group-title="News",A News
        http://h/live/1.ts
        #EXTINF:-1 tvg-type="movie" group-title="Films",A Film
        http://h/movie/2.mp4
        #EXTINF:-1 group-title="Shows",Show S01 E01
        http://h/series/3.mp4
        #EXTINF:-1 group-title="Shows",Show S01 E02
        http://h/series/4.mp4
        """)
        _ = try await s.syncLive(provider: "p", from: src)
        let movies = try await s.syncMovies(provider: "p", from: src)
        let series = try await s.syncSeries(provider: "p", from: src)
        XCTAssertEqual(try s.channels(provider: "p", category: nil).map(\.name), ["A News"])
        XCTAssertEqual(series, 1)
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .series, category: nil).map(\.name), ["Show"])
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .movie, category: nil).count, movies)
        // A live resync leaves VOD alone, and a VOD resync never duplicates.
        _ = try await s.syncLive(provider: "p", from: src)
        _ = try await s.syncSeries(provider: "p", from: src)
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .series, category: nil).count, 1)
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .movie, category: nil).count, movies)
        XCTAssertEqual(try s.liveCategories(provider: "p").map(\.name), ["News"])
        try s.removeProvider("p")
        XCTAssertEqual(try s.vodTitles(provider: "p", kind: .series, category: nil).count, 0)
        XCTAssertEqual(try s.vodCategories(provider: "p", kind: .movie).count, 0)
        XCTAssertNil(try s.lastVodSync(provider: "p", kind: .movie))
    }

    func testXtreamVodSync() async throws {
        let (s, path) = try store(); defer { try? FileManager.default.removeItem(atPath: path) }
        func j(_ s: String) -> Data { Data(s.utf8) }
        let src = XtreamSource(baseUrl: "http://x", login: Login(username: "u", password: "p"), format: .ts, canned: [
            "": j(#"{"user_info":{"auth":1}}"#),
            "get_vod_categories": j(#"[{"category_id":"5","category_name":"Kids"}]"#),
            "get_vod_streams": j(#"[{"stream_id":7,"name":"Toy","category_id":"5","stream_icon":"http://i/7.jpg","rating":"8.1","container_extension":"mkv","added":"1700000000"}]"#),
            "get_series_categories": j(#"[]"#),
            "get_series": j(#"[{"series_id":9,"name":"Loose","category_id":"77","cover":"http://i/9.jpg","releaseDate":"2019-01-01"}]"#),
        ])
        try await s.syncMovies(provider: "x", from: src)
        try await s.syncSeries(provider: "x", from: src)
        let m = try XCTUnwrap(s.vodTitles(provider: "x", kind: .movie, category: "5").first)
        XCTAssertEqual(m.streamUrl, "http://x/movie/~iptvu~/~iptvp~/7.mkv")
        XCTAssertEqual(m.added, 1_700_000_000_000); XCTAssertEqual(m.rating, 8.1)
        let ser = try s.vodCategories(provider: "x", kind: .series)
        XCTAssertEqual(ser, [VodCategory(remoteId: "", name: "Uncategorised", count: 1)])
        XCTAssertEqual(try s.vodTitles(provider: "x", kind: .series, category: "").first?.year, 2019)
    }
}

final class WatchProgressTests: XCTestCase {
    func ep(_ id: String, _ s: Int, _ n: Int) -> Episode {
        Episode(remoteId: id, season: s, number: n, title: id, plot: nil, thumb: nil, durationSecs: nil, streamUrl: "u/\(id)")
    }
    func row(_ ep: String, _ at: Int64, done: Bool, pos: Int64 = 60_000) -> WatchRow {
        WatchRow(kind: .series, remoteId: "s", episode: ep, positionMs: pos, durationMs: 3_000_000, at: at, completed: done)
    }

    func testIsWatched() {
        XCTAssertFalse(isWatched(positionMs: 10, durationMs: 0))
        XCTAssertTrue(isWatched(positionMs: 950, durationMs: 1000))
        XCTAssertTrue(isWatched(positionMs: 3_000_000, durationMs: 3_100_000))
        XCTAssertFalse(isWatched(positionMs: 1_000_000, durationMs: 3_100_000))
    }

    func testProgressRow() {
        XCTAssertNil(progressRow(kind: .movie, remoteId: "m", episode: "", positionMs: 10_000, durationMs: 6_000_000, ended: false, at: 1))
        let r = progressRow(kind: .movie, remoteId: "m", episode: "", positionMs: 600_000, durationMs: 6_000_000, ended: false, at: 1)
        XCTAssertEqual(r?.positionMs, 600_000); XCTAssertEqual(r?.completed, false)
        let done = progressRow(kind: .movie, remoteId: "m", episode: "", positionMs: 5_990_000, durationMs: 6_000_000, ended: false, at: 1)
        XCTAssertEqual(done?.completed, true); XCTAssertEqual(done?.positionMs, 0)
        XCTAssertEqual(resumeAt(r), 600_000); XCTAssertEqual(resumeAt(done), 0); XCTAssertEqual(resumeAt(nil), 0)
    }

    func testNextEpisode() {
        let eps = [ep("b", 1, 2), ep("a", 1, 1), ep("c", 2, 1)]
        XCTAssertNil(nextEpisode([], []))
        XCTAssertEqual(nextEpisode(eps, []), NextEpisode(episode: eps[1], startMs: 0, resume: false))
        XCTAssertEqual(nextEpisode(eps, [row("a", 1, done: true), row("b", 2, done: false, pos: 42)]),
                       NextEpisode(episode: eps[0], startMs: 42, resume: true))
        XCTAssertEqual(nextEpisode(eps, [row("b", 5, done: true), row("a", 1, done: false)]).map(\.episode.remoteId), "c")
        // After the finale: back to the first. Rows of unlisted episodes are ignored.
        XCTAssertEqual(nextEpisode(eps, [row("c", 5, done: true), row("gone", 9, done: false)]).map(\.episode.remoteId), "a")
    }

    func testNextShadeSweepsOverTheLast25Seconds() { // NextShadeTest.kt (#71)
        let len: Int64 = 1_500_000
        XCTAssertNil(nextShade(positionMs: len - 25_001, durationMs: len))
        XCTAssertEqual(nextShade(positionMs: len - 25_000, durationMs: len), 0)
        XCTAssertEqual(nextShade(positionMs: len - 12_500, durationMs: len), 0.5)
        XCTAssertEqual(nextShade(positionMs: len + 10, durationMs: len), 1)
        XCTAssertNil(nextShade(positionMs: 60_000, durationMs: 61_000)) // too short
        XCTAssertNil(nextShade(positionMs: 0, durationMs: 0)) // length unknown
    }

    func testNextEpisodeRunsIntoTheNextSeasonAndStopsAtTheLast() { // WatchProgressTest.kt (#71)
        let eps = [ep("s2e1", 2, 1), ep("s1e2", 1, 2), ep("s1e1", 1, 1)]
        XCTAssertEqual(episodeAfter(eps, "s1e1")?.remoteId, "s1e2")
        XCTAssertEqual(episodeAfter(eps, "s1e2")?.remoteId, "s2e1")
        XCTAssertNil(episodeAfter(eps, "s2e1"))
        XCTAssertNil(episodeAfter(eps, "gone"))
    }

    func testInIntro() {
        XCTAssertFalse(inIntro(positionMs: 59_999, 60_000...90_000))
        XCTAssertTrue(inIntro(positionMs: 60_000, 60_000...90_000))
        XCTAssertTrue(inIntro(positionMs: 88_999, 60_000...90_000))
        XCTAssertFalse(inIntro(positionMs: 89_000, 60_000...90_000))
    }

    func testContinueWatchingAndFraction() {
        let now: Int64 = 100 * 24 * 3_600_000
        let rows = [
            WatchRow(kind: .movie, remoteId: "m1", positionMs: 50, durationMs: 100, at: now - 10, completed: false),
            WatchRow(kind: .movie, remoteId: "m2", positionMs: 0, durationMs: 100, at: now - 5, completed: true),
            WatchRow(kind: .movie, remoteId: "m3", positionMs: 10, durationMs: 100, at: now - 1, completed: false),
            WatchRow(kind: .series, remoteId: "s1", episode: "e1", positionMs: 0, durationMs: 100, at: now - 1000, completed: true),
            WatchRow(kind: .series, remoteId: "s2", episode: "e1", positionMs: 0, durationMs: 100, at: now - 40 * 24 * 3_600_000, completed: true),
        ]
        XCTAssertEqual(continueWatching(rows, kind: .movie, now: now), ["m3", "m1"])
        XCTAssertEqual(continueWatching(rows, kind: .series, now: now), ["s1"])
        XCTAssertEqual(progressFraction(rows, kind: .movie, remoteId: "m1"), 0.5)
        XCTAssertNil(progressFraction(rows, kind: .movie, remoteId: "m2"))
        XCTAssertNil(progressFraction(rows, kind: .movie, remoteId: "zz"))
    }
}
