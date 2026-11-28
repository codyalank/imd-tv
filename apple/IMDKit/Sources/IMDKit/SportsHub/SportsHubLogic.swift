import Foundation

// Pure parts of ui/sports/SportsViewModel.kt, SportsScreen.kt and RaceUi.kt: which sport and leagues a day shows, the favourites'
// hero cards, how long to wait before the next refresh, and how a guide programme or channel name is scored for Where to watch.

/// The SportsHub settings the logic reads (AppSettings' sports* fields on Android).
public struct HubPrefs: Sendable, Hashable {
    /// Sport keys (HubSport.key) Change sport cycles through.
    public var sports: Set<String>
    /// The sport SportsHub shows.
    public var sport: String
    /// Followed competitions (HubLeague.id).
    public var leagues: Set<String>
    /// Favourite teams, "soccer:362:Aston Villa".
    public var teams: Set<String>
    /// A favourite team's finished game still counts as a favourite.
    public var teamResults: Bool
    /// "Match TV language": Where to watch leaves out channels named for another language.
    public var matchTvLanguage: Bool
    public init(sports: Set<String> = Set(HubSport.allCases.map(\.key)), sport: String = "soccer", leagues: Set<String> = [],
                teams: Set<String> = [], teamResults: Bool = false, matchTvLanguage: Bool = false) {
        self.sports = sports; self.sport = sport; self.leagues = leagues; self.teams = teams; self.teamResults = teamResults; self.matchTvLanguage = matchTvLanguage
    }
}

public enum HubPage: String, CaseIterable, Sendable { case games, teams, leagues, standings, settings }

extension SportsHub {
    /// The sport shown: the chosen one if switched on, else the first switched on, else football.
    public static func sport(_ p: HubPrefs) -> HubSport {
        HubSport.allCases.first { $0.key == p.sport && p.sports.contains($0.key) } ?? HubSport.allCases.first { p.sports.contains($0.key) } ?? .football
    }

    public static func leagues(_ s: HubSport) -> [HubLeague] { leagues.filter { $0.sport == s } }

    /// The leagues whose games a day shows: opt-in ones only when followed.
    public static func dayLeagues(_ s: HubSport, _ p: HubPrefs) -> [HubLeague] { leagues(s).filter { !$0.optIn || p.leagues.contains($0.id) } }

    /// The Standings page's competitions: the followed ones with a table, else every one with a table.
    public static func standingsLeagues(_ s: HubSport, _ p: HubPrefs) -> [HubLeague] {
        let all = leagues(s).filter { $0.sport != .cricket && $0.table }
        let followed = all.filter { p.leagues.contains($0.id) }
        return followed.isEmpty ? all : followed
    }

    /// The column shown bold in a sport's table ("points", "championshipPts", "winPercent"); nil = none.
    public static func boldColumn(_ s: HubSport) -> Int? {
        tableColumns(s).firstIndex { $0 == "points" || $0 == "championshipPts" || $0 == "winPercent" }
    }

    /// Favourite teams' games: each gets the big card at the top of the favourites box.
    public static func heroes(_ list: [HubGame], _ p: HubPrefs) -> [HubGame] {
        let keys = p.teams.map(favouriteTeamKey)
        return favouritesFirst(list, teams: p.teams, leagues: [], teamResults: p.teamResults).favourites
            .filter { g in keys.contains(where: g.has) && (p.teamResults || g.state != .post) }
    }

    /// The favourites panel for the prefs (favourite teams' games, then followed leagues'), and the rest.
    public static func favourites(_ list: [HubGame], _ p: HubPrefs) -> (favourites: [HubGame], rest: [HubGame]) {
        favouritesFirst(list, teams: p.teams, leagues: p.leagues, teamResults: p.teamResults)
    }

    /// Hero games whose lineups are worth asking for: before kick-off, from 90 min out, not yet known to be out. F1 has none.
    public static func lineupsDue(_ heroes: [HubGame], lineupsOut: [String: Bool], now: Int64) -> [HubGame] {
        heroes.filter { $0.race == nil && $0.state == .pre && now >= $0.start - 90 * 60_000 && lineupsOut[$0.id] != true }
    }

    /// When lineups come out: 75 min before kick-off in UEFA competitions, 60 elsewhere.
    public static func lineupsAt(_ g: HubGame) -> Int64 { g.start - (g.league.slug.hasPrefix("uefa.") ? 75 : 60) * 60_000 }

    /// Day refresh: every 60 s with a live game (or offline), more often while a favourite's lineups are due, else at the
    /// next kick-off (+30 s), at most 15 min. [got]: whether this refresh answered.
    public static func pollDelayMs(got: Bool, games list: [HubGame], heroes: [HubGame], lineupsOut: [String: Bool], now: Int64) -> Int64 {
        let nextKickOff = list.filter { $0.state == .pre && $0.start > now }.map(\.start).min()
        if !got { return 60_000 }
        if list.contains(where: { $0.state == .in }) { return 60_000 }
        if heroes.contains(where: { $0.state == .pre && now >= $0.start - 90 * 60_000 && lineupsOut[$0.id] != true }) {
            return min(5 * 60_000, nextKickOff.map { max($0 - now + 30_000, 60_000) } ?? 5 * 60_000)
        }
        if let n = nextKickOff { return min(max(n - now + 30_000, 60_000), 15 * 60_000) }
        return 15 * 60_000
    }

    /// Match page refresh: 60 s live; before kick-off wake at kick-off (1–15 min); after, 15 min.
    public static func matchPollDelayMs(_ shown: HubGame, now: Int64) -> Int64 {
        switch shown.state {
        case .in: return 60_000
        case .pre: return min(max(shown.start - now + 30_000, 60_000), 15 * 60_000)
        case .post: return 15 * 60_000
        }
    }

    /// Nothing left to watch: an hour after the game ended (finished, and an hour past its usual end).
    public static func over(_ g: HubGame, now: Int64) -> Bool { g.state == .post && now > usualEnd(g) + 3_600_000 }

    // MARK: Where to watch (the guide search itself lives with the channel search, outside this module area)

    /// The words to search the guide and channel names for: golf's tournament, F1's weekend, else the home team's names.
    public static func watchQueries(_ g: HubGame) -> [String] {
        if g.league.sport == .golf, let r = g.race { return ["golf"] + r.place.sorted() }
        if g.race != nil { return ["formula 1", "f1", "grand prix"] }
        return teamNames(g.home)
    }

    /// How well a programme's title + description (or an event channel's name) names [g]: nil = not at all, 0 best.
    public static func watchStrength(_ text: String, _ g: HubGame) -> Int? {
        if g.league.sport == .golf, let r = g.race { return golfMatch(text, r) }
        if let r = g.race { return raceMatch(text, r) }
        return gameMatch(text, g.home, g.away)
    }

    /// Two copies of a channel name can be the same channel unless both name a country and they differ ("VIP:" names none).
    public static func sameCountry(_ a: String?, _ b: String?) -> Bool { a == nil || b == nil || a == b }

    /// 0 = the TV's country, 1 = its language, 2 = elsewhere ([country] from the channel's name or category).
    public static func placeRank(country: String?, home: String?, countryLanguage: String?, tvLanguage: String?) -> Int {
        if let country, country == home { return 0 }
        return countryLanguage == tvLanguage ? 1 : 2
    }

    /// Where to watch, best first: the game as the only fixture named; then on now (not a show starting soon); then the
    /// TV's country, language; then the earliest start.
    public static func rankWatch<T>(_ hits: [(item: T, match: Int, start: Int64, place: Int)], now: Int64) -> [T] {
        hits.hubStableSorted { a, b in
            (a.match, a.start > now ? 1 : 0, a.place, a.start) < (b.match, b.start > now ? 1 : 0, b.place, b.start)
        }.map(\.item)
    }

    // MARK: F1 (RaceUi.kt)

    /// The followed F1 teams' names ("racing:106893:Mercedes" → "Mercedes").
    public static func followedF1Teams(_ favs: some Collection<String>) -> [String] { favs.filter { $0.hasPrefix("racing:") }.map(favouriteName) }

    /// The followed teams' drivers in this session: "K. Antonelli P1" once it has run, else just their names
    /// (from [teams]: ESPN lists no drivers before a session).
    public static func followedDrivers(_ g: HubGame, favs: some Collection<String>, teams: [HubDriverTeam]) -> [String] {
        let mine = followedF1Teams(favs)
        // Teams are matched by surname: only F1 has them (a golfer could share a driver's name).
        if mine.isEmpty || g.league.sport != .f1 { return [] }
        let order = g.race?.order ?? []
        if g.state == .pre || order.isEmpty { return teams.filter { t in mine.contains { sameTeam($0, t.team) } }.map(\.name) }
        return order.enumerated().compactMap { i, d in
            guard let t = driverTeam(d, teams), mine.contains(where: { sameTeam($0, t.team) }) else { return nil }
            return "\(d.short) P\(i + 1)"
        }
    }

    /// "1. J. Thitikul -24": golf adds the to-par score.
    public static func withScore(_ name: String, _ d: HubDriver) -> String { d.score.map { "\(name) \($0)" } ?? name }
}

#if canImport(Combine)
import Combine

/// SportsHub's view model (port of SportsViewModel without the channel lookup and Compose bits). The screen owns the
/// polling tasks: run `pollDay()` / `pollMatch(_:)` in a `.task {}` so leaving the screen cancels them.
@MainActor
public final class SportsHubModel: ObservableObject {
    public let client: EspnHubClient
    public let timeZone: TimeZone
    @Published public var prefs: HubPrefs
    // Kept here, so Back from a match page returns to the same page, day and card.
    @Published public var page: HubPage = .games
    @Published public var dayOffset = 0
    public var lastFocusedGame: String?
    /// Set when a match page opens: on return the screen puts focus back on [lastFocusedGame].
    public var returning = false

    /// The day's games for the sport; nil before the first answer. [failed]: no answer and no cache.
    @Published public private(set) var games: HubFetched<[HubGame]>?
    @Published public private(set) var failed = false
    /// Favourite team's game: whether ESPN has its lineups yet (checked from 90 min before kick-off).
    @Published public private(set) var lineupsOut: [String: Bool] = [:]
    @Published public private(set) var match: HubFetched<HubMatch>?
    @Published public private(set) var matchFailed = false
    /// F1 drivers' teams: fetched once, when an F1 page first needs them.
    @Published public private(set) var driverTeams: [HubDriverTeam] = []
    private var driverTeamsAsked = false
    private var shownKey: (HubSport, Int)?
    let clock: @Sendable () -> Date

    public init(client: EspnHubClient, prefs: HubPrefs = HubPrefs(), timeZone: TimeZone = .current, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client; self.prefs = prefs; self.timeZone = timeZone; self.clock = clock
    }

    var now: Int64 { Int64(clock().timeIntervalSince1970 * 1000) }
    public var sport: HubSport { SportsHub.sport(prefs) }
    public var day: HubDay { HubDay.today(timeZone, now: clock()).adding(days: dayOffset) }
    public var heroes: [HubGame] { SportsHub.heroes(games?.value ?? [], prefs) }
    public var favourites: (favourites: [HubGame], rest: [HubGame]) { SportsHub.favourites(games?.value ?? [], prefs) }

    /// One refresh of the shown sport and day; returns how long to wait before the next (ms).
    @discardableResult
    public func refreshDay() async -> Int64 {
        let s = sport, offset = dayOffset
        // Another sport or day: start over. The same (back from a match page): keep what's shown, refresh in place.
        if shownKey.map({ $0.0 != s || $0.1 != offset }) ?? true { games = nil; failed = false }
        shownKey = (s, offset)
        let leagues = SportsHub.dayLeagues(s, prefs), d = day
        // Nothing shown yet: the last saved games at once ("Updated hh:mm") while ESPN answers.
        if games == nil, let cached = await client.day(leagues, d, cacheOnly: true) { games = cached }
        let got = await client.day(leagues, d)
        guard shownKey.map({ $0.0 == s && $0.1 == offset }) ?? false else { return 0 } // changed while asking
        if let got { games = got }
        failed = got == nil && games == nil
        let list = games?.value ?? []
        let heroes = SportsHub.heroes(list, prefs)
        await checkLineups(heroes)
        return SportsHub.pollDelayMs(got: got != nil, games: list, heroes: heroes, lineupsOut: lineupsOut, now: now)
    }

    /// Polls the day until cancelled.
    public func pollDay() async {
        while !Task.isCancelled {
            let wait = await refreshDay()
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 1)) * 1_000_000)
        }
    }

    func checkLineups(_ heroes: [HubGame]) async {
        for g in SportsHub.lineupsDue(heroes, lineupsOut: lineupsOut, now: now) {
            guard let m = try? await client.match(g) else { continue }
            lineupsOut[g.id] = m.value.teams.contains { !$0.starters.isEmpty }
        }
    }

    /// One refresh of the match page; returns the wait before the next (ms).
    @discardableResult
    public func refreshMatch(_ g: HubGame) async -> Int64 {
        let m = await client.matchPage(g)
        if let m { match = m }
        matchFailed = m == nil && match == nil
        return SportsHub.matchPollDelayMs(m?.value.game ?? g, now: now)
    }

    /// Polls the match page until cancelled.
    public func pollMatch(_ g: HubGame) async {
        match = nil; matchFailed = false
        while !Task.isCancelled {
            let wait = await refreshMatch(g)
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 1)) * 1_000_000)
        }
    }

    // Standings and team picker: fetched when their page opens.
    public func standings(_ l: HubLeague) async -> HubFetched<[HubTable]>? { try? await client.standings(l) }
    public func form(_ l: HubLeague, teams: Set<String>) async -> [String: String] { await client.form(l, teams: teams) }
    public func teams(_ l: HubLeague) async -> [HubSide]? { try? await client.teams(l) }

    public func loadDriverTeams() async {
        if driverTeamsAsked { return }
        driverTeamsAsked = true
        if let t = try? await client.driverTeams() { driverTeams = t } else { driverTeamsAsked = false }
    }
}
#endif
