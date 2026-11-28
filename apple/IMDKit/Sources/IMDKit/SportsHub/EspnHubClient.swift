import Foundation

/// ESPN's site API (and Jolpica for F1 teams), cached per URL on disk. Port of EspnClient in data/sports/Espn.kt.
/// Every answer is saved; on failure the last good copy comes back marked stale.
public actor EspnHubClient {
    public static let site = "https://site.api.espn.com/apis/site/v2/sports"
    public static func defaultUserAgent(version: String) -> String { "IMD TV/\(version) (tvOS; +https://github.com/majorleeevil/imd-tv)" }

    let http: HTTP
    let cacheDir: URL
    let timeZone: TimeZone
    let clock: @Sendable () -> Date

    /// [http]'s user agent is used if set, else IMD TV's own (#58: say who is asking, honestly, rather than pass as a browser).
    /// [timeZone] is the viewer's: it decides which sessions of an F1 weekend, or cricket games, fall on a day.
    public init(http: HTTP = HTTP(), cacheDir: URL, appVersion: String = "1.0", timeZone: TimeZone = .current,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        var h = http
        if h.userAgent == nil { h.userAgent = Self.defaultUserAgent(version: appVersion) }
        self.http = h; self.cacheDir = cacheDir; self.timeZone = timeZone; self.clock = clock
    }

    struct HTTPFailure: Error { let code: Int }
    struct NoCache: Error {}

    /// Java's String.hashCode, so the cache file names match the Android app's ("%08x.json").
    static func javaHash(_ s: String) -> UInt32 {
        var h: Int32 = 0
        for u in s.utf16 { h = h &* 31 &+ Int32(u) }
        return UInt32(bitPattern: h)
    }

    func cacheFile(_ url: String) -> URL { cacheDir.appendingPathComponent(String(format: "%08x", Self.javaHash(url)) + ".json") }

    func nowMs() -> Int64 { Int64(clock().timeIntervalSince1970 * 1000) }

    static func modified(_ file: URL) -> Int64? {
        guard let d = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
        return Int64(d.timeIntervalSince1970 * 1000)
    }

    /// The URL's body, cached per URL; on failure the last good copy (stale), else the error.
    /// [cacheOnly]: the last saved answer (stale), no network; throws when there is none.
    /// [maxAgeMs]: a saved answer younger than this is used as it is, without asking again (#58: fewer requests).
    func get(_ url: String, cacheOnly: Bool = false, maxAgeMs: Int64 = 0) async throws -> HubFetched<JSONValue> {
        let file = cacheFile(url)
        do {
            if cacheOnly { throw NoCache() }
            if let saved = Self.modified(file), saved > 0, nowMs() - saved < maxAgeMs {
                return HubFetched(value: try SportsHub.json(try Data(contentsOf: file)), updatedAt: saved, stale: false)
            }
            guard let u = URL(string: url) else { throw HTTPFailure(code: 0) }
            let (body, code) = try await http.data(u)
            guard (200..<300).contains(code) else { throw HTTPFailure(code: code) }
            let parsed = try SportsHub.json(body)
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try? body.write(to: file, options: .atomic)
            let now = nowMs()
            // The file's age is what maxAge checks: stamp it with this client's clock.
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(now) / 1000)], ofItemAtPath: file.path)
            return HubFetched(value: parsed, updatedAt: now, stale: false)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            guard let saved = Self.modified(file), let data = try? Data(contentsOf: file) else { throw error }
            return HubFetched(value: try SportsHub.json(data), updatedAt: saved, stale: true)
        }
    }

    func today() -> HubDay { HubDay.today(timeZone, now: clock()) }

    func dayOf(_ g: HubGame) -> HubDay { HubDay.of(ms: g.start, timeZone) }

    func dayPart(_ l: HubLeague, _ day: HubDay, cacheOnly: Bool, past: Int64) async throws -> HubFetched<[HubGame]> {
        // Golf: a tournament runs for days, and its match page asks for its first day.
        let maxAge = l.sport == .golf ? 0 : past
        if l.sport == .cricket {
            let f = try await get("https://site.api.espn.com/apis/personalized/v2/scoreboard/header?sport=cricket&region=gb", cacheOnly: cacheOnly, maxAgeMs: maxAge)
            return HubFetched(value: SportsHub.parseCricket(f.value, league: l).filter { dayOf($0) == day }, updatedAt: f.updatedAt, stale: f.stale)
        }
        let f = try await get("\(Self.site)/\(l.sport.key)/\(l.slug)/scoreboard?dates=\(day.basic)", cacheOnly: cacheOnly, maxAgeMs: maxAge)
        let games: [HubGame]
        switch l.sport {
        // The weekend comes whole: keep the sessions on this (local) day.
        case .f1: games = SportsHub.parseRacing(f.value, league: l).filter { dayOf($0) == day }
        case .golf: games = SportsHub.parseGolf(f.value, league: l)
        case .mma: games = SportsHub.parseFights(f.value, league: l)
        default: games = SportsHub.parseScoreboard(f.value, league: l)
        }
        return HubFetched(value: games, updatedAt: f.updatedAt, stale: f.stale)
    }

    /// One day's games of [leagues], fetched in parallel; a league that fails (and has no cache) is left out. Nil = all failed.
    /// [cacheOnly]: the last saved answers only, to show at once while the network answers.
    /// Note: ESPN's dates= is its own (US Eastern) day, so a US game after midnight UK shows on the day before.
    public func day(_ leagues: [HubLeague], _ day: HubDay, cacheOnly: Bool = false) async -> HubFetched<[HubGame]>? {
        // Results from before yesterday don't change; ESPN's day is US time.
        let past: Int64 = day < today().adding(days: -1) ? .max : 0
        let parts = await withTaskGroup(of: (Int, HubFetched<[HubGame]>?).self) { group in
            for (i, l) in leagues.enumerated() {
                group.addTask { (i, try? await self.dayPart(l, day, cacheOnly: cacheOnly, past: past)) }
            }
            var out: [(Int, HubFetched<[HubGame]>)] = []
            for await (i, f) in group { if let f { out.append((i, f)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if parts.isEmpty { return nil }
        return HubFetched(value: parts.flatMap(\.value), updatedAt: parts.map(\.updatedAt).min()!, stale: parts.contains(where: \.stale))
    }

    /// The match page: lineups, form, stats and key events (team sports with an ESPN summary).
    public func match(_ g: HubGame) async throws -> HubFetched<HubMatch> {
        let f = try await get("\(Self.site)/\(g.league.sport.key)/\(g.league.slug)/summary?event=\(g.id)")
        return HubFetched(value: SportsHub.parseSummary(f.value, league: g.league), updatedAt: f.updatedAt, stale: f.stale)
    }

    /// The match page for any game: F1, golf and UFC have no summary, so the session, tournament or fight comes back with its day.
    /// Nil when it can't be had (the view model's pollMatch).
    public func matchPage(_ g: HubGame) async -> HubFetched<HubMatch>? {
        if g.race == nil && g.league.sport != .mma { return try? await match(g) }
        guard let f = await day([g.league], dayOf(g)), let found = f.value.first(where: { $0.id == g.id }) else { return nil }
        return HubFetched(value: HubMatch(game: found, teams: [], stats: [], venue: nil), updatedAt: f.updatedAt, stale: f.stale)
    }

    public func standings(_ l: HubLeague) async throws -> HubFetched<[HubTable]> {
        let f = try await get("https://site.api.espn.com/apis/v2/sports/\(l.sport.key)/\(l.slug)/standings", maxAgeMs: 15 * 60_000)
        return HubFetched(value: SportsHub.parseStandings(f.value), updatedAt: f.updatedAt, stale: f.stale)
    }

    /// A league's teams (the favourite picker). Golfers and fighters can't be favourites (no ESPN team list).
    public func teams(_ l: HubLeague) async throws -> [HubSide] {
        if l.sport == .cricket { return SportsHub.cricketNations }
        if l.sport == .golf || l.sport == .mma { return [] }
        return SportsHub.parseTeams(try await get("\(Self.site)/\(l.sport.key)/\(l.slug)/teams", maxAgeMs: 24 * 3_600_000).value)
    }

    /// F1 drivers' teams (Jolpica, the open Ergast successor), cached like the rest.
    public func driverTeams() async throws -> [HubDriverTeam] {
        SportsHub.parseDriverTeams(try await get("https://api.jolpi.ca/ergast/f1/current/driverStandings.json", maxAgeMs: 12 * 3_600_000).value)
    }

    /// Each team's last five (oldest first) from its latest result; the standings feed has no form. A week at a time, up to
    /// four, until every team in [teams] has one (European cups play every other week).
    public func form(_ l: HubLeague, teams: Set<String>) async -> [String: String] {
        var found: [String: String] = [:]
        let today = today()
        for week in 0..<4 {
            let days = await withTaskGroup(of: [HubGame].self) { group in
                for d in week * 7..<week * 7 + 7 { group.addTask { await self.day([l], today.adding(days: -d))?.value ?? [] } }
                var all: [HubGame] = []
                for await g in group { all += g }
                return all
            }
            SportsHub.addForm(&found, from: days)
            if teams.isSubset(of: found.keys) { break }
        }
        return found
    }
}

extension SportsHub {
    /// Adds each side's form ("WDLWW", newest first from ESPN) as its last five oldest first, from the latest finished game; kept if already found.
    public static func addForm(_ found: inout [String: String], from games: [HubGame]) {
        for s in games.filter({ $0.state == .post }).hubStableSorted(by: { $0.start > $1.start }).flatMap({ [$0.home, $0.away] }) {
            guard let f = s.form, !f.isEmpty, found[s.id] == nil else { continue }
            found[s.id] = String(f.prefix(5).reversed())
        }
    }
}
