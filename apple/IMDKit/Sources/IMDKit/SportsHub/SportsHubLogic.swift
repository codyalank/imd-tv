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
    /// SportsHub › Game reminders (#96).
    public var reminders: Bool
    public init(sports: Set<String> = Set(HubSport.allCases.map(\.key)), sport: String = "soccer", leagues: Set<String> = [],
                teams: Set<String> = [], teamResults: Bool = false, matchTvLanguage: Bool = false, reminders: Bool = false) {
        self.sports = sports; self.sport = sport; self.leagues = leagues; self.teams = teams; self.teamResults = teamResults; self.matchTvLanguage = matchTvLanguage
        self.reminders = reminders
    }
}

public enum HubPage: String, CaseIterable, Sendable { case games, teams, leagues, standings, settings }

extension SportsHub {
    /// Change sport's first choice, as AppSettings.sportsSport keeps it (#68): Games shows every sport switched on.
    public static let allSports = "all"

    /// The sport shown: the chosen one if switched on, else the first switched on, else football. (All sports: the pages
    /// other than Games are always one sport's, this one.)
    public static func sport(_ p: HubPrefs) -> HubSport {
        HubSport.allCases.first { $0.key == p.sport && p.sports.contains($0.key) } ?? HubSport.allCases.first { p.sports.contains($0.key) } ?? .football
    }

    /// The sports Games shows: the one picked, or all of them.
    public static func gameSports(_ p: HubPrefs) -> [HubSport] {
        p.sport == allSports ? HubSport.allCases.filter { p.sports.contains($0.key) } : [sport(p)]
    }

    public static func leagues(_ s: HubSport) -> [HubLeague] { leagues.filter { $0.sport == s } }

    /// The leagues whose games a day shows: opt-in ones only when followed.
    public static func dayLeagues(_ s: HubSport, _ p: HubPrefs) -> [HubLeague] { dayLeagues([s], p) }
    public static func dayLeagues(_ s: [HubSport], _ p: HubPrefs) -> [HubLeague] {
        leagues.filter { s.contains($0.sport) && (!$0.optIn || p.leagues.contains($0.id)) }
    }

    /// All sports is ~50 leagues: each minute only those playing (or about to) are asked again; the rest are [quiet].
    /// One sport, or nothing fresh shown yet: none.
    public static func quietLeagues(_ leagues: [HubLeague], sports: Int, shown: HubFetched<[HubGame]>?, now: Int64) -> Set<HubLeague> {
        guard sports > 1, let shown, !shown.stale else { return [] }
        let busy = Set(shown.value.filter { $0.state == .in || $0.state == .pre && $0.start < now + 90_000 }.map(\.league))
        return Set(leagues).subtracting(busy)
    }

    /// The box's big cards: the favourite teams' games, then the game [picked] below them (254c20c: a game moved onto joins
    /// the box, with its Stats and lineups).
    public static func boxGames(_ heroes: [HubGame], picked: HubGame?) -> [HubGame] {
        guard let picked, !heroes.contains(where: { $0.id == picked.id }) else { return heroes }
        return heroes + [picked]
    }

    /// Game reminders (#96) pop up this long before kick-off.
    public static let remindBeforeGame: Int64 = 5 * 60_000

    /// A game worth a reminder: still to start, at a known time, one of [keys]' teams playing (race weekends left out:
    /// every session would remind).
    public static func remindable(_ g: HubGame, keys: Set<String>) -> Bool {
        g.state == .pre && g.timed && g.race == nil && keys.contains(where: g.has)
    }

    /// The followed teams' sports: the leagues a reminder check asks for.
    public static func reminderSports(_ keys: Set<String>) -> [HubSport] {
        HubSport.allCases.filter { sp in keys.contains { $0.hasPrefix(sp.key + ":") } }
    }

    /// Before the first check, so moving along the cards doesn't ask about each one passed.
    public static let lineupSettle: Int64 = 1_500

    /// How long until [g]'s lineups are worth asking for (from 90 min before kick-off); nil = never: only football has them
    /// on ESPN (bcb1fd5).
    public static func nextLineupCheck(_ g: HubGame, now: Int64) -> Int64? {
        if g.league.sport != .football || g.league.sdb || !g.timed || g.state != .pre { return nil }
        return max(g.start - 90 * 60_000 - now, lineupSettle)
    }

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

    /// When lineups come out: 75 min before kick-off in UEFA competitions, 60 elsewhere.
    public static func lineupsAt(_ g: HubGame) -> Int64 { g.start - (g.league.slug.hasPrefix("uefa.") ? 75 : 60) * 60_000 }

    /// Day refresh: every 60 s with a live game (or offline, or a league refused: [got] stale), else at the next kick-off
    /// (+30 s), at most 15 min. Leagues TheSportsDB's limit left out ([limitedUntil] ahead, [sdb] asked): as soon as it allows.
    /// (Lineups are no longer this loop's: each card asks for its own, nextLineupCheck.)
    public static func pollDelayMs(got: HubFetched<[HubGame]>?, games list: [HubGame], now: Int64, limitedUntil: Int64 = 0, sdb: Bool = false) -> Int64 {
        let nextKickOff = list.filter { $0.state == .pre && $0.start > now }.map(\.start).min()
        let wait: Int64
        if got == nil || got!.stale { wait = 60_000 }
        else if list.contains(where: { $0.state == .in }) { wait = 60_000 }
        else if let n = nextKickOff { wait = min(max(n - now + 30_000, 60_000), 15 * 60_000) }
        else { wait = 15 * 60_000 }
        let limited = limitedUntil - now
        return limited > 0 && sdb ? min(wait, limited + 500) : wait
    }

    /// Match page refresh: 60 s live; before kick-off, every 2 min while lineups are due and not out, else wake at kick-off
    /// (1–15 min); after, 15 min.
    public static func matchPollDelayMs(_ shown: HubGame, now: Int64, lineupsKnown: Bool = false) -> Int64 {
        switch shown.state {
        case .in: return 60_000
        case .pre:
            if !lineupsKnown && nextLineupCheck(shown, now: now) == lineupSettle { return 2 * 60_000 }
            return min(max(shown.start - now + 30_000, 60_000), 15 * 60_000)
        case .post: return 15 * 60_000
        }
    }

    /// Nothing left to watch: an hour after the game ended (finished, and an hour past its usual end).
    public static func over(_ g: HubGame, now: Int64) -> Bool { g.state == .post && now > usualEnd(g) + 3_600_000 }

    // MARK: Where to watch (the guide search itself lives with the channel search, outside this module area)

    /// The words to search the guide and channel names for: a TheSportsDB event's sport, NASCAR, tennis players (and
    /// "tennis"), golf's tournament, F1's weekend, else the home team's names.
    public static func watchQueries(_ g: HubGame) -> [String] {
        if let w = g.league.sdbWords, g.race != nil { var seen = Set<String>(); return w.filter { seen.insert($0).inserted } }
        if g.league.sport == .nascar { return ["nascar"] }
        if g.league.sport == .tennis { return teamNames(g.home) + ["tennis"] }
        if g.league.sport == .golf, let r = g.race { return ["golf"] + r.place.sorted() }
        if g.race != nil { return ["formula 1", "f1", "grand prix"] }
        return teamNames(g.home)
    }

    /// How well a programme's title + description (or an event channel's name) names [g]: nil = not at all, 0 best.
    public static func watchStrength(_ text: String, _ g: HubGame) -> Int? {
        if g.league.sdb, g.race != nil { return sdbMatch(text, g) }
        if g.league.sport == .nascar, let r = g.race { return nascarMatch(text, r) }
        if g.league.sport == .tennis { return tennisMatch(text, g) }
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
    /// A box card's game: whether ESPN has its lineups yet (each card asks for its own, watchLineups).
    @Published public private(set) var lineupsOut: [String: Bool] = [:]
    /// SportsHub › Game reminders (#96): the followed team's game whose popup shows; answering clears it.
    @Published public var dueGame: HubGame?
    // Kept in memory, as Android: a restart before kick-off reminds again.
    private var reminded = Set<String>()
    @Published public private(set) var match: HubFetched<HubMatch>?
    @Published public private(set) var matchFailed = false
    /// F1 drivers' teams: fetched once, when an F1 page first needs them.
    @Published public private(set) var driverTeams: [HubDriverTeam] = []
    private var driverTeamsAsked = false
    private var shownKey: ([HubSport], Int)?
    let clock: @Sendable () -> Date

    public init(client: EspnHubClient, prefs: HubPrefs = HubPrefs(), timeZone: TimeZone = .current, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client; self.prefs = prefs; self.timeZone = timeZone; self.clock = clock
    }

    var now: Int64 { Int64(clock().timeIntervalSince1970 * 1000) }
    public var sport: HubSport { SportsHub.sport(prefs) }
    /// The sports the Games page shows (All sports: every one switched on).
    public var gameSports: [HubSport] { SportsHub.gameSports(prefs) }
    public var day: HubDay { HubDay.today(timeZone, now: clock()).adding(days: dayOffset) }
    public var heroes: [HubGame] { SportsHub.heroes(games?.value ?? [], prefs) }
    public var favourites: (favourites: [HubGame], rest: [HubGame]) { SportsHub.favourites(games?.value ?? [], prefs) }

    /// One refresh of the shown sports and day; returns how long to wait before the next (ms).
    @discardableResult
    public func refreshDay() async -> Int64 {
        let s = gameSports, offset = dayOffset
        // Another sport or day: start over. The same (back from a match page): keep what's shown, refresh in place.
        if shownKey.map({ $0.0 != s || $0.1 != offset }) ?? true { games = nil; failed = false }
        shownKey = (s, offset)
        let leagues = SportsHub.dayLeagues(s, prefs), d = day
        // Nothing shown yet: the last saved games at once ("Updated hh:mm") while ESPN answers.
        if games == nil, let cached = await client.day(leagues, d, cacheOnly: true) { games = cached }
        let quiet = SportsHub.quietLeagues(leagues, sports: s.count, shown: games, now: now)
        let got = await client.day(leagues, d, quiet: quiet)
        guard shownKey.map({ $0.0 == s && $0.1 == offset }) ?? false else { return 0 } // changed while asking
        if let got { games = got }
        failed = got == nil && games == nil
        let list = games?.value ?? []
        return SportsHub.pollDelayMs(got: got, games: list, now: now, limitedUntil: await client.limitedUntil, sdb: leagues.contains(where: \.sdb))
    }

    /// Polls the day until cancelled.
    public func pollDay() async {
        while !Task.isCancelled {
            let wait = await refreshDay()
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 1)) * 1_000_000)
        }
    }

    /// Asks until [g]'s lineups are out or it has kicked off. Runs while its card shows, followed or only browsed (bcb1fd5):
    /// the screen runs it in the card's `.task`, so the card going cancels it.
    public func watchLineups(_ g: HubGame) async {
        while lineupsOut[g.id] != true && !Task.isCancelled {
            guard let wait = SportsHub.nextLineupCheck(g, now: now) else { return }
            try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000)
            if Task.isCancelled { return }
            if let m = try? await client.match(g), m.value.teams.contains(where: { !$0.starters.isEmpty }) { lineupsOut[g.id] = true }
            else { try? await Task.sleep(nanoseconds: 2 * 60_000 * 1_000_000) }
        }
    }

    /// While the app is open with reminders on (#96): today's games of followed teams, each one's popup
    /// remindBeforeGame before it starts. tvOS has no background work: nothing reminds while the app is closed.
    public func watchReminders() async {
        while !Task.isCancelled {
            let keys = Set(prefs.teams.map(SportsHub.favouriteTeamKey))
            let n = now
            var next: [HubGame] = []
            if !keys.isEmpty {
                let leagues = SportsHub.dayLeagues(SportsHub.reminderSports(keys), prefs)
                next = (await client.day(leagues, HubDay.today(timeZone, now: clock()))?.value ?? [])
                    .filter { SportsHub.remindable($0, keys: keys) && !reminded.contains($0.id) }.hubStableSorted { $0.start < $1.start }
            }
            if Task.isCancelled { return }
            if dueGame == nil, let g = next.first(where: { $0.start - SportsHub.remindBeforeGame <= n }) { reminded.insert(g.id); dueGame = g }
            let wait = next.first { !reminded.contains($0.id) }.map { $0.start - SportsHub.remindBeforeGame - n } ?? 30 * 60_000
            try? await Task.sleep(nanoseconds: UInt64(min(max(wait, 30_000), 30 * 60_000)) * 1_000_000)
        }
    }

    /// One refresh of the match page; returns the wait before the next (ms).
    @discardableResult
    public func refreshMatch(_ g: HubGame) async -> Int64 {
        let m = await client.matchPage(g)
        if let m { match = m }
        matchFailed = m == nil && match == nil
        return SportsHub.matchPollDelayMs(m?.value.game ?? g, now: now, lineupsKnown: m?.value.teams.contains { !$0.starters.isEmpty } == true)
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
