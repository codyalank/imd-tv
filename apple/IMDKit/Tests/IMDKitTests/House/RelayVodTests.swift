import XCTest
@testable import IMDKit

final class RelayVodTests: XCTestCase {
    func testCleanTitleStripsTrailingYearDash() {
        let (n, y) = cleanRelayTitle(name: "Ocean's Thirteen - 2007", year: nil)
        XCTAssertEqual(n, "Ocean's Thirteen")
        XCTAssertEqual(y, 2007)
    }

    func testCleanTitleStripsParensYearAndBracketTag() {
        let (n, y) = cleanRelayTitle(name: "Ocean's Thirteen (2007) [4K]", year: nil)
        XCTAssertEqual(n, "Ocean's Thirteen")
        XCTAssertEqual(y, 2007)
    }

    func testCleanTitleKeepsProvidedYearAndStripsCountryPrefix() {
        let (n, y) = cleanRelayTitle(name: "US | Dune", year: 2021)
        XCTAssertEqual(n, "Dune")
        XCTAssertEqual(y, 2021)
    }

    func testCleanTitleWithoutYearJustTrims() {
        let (n, y) = cleanRelayTitle(name: "  Inception  ", year: nil)
        XCTAssertEqual(n, "Inception")
        XCTAssertNil(y)
    }

    func testStreamLabelAllParts() {
        let s = relayStreamLabel(resolution: "4K", hdr: ["HDR10"], source: "WEB-DL",
                                 sizeGb: 12.3456, addon: "Torrentio")
        XCTAssertEqual(s, "4K · HDR10 · WEB-DL · 12.3 GB · Torrentio")
    }

    func testStreamLabelMissingResolutionAndHdr() {
        let s = relayStreamLabel(resolution: nil, hdr: [], source: "BluRay", sizeGb: 2.0, addon: "Comet")
        XCTAssertEqual(s, "SD? · BluRay · 2.0 GB · Comet")
    }

    func testStreamLabelDropsBlanks() {
        let s = relayStreamLabel(resolution: "1080p", hdr: [], source: nil, sizeGb: nil, addon: nil)
        XCTAssertEqual(s, "1080p")
    }

    func testStreamLabelJoinsMultipleHdrTags() {
        let s = relayStreamLabel(resolution: "2160p", hdr: ["HDR10", "DV"], source: nil, sizeGb: nil, addon: "A")
        XCTAssertEqual(s, "2160p · HDR10 DV · A")
    }
}
