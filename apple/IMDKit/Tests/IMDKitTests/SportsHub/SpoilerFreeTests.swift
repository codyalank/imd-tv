import XCTest
@testable import IMDKit

/// Port of SpoilerFreeTest.kt (#90).
final class SpoilerFreeTests: XCTestCase {
    let side = HubSide(id: "1", name: "A", short: "A", abbr: "A", logo: nil, score: "2", form: "WWL")
    func g(_ state: HubGameState, _ detail: String) -> HubGame {
        HubGame(id: "g", league: HubLeague(sport: .football, slug: "eng.1", name: "Premier League"), leagueName: "Premier League", leagueLogo: nil,
                start: 0, state: state, detail: detail, home: side, away: side, broadcasts: [])
    }

    func testScoresAndFormGo() {
        let x = g(.in, "63'").spoilerFree()
        XCTAssertNil(x.home.score); XCTAssertNil(x.away.form); XCTAssertEqual(x.detail, "63'")
    }

    func testFinishedSaysOnlyFt() { XCTAssertEqual(g(.post, "India won by 5 wickets").spoilerFree().detail, "FT") }

    func testLiveSentenceDropped() { XCTAssertEqual(g(.in, "India need 45 runs").spoilerFree().detail, "") }

    func testMatchLosesStatsEventsAndForm() {
        let sheet = HubTeamSheet(side: side, formation: nil, starters: [], subs: [], form: [HubFormGame(result: "W", score: "2-0", opponent: "B", atVs: "v", league: "", date: 0)])
        let m = HubMatch(game: g(.post, "FT"), teams: [sheet], stats: [HubStatLine(label: "Shots", home: "5", away: "3")], venue: nil,
                         events: [HubKeyEvent(kind: .goal, minute: "12'", teamId: "1", who: ["X"])]).spoilerFree()
        XCTAssertTrue(m.stats.isEmpty); XCTAssertTrue(m.events.isEmpty)
        XCTAssertTrue(m.teams[0].form.isEmpty); XCTAssertNil(m.teams[0].side.score); XCTAssertNil(m.game?.home.score)
        var race = g(.post, "Final"); race.race = HubRace(gp: "GP", session: .race, place: [], order: [HubDriver(id: "1", name: "A", short: "A", flag: nil)])
        XCTAssertTrue(race.spoilerFree().race!.order.isEmpty)
    }
}
