import Foundation

/// TheSportsDB's free key: 30 requests a minute by its docs, the 12th refused on 1 Dec 2026, then everything for two minutes.
/// All sports asks for 17 leagues a day, so flicking through the days reached it (#68). [until]: nothing is asked before then.
public struct HubRequestLimit: Sendable {
    let max: Int, windowMs: Int64
    private var asked: [Int64] = []
    public private(set) var until: Int64 = 0
    public init(max: Int = 8, windowMs: Int64 = 60_000) { self.max = max; self.windowMs = windowMs }

    public mutating func take(_ now: Int64) -> Bool {
        while let f = asked.first, f <= now - windowMs { asked.removeFirst() }
        if now < until { return false }
        if asked.count >= max { until = asked[0] + windowMs + 1; return false }
        asked.append(now)
        return true
    }

    public mutating func refused(_ now: Int64, seconds: Int64) { until = Swift.max(until, now + seconds * 1000) }
}

/// ESPN's site API (and Jolpica for F1 teams, TheSportsDB for sports ESPN hasn't), cached per URL on disk. Port of
/// EspnClient in data/sports/Espn.kt. Every answer is saved; on failure the last good copy comes back marked stale.
public actor EspnHubClient {
    static let espnApi = "https://site.api.espn.com"
    /// 3 Dec 2026: ESPN's site.api host refuses VPN addresses (403); site.web.api serves the same answers.
    static let espnWeb = "https://site.web.api.espn.com"
    static let sdbApi = "https://www.thesportsdb.com/api/v1/json/123"
    public static let site = "\(espnWeb)/apis/site/v2/sports"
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
    struct Limited: Error {}

    private var sdbLimit = HubRequestLimit()
    /// ESPN states no limit; only its own "slow down" (429, or 403 as a block looks) pauses it.
    private var espnLimit = HubRequestLimit(max: .max)
    /// When the leagues left out by TheSportsDB's limit can be asked for; in the past = none were.
    public var limitedUntil: Int64 { sdbLimit.until }
    /// Games after midnight, by the day before's URL: when read, and those on the day shown. Kept so a busy day's answer
    /// isn't read again every minute.
    private var spills: [String: (read: Int64, games: [HubGame])] = [:]
    /// All sports asks for over 50 leagues at once: at most this many requests at a time.
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    static let few = 6

    private func slot() async {
        if running < Self.few { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }

    /// One request; (body, status, Retry-After seconds).
    private func ask(_ url: URL) async throws -> (Data, Int, Int64?) {
        await slot()
        defer { release() }
        let (data, resp) = try await http.session.data(for: http.request(url))
        let r = resp as? HTTPURLResponse
        return (data, r?.statusCode ?? 0, (r?.value(forHTTPHeaderField: "Retry-After")).flatMap { Int64($0) })
    }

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
            let sdb = url.hasPrefix(Self.sdbApi)
            let espn = url.contains(".espn.com/")
            if sdb && !sdbLimit.take(nowMs()) || espn && !espnLimit.take(nowMs()) { throw Limited() }
            // Either ESPN host refusing (403) tries the other.
            let other: String? = url.hasPrefix(Self.espnWeb) ? Self.espnApi + url.dropFirst(Self.espnWeb.count)
                : url.hasPrefix(Self.espnApi) ? Self.espnWeb + url.dropFirst(Self.espnApi.count) : nil
            var (body, code, retry) = try await ask(u)
            if code == 403, let other, let o = URL(string: other) { (body, code, retry) = try await ask(o) }
            if code == 429 || code == 403 && !sdb {
                let secs = Swift.min(Swift.max(retry ?? 120, 1), 600)
                if sdb { sdbLimit.refused(nowMs(), seconds: secs) } else if espn { espnLimit.refused(nowMs(), seconds: secs) }
            }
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

    func board(_ l: HubLeague, _ d: HubDay) -> String { "\(Self.site)/\(l.sport.path)/\(l.slug)/scoreboard?dates=\(d.basic)\(l.query)" }

    func dayPart(_ l: HubLeague, _ day: HubDay, cacheOnly: Bool, past: Int64, quiet: Bool) async throws -> HubFetched<[HubGame]> {
        // Golf: a tournament runs for days, and its match page asks for its first day. Tennis: a Grand Slam comes whole, 1.7 MB.
        let maxAge: Int64 = quiet ? 10 * 60_000 : l.sport == .golf ? 0 : l.sport == .tennis ? Swift.max(past, 2 * 60_000) : past
        let today = today()
        if l.sport == .cricket && day > today {
            // Days ahead: the panel of every series (its days are each ground's own, so the ones either side too).
            var fs: [HubFetched<JSONValue>] = []
            for d in -1...1 {
                if let f = try? await get("\(Self.espnWeb)/apis/site/v2/sports/cricket/scorepanel?dates=\(day.adding(days: d).basic)", cacheOnly: cacheOnly, maxAgeMs: 30 * 60_000) { fs.append(f) }
            }
            guard !fs.isEmpty else { throw NoCache() }
            var seen = Set<String>()
            let games = fs.flatMap { SportsHub.parseCricketPanel($0.value, league: l) }.filter { dayOf($0) == day && seen.insert($0.id).inserted }
            return HubFetched(value: games, updatedAt: fs.map(\.updatedAt).min()!, stale: fs.contains(where: \.stale))
        }
        if l.sport == .cricket {
            let f = try await get("\(Self.espnWeb)/apis/personalized/v2/scoreboard/header?sport=cricket&region=gb", cacheOnly: cacheOnly, maxAgeMs: maxAge)
            return HubFetched(value: SportsHub.parseCricket(f.value, league: l).filter { SportsHub.cricketOn($0, day: day, today: today, timeZone) },
                              updatedAt: f.updatedAt, stale: f.stale)
        }
        if l.sdb { return try await sdbDay(l, day, cacheOnly: cacheOnly) }
        let f = try await get(board(l, day), cacheOnly: cacheOnly, maxAgeMs: maxAge)
        func games(_ root: JSONValue) -> [HubGame] {
            switch l.sport {
            // The weekend comes whole: keep the sessions on this (local) day.
            case .f1: return SportsHub.parseRacing(root, league: l).filter { dayOf($0) == day }
            case .golf, .nascar: return SportsHub.parseGolf(root, league: l)
            case .mma: return SportsHub.parseFights(root, league: l)
            case .tennis: return SportsHub.parseTennis(root, league: l, day: day, timeZone)
            default: return SportsHub.parseScoreboard(root, league: l)
            }
        }
        var list = games(f.value)
        if l.sport != .f1 {
            // After midnight here: in ESPN's answer for the day before. A game is on both days (the one before says "Wed 00:30").
            let offset = timeZone.secondsFromGMT(for: clock()) / 3600
            if !(day < today) && SportsHub.startsTheDayBefore(l, offsetHours: offset) {
                list += await spill(l, day, cacheOnly: cacheOnly, parse: games)
            }
            var seen = Set<String>()
            list = list.filter { seen.insert($0.id).inserted }
        }
        return HubFetched(value: list, updatedAt: f.updatedAt, stale: f.stale)
    }

    /// The day before's games of [l] that are on [day] here; read again only as often as spillMaxAge says.
    private func spill(_ l: HubLeague, _ day: HubDay, cacheOnly: Bool, parse: (JSONValue) -> [HubGame]) async -> [HubGame] {
        let url = board(l, day.adding(days: -1))
        let key = "\(day) \(url)"
        let now = nowMs()
        func on(_ root: JSONValue) -> [HubGame] { parse(root).filter { dayOf($0) == day } }
        if let k = spills[key], now - k.read < SportsHub.spillMaxAge(k.games, now: now) { return k.games }
        if let saved = try? await get(url, cacheOnly: true) {
            let s = on(saved.value)
            if cacheOnly || now - saved.updatedAt < SportsHub.spillMaxAge(s, now: now) { spills[key] = (saved.updatedAt, s); return s }
        }
        if cacheOnly { return [] }
        guard let f = try? await get(url) else { return [] }
        let s = on(f.value)
        spills[key] = (f.updatedAt, s)
        return s
    }

    /// TheSportsDB's day of [l] in as few requests as it can: its free key allows few a minute.
    func sdbDay(_ l: HubLeague, _ day: HubDay, cacheOnly: Bool) async throws -> HubFetched<[HubGame]> {
        let url = "\(Self.sdbApi)/eventsday.php?d=\(day)&l=\(l.slug)"
        let today = today()
        let now = nowMs()
        let saved = (try? await get(url, cacheOnly: true)).map { SportsHub.parseSportsDb($0.value, league: l, now: now) }
        // One answer says which of the days ahead have nothing.
        if !cacheOnly && day > today && (saved ?? []).isEmpty,
           let next = try? await get("\(Self.sdbApi)/eventsnextleague.php?id=\(l.slug)", maxAgeMs: 12 * 3_600_000),
           !next.stale && !SportsHub.sdbMayPlay(next.value, day: day) {
            return HubFetched(value: [], updatedAt: next.updatedAt, stale: false)
        }
        let age = SportsHub.sdbMaxAge(saved, day: day, today: today)
        let f = try await get(url, cacheOnly: cacheOnly, maxAgeMs: age)
        func round(_ r: String, _ s: String) async -> [JSONValue] {
            ((try? await get("\(Self.sdbApi)/eventsround.php?id=\(l.slug)&r=\(r)&s=\(s)", cacheOnly: cacheOnly, maxAgeMs: age))?.value.ha("events") ?? [])
                .filter { $0.hs("dateEvent") == day.description }
        }
        let full = SportsHub.sdbRounds(f.value)
        var more: [JSONValue] = []
        if !SportsHub.roundPerEvent(full) {
            for r in full { more += await round(r.round, r.season) }
        } else {
            // Boxing: a card per round. The numbers between, then outwards until one is another day's.
            let known = full.compactMap { Int($0.round) }
            let season = full[0].season
            if let lo = known.min(), let hi = known.max() {
                for n in (lo...hi).filter({ !known.contains($0) }).prefix(SportsHub.sdbMoreCards) { more += await round(String(n), season) }
                for step in [1, -1] {
                    var n = step > 0 ? hi : lo
                    for _ in 0..<SportsHub.sdbMoreCards {
                        n += step
                        let cards = n > 0 ? await round(String(n), season) : []
                        if cards.isEmpty { break }
                        more += cards
                    }
                }
            }
        }
        var seen = Set<String>()
        let games = SportsHub.parseSportsDb(.object(["events": .array(f.value.ha("events") + more)]), league: l, now: nowMs()).filter { seen.insert($0.id).inserted }
        return HubFetched(value: games, updatedAt: f.updatedAt, stale: f.stale)
    }

    /// One day's games of [leagues], fetched in parallel; a league that fails (and has no cache) is left out. Nil = all failed.
    /// [cacheOnly]: the last saved answers only, to show at once while the network answers.
    /// [quiet]: leagues with nothing on now, asked again only once their saved answer is 10 min old.
    public func day(_ leagues: [HubLeague], _ day: HubDay, cacheOnly: Bool = false, quiet: Set<HubLeague> = []) async -> HubFetched<[HubGame]>? {
        // Results from before yesterday don't change (the standings' form reads up to four weeks of days); ESPN's day is US time.
        let past: Int64 = day < today().adding(days: -1) ? .max : 0
        let parts = await withTaskGroup(of: (Int, HubFetched<[HubGame]>?).self) { group in
            for (i, l) in leagues.enumerated() {
                group.addTask { (i, try? await self.dayPart(l, day, cacheOnly: cacheOnly, past: past, quiet: quiet.contains(l))) }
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
        let f = try await get("\(Self.site)/\(g.league.sport.path)/\(g.series ?? g.league.slug)/summary?event=\(g.id)")
        return HubFetched(value: SportsHub.parseSummary(f.value, league: g.league), updatedAt: f.updatedAt, stale: f.stale)
    }

    /// The match page for any game: F1, golf, tennis, UFC and TheSportsDB have no summary, so the session, tournament, match
    /// or fight comes back with its day. Nil when it can't be had (the view model's pollMatch).
    public func matchPage(_ g: HubGame) async -> HubFetched<HubMatch>? {
        if g.race == nil && g.league.sport != .mma && g.league.sport != .tennis && !g.league.sdb { return try? await match(g) }
        guard let f = await day([g.league], dayOf(g)), let found = f.value.first(where: { $0.id == g.id }) else { return nil }
        return HubFetched(value: HubMatch(game: found, teams: [], stats: [], venue: nil), updatedAt: f.updatedAt, stale: f.stale)
    }

    public func standings(_ l: HubLeague) async throws -> HubFetched<[HubTable]> {
        let f = try await get("\(Self.espnWeb)/apis/v2/sports/\(l.sport.path)/\(l.slug)/standings", maxAgeMs: 15 * 60_000)
        return HubFetched(value: SportsHub.parseStandings(f.value), updatedAt: f.updatedAt, stale: f.stale)
    }

    /// A league's teams (the favourite picker). Golfers, players, fighters and drivers can't be favourites (no ESPN team
    /// list), nor TheSportsDB's. #87: every college team (ESPN gives 50 unless asked for more).
    public func teams(_ l: HubLeague) async throws -> [HubSide] {
        if l.sport == .cricket { return SportsHub.cricketNations }
        if !SportsHub.hasTeams(l) { return [] }
        return SportsHub.parseTeams(try await get("\(Self.site)/\(l.sport.path)/\(l.slug)/teams?limit=1000", maxAgeMs: 24 * 3_600_000).value)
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
