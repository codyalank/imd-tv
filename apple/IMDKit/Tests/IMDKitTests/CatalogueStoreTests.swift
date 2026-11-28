import XCTest
@testable import IMDKit

final class CatalogueStoreTests: XCTestCase {
    func testSyncAndRead() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("imd-\(UUID().uuidString).db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try CatalogueStore(path: path)
        let src = M3USource(text: """
        #EXTM3U
        #EXTINF:-1 group-title="News",B News
        http://h/2.ts|User-Agent=x
        #EXTINF:-1 group-title="News",A News
        http://h/1.ts
        #EXTINF:-1 group-title="Sport",Sport 1
        http://h/3.ts
        #EXTINF:-1,Dangling
        """)
        let info = try await store.syncLive(provider: "p1", from: src)
        XCTAssertEqual(info.channels, 3); XCTAssertEqual(info.skipped, 1)
        XCTAssertEqual(try store.liveCategories(provider: "p1").map(\.name), ["News", "Sport"])
        XCTAssertEqual(try store.channels(provider: "p1", category: "News").map(\.name), ["B News", "A News"])
        XCTAssertEqual(try store.channels(provider: "p1", category: "News")[0].streamUrl, "http://h/2.ts|User-Agent=x")
        XCTAssertEqual(try store.search(provider: "p1", "sport").map(\.name), ["Sport 1"])
        XCTAssertEqual(try store.lastSync(provider: "p1")?.channels, 3)
        // a resync replaces, never duplicates
        _ = try await store.syncLive(provider: "p1", from: src)
        XCTAssertEqual(try store.channels(provider: "p1", category: nil).count, 3)
        try store.removeProvider("p1")
        XCTAssertEqual(try store.channels(provider: "p1", category: nil).count, 0)
    }
}
