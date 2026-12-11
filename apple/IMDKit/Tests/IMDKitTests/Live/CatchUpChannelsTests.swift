import XCTest
@testable import IMDKit

/// The Catch-up tab's channels (upstream 6a3ae12, 17a45a9, 7fa6097).
final class CatchUpChannelsTests: XCTestCase {
    func ch(_ id: String, cat: String, days: Int?, n: Int? = nil) -> Channel {
        Channel(remoteId: id, categoryRemoteId: cat, name: "Ch \(id)", logo: nil, number: n, tvgId: nil, streamUrl: "http://h/\(id)", archiveDays: days)
    }
    let cats = [IMDKit.Category(remoteId: "a", name: "A", kind: .live), IMDKit.Category(remoteId: "b", name: "B", kind: .live)]

    func view(_ chs: [Channel], _ f: (inout PlaylistEdits) -> Void = { _ in }) -> LiveCatalogueView {
        var e = PlaylistEdits(); f(&e)
        return LiveCatalogueView(categories: cats, channels: chs, edits: e, hideHeader: false)
    }

    func testOnlyShownChannelsWithCatchUpByNumber() {
        let v = view([ch("1", cat: "a", days: 3, n: 20), ch("2", cat: "a", days: nil, n: 1), ch("3", cat: "b", days: 7, n: 5), ch("4", cat: "a", days: 2, n: 2)]) {
            $0.setHidden(["4"], true)
        }
        XCTAssertEqual(["3", "1"], v.catchUpChannels(kept: [], number: \.number).map(\.remoteId))
    }

    func testHiddenCategoryKeepsFavouritesAndYourCategories() {
        let v = view([ch("1", cat: "a", days: 3), ch("2", cat: "b", days: 3), ch("3", cat: "b", days: 3)]) {
            $0.setCategoriesHidden(.live, ["b"], true)
        }
        XCTAssertEqual(["1", "3"], v.catchUpChannels(kept: ["3"], number: { _ in nil }).map(\.remoteId))
    }

    func testMergedCopyWithCatchUpStandsInForAHeadWithout() {
        // 2 is merged into 1 (no catch-up): 2 shows; 4 is merged into 3 (has catch-up): only 3.
        let v = view([ch("1", cat: "a", days: nil, n: 1), ch("2", cat: "b", days: 3, n: 2), ch("3", cat: "a", days: 3, n: 3), ch("4", cat: "a", days: 3, n: 4)]) {
            $0.merge("2", into: "1"); $0.merge("4", into: "3"); $0.setCategoriesHidden(.live, ["b"], true)
        }
        XCTAssertEqual(["2", "3"], v.catchUpChannels(kept: [], number: \.number).map(\.remoteId)) // 2 goes by its head's (shown) category
    }
}
