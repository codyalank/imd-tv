import XCTest
@testable import IMDKit

/// The Top Shelf snapshot (#67's home screen cards on tvOS); after WatchNextTest.kt.
final class TopShelfTests: XCTestCase {
    func testLinksRoundTrip() {
        XCTAssertEqual(TopShelfTarget(url: TopShelfTarget.live.url), .live)
        let t = TopShelfTarget.title(provider: "p 1/x", kind: .series, remoteId: "tt9:1/2")
        XCTAssertEqual(TopShelfTarget(url: t.url), t)
        XCTAssertTrue(t.url.absoluteString.hasPrefix("housetv://title/"))
        XCTAssertNil(TopShelfTarget(url: URL(string: "housetv://title/p/live/1")!))
        XCTAssertNil(TopShelfTarget(url: URL(string: "https://title/p/movie/1")!))
        XCTAssertNil(TopShelfTarget(url: URL(string: "housetv://other")!))
    }

    func testVodCardsAsContinueWatching() {
        let now: Int64 = 100 * 24 * 3_600_000
        func row(_ k: Kind, _ id: String, at: Int64, done: Bool, poster: String? = "https://p/\(UUID().uuidString)") -> TopShelfProgress {
            TopShelfProgress(provider: "p", kind: k, remoteId: id, positionMs: 60_000, durationMs: 600_000, at: at, completed: done, title: id, poster: poster)
        }
        let cards = topShelfVodCards([
            row(.movie, "m1", at: now - 10, done: false),
            row(.movie, "m2", at: now - 5, done: true), // watched: gone
            row(.series, "s1", at: now - 1, done: true), // watched lately: the next is due
            row(.series, "s1", at: now - 100, done: false), // older row of the same series
            row(.series, "s2", at: now - 40 * 24 * 3_600_000, done: true), // long ago
            row(.movie, "m3", at: now - 2, done: false, poster: "http://plex/photo?X-Plex-Token=\(PASS_TOKEN)"),
        ], now: now)
        XCTAssertEqual(cards.map(\.title), ["s1", "m3", "m1"])
        XCTAssertNil(cards[1].image, "no login placeholders for the Top Shelf to load")
        XCTAssertEqual(cards[2].positionMs, 60_000); XCTAssertEqual(cards[0].durationMs, 0)
        XCTAssertEqual(TopShelfTarget(url: URL(string: cards[0].link)!), .title(provider: "p", kind: .series, remoteId: "s1"))
        XCTAssertNil(topShelfImage("http://plex/photo?X-Plex-Token=%7Eiptvp%7E"))
        XCTAssertNil(topShelfImage("file:///x.png"))
        // Plex posters: the playlist's token put back for the Top Shelf (Cody's call), never a placeholder left.
        let plex = Login(username: "", password: "tok&en")
        XCTAssertEqual(topShelfImage("http://plex/photo?url=%2Fa&X-Plex-Token=%7Eiptvp%7E", login: plex), "http://plex/photo?url=%2Fa&X-Plex-Token=tok%26en")
        XCTAssertEqual(topShelfImage("http://jf/Items/1/Images/Primary?api_key=\(PASS_TOKEN)", login: plex), "http://jf/Items/1/Images/Primary?api_key=tok%26en")
        let withPoster = topShelfVodCards([row(.movie, "m3", at: now - 2, done: false, poster: "http://plex/photo?X-Plex-Token=\(PASS_TOKEN)")], now: now) { _ in plex }
        XCTAssertEqual(withPoster.first?.image, "http://plex/photo?X-Plex-Token=tok%26en")
        let many = (0..<15).map { row(.movie, "x\($0)", at: now - Int64($0), done: false) }
        XCTAssertEqual(topShelfVodCards(many, now: now).count, TOP_SHELF_MAX_VOD)
    }

    func testSnapshotIsJson() throws {
        let s = TopShelfSnapshot(liveTitle: "Live TV", live: [TopShelfCard(title: "BBC One", image: nil, square: true, link: TopShelfTarget.live.url.absoluteString)])
        XCTAssertEqual(try JSONDecoder().decode(TopShelfSnapshot.self, from: JSONEncoder().encode(s)), s)
        XCTAssertFalse(s.isEmpty); XCTAssertTrue(TopShelfSnapshot().isEmpty)
    }
}
