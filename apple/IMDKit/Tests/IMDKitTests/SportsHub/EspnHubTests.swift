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
        XCTAssertTrue(cricket.allSatisfy { Int($0.series ?? "") != nil }) // the match page 404s on "header" (#70)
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

    // MARK: 1.1.0 (#68, #70, #87, #89)

    func testNascarAndSportKeys() {
        let cup = HubRace(gp: "NASCAR Cup Series at Miami", session: .race, place: ["miami"], order: [])
        XCTAssertEqual(SportsHub.nascarMatch("NASCAR Cup Series: Miami", cup), 0)
        XCTAssertEqual(SportsHub.nascarMatch("Live NASCAR", cup), 1)
        XCTAssertNil(SportsHub.nascarMatch("NASCAR Truck Series: Miami", cup))
        XCTAssertNil(SportsHub.nascarMatch("Miami Dolphins", cup))
        XCTAssertEqual(SportsHub.league(id: "nascar/nascar-premier")!.sport.path, "racing")
        XCTAssertEqual(HubSport.allCases.map(\.key), BSettings.allSportKeys) // the order and keys Android syncs
    }

    /// Shapes as TheSportsDB returned them (2026-11-30), trimmed.
    func testSportsDbEventsBecomeGames() { // #68
        func day(_ id: String, _ e: String, _ now: String) -> [HubGame] {
            SportsHub.parseSportsDb(raw("{\"events\":[\(e)]}"), league: SportsHub.league(id: id)!, now: ms(now))
        }
        let gp = day("motorsport/4407", #"{"idEvent":"1","strEvent":"Valencia GP","strTimestamp":"2026-11-29T13:00:00","strTime":"13:00:00","strStatus":"FT","strVenue":"Circuit Ricardo Tormo","strHomeTeam":null,"strResult":"1\t/Raul Fernandez\t\t/Trackhouse\t/40:46.900\r\n2\t/Marc Marquez\t/Ducati"}"#, "2026-11-29T18:00:00Z").first!
        XCTAssertEqual(gp.state, .post)
        XCTAssertEqual(gp.race?.order.map(\.name), ["Raul Fernandez", "Marc Marquez"])
        XCTAssertEqual(SportsHub.sdbMatch("MotoGP: Valencia", gp), 0); XCTAssertEqual(SportsHub.sdbMatch("Moto GP review", gp), 1)
        XCTAssertNil(SportsHub.sdbMatch("Valencia v Betis", gp))
        let ball = #"{"idEvent":"2","strEvent":"A vs B","strTimestamp":"2026-12-06T15:00:00","strTime":"15:00:00","strStatus":"NS","strHomeTeam":"TBV Lemgo","strAwayTeam":"Bergischer HC","idHomeTeam":"7","idAwayTeam":"8","intHomeScore":null}"#
        XCTAssertEqual(["14:00", "15:30", "20:00"].map { day("handball/4533", ball, "2026-12-06T\($0):00Z").first!.state }, [.pre, .in, .post])
        let gaa = day("gaelic/5564", #"{"idEvent":"3","strEvent":"x","strTimestamp":"2026-07-26T14:30:00","strTime":"14:30:00","strStatus":"FT","strHomeTeam":"Kerry GAA Football","strAwayTeam":"Mayo GAA Football","intHomeScore":"1","intAwayScore":"1"}"#, "2026-07-27T00:00:00Z").first!
        XCTAssertEqual(gaa.home.name, "Kerry"); XCTAssertNil(gaa.home.score) // goals without points
        let fight = day("boxing/4445", #"{"idEvent":"4","strEvent":"Conah Walker vs Alexis Rocha","strTimestamp":"2026-12-05T00:00:00","strTime":"00:00:00","strStatus":null,"strHomeTeam":null}"#, "2026-12-05T12:00:00Z").first!
        XCTAssertEqual(fight.home.name, "Conah Walker"); XCTAssertEqual(fight.away.name, "Alexis Rocha")
        XCTAssertFalse(fight.timed); XCTAssertEqual(fight.state, .pre)
        XCTAssertTrue(SportsHub.parseSportsDb(raw(#"{"events":null}"#), league: SportsHub.league(id: "darts/4554")!).isEmpty)
    }

    func testCricketScoreSplitsFromItsOvers() { // #70
        func side(_ score: String?) -> HubSide { HubSide(id: "1", name: "A", short: "A", abbr: "A", logo: nil, score: score) }
        XCTAssertEqual(side("78 (23.2/50 ov, target 224)").shortScore, "78")
        XCTAssertEqual(side("78 (23.2/50 ov, target 224)").overs, "23.2/50 ov, target 224")
        XCTAssertEqual(side("250 & 123/3").shortScore, "250 & 123/3")
        XCTAssertEqual(side("2").overs, "")
        XCTAssertEqual(side(nil).shortScore, "")
    }

    func testATestMatchStaysOnTodayWhileItIsPlayed() { // #68
        let utc = TimeZone(identifier: "UTC")!
        let day = HubDay(year: 2026, month: 11, day: 27)
        func on(_ state: HubGameState, _ d: HubDay, _ today: HubDay) -> Bool {
            var g = SportsHub.parseCricket(fx("cricket-header.json"), league: SportsHub.league(id: "cricket/header")!).first!
            g.start = ms("2026-11-27T05:00:00Z"); g.state = state
            return SportsHub.cricketOn(g, day: d, today: today, utc)
        }
        XCTAssertTrue(on(.pre, day, day))
        XCTAssertTrue(on(.in, day.adding(days: 3), day.adding(days: 3)))
        XCTAssertFalse(on(.in, day.adding(days: 4), day.adding(days: 3))) // not tomorrow
        XCTAssertFalse(on(.post, day.adding(days: 3), day.adding(days: 3)))
    }

    func testTheSportsDbLimit() {
        var l = HubRequestLimit(max: 3, windowMs: 60_000)
        XCTAssertTrue((0...2).allSatisfy { l.take(1_000 * Int64($0)) })
        XCTAssertFalse(l.take(3_000))
        XCTAssertEqual(l.until, 60_001)
        XCTAssertFalse(l.take(59_000))
        XCTAssertTrue(l.take(60_500)) // the first is a minute old
        XCTAssertFalse(l.take(60_600))
        l.refused(100_000, seconds: 120)
        XCTAssertFalse(l.take(219_000))
        XCTAssertTrue(l.take(220_000))
    }

    private func at(_ iso: String, _ state: HubGameState = .pre, _ detail: String = "") -> HubGame {
        let s = HubSide(id: "1", name: "A", short: "A", abbr: "A", logo: nil, score: nil)
        return HubGame(id: iso, league: SportsHub.league(id: "handball/4533")!, leagueName: "X", leagueLogo: nil, start: ms(iso), state: state,
                       detail: detail, home: s, away: s, broadcasts: [])
    }

    func testTennisIsTheToursSinglesOfTheDay() {
        let utc = TimeZone(identifier: "UTC")!, d = HubDay(year: 2026, month: 9, day: 1)
        let men = SportsHub.parseTennis(fx("scoreboard-tennis.json"), league: SportsHub.league(id: "tennis/atp")!, day: d, utc)
        let women = SportsHub.parseTennis(fx("scoreboard-tennis.json"), league: SportsHub.league(id: "tennis/wta")!, day: d, utc)
        XCTAssertEqual(men.count, 3); XCTAssertEqual(women.count, 3)
        XCTAssertTrue(men.allSatisfy { m in !women.contains { $0.id == m.id } })
        XCTAssertTrue(men.allSatisfy {
            $0.state == .post && $0.home.logo != nil && $0.detail.range(of: #"^(\d+-\d+ ?)+$"#, options: .regularExpression) != nil
                && max(Int($0.home.score!)!, Int($0.away.score!)!) >= 2
        })
        XCTAssertEqual(men.first?.leagueName, "US Open · ATP")
        XCTAssertTrue(SportsHub.parseTennis(fx("scoreboard-tennis.json"), league: SportsHub.league(id: "tennis/atp")!, day: d.adding(days: 1), utc).isEmpty)
        XCTAssertEqual(SportsHub.tennisMatch("\(men[0].home.name) v \(men[0].away.name)", men[0]), 0)
        XCTAssertEqual(SportsHub.tennisMatch("Live Tennis: US Open", men[0]), 1); XCTAssertNil(SportsHub.tennisMatch("US Open golf", men[0]))
    }

    func testAFullSportsDbDayAsksForItsRounds() {
        func day(_ rounds: String...) -> JSONValue { raw("{\"events\":[" + rounds.map { "{\"intRound\":\"\($0)\",\"strSeason\":\"2026\"}" }.joined(separator: ",") + "]}") }
        XCTAssertEqual(SportsHub.sdbRounds(day("15", "15", "15")), [HubRound(round: "15", season: "2026")])
        XCTAssertEqual(SportsHub.sdbRounds(day("15", "15")), []) // not full
        XCTAssertTrue(SportsHub.roundPerEvent(SportsHub.sdbRounds(day("121", "122", "123")))) // boxing: a round per card
        XCTAssertFalse(SportsHub.roundPerEvent(SportsHub.sdbRounds(day("15", "15", "15"))))
        XCTAssertEqual(SportsHub.sdbRounds(day("0", "0", "0")), [])
        XCTAssertEqual(SportsHub.sdbRounds(raw(#"{"events":null}"#)), [])
    }

    func testSportsDbNextEventRulesDaysOut() {
        let d = HubDay(year: 2026, month: 12, day: 5)
        XCTAssertFalse(SportsHub.sdbMayPlay(raw(#"{"events":null}"#), day: d))
        XCTAssertFalse(SportsHub.sdbMayPlay(raw(#"{"events":[{"dateEvent":"2027-03-06"}]}"#), day: d))
        XCTAssertTrue(SportsHub.sdbMayPlay(raw(#"{"events":[{"dateEvent":"2026-12-07"}]}"#), day: d)) // its practice may be on the 5th
        XCTAssertTrue(SportsHub.sdbMayPlay(raw(#"{"events":[{"dateEvent":"2026-12-03"}]}"#), day: d))
        XCTAssertTrue(SportsHub.sdbMayPlay(raw(#"{"events":[{"dateEvent":null}]}"#), day: d))
    }

    func testSportsDbDaysKeepUnlessAScoreIsToCome() {
        let t = HubDay(year: 2026, month: 12, day: 5); let h: Int64 = 3_600_000
        XCTAssertEqual(SportsHub.sdbMaxAge(nil, day: t, today: t), 0)
        XCTAssertEqual(SportsHub.sdbMaxAge([], day: t, today: t), 6 * h)
        XCTAssertEqual(SportsHub.sdbMaxAge([at("2026-12-05T15:00:00Z")], day: t, today: t), h / 2)
        XCTAssertEqual(SportsHub.sdbMaxAge([at("2026-12-05T15:00:00Z", .post)], day: t, today: t), h / 2) // over by the clock, no result yet
        XCTAssertEqual(SportsHub.sdbMaxAge([at("2026-12-05T15:00:00Z", .post, "FT")], day: t, today: t), 6 * h)
        XCTAssertEqual(SportsHub.sdbMaxAge([at("2026-12-06T15:00:00Z")], day: t.adding(days: 1), today: t), 6 * h)
        XCTAssertEqual(SportsHub.sdbMaxAge([], day: t.adding(days: -2), today: t), .max)
    }

    func testGamesAfterMidnightAreInEspnsDayBefore() {
        func l(_ id: String) -> HubLeague { SportsHub.league(id: id)! }
        XCTAssertTrue(SportsHub.startsTheDayBefore(l("basketball/nba"), offsetHours: 0)); XCTAssertTrue(SportsHub.startsTheDayBefore(l("soccer/usa.1"), offsetHours: 0))
        XCTAssertFalse(SportsHub.startsTheDayBefore(l("soccer/eng.1"), offsetHours: 0)); XCTAssertTrue(SportsHub.startsTheDayBefore(l("soccer/eng.1"), offsetHours: 10))
        XCTAssertFalse(SportsHub.startsTheDayBefore(l("tennis/atp"), offsetHours: 10)); XCTAssertFalse(SportsHub.startsTheDayBefore(l("handball/4533"), offsetHours: 10))
        let now = ms("2026-12-05T00:40:00Z")
        XCTAssertEqual(SportsHub.spillMaxAge([at("2026-12-05T00:30:00Z", .in)], now: now), 0)
        XCTAssertEqual(SportsHub.spillMaxAge([at("2026-12-05T00:41:00Z")], now: now), 0)
        XCTAssertEqual(SportsHub.spillMaxAge([at("2026-12-05T03:00:00Z")], now: now), 30 * 60_000)
        XCTAssertEqual(SportsHub.spillMaxAge([at("2026-12-05T00:10:00Z", .post)], now: now), 6 * 3_600_000)
    }

    func testLeaguesAreUniqueAndEveryRegionHasAName() {
        XCTAssertEqual(SportsHub.leagues.count, Set(SportsHub.leagues.map(\.id)).count)
        // The team picker and the tables list them without their country.
        let byName = Dictionary(grouping: SportsHub.leagues, by: { "\($0.sport.key)|\($0.name)" })
        XCTAssertEqual(byName.filter { $0.value.count > 1 }.map(\.key), [])
        let named: Set<HubRegion> = [.none, .england, .scotland, .europe, .asia, .international]
        XCTAssertTrue(HubRegion.allCases.allSatisfy { named.contains($0) || $0.country != nil })
    }

    func testCricketPanelLeavesYouthAndClubsOut() {
        let games = SportsHub.parseCricketPanel(fx("cricket-panel.json"), league: SportsHub.league(id: "cricket/header")!)
        XCTAssertEqual(games.map(\.home.name), ["Namibia", "South Africa", "Baroda"]) // internationals first
        XCTAssertEqual(games.first?.series, "21320")
        XCTAssertEqual(games.first?.leagueName, "ICC Cricket World Cup Qualifier Play-off")
    }

    func testOnlySomeSportsKickOff() {
        XCTAssertEqual(HubSport.allCases.filter(SportsHub.kicksOff), [.football, .americanFootball, .rugby, .rugbyLeague])
        XCTAssertFalse(SportsHub.hasTeams(SportsHub.league(id: "tennis/atp")!)); XCTAssertFalse(SportsHub.hasTeams(SportsHub.league(id: "darts/4554")!))
        XCTAssertTrue(SportsHub.hasTeams(SportsHub.league(id: "australian-football/afl")!))
        XCTAssertEqual(SportsHub.tableCell("percentage", "137.200"), "137.2") // 12cdd79: AFL's percentage fits its column
        XCTAssertEqual(SportsHub.tableCell("points", "137.200"), "137.200")
    }
}
