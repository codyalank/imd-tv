import XCTest
@testable import IMDKit

/// Port of EspnClientTest.kt (#58: answers that can't have changed come from the cache) plus the cache's stale fallback.
final class EspnHubClientTests: XCTestCase {
    var code = 200
    var body = Data(#"{"events":[],"children":[]}"#.utf8)
    var dir: URL!

    override func setUp() {
        StubProtocol.requests = []
        StubProtocol.handler = { [unowned self] _ in (self.code, self.body) }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("espn-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir); StubProtocol.handler = nil }

    func client() -> EspnHubClient { EspnHubClient(http: HTTP(session: StubProtocol.session()), cacheDir: dir, appVersion: "test") }
    let pl = SportsHub.league(id: "soccer/eng.1")!

    func testPastDaysAndStandingsAreAskedOnceTodayEveryTime() async throws {
        let espn = client()
        let today = HubDay.today()
        for _ in 0..<2 { _ = await espn.day([pl], today.adding(days: -5)) }
        for _ in 0..<2 { _ = try await espn.standings(pl) }
        for _ in 0..<2 { _ = await espn.day([pl], today) }
        XCTAssertEqual(StubProtocol.requests.count, 4) // past day 1, standings 1, today 2
        XCTAssertTrue(StubProtocol.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("IMD TV/") == true })
        XCTAssertTrue(StubProtocol.requests[0].url!.absoluteString.hasPrefix("https://site.api.espn.com/apis/site/v2/sports/soccer/eng.1/scoreboard?dates="))
    }

    func testFailureFallsBackToTheLastGoodCopy() async throws {
        let espn = client()
        let today = HubDay.today()
        body = fixture("sportshub/scoreboard-soccer-eng2-20261124.json")
        let eng2 = SportsHub.league(id: "soccer/eng.2")!
        // Nothing saved yet: cache only has no answer.
        let none = await espn.day([eng2], today, cacheOnly: true)
        XCTAssertNil(none)
        let fresh = await espn.day([eng2], today)
        XCTAssertEqual(fresh?.value.count, 8); XCTAssertEqual(fresh?.stale, false)
        code = 500
        let stale = await espn.day([eng2], today)
        XCTAssertEqual(stale?.value.count, 8); XCTAssertEqual(stale?.stale, true)
        let cached = await espn.day([eng2], today, cacheOnly: true)
        XCTAssertEqual(cached?.value.count, 8)
        // Another league, never answered: left out, and nil when it's the only one.
        let other = await espn.day([pl], today)
        XCTAssertNil(other)
        let both = await espn.day([pl, eng2], today)
        XCTAssertEqual(both?.value.count, 8)
    }

    func testTeamsPerSport() async throws {
        let espn = client()
        body = fixture("sportshub/teams-eng1.json")
        let n = try await espn.teams(pl).count
        XCTAssertEqual(n, 20)
        let cricket = try await espn.teams(SportsHub.league(id: "cricket/header")!)
        XCTAssertEqual(cricket.first?.name, "England")
        let golf = try await espn.teams(SportsHub.league(id: "golf/pga")!)
        XCTAssertTrue(golf.isEmpty)
        body = fixture("sportshub/jolpica-driverstandings.json")
        let drivers = try await espn.driverTeams().count
        XCTAssertGreaterThanOrEqual(drivers, 20)
    }
}
