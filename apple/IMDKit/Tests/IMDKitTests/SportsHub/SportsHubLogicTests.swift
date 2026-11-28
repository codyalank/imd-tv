import XCTest
@testable import IMDKit

/// SportsViewModel's pure logic, LiveFirstTest and SameCountryTest (the country detection itself belongs to the catalogue).
final class SportsHubLogicTests: XCTestCase {
    let side = HubSide(id: "1", name: "A", short: "A", abbr: "A", logo: nil, score: nil)
    let europa = HubLeague(sport: .football, slug: "uefa.europa", name: "Europa League")
    func g(_ id: String, _ state: HubGameState, _ start: Int64, home: HubSide? = nil) -> HubGame {
        HubGame(id: id, league: europa, leagueName: "Europa League", leagueLogo: nil, start: start, state: state, detail: "",
                home: home ?? side, away: side, broadcasts: [])
    }

    /// Live games first, then those still to kick off (soonest first), full time last.
    func testLiveThenUpcomingThenFinished() {
        let row = [g("ft", .post, 100), g("later", .pre, 400), g("live2", .in, 300), g("soon", .pre, 350), g("live1", .in, 200)]
        XCTAssertEqual(SportsHub.liveFirst(row).map(\.id), ["live1", "live2", "soon", "later", "ft"])
    }

    func testCopiesOfAChannelStayInOneCountry() {
        XCTAssertTrue(SportsHub.sameCountry(nil, "GB")) // "VIP:" names no country
        XCTAssertTrue(SportsHub.sameCountry("GB", "GB"))
        XCTAssertFalse(SportsHub.sameCountry("DE", "GB"))
    }

    func testSportAndDayLeagues() {
        XCTAssertEqual(SportsHub.sport(HubPrefs(sport: "racing")), .f1)
        XCTAssertEqual(SportsHub.sport(HubPrefs(sports: ["hockey", "basketball"], sport: "soccer")), .basketball) // first switched on, in order
        XCTAssertEqual(SportsHub.sport(HubPrefs(sports: [])), .football)
        let plain = SportsHub.dayLeagues(.football, HubPrefs())
        XCTAssertFalse(plain.contains { $0.optIn })
        XCTAssertTrue(SportsHub.dayLeagues(.football, HubPrefs(leagues: ["soccer/ksa.1"])).contains { $0.id == "soccer/ksa.1" })
        XCTAssertEqual(SportsHub.standingsLeagues(.football, HubPrefs(leagues: ["soccer/eng.1", "soccer/eng.fa"])).map(\.id), ["soccer/eng.1"])
        XCTAssertTrue(SportsHub.standingsLeagues(.cricket, HubPrefs()).isEmpty)
        XCTAssertEqual(SportsHub.boldColumn(.football), 7)
        XCTAssertNil(SportsHub.boldColumn(.golf))
    }

    func testHeroesAreTheFavouriteTeamsGames() {
        let villa = HubSide(id: "362", name: "Aston Villa", short: "Aston Villa", abbr: "AVL", logo: nil, score: nil)
        let list = [g("a", .pre, 300, home: villa), g("b", .in, 200), g("c", .post, 100, home: villa)]
        let p = HubPrefs(leagues: ["soccer/uefa.europa"], teams: ["soccer:362:Aston Villa"])
        XCTAssertEqual(SportsHub.heroes(list, p).map(\.id), ["a"])
        var withResults = p; withResults.teamResults = true
        XCTAssertEqual(SportsHub.heroes(list, withResults).map(\.id), ["a", "c"])
        XCTAssertEqual(SportsHub.favourites(list, p).favourites.map(\.id), ["a", "c", "b"]) // team games first; the followed league keeps the rest
    }

    func testPollDelays() {
        let now: Int64 = 1_000_000_000
        XCTAssertEqual(SportsHub.pollDelayMs(got: false, games: [], heroes: [], lineupsOut: [:], now: now), 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: true, games: [g("x", .in, now - 1)], heroes: [], lineupsOut: [:], now: now), 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: true, games: [], heroes: [], lineupsOut: [:], now: now), 15 * 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: true, games: [g("x", .pre, now + 5 * 60_000)], heroes: [], lineupsOut: [:], now: now), 5 * 60_000 + 30_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: true, games: [g("x", .pre, now + 3_600_000)], heroes: [], lineupsOut: [:], now: now), 15 * 60_000)
        // A favourite's lineups due (kick-off in an hour): every 5 min until they're out.
        let hero = g("h", .pre, now + 3_600_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: true, games: [hero], heroes: [hero], lineupsOut: [:], now: now), 5 * 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: true, games: [hero], heroes: [hero], lineupsOut: ["h": true], now: now), 15 * 60_000)
        XCTAssertEqual(SportsHub.lineupsDue([hero], lineupsOut: [:], now: now).map(\.id), ["h"])
        XCTAssertEqual(SportsHub.lineupsAt(hero), hero.start - 75 * 60_000)
        XCTAssertEqual(SportsHub.matchPollDelayMs(g("m", .pre, now + 10_000), now: now), 60_000)
        XCTAssertEqual(SportsHub.matchPollDelayMs(g("m", .post, now), now: now), 15 * 60_000)
        XCTAssertTrue(SportsHub.over(g("o", .post, now - 4 * 3_600_000), now: now))
        XCTAssertFalse(SportsHub.over(g("o", .post, now - 3_600_000), now: now))
    }

    func testWatchStrengthAndRanking() {
        let gala = HubSide(id: "1", name: "Galatasaray", short: "Galatasaray", abbr: "GAL", logo: nil, score: nil)
        let villa = HubSide(id: "362", name: "Aston Villa", short: "Aston Villa", abbr: "AVL", logo: nil, score: nil)
        var game = g("x", .pre, 1000, home: gala); game.away = villa
        XCTAssertEqual(SportsHub.watchQueries(game), ["galatasaray"])
        XCTAssertEqual(SportsHub.watchStrength("Galatasaray v Aston Villa", game), 0)
        XCTAssertNil(SportsHub.watchStrength("Aston Villa Review", game))
        let ranked = SportsHub.rankWatch([(item: "later", match: 0, start: 2000, place: 0), (item: "loose", match: 1, start: 0, place: 0),
                                          (item: "abroad", match: 0, start: 500, place: 2), (item: "home", match: 0, start: 900, place: 0)], now: 1000)
        XCTAssertEqual(ranked, ["home", "abroad", "later", "loose"])
        XCTAssertEqual(SportsHub.placeRank(country: "GB", home: "GB", countryLanguage: "en", tvLanguage: "en"), 0)
        XCTAssertEqual(SportsHub.placeRank(country: "AU", home: "GB", countryLanguage: "en", tvLanguage: "en"), 1)
        XCTAssertEqual(SportsHub.placeRank(country: "DE", home: "GB", countryLanguage: "de", tvLanguage: "en"), 2)
    }

    func testFollowedDriversAndForm() {
        let f1 = SportsHub.league(id: "racing/f1")!
        let race = SportsHub.parseRacing(try! SportsHub.json(fixture("sportshub/scoreboard-f1-20261121.json")), league: f1).last!
        let teams = SportsHub.parseDriverTeams(try! SportsHub.json(fixture("sportshub/jolpica-driverstandings.json")))
        let red = SportsHub.followedDrivers(race, favs: ["racing:1:Red Bull"], teams: teams)
        XCTAssertEqual(red.first?.hasSuffix(" P1"), true) // Verstappen won
        XCTAssertTrue(SportsHub.followedDrivers(race, favs: ["soccer:362:Aston Villa"], teams: teams).isEmpty)
        var pre = race; pre.state = .pre
        XCTAssertGreaterThanOrEqual(SportsHub.followedDrivers(pre, favs: ["racing:1:Red Bull"], teams: teams).count, 2) // names only, every driver the team ran

        var a = g("1", .post, 200), b = g("2", .post, 100)
        a.home = HubSide(id: "t1", name: "T1", short: "T1", abbr: "T1", logo: nil, score: nil, form: "WWDLLW")
        b.home = HubSide(id: "t1", name: "T1", short: "T1", abbr: "T1", logo: nil, score: nil, form: "LLLLL")
        b.away = HubSide(id: "t2", name: "T2", short: "T2", abbr: "T2", logo: nil, score: nil, form: "DW")
        var found: [String: String] = [:]
        SportsHub.addForm(&found, from: [b, a, g("3", .pre, 300)])
        XCTAssertEqual(found, ["t1": "LLDWW", "t2": "WD"]) // the latest game's five, oldest first
    }

    @MainActor
    func testModelRefreshesTheDay() async {
        StubProtocol.requests = []
        let body = fixture("sportshub/scoreboard-soccer-eng2-20261124.json")
        StubProtocol.handler = { req in req.url!.path.contains("/soccer/eng.2/") ? (200, body) : (200, Data(#"{"events":[]}"#.utf8)) }
        defer { StubProtocol.handler = nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("espn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SportsHubModel(client: EspnHubClient(http: HTTP(session: StubProtocol.session()), cacheDir: dir))
        let wait = await model.refreshDay()
        XCTAssertEqual(model.games?.value.count, 8)
        XCTAssertFalse(model.failed)
        XCTAssertGreaterThanOrEqual(wait, 60_000)
        XCTAssertEqual(StubProtocol.requests.count, SportsHub.dayLeagues(.football, HubPrefs()).count)
    }
}
