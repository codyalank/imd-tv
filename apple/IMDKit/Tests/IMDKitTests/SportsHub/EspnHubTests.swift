import XCTest
@testable import IMDKit

/// Port of app/src/test/.../data/sports/EspnTest.kt.
final class EspnHubTests: XCTestCase {
    func fx(_ name: String) -> JSONValue { try! SportsHub.json(fixture("sportshub/" + name)) }
    func raw(_ s: String) -> JSONValue { try! SportsHub.json(Data(s.utf8)) }
    let ucl = SportsHub.league(id: "soccer/uefa.champions")!
    let eng2 = SportsHub.league(id: "soccer/eng.2")!
    let f1 = SportsHub.league(id: "racing/f1")!

    func testScoreboardEverySport() {
        let games = SportsHub.parseScoreboard(fx("scoreboard-soccer-ucl-20261124.json"), league: ucl)
        let villa = games.filter { $0.id == "401915300" }
        XCTAssertEqual(villa.count, 1)
        XCTAssertEqual(villa[0].away.name, "Aston Villa")
        XCTAssertEqual(villa[0].home.name, "Galatasaray")
        XCTAssertEqual(villa[0].start, ms("2026-11-24T17:45:00Z"))
        XCTAssertEqual(villa[0].state, .pre)
        XCTAssertEqual(villa[0].leagueName, "UEFA Champions League")
        XCTAssertEqual(SportsHub.parseScoreboard(fx("scoreboard-soccer-eng2-20261124.json"), league: eng2).count, 8)
        for (f, l) in [("scoreboard-nfl.json", "football/nfl"), ("scoreboard-nba.json", "basketball/nba"), ("scoreboard-nhl.json", "hockey/nhl"), ("scoreboard-rugby-urc.json", "rugby/270557")] {
            XCTAssertFalse(SportsHub.parseScoreboard(fx(f), league: SportsHub.league(id: l)!).isEmpty, f)
        }
        let cricket = SportsHub.parseCricket(fx("cricket-header.json"), league: SportsHub.league(id: "cricket/header")!)
        XCTAssertFalse(cricket.isEmpty)
        XCTAssertTrue(cricket.contains { $0.state == .post && $0.home.score != nil })
    }

    func testBadShapesDropGamesNotTheScreen() {
        let bad = raw(#"{"events":[{"id":"1"},{"id":"2","date":"x","competitions":[{"competitors":"no"}]}, 3], "leagues": "?"}"#)
        XCTAssertTrue(SportsHub.parseScoreboard(bad, league: eng2).isEmpty)
        XCTAssertTrue(SportsHub.parseSummary(raw("[]"), league: eng2).teams.isEmpty)
        XCTAssertTrue(SportsHub.parseStandings(raw("{}")).isEmpty)
    }

    func testSummaryLineupsFormAndStats() {
        let m = SportsHub.parseSummary(fx("summary-soccer-eng2-post.json"), league: eng2)
        XCTAssertEqual(m.game?.state, .post)
        let saints = m.teams.first { $0.side.name == "Southampton" }!
        XCTAssertEqual(saints.formation, "4-2-3-1")
        XCTAssertEqual(saints.starters.count, 11)
        XCTAssertEqual(saints.subs.count, 9)
        XCTAssertEqual(saints.form.count, 5)
        XCTAssertTrue(m.stats.contains { $0.label == "Possession" })
        // Keeper, then the back four left to right, two, three, one.
        let lines = SportsHub.lineup(saints.formation, saints.starters).map { $0.map(\.name) }
        XCTAssertEqual(lines, [["D. Peretz"], ["R. Manning", "J. Stephens", "Z. Abbott", "F. Downes"], ["J. Ward-Prowse", "C. Bragg"],
                               ["S. Edozie", "F. Azaz", "T. Fellows"], ["C. Larin"]])
    }

    func testPreMatchGenericPositionsUseFormationPlaces() {
        let m = SportsHub.parseSummary(fx("summary-soccer-ucl-pre-lineups.json"), league: ucl)
        let villa = m.teams.first { $0.side.name == "Aston Villa" }!
        let lines = SportsHub.lineup(villa.formation, villa.starters).map { $0.map(\.name) }
        XCTAssertEqual(lines, [["Z. Suzuki"], ["I. Maatsen", "T. Mings", "V. Lindelöf", "T. Harwood-Bellis"], ["J. Gomes", "B. Kamara"],
                               ["J. McGinn", "J. Manzambi", "Alysson"], ["N. Jackson"]])
        let gala = m.teams.first { $0.side.name == "Galatasaray" }!
        XCTAssertEqual(SportsHub.lineup(gala.formation, gala.starters).map(\.count), [1, 4, 3, 3])
    }

    func testKitColoursAvoidAClash() {
        let m = SportsHub.parseSummary(fx("summary-soccer-ucl-pre-lineups.json"), league: ucl)
        let gala = m.teams.first { $0.side.name == "Galatasaray" }!.side
        let villa = m.teams.first { $0.side.name == "Aston Villa" }!.side
        let k = SportsHub.kitColours(gala, villa) // Villa away in their away colour
        XCTAssertEqual(k.home, "aa0031"); XCTAssertEqual(k.away, "000000")
        var whiteHome = gala; whiteHome.color = "ffffff"
        var whiteAway = villa; whiteAway.altColor = "fefefe"
        let k2 = SportsHub.kitColours(whiteHome, whiteAway) // both white: Villa wear their home colour
        XCTAssertEqual(k2.home, "ffffff"); XCTAssertEqual(k2.away, "660e36")
    }

    func testLineupWithoutFormationStillPlacesEveryone() {
        let ps = ["G", "LB", "CD", "RB", "CM", "F"].enumerated().map { i, p in
            HubPlayer(jersey: "\(i)", name: p, position: p, starter: true, place: i + 1, subbedIn: false, subbedOut: false)
        }
        let lines = SportsHub.lineup(nil, ps)
        XCTAssertEqual(lines.flatMap { $0 }.count, 6)
        XCTAssertEqual(lines[0][0].position, "G")
    }

    func testStandingsAndTeams() {
        let t = SportsHub.parseStandings(fx("standings-eng1.json"))
        XCTAssertEqual(t.count, 1)
        XCTAssertEqual(t[0].rows.count, 20)
        XCTAssertEqual(t[0].rows[0].rank, 1)
        XCTAssertEqual(SportsHub.parseTeams(fx("teams-eng1.json")).count, 20)
    }

    func testFavouriteTeamBeatsFollowedLeague() {
        let games = SportsHub.parseScoreboard(fx("scoreboard-soccer-eng2-20261124.json"), league: eng2) + SportsHub.parseScoreboard(fx("scoreboard-soccer-ucl-20261124.json"), league: ucl)
        let (fav, rest) = SportsHub.favouritesFirst(games, teams: [SportsHub.favouriteKey(.football, "362", "Aston Villa")], leagues: ["soccer/eng.1", "soccer/eng.2"])
        XCTAssertEqual(fav.first?.id, "401915300") // UCL: not a followed league, but Villa are playing
        XCTAssertEqual(fav.count, 9)
        XCTAssertFalse(rest.contains { $0.league == eng2 })
        XCTAssertFalse(rest.contains { $0.id == "401915300" })
    }

    func testFinishedTeamGameLeavesFavouritesWhenResultsOff() {
        let games = SportsHub.parseScoreboard(fx("scoreboard-soccer-eng2-20261124.json"), league: eng2) + SportsHub.parseScoreboard(fx("scoreboard-soccer-ucl-20261124.json"), league: ucl)
        let villa: Set = [SportsHub.favouriteKey(.football, "362", "Aston Villa")]
        let list = games.map { g -> HubGame in var g = g; if g.id == "401915300" { g.state = .post }; return g }
        XCTAssertTrue(SportsHub.favouritesFirst(list, teams: villa, leagues: [], teamResults: true).favourites.contains { $0.id == "401915300" })
        XCTAssertTrue(SportsHub.favouritesFirst(list, teams: villa, leagues: [], teamResults: false).rest.contains { $0.id == "401915300" })
    }

    func testEventChannelNamesNameBothTeams() {
        let wolves = HubSide(id: "380", name: "Wolverhampton Wanderers", short: "Wolves", abbr: "WOL", logo: nil, score: nil)
        let leeds = HubSide(id: "357", name: "Leeds United", short: "Leeds", abbr: "LEE", logo: nil, score: nil)
        XCTAssertTrue(SportsHub.titleNamesGame("UK| EPL 03: Wolves v Leeds 20:00", wolves, leeds))
        XCTAssertFalse(SportsHub.titleNamesGame("UK| Championship PPV 03", wolves, leeds))
    }

    func testProgrammeTitlesNameBothTeams() {
        let gala = HubSide(id: "1", name: "Galatasaray", short: "Galatasaray", abbr: "GAL", logo: nil, score: nil)
        let villa = HubSide(id: "362", name: "Aston Villa", short: "Aston Villa", abbr: "AVL", logo: nil, score: nil)
        XCTAssertTrue(SportsHub.titleNamesGame("Live: Galatasaray v Aston Villa", gala, villa))
        // The title names only the competition, the description the teams.
        XCTAssertFalse(SportsHub.titleNamesGame("Live UEFA Champions League", gala, villa))
        XCTAssertTrue(SportsHub.titleNamesGame("Live UEFA Champions League Galatasaray v Aston Villa (Kick-off 5.45pm). Coverage of the league phase match from Rams Park.", gala, villa))
        XCTAssertTrue(SportsHub.titleNamesGame("UEFA Champions League - Galatasaray vs Aston Villa FC", gala, villa))
        XCTAssertEqual(SportsHub.gameMatch("Live UEFA Champions League Galatasaray v Aston Villa (Kick-off 5.45pm). Coverage of the league phase match from Rams Park.", gala, villa), 0)
        XCTAssertEqual(SportsHub.gameMatch("UEFA Champions League - Galatasaray vs Aston Villa FC", gala, villa), 0)
        XCTAssertEqual(SportsHub.gameMatch("UCL: Aston Villa @ Galatasaray", gala, villa), 0)
        // A goals show names the game among others, so it ranks below the match itself.
        XCTAssertEqual(SportsHub.gameMatch("Live: UEFA Champions League Goals Show Xtra Coverage of all the goals from Tuesday's fixtures, including Manchester City v Napoli, Arsenal v Borussia Dortmund, and Galatasaray v Aston Villa.", gala, villa), 1)
        XCTAssertEqual(SportsHub.gameMatch("Galatasaray host Aston Villa in Istanbul", gala, villa), 1)
        XCTAssertFalse(SportsHub.titleNamesGame("Aston Villa: Season Review", gala, villa))
        let utd = HubSide(id: "360", name: "Manchester United", short: "Man United", abbr: "MUN", logo: nil, score: nil)
        let spurs = HubSide(id: "367", name: "Tottenham Hotspur", short: "Tottenham", abbr: "TOT", logo: nil, score: nil)
        XCTAssertTrue(SportsHub.titleNamesGame("Live PL: Man Utd v Spurs", utd, spurs))
        XCTAssertTrue(SportsHub.titleNamesGame("Brighton & Hove Albion v Man Utd", HubSide(id: "331", name: "Brighton & Hove Albion", short: "Brighton", abbr: "BHA", logo: nil, score: nil), utd))
    }

    func testKeyEventsNewestFirst() {
        let ev = SportsHub.parseSummary(fx("summary-soccer-eng2-post.json"), league: eng2).events
        XCTAssertEqual(ev.first?.kind, .fulltime)
        XCTAssertEqual(ev.last?.kind, .kickoff)
        XCTAssertEqual(ev.filter { $0.kind == .goal }.count, 2)
        XCTAssertFalse(ev.contains { $0.who.isEmpty && $0.kind == .sub })
        let sub = ev.last { $0.kind == .sub }! // the first substitution of the game
        XCTAssertEqual(sub.who, ["Kuryu Matsuki", "Cameron Bragg"])
        XCTAssertEqual(sub.minute, "45'")
        let lastGoal = ev.first { $0.kind == .goal }!
        XCTAssertEqual(lastGoal.minute, "90'+5'"); XCTAssertEqual(lastGoal.teamId, "376"); XCTAssertEqual(lastGoal.who.first, "Divin Mubama")
    }

    func testF1WeekendIsOneGamePerSession() {
        let sessions = SportsHub.parseRacing(fx("scoreboard-f1-20261121.json"), league: f1)
        XCTAssertEqual(sessions.map { $0.race!.session }, [.fp1, .fp2, .fp3, .qualifying, .race])
        let race = sessions.last!
        XCTAssertEqual(race.race?.gp, "Las Vegas Grand Prix")
        XCTAssertEqual(race.state, .post)
        XCTAssertEqual(race.race?.order.first?.name, "Max Verstappen")
        XCTAssertTrue(race.has("racing:106893:Mercedes"))
        XCTAssertFalse(race.has("soccer:362:Aston Villa"))
    }

    func testGpNameDropsTheSponsor() {
        XCTAssertEqual(SportsHub.gpName("Qatar Airways Qatar Grand Prix"), "Qatar Grand Prix")
        XCTAssertEqual(SportsHub.gpName("MSC Cruises São Paulo Grand Prix"), "São Paulo Grand Prix")
        XCTAssertEqual(SportsHub.gpName("Mexico City Grand Prix"), "Mexico City Grand Prix")
        XCTAssertEqual(SportsHub.gpName("Monaco Grand Prix"), "Monaco Grand Prix")
        XCTAssertEqual(SportsHub.gpName("Gulf Air Bahrain Grand Prix in Malaysia"), "Bahrain Grand Prix in Malaysia")
    }

    func testRaceMatchKnowsTheSession() {
        let r = HubRace(gp: "Qatar Grand Prix", session: .qualifying, place: ["qatar", "lusail"], order: [])
        XCTAssertEqual(SportsHub.raceMatch("Formula 1: Qatar Grand Prix Qualifying", r), 0)
        XCTAssertEqual(SportsHub.raceMatch("F1: Qatar Grand Prix", r), 1)
        XCTAssertNil(SportsHub.raceMatch("F1: Qatar Grand Prix Sprint Qualifying", r))
        XCTAssertNil(SportsHub.raceMatch("Formula 1: Qatar Grand Prix - Race", r))
        XCTAssertNil(SportsHub.raceMatch("Formula 1: Las Vegas Grand Prix Qualifying", r))
        XCTAssertNil(SportsHub.raceMatch("Qatar v Oman", r))
        var race = r; race.session = .race
        XCTAssertEqual(SportsHub.raceMatch("Formula 1: Qatar GP Race", race), 0)
        var sq = r; sq.session = .sprintQualifying
        XCTAssertEqual(SportsHub.raceMatch("F1 Sprint Qualifying Lusail", sq), 0)
    }

    func testF1DriversAndTeams() {
        let teams = SportsHub.parseDriverTeams(fx("jolpica-driverstandings.json"))
        XCTAssertGreaterThanOrEqual(teams.count, 20)
        let race = SportsHub.parseRacing(fx("scoreboard-f1-20261121.json"), league: f1).last!.race!
        XCTAssertGreaterThanOrEqual(race.order.filter { SportsHub.driverTeam($0, teams) != nil }.count, 20)
        XCTAssertTrue(SportsHub.sameTeam("Haas F1 Team", "Haas")); XCTAssertTrue(SportsHub.sameTeam("RB F1 Team", "Racing Bulls"))
        XCTAssertFalse(SportsHub.sameTeam("Red Bull", "Racing Bulls"))
        let tables = SportsHub.parseStandings(fx("standings-f1.json"))
        XCTAssertEqual(tables.count, 2)
        XCTAssertFalse((tables[0].rows.first?.stats["championshipPts"] ?? "").isEmpty)
    }

    func testUsualEndIsKickOffPlusTheSportsLength() {
        let g = SportsHub.parseScoreboard(fx("scoreboard-soccer-ucl-20261124.json"), league: ucl).first!
        XCTAssertEqual(SportsHub.usualEnd(g), g.start + 115 * 60_000)
        let race = SportsHub.parseRacing(fx("scoreboard-f1-20261121.json"), league: f1)
        XCTAssertEqual(SportsHub.usualEnd(race.first!), race.first!.start + 60 * 60_000) // practice
        XCTAssertEqual(SportsHub.usualEnd(race.last!), race.last!.start + 120 * 60_000)
    }

    /// ESPN's "CSU Craiova" is "Universitatea Craiova" in the guide and event channel names.
    func testClubsMatchOnTheirDistinctiveLastWord() {
        let brighton = HubSide(id: "331", name: "Brighton & Hove Albion", short: "Brighton", abbr: "BHA", logo: nil, score: nil)
        let craiova = HubSide(id: "2", name: "CSU Craiova", short: "CSU Craiova", abbr: "CRA", logo: nil, score: nil)
        XCTAssertEqual(SportsHub.gameMatch("Brighton vs. Universitatea Craiova", brighton, craiova), 0)
        XCTAssertEqual(SportsHub.gameMatch("Live UEFA Conference League Brighton v Universitatea Craiova (Kick-off 5.45pm).", brighton, craiova), 0)
        // Generic last words stay out: "Leeds United" must not match any "... United".
        let leeds = HubSide(id: "357", name: "Leeds United", short: "Leeds United", abbr: "LEE", logo: nil, score: nil)
        XCTAssertNil(SportsHub.gameMatch("Brighton v Newcastle United", brighton, leeds))
        XCTAssertNil(SportsHub.gameMatch("Brighton v Aston Villa", brighton, craiova))
    }

    func testLevelScoreSettledOnPenaltiesIsADraw() {
        XCTAssertEqual(SportsHub.formResult("L", "1-1"), "D") // lost the shoot-out
        XCTAssertEqual(SportsHub.formResult("W", "2 - 2"), "D")
        XCTAssertEqual(SportsHub.formResult("L", "0-1"), "L")
        XCTAssertEqual(SportsHub.formResult("W", ""), "W")
    }

    func testGolfIsALeaderboardAndUfcACardOfFights() {
        let golfs = SportsHub.parseGolf(fx("scoreboard-golf-lpga.json"), league: SportsHub.league(id: "golf/lpga")!)
        XCTAssertEqual(golfs.count, 1)
        let golf = golfs[0], r = golf.race!
        XCTAssertEqual(r.gp, "CME Group Tour Championship")
        XCTAssertEqual(golf.state, .post)
        XCTAssertEqual(r.order.first?.name, "Jeeno Thitikul")
        XCTAssertEqual(r.order.first?.score, "-24")
        XCTAssertEqual(SportsHub.golfMatch("Live Golf: CME Group Tour Championship", r), 0)
        XCTAssertEqual(SportsHub.golfMatch("LPGA Tour Golf highlights", r), 1)
        XCTAssertNil(SportsHub.golfMatch("CME Group news", r))
        let fights = SportsHub.parseFights(fx("scoreboard-ufc.json"), league: SportsHub.league(id: "mma/ufc")!)
        XCTAssertEqual(fights.count, 14)
        XCTAssertTrue(fights.allSatisfy { !$0.home.name.isEmpty && !$0.away.name.isEmpty && $0.home.logo != nil })
        XCTAssertEqual(fights.first?.leagueName, "UFC Fight Night: Adesanya vs Magomedov")
    }

    // --- Swift-side extras ---

    func testNormTeamAndHelpers() {
        XCTAssertEqual(SportsHub.normTeam("Brighton & Hove Albion FC"), "brighton and hove albion")
        XCTAssertEqual(SportsHub.normTeam("Atlético-Madrid: CF"), "atletico madrid")
        XCTAssertEqual(SportsHub.normTeam("Nott'm Forest"), "nott'm forest")
        XCTAssertEqual(SportsHub.teamNames(HubSide(id: "2", name: "CSU Craiova", short: "CSU Craiova", abbr: "", logo: nil, score: nil)), ["csu craiova", "craiova"])
        XCTAssertEqual(SportsHub.favouriteName("soccer:362:Aston Villa: The Villans"), "Aston Villa: The Villans")
        XCTAssertEqual(SportsHub.favouriteTeamKey("soccer:362:Aston Villa"), "soccer:362")
        XCTAssertEqual(SportsHub.smallLogo("https://a.espncdn.com/i/teamlogos/soccer/500/362.png"),
                       "https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/362.png&w=96&h=96")
        XCTAssertEqual(SportsHub.smallLogo("https://example.com/x.png"), "https://example.com/x.png")
        XCTAssertEqual(SportsHub.time("2026-11-24T17:45Z"), ms("2026-11-24T17:45:00Z"))
        XCTAssertEqual(SportsHub.time("2026-11-24T18:45:30+01:00"), ms("2026-11-24T17:45:30Z"))
        XCTAssertEqual(SportsHub.time("2026-11-24T17:45:00.250Z"), ms("2026-11-24T17:45:00Z") + 250)
        XCTAssertNil(SportsHub.time("x"))
        XCTAssertEqual(EspnHubClient.javaHash("hello"), 99162322) // "hello".hashCode() on the JVM
        XCTAssertEqual(HubDay(year: 2026, month: 3, day: 1).adding(days: -1), HubDay(year: 2026, month: 2, day: 28))
        XCTAssertEqual(HubDay(year: 2026, month: 11, day: 24).basic, "20261124")
    }
}
