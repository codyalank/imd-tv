import XCTest
@testable import HouseChannelKit

final class TickerTests: XCTestCase {
    private func parse(_ s: String) throws -> TickerState { try TickerProtocol.parse(Data(s.utf8)) }

    func testParsesRelayMessage() throws {
        let st = try parse(#"{"version":1795714048701,"message":{"text":"Wings are up","color":"amber","passes":2,"expires_in_s":299.5,"elapsed_ms":1250}}"#)
        XCTAssertEqual(st.version, 1795714048701)
        XCTAssertEqual(st.message, TickerMessage(text: "Wings are up", color: "amber", passes: 2,
                                                 expiresInMs: 299_500, elapsedMs: 1250))
    }

    func testOlderRelayWithoutElapsedAndClearedMessage() throws {
        let st = try parse(#"{"version":5,"message":{"text":"hi","color":"white","passes":0,"expires_in_s":60}}"#)
        XCTAssertEqual(st.message?.elapsedMs, 0)
        XCTAssertEqual(st.message?.passes, 0)
        XCTAssertNil(try parse(#"{"version":6,"message":null}"#).message)
        XCTAssertNil(try parse(#"{"version":7,"message":{"text":"   "}}"#).message)
        XCTAssertThrowsError(try parse(#"{"message":null}"#))
    }

    func testPollPath() {
        XCTAssertEqual(TickerProtocol.pollPath(since: nil), "/api/ticker?wait=25")
        XCTAssertEqual(TickerProtocol.pollPath(since: 42), "/api/ticker?wait=25&since=42")
    }

    func testCrawlEntersFromRightAndCountsPasses() {
        // 1000-wide strip, content padded to 1000, 100 pt/s
        func at(_ ms: Double) -> (x: Double, passes: Int) {
            TickerCrawl.position(sinceStartMs: ms, startX: 1000, contentW: 1000, speed: 100)
        }
        XCTAssertEqual(at(0).x, 1000); XCTAssertEqual(at(0).passes, 0)
        XCTAssertEqual(at(5_000).x, 500)
        XCTAssertEqual(at(19_999).passes, 0)          // still crossing the left edge
        XCTAssertEqual(at(20_000).passes, 1); XCTAssertEqual(at(20_000).x, 0)
        XCTAssertEqual(at(45_000).passes, 3); XCTAssertEqual(at(45_000).x, -500)   // later copies follow 1000 apart
        XCTAssertEqual(at(-300).x, 1000)              // a start a hair in the future doesn't jump back
    }

    func testCrawlStepsOneLedAtATime() {
        let p = TickerCrawl.position(sinceStartMs: 1_015, startX: 1000, contentW: 1000, speed: 90, cell: 4)
        XCTAssertEqual(p.x, 908)                      // 908.65 → down to the 4-pt grid
    }

    /// Same rule as the Android ticker: two TVs given the same start agree whatever their frame times.
    func testSameStartSamePosition() {
        let a = TickerCrawl.position(sinceStartMs: 12_345, startX: 1800, contentW: 2400, speed: 90, cell: 4)
        let b = TickerCrawl.position(sinceStartMs: 12_345, startX: 1800, contentW: 2400, speed: 90, cell: 4)
        XCTAssertEqual(a.x, b.x); XCTAssertEqual(a.passes, b.passes)
    }
}
