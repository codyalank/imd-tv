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
        func got(_ games: [HubGame], stale: Bool = false) -> HubFetched<[HubGame]> { HubFetched(value: games, updatedAt: now, stale: stale) }
        XCTAssertEqual(SportsHub.pollDelayMs(got: nil, games: [], now: now), 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([], stale: true), games: [], now: now), 60_000) // some league refused
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([]), games: [g("x", .in, now - 1)], now: now), 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([]), games: [], now: now), 15 * 60_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([]), games: [g("x", .pre, now + 5 * 60_000)], now: now), 5 * 60_000 + 30_000)
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([]), games: [g("x", .pre, now + 3_600_000)], now: now), 15 * 60_000)
        // Leagues TheSportsDB's limit left out: as soon as it allows (#68).
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([]), games: [], now: now, limitedUntil: now + 20_000, sdb: true), 20_500)
        XCTAssertEqual(SportsHub.pollDelayMs(got: got([]), games: [], now: now, limitedUntil: now + 20_000, sdb: false), 15 * 60_000)
        let hero = g("h", .pre, now + 3_600_000)
        XCTAssertEqual(SportsHub.lineupsAt(hero), hero.start - 75 * 60_000)
        XCTAssertEqual(SportsHub.matchPollDelayMs(g("m", .pre, now + 10_000), now: now), 2 * 60_000) // lineups due, not out
        XCTAssertEqual(SportsHub.matchPollDelayMs(g("m", .pre, now + 10_000), now: now, lineupsKnown: true), 60_000)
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

    // BoxGamesTest.kt (254c20c)
    func testFavouritesAloneUntilAGameIsPicked() {
        let favs = [g("f1", .pre, 0), g("f2", .pre, 0)]
        XCTAssertEqual(SportsHub.boxGames(favs, picked: nil).map(\.id), ["f1", "f2"])
        XCTAssertEqual(SportsHub.boxGames(favs, picked: g("x", .pre, 0)).map(\.id), ["f1", "f2", "x"]) // a picked game goes below
        XCTAssertEqual(SportsHub.boxGames(favs, picked: g("f1", .in, 0)).map(\.id), ["f1", "f2"]) // not shown twice
    }

    // LineupCheckTest.kt (bcb1fd5)
    func testLineupsAreAskedFrom90MinutesBeforeFootballOnly() {
        let kickOff: Int64 = 100 * 60 * 60_000
        func game(_ s: HubSport, _ state: HubGameState = .pre, timed: Bool = true) -> HubGame {
            var x = g("1", state, kickOff); x.league = HubLeague(sport: s, slug: "x", name: "X"); x.timed = timed; return x
        }
        func before(_ min: Int64) -> Int64 { kickOff - min * 60_000 }
        XCTAssertEqual(SportsHub.nextLineupCheck(game(.football), now: before(120)), 30 * 60_000)
        XCTAssertEqual(SportsHub.nextLineupCheck(game(.football), now: before(45)), SportsHub.lineupSettle)
        XCTAssertEqual(SportsHub.nextLineupCheck(game(.football), now: kickOff + 60_000), SportsHub.lineupSettle)
        XCTAssertNil(SportsHub.nextLineupCheck(game(.football, .in), now: before(0)))
        XCTAssertNil(SportsHub.nextLineupCheck(game(.basketball), now: before(45)))
        XCTAssertNil(SportsHub.nextLineupCheck(game(.football, timed: false), now: before(45)))
        XCTAssertNil(SportsHub.nextLineupCheck(game(.handball), now: before(45)))
    }

    // RemindableTest.kt (#96)
    func testRemindableIsAFollowedTeamBeforeAKnownStart() {
        let villa = HubSide(id: "362", name: "Aston Villa", short: "Villa", abbr: "AVL", logo: nil, score: nil)
        func game(_ state: HubGameState, timed: Bool = true) -> HubGame { var x = g("g", state, 0, home: villa); x.timed = timed; return x }
        let keys: Set<String> = ["soccer:362"]
        XCTAssertTrue(SportsHub.remindable(game(.pre), keys: keys))
        XCTAssertFalse(SportsHub.remindable(game(.pre), keys: ["soccer:9"]))
        XCTAssertFalse(SportsHub.remindable(game(.in), keys: keys))
        XCTAssertFalse(SportsHub.remindable(game(.pre, timed: false), keys: keys))
        XCTAssertEqual(SportsHub.reminderSports(["soccer:362", "racing:1", "nascar:2"]), [.football, .f1, .nascar])
    }

    /// All sports (#68): Games shows every sport switched on; the other pages stay one sport's.
    func testAllSportsAndQuietLeagues() {
        let p = HubPrefs(sports: ["hockey", "soccer", "tennis"], sport: SportsHub.allSports)
        XCTAssertEqual(SportsHub.gameSports(p), [.football, .hockey, .tennis])
        XCTAssertEqual(SportsHub.sport(p), .football)
        XCTAssertEqual(SportsHub.gameSports(HubPrefs(sport: "hockey")), [.hockey])
        let leagues = SportsHub.dayLeagues([.football, .hockey], HubPrefs())
        XCTAssertTrue(leagues.contains { $0.sport == .hockey } && leagues.contains { $0.sport == .football })
        let now: Int64 = 1_000_000
        var on = g("on", .in, now); on.league = SportsHub.league(id: "hockey/nhl")!
        let shown = HubFetched(value: [on], updatedAt: now, stale: false)
        let quiet = SportsHub.quietLeagues(leagues, sports: 2, shown: shown, now: now)
        XCTAssertFalse(quiet.contains(on.league)); XCTAssertEqual(quiet.count, leagues.count - 1)
        XCTAssertTrue(SportsHub.quietLeagues(leagues, sports: 1, shown: shown, now: now).isEmpty)
        XCTAssertTrue(SportsHub.quietLeagues(leagues, sports: 2, shown: HubFetched(value: [], updatedAt: now, stale: true), now: now).isEmpty)
    }

    func testWatchQueriesPerSport() {
        let gp = SportsHub.parseSportsDb(try! SportsHub.json(Data(#"{"events":[{"idEvent":"1","strEvent":"Valencia GP","strTimestamp":"2026-11-29T13:00:00"}]}"#.utf8)),
                                         league: SportsHub.league(id: "motorsport/4407")!).first!
        XCTAssertEqual(SportsHub.watchQueries(gp), ["motogp", "moto gp"])
        XCTAssertEqual(SportsHub.watchStrength("MotoGP: Valencia", gp), 0)
        var cup = g("n", .pre, 0); cup.league = SportsHub.league(id: "nascar/nascar-premier")!
        cup.race = HubRace(gp: "NASCAR Cup Series at Miami", session: .race, place: ["miami"], order: [])
        XCTAssertEqual(SportsHub.watchQueries(cup), ["nascar"])
        XCTAssertEqual(SportsHub.watchStrength("NASCAR Cup Series: Miami", cup), 0)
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
