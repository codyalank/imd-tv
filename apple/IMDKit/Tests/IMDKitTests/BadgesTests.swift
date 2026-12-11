import XCTest
@testable import IMDKit

/// Port of BadgesTest.kt's resolution cases (#91).
final class BadgesTests: XCTestCase {
    func testResolution() {
        let cases = [576: "SD", 719: "SD", 720: "HD", 1080: "FULL HD", 1088: "FULL HD", 2160: "4K", 800: "FULL HD", 1440: "FULL HD", 1600: "4K"]
        for (h, b) in cases { XCTAssertEqual(resolutionBadge(h), b, "\(h)") }
    }
}
