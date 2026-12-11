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
        // 4da612c: site.web.api first (site.api refuses VPN addresses).
        XCTAssertTrue(StubProtocol.requests[0].url!.absoluteString.hasPrefix("https://site.web.api.espn.com/apis/site/v2/sports/soccer/eng.1/scoreboard?dates="))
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

    // MARK: 1.1.0 (#68)

    func testEmptyDaysAheadAreOneRequestPerSportsDbLeague() async {
        let espn = client()
        for d in 1...4 { _ = await espn.day([SportsHub.league(id: "darts/4554")!], HubDay.today().adding(days: d)) }
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertTrue(StubProtocol.requests.first?.url?.absoluteString.contains("eventsnextleague") == true)
    }

    func testEspnIsLeftAloneOnceItRefuses() async {
        let espn = client()
        code = 429
        for _ in 0..<3 { _ = await espn.day([pl], HubDay.today()) }
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    func testOneEspnHostRefusingAsksTheOtherAndKeepsGoing() async { // 4da612c
        StubProtocol.handler = { req in
            req.url!.host == "site.web.api.espn.com" ? (403, Data("<HTML>Access Denied</HTML>".utf8)) : (200, Data(#"{"events":[],"children":[]}"#.utf8))
        }
        let espn = client()
        for _ in 0..<2 { let f = await espn.day([pl], HubDay.today()); XCTAssertNotNil(f) }
        XCTAssertEqual(StubProtocol.requests.count, 4) // each day: the refused host, then the other; no pause
        XCTAssertEqual(StubProtocol.requests.filter { $0.url!.host == "site.api.espn.com" }.count, 2)
    }

    func testABusyBoxingDayShowsEveryCard() async {
        let day = HubDay.today()
        func card(_ n: Int, _ d: HubDay) -> String {
            #"{"idEvent":"\#(n)","strEvent":"A\#(n) vs B\#(n)","intRound":"\#(n)","strSeason":"2026","dateEvent":"\#(d)","strTimestamp":"\#(d)T20:00:00","strTime":"20:00:00","strStatus":"NS"}"#
        }
        // Cards 9 to 13 are the day's; its answer has three of them.
        StubProtocol.handler = { req in
            let url = req.url!.absoluteString
            if let r = url.range(of: #"r=(\d+)"#, options: .regularExpression), let n = Int(url[r].dropFirst(2)) {
                return (200, Data(#"{"events":[\#(card(n, (9...13).contains(n) ? day : day.adding(days: 7)))]}"#.utf8))
            }
            return (200, Data(("{\"events\":[" + [10, 11, 12].map { card($0, day) }.joined(separator: ",") + "]}").utf8))
        }
        let espn = client()
        let games = await espn.day([SportsHub.league(id: "boxing/4445")!], day)?.value ?? []
        XCTAssertEqual(Set(games.map { Int($0.id.dropFirst(3))! }), Set(9...13))
        XCTAssertEqual(StubProtocol.requests.count, 5) // the day, 13, 14 (another day's), 9, 8
    }

    func testTheDayBeforeIsNotReadAgainEveryMinute() async {
        let espn = client()
        for _ in 0..<3 { _ = await espn.day([SportsHub.league(id: "basketball/nba")!], HubDay.today()) }
        XCTAssertEqual(StubProtocol.requests.count, 4) // today three times, yesterday once
    }

    func testCollegeTeamsAskForAllOfThem() async throws { // #87
        let espn = client()
        _ = try await espn.teams(SportsHub.league(id: "football/college-football")!)
        XCTAssertTrue(StubProtocol.requests.last?.url?.absoluteString.hasSuffix("/teams?limit=1000") == true)
        let none = try await espn.teams(SportsHub.league(id: "tennis/atp")!)
        XCTAssertTrue(none.isEmpty)
    }
}
