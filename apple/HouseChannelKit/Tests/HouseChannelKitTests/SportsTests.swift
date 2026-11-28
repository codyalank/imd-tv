import XCTest
@testable import HouseChannelKit

/// Same behaviour as the Android SportsTicker (ScoreFetcher + TickerService.buildScores/buildLines).
final class SportsTests: XCTestCase {
    // trimmed real ESPN NFL scoreboard (2026-11-26): CHI@DET pre with DraftKings odds, GB@LAR final,
    // and the CHI@DET game edited to live with CHI in possession
    static let fixture = #"{"events":[{"id":"401873081","date":"2026-11-26T18:00Z","status":{"type":{"state":"pre","shortDetail":"11/26 - 1:00 PM EST"}},"competitions":[{"competitors":[{"homeAway":"home","score":"0","winner":false,"team":{"id":"8","abbreviation":"DET","shortDisplayName":"Lions"}},{"homeAway":"away","score":"0","winner":false,"team":{"id":"3","abbreviation":"CHI","shortDisplayName":"Bears"}}],"odds":[{"provider":{"name":"DraftKings"},"overUnder":56.5,"spread":1.5,"moneyline":{"home":{"close":{"odds":"-101"},"open":{"odds":"-135"}},"away":{"close":{"odds":"-116"},"open":{"odds":"+114"}}},"pointSpread":{"home":{"close":{"line":"+1.5","odds":"-117"},"open":{"line":"-2.5","odds":"-110"}},"away":{"close":{"line":"-1.5","odds":"-103"},"open":{"line":"+2.5","odds":"-110"}}}}]}]},{"id":"401873079","date":"2026-11-26T01:00Z","status":{"type":{"state":"post","shortDetail":"Final"}},"competitions":[{"competitors":[{"homeAway":"home","score":"26","winner":true,"team":{"id":"14","abbreviation":"LAR","shortDisplayName":"Rams"}},{"homeAway":"away","score":"13","winner":false,"team":{"id":"9","abbreviation":"GB","shortDisplayName":"Packers"}}]}]},{"id":"live1","date":"2026-11-26T18:00Z","status":{"type":{"state":"in","shortDetail":"3rd - 4:12"}},"competitions":[{"competitors":[{"homeAway":"home","score":"17","winner":false,"team":{"id":"8","abbreviation":"DET","shortDisplayName":"Lions"}},{"homeAway":"away","score":"10","winner":false,"team":{"id":"3","abbreviation":"CHI","shortDisplayName":"Bears"}}],"situation":{"possession":"3","shortDownDistanceText":"2nd & 7 at DET 35"}}]}]}"#
    let nfl = League.byKey("nfl")!
    let tz = TimeZone(identifier: "America/Chicago")!

    func games() throws -> [Game] { try ESPN.parse(Data(Self.fixture.utf8), league: nfl) }

    func testParse() throws {
        let g = try games()
        XCTAssertEqual(g.count, 3)
        let pre = g[0]
        XCTAssertEqual([pre.awayAbbr, pre.homeAbbr, pre.state], ["CHI", "DET", "pre"])
        XCTAssertEqual(pre.startMs, 1_795_716_000_000)                  // 2026-11-26T18:00Z, no seconds
        XCTAssertTrue(pre.hasOdds)
        XCTAssertEqual(pre.homeSpread, "+1.5"); XCTAssertEqual(pre.awaySpread, "-1.5")
        XCTAssertEqual(pre.homeSpreadOpen, "-2.5")
        XCTAssertEqual(pre.homeML, "-101"); XCTAssertEqual(pre.awayML, "-116")
        XCTAssertEqual(pre.total, "56.5"); XCTAssertEqual(pre.provider, "DraftKings")
        XCTAssertEqual([g[1].awayScore, g[1].homeScore, g[1].detail], ["13", "26", "Final"])
        XCTAssertTrue(g[1].homeWin)
        let live = g[2]
        XCTAssertEqual(live.state, "in"); XCTAssertTrue(live.awayPoss); XCTAssertFalse(live.homePoss)
        XCTAssertEqual(live.situation, "2nd & 7 at DET 35")
    }

    func testComposeOrdersLiveUpcomingFinalAndFilters() throws {
        let g = try games()
        let c = Board.compose(today: g, filter: TickerFilter())
        XCTAssertEqual(c.games.map(\.state), ["in", "pre", "post"])
        XCTAssertEqual(c.live, 1)
        XCTAssertEqual(c.lines.map(\.id), ["401873081"])
        XCTAssertEqual(Board.compose(today: g, filter: TickerFilter(hideFinal: true)).games.count, 2)
        let favOnly = Board.compose(today: g, filter: TickerFilter(favs: ["GB"], favOnly: true))
        XCTAssertEqual(favOnly.games.map(\.homeAbbr), ["LAR"])
        // favOnly with no favourites set shows everything (Android: favOnly && !favs.isEmpty)
        XCTAssertEqual(Board.compose(today: g, filter: TickerFilter(favOnly: true)).games.count, 3)
    }

    func testTomorrowOddsAddedOnceForLines() throws {
        let g = try games()
        var t = g[0]; t.id = "tmrw"; t.startMs += 86_400_000
        let c = Board.compose(today: g, tomorrow: [g[0], t], filter: TickerFilter())
        XCTAssertEqual(c.lines.map(\.id), ["401873081", "tmrw"])
    }

    func testLedScoresRow() throws {
        let g = try games()
        let now = Date(timeIntervalSince1970: 1_795_700_000)          // same day in Chicago
        let s = Board.scores([g[2], g[0]], favs: ["DET"], led: true, now: now, tz: tz)
        XCTAssertEqual(s.map(\.text), ["NFL", " ", "CHI \u{25C0}", " 10", "  ", "*DET", " 17", "  3RD - 4:12",
                                       "  2ND & 7 AT DET 35", "   \u{2022}   ",
                                       "NFL", " ", "CHI", " @ ", "*DET", "  12:00P", "   \u{2022}   "])
        XCTAssertEqual(s[0].badge, nfl.color); XCTAssertEqual(s[0].color, nfl.led)
        XCTAssertEqual(s[6].color, Board.ledGreen)                     // DET leads
        XCTAssertEqual(s[5].color, Board.ledFav)                       // favourite
        XCTAssertEqual(s[7].color, Board.ledRed)                       // live detail
    }

    func testClassicScoresRow() throws {
        let g = try games()
        let s = Board.scores([g[1]], favs: ["GB"], led: false, tz: tz)
        XCTAssertEqual(s.map(\.text), ["NFL", " ", "\u{2605}GB", " 13", "  ", "LAR", " 26", "  Final", "      "])
        XCTAssertEqual(s[6].color, Board.gold)                         // winner
    }

    func testLinesRow() throws {
        let g = try games()
        let now = Date(timeIntervalSince1970: 1_795_600_000)          // day before
        let s = Board.lines([g[0]], favs: [], now: now, tz: tz)
        XCTAssertEqual(s.map(\.text), ["NFL", " ", "CHI", " -1.5", " -116", "  ", "DET", " +1.5", "\u{25B2}", " -101",
                                       "  O/U ", "56.5", "  THU 12:00P", "   \u{2022}   ", "ODDS: DRAFTKINGS", "   \u{2022}   "])
        XCTAssertEqual(s[3].color, Board.ledRed); XCTAssertEqual(s[7].color, Board.ledGreen)
    }

    func testFavsParsing() {
        XCTAssertEqual(TickerFilter.favs(" kc, DAL  lal,,"), ["KC", "DAL", "LAL"])
    }
}
