import Foundation

// Port of the parsers in data/sports/Espn.kt. Anything of the wrong shape reads as nil/empty; a game that doesn't parse is skipped.

// --- JSON helpers (Kotlin's o/s/a/first on JsonElement?). ---
extension Optional where Wrapped == JSONValue {
    func ho(_ key: String) -> JSONValue? { self?[key] }
    /// A primitive's content as is (strings untrimmed); nil for null, objects and arrays.
    func hs(_ key: String) -> String? { ho(key).hprim }
    func ha(_ key: String) -> [JSONValue] { ho(key)?.array ?? [] }
    func hfirst(_ key: String) -> JSONValue? { ha(key).first }
    var hprim: String? {
        switch self {
        case .string(let s)?: return s
        case .number?, .bool?: return self!.text
        default: return nil
        }
    }
}
extension JSONValue {
    func ho(_ key: String) -> JSONValue? { self[key] }
    func hs(_ key: String) -> String? { Optional(self).hs(key) }
    func ha(_ key: String) -> [JSONValue] { Optional(self).ha(key) }
    func hfirst(_ key: String) -> JSONValue? { Optional(self).hfirst(key) }
}

extension Array {
    /// Kotlin's sortedBy/sortedWith: stable.
    func hubStableSorted(by less: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { x, y in less(x.element, y.element) ? true : less(y.element, x.element) ? false : x.offset < y.offset }.map(\.element)
    }
}

extension SportsHub {
    /// Decodes ESPN/Jolpica JSON into the lenient tree the parsers read.
    public static func json(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }

    /// ESPN's "2026-11-24T17:45Z" (seconds optional, fractions and offsets allowed) → epoch ms.
    static func time(_ iso: String?) -> Int64? {
        guard let iso else { return nil }
        let re = try! NSRegularExpression(pattern: #"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d)(?::(\d\d)(\.\d+)?)?(Z|[+-]\d\d:?\d\d)$"#)
        let ns = iso as NSString
        guard let m = re.firstMatch(in: iso, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        guard let y = Int(g(1)!), let mo = Int(g(2)!), let d = Int(g(3)!), let h = Int(g(4)!), let mi = Int(g(5)!),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60 else { return nil }
        let sec = Int(g(6) ?? "0") ?? 0
        guard sec < 61 else { return nil }
        let frac = g(7).flatMap { Double("0" + $0) } ?? 0
        var off = 0
        let z = g(8)!
        if z != "Z" {
            let digits = z.dropFirst().filter(\.isNumber)
            off = (Int(digits.prefix(2))! * 60 + Int(digits.suffix(2))!) * 60 * (z.hasPrefix("-") ? -1 : 1)
        }
        // Days from civil (Howard Hinnant).
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        let secs = Int64(days) * 86400 + Int64(h * 3600 + mi * 60 + sec - off)
        return secs * 1000 + Int64((frac * 1000).rounded(.down))
    }

    static func hex(_ s: String?) -> String? {
        guard let s, s.count == 6, s.allSatisfy(\.isHexDigit) else { return nil }
        return s
    }

    static func rgb(_ h: String) -> (Int, Int, Int) {
        let v = Int(h, radix: 16) ?? 0
        return (v >> 16 & 255, v >> 8 & 255, v & 255)
    }

    /// Near enough the same colour that the kits would clash (white vs off-white).
    public static func clash(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        let (r1, g1, b1) = rgb(a), (r2, g2, b2) = rgb(b)
        return (r1 - r2) * (r1 - r2) + (g1 - g2) * (g1 - g2) + (b1 - b2) * (b1 - b2) < 60 * 60
    }

    /// Kit colours for the lineups: home in its home colour, away in its away colour, or its home colour if that would clash.
    public static func kitColours(_ home: HubSide, _ away: HubSide) -> (home: String?, away: String?) {
        (home.color, away.altColor.flatMap { clash($0, home.color) ? nil : $0 } ?? away.color)
    }

    static func state(_ s: String?) -> HubGameState { s == "in" ? .in : s == "post" ? .post : .pre }

    static func side(_ c: JSONValue) -> HubSide? {
        // Cricket's header puts the team fields on the competitor; F1 standings have drivers.
        let t: JSONValue = c.ho("team") ?? c.ho("athlete") ?? c
        guard let id = t.hs("id") ?? c.hs("id"), let name = t.hs("displayName") ?? t.hs("name") else { return nil }
        let score: String? = c.hs("score") ?? (c.ho("score")?.object != nil ? c.ho("score").hs("displayValue") : nil)
        return HubSide(id: id, name: name, short: t.hs("shortDisplayName") ?? name, abbr: t.hs("abbreviation") ?? String(name.prefix(3)).uppercased(),
                       logo: t.hs("logo") ?? t.hfirst("logos").hs("href") ?? c.hs("logo") ?? t.ho("flag").hs("href"), score: score,
                       color: hex(t.hs("color")), altColor: hex(t.hs("alternateColor")), form: c.hs("form"))
    }

    static func broadcasts(_ comp: JSONValue?) -> [String] { comp.ha("broadcasts").flatMap { $0.ha("names").compactMap { Optional($0).hprim } } }

    static func leagueHead(_ root: JSONValue, _ league: HubLeague) -> (String, String?) {
        let l = root.hfirst("leagues")
        return (l.hs("name") ?? league.name, l.hfirst("logos").hs("href"))
    }

    /// One scoreboard response → its games; a game that doesn't parse is skipped.
    public static func parseScoreboard(_ root: JSONValue, league: HubLeague) -> [HubGame] {
        var (name, logo) = leagueHead(root, league)
        if league.sport == .rugbyLeague { name = league.name } // ESPN calls the NRL "Rugby League"
        return root.ha("events").compactMap { e in game(e, e.hfirst("competitions"), league, name, logo) }
    }

    static func game(_ e: JSONValue, _ comp: JSONValue?, _ league: HubLeague, _ leagueName: String, _ leagueLogo: String?) -> HubGame? {
        var cs = comp.ha("competitors"); if cs.isEmpty { cs = e.ha("competitors") }
        let sides: [(String, HubSide)] = cs.compactMap { c in side(c).map { (c.hs("homeAway") ?? "", $0) } }
        guard sides.count == 2 else { return nil }
        let hi = sides.firstIndex { $0.0 == "home" } ?? 0
        let home = sides[hi].1, away = sides[1 - hi].1
        let st = e.ho("status") ?? comp.ho("status")
        let type = st.ho("type")
        let stateStr = type.hs("state") ?? st.hprim // cricket header: "status": "post"
        guard let id = e.hs("id"), let start = time(e.hs("date") ?? comp.hs("date")) else { return nil }
        return HubGame(id: id, league: league, leagueName: leagueName, leagueLogo: leagueLogo, start: start, state: state(stateStr),
                       detail: type.hs("shortDetail") ?? e.hs("summary") ?? "", home: home, away: away, broadcasts: broadcasts(comp))
    }

    static let sessions: [String: HubRaceSession] = ["FP1": .fp1, "FP2": .fp2, "FP3": .fp3, "SS": .sprintQualifying, "SR": .sprint, "Qual": .qualifying, "Race": .race]
    // The first word of a two-word place ("Las Vegas"): ESPN puts the sponsor first, so the name is cut back to the place.
    static let placeFirst: Set<String> = ["saudi", "united", "mexico", "são", "sao", "las", "abu", "emilia"]

    /// "Qatar Airways Qatar Grand Prix" → "Qatar Grand Prix"; anything after ("… in Malaysia") stays.
    public static func gpName(_ name: String) -> String {
        let re = try! NSRegularExpression(pattern: #"(\S+ )?(\S+) Grand Prix"#)
        let ns = name as NSString
        guard let m = re.matches(in: name, range: NSRange(location: 0, length: ns.length)).last else { return name }
        let r1 = m.range(at: 1)
        let first = r1.location == NSNotFound ? "" : ns.substring(with: r1).trimmingCharacters(in: .whitespaces)
        let start = placeFirst.contains(first.lowercased()) ? m.range.location : m.range(at: 2).location
        return ns.substring(from: start)
    }

    /// An F1 weekend's scoreboard → one game per session.
    public static func parseRacing(_ root: JSONValue, league: HubLeague) -> [HubGame] {
        let (leagueName, leagueLogo) = leagueHead(root, league)
        return root.ha("events").flatMap { e -> [HubGame] in
            let gp = gpName(e.hs("name") ?? "")
            let addr = e.ho("circuit").ho("address")
            var base = gp.hasSuffix(" Grand Prix") ? String(gp.dropLast(" Grand Prix".count)) : gp
            if let r = base.range(of: " Grand Prix") { base = String(base[..<r.lowerBound]) }
            let place = Set([base, addr.hs("city"), addr.hs("country")].compactMap { $0 }.map(normTeam).filter { $0.count >= 3 })
            let side = HubSide(id: e.hs("id") ?? "", name: gp, short: gp, abbr: "F1", logo: leagueLogo, score: nil)
            return e.ha("competitions").compactMap { c -> HubGame? in
                guard let session = c.ho("type").hs("abbreviation").flatMap({ sessions[$0] }) else { return nil }
                let type = c.ho("status").ho("type")
                let order = c.ha("competitors").hubStableSorted { (Int($0.hs("order") ?? "") ?? 99) < (Int($1.hs("order") ?? "") ?? 99) }.compactMap { d -> HubDriver? in
                    let a = d.ho("athlete"); guard let name = a.hs("displayName") else { return nil }
                    return HubDriver(id: d.hs("id") ?? "", name: name, short: a.hs("shortName") ?? name, flag: a.ho("flag").hs("href"))
                }
                guard let id = c.hs("id"), let start = time(c.hs("date")) else { return nil }
                return HubGame(id: id, league: league, leagueName: leagueName, leagueLogo: leagueLogo, start: start, state: state(type.hs("state")),
                               detail: type.hs("shortDetail") ?? "", home: side, away: side, broadcasts: broadcasts(c),
                               race: HubRace(gp: gp, session: session, place: place, order: order))
            }
        }
    }

    /// Jolpica's driver standings → each driver's current team (the last one listed).
    public static func parseDriverTeams(_ root: JSONValue) -> [HubDriverTeam] {
        root.ho("MRData").ho("StandingsTable").hfirst("StandingsLists").ha("DriverStandings").compactMap { x in
            let d = x.ho("Driver")
            guard let family = d.hs("familyName"), let team = x.ha("Constructors").last.hs("name") else { return nil }
            return HubDriverTeam(name: "\(d.hs("givenName") ?? "") \(family)".trimmingCharacters(in: .whitespaces), code: d.hs("code") ?? "",
                                 number: d.hs("permanentNumber"), team: team, points: x.hs("points") ?? "")
        }
    }

    /// A golf tour's (or NASCAR series') scoreboard → one "game" per tournament: its leaderboard as the race order.
    public static func parseGolf(_ root: JSONValue, league: HubLeague) -> [HubGame] {
        let (leagueName, leagueLogo) = leagueHead(root, league)
        return root.ha("events").compactMap { e -> HubGame? in
            let c = e.hfirst("competitions")
            guard let name = e.hs("name") else { return nil }
            let type = (e.ho("status") ?? c.ho("status")).ho("type")
            let order = c.ha("competitors").hubStableSorted { (Int($0.hs("order") ?? "") ?? 999) < (Int($1.hs("order") ?? "") ?? 999) }.compactMap { d -> HubDriver? in
                let a = d.ho("athlete"); guard let n = a.hs("displayName") else { return nil }
                return HubDriver(id: d.hs("id") ?? "", name: n, short: a.hs("shortName") ?? n, flag: a.ho("flag").hs("href"), score: d.hs("score"))
            }
            guard let id = e.hs("id"), let start = time(e.hs("date")) else { return nil }
            let side = HubSide(id: id, name: name, short: name, abbr: league.sport.key.uppercased(), logo: leagueLogo, score: nil)
            let note = type.hs("detail") ?? type.hs("description")
            return HubGame(id: id, league: league, leagueName: leagueName, leagueLogo: leagueLogo, start: start, state: state(type.hs("state")),
                           detail: note ?? "", home: side, away: side, broadcasts: broadcasts(c),
                           race: HubRace(gp: name, session: .race, place: [normTeam(name)], order: order, note: note))
        }
    }

    /// UFC's scoreboard → one game per fight on the card, the two fighters as the sides.
    public static func parseFights(_ root: JSONValue, league: HubLeague) -> [HubGame] {
        let (leagueName, leagueLogo) = leagueHead(root, league)
        return root.ha("events").flatMap { e -> [HubGame] in
            let card = e.hs("name") ?? leagueName
            return e.ha("competitions").compactMap { c in game(c, c, league, card, leagueLogo) }
        }
    }

    /// Cricket's header feed: every current series at once.
    public static func parseCricket(_ root: JSONValue, league: HubLeague) -> [HubGame] {
        root.hfirst("sports").ha("leagues").flatMap { l -> [HubGame] in
            guard let name = l.hs("name") else { return [] }
            return l.ha("events").compactMap { e in game(e, e, league, name, nil).map { var g = $0; g.series = l.hs("id"); return g } }
        }
    }

    static let youth = try! NSRegularExpression(pattern: #"\b(Under-?\d+|U-?\d\d)"#, options: .caseInsensitive)
    static func isYouth(_ s: String) -> Bool { youth.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    /// One date of ESPN's cricket panel: every series, so youth, club and unclassed matches and undrawn teams are left out;
    /// internationals first.
    public static func parseCricketPanel(_ root: JSONValue, league: HubLeague) -> [HubGame] {
        root.ha("scores").flatMap { s -> [(Bool, HubGame)] in
            let l = s.hfirst("leagues")
            guard let name = l.hs("name") else { return [] }
            return s.ha("events").compactMap { e -> (Bool, HubGame)? in
                let c = e.hfirst("competitions")
                let cls = c.ho("class")
                let teams = c.ha("competitors").map { $0.ho("team").hs("displayName") ?? "" }
                if isYouth(name) || teams.contains(where: { isYouth($0) || $0 == "TBA" || $0 == "TBC" || $0.hasSuffix(" Club") })
                    || (cls.hs("generalClassCard") ?? "").hasPrefix("Other") { return nil }
                guard var g = game(e, c, league, name, nil) else { return nil }
                g.series = l.hs("id")
                return ((Int(cls.hs("internationalClassId") ?? "") ?? 0) > 0, g)
            }
        }.hubStableSorted { $0.0 && !$1.0 }.map(\.1)
    }

    /// A match is on its first day and, as a Test lasts five, on [today] while it's being played (#68).
    public static func cricketOn(_ g: HubGame, day: HubDay, today: HubDay, _ tz: TimeZone) -> Bool {
        HubDay.of(ms: g.start, tz) == day || day == today && g.state == .in
    }

    // MARK: TheSportsDB (#68)

    static let dbDone: Set<String> = ["FT", "AET", "AP", "AOT", "PEN", "Match Finished", "Race Finished", "CANC", "Cancelled", "ABD", "PST", "Postponed"]
    static let dbNotStarted: Set<String> = ["", "NS", "Not Started", "TBD"]
    static let dbRace = try! NSRegularExpression(pattern: #"\t+/?"#)

    /// TheSportsDB's day of one league (free key: up to three events, no live scores). Its images aren't cleared for use in
    /// apps, so none is taken. Where it gives no status, the usual length says whether the event is on.
    public static func parseSportsDb(_ root: JSONValue, league: HubLeague, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> [HubGame] {
        root.ha("events").compactMap { e -> HubGame? in
            guard let idEvent = e.hs("idEvent"), let name = e.hs("strEvent") else { return nil }
            let id = "sdb" + idEvent
            var stamp = e.hs("strTimestamp") ?? ((e.hs("dateEvent") ?? "null") + "T00:00:00")
            if stamp.hasSuffix("Z") { stamp.removeLast() }
            if stamp.hasSuffix("+00:00") { stamp.removeLast(6) }
            guard let start = time(stamp + "Z") else { return nil }
            func plain(_ n: String) -> String { n.replacingOccurrences(of: #" GAA( Football| Hurling)?$"#, with: "", options: .regularExpression) }
            // GAA scores come as goals without the points: none is better than a wrong one.
            func side(_ n: String, _ key: String, _ score: String) -> HubSide {
                let p = plain(n)
                return HubSide(id: e.hs(key) ?? "sdb" + p, name: p, short: p, abbr: String(p.prefix(3)).uppercased(), logo: nil,
                               score: league.sport == .gaelic ? nil : e.hs(score))
            }
            func half(_ before: Bool) -> String {
                guard league.sport == .boxing, let r = name.range(of: " vs ") else { return "" }
                return String(before ? name[..<r.lowerBound] : name[r.upperBound...])
            }
            let home = (e.hs("strHomeTeam") ?? "").isEmpty ? half(true) : e.hs("strHomeTeam")!
            let away = (e.hs("strAwayTeam") ?? "").isEmpty ? half(false) : e.hs("strAwayTeam")!
            let pair = !home.isEmpty && !away.isEmpty
            let event = HubSide(id: id, name: name, short: name, abbr: league.name, logo: nil, score: nil)
            var order: [HubDriver] = []
            if !pair {
                var seen = Set<String>()
                for l in (e.hs("strResult") ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                    let ls = String(l), ns = ls as NSString
                    var f: [String] = [], at = 0
                    for m in dbRace.matches(in: ls, range: NSRange(location: 0, length: ns.length)) {
                        f.append(ns.substring(with: NSRange(location: at, length: m.range.location - at))); at = m.range.location + m.range.length
                    }
                    f.append(ns.substring(from: at))
                    f = f.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    if f.count < 2 || Int(f[0]) == nil || f[1].isEmpty || !seen.insert(f[1]).inserted { continue }
                    order.append(HubDriver(id: f[1], name: f[1], short: f[1], flag: nil))
                }
            }
            let status = e.hs("strStatus") ?? ""
            let timed = e.hs("strTime") != "00:00:00" && e.hs("strTimestamp") != nil
            let venue = e.hs("strVenue") ?? ""
            var g = HubGame(id: id, league: league, leagueName: league.name, leagueLogo: nil, start: start, state: .pre,
                            detail: dbNotStarted.contains(status) ? "" : status,
                            home: pair ? side(home, "idHomeTeam", "intHomeScore") : event, away: pair ? side(away, "idAwayTeam", "intAwayScore") : event,
                            broadcasts: [], race: pair ? nil : HubRace(gp: name, session: .race, place: [normTeam(name)], order: order, note: venue.isEmpty ? league.name : venue),
                            timed: timed)
            g.state = dbDone.contains(status) || (timed ? now > usualEnd(g) : now > start + 86_400_000) ? .post
                : !dbNotStarted.contains(status) ? .in
                : timed && now >= start ? .in : .pre
            return g
        }
    }

    // Words an event's name shares with any other: they don't tell which one a programme is.
    static let dbCommon: Set<String> = ["race", "grand", "final", "finals", "prix", "eprix", "practice", "free", "qualifying", "sprint", "shootout", "round",
                                        "championship", "world", "players", "darts", "boxing", "motogp"]

    /// How well [text] names a TheSportsDB event with no teams: nil = not its sport; 0 = this event by name; 1 = the sport only.
    public static func sdbMatch(_ text: String, _ g: HubGame) -> Int? {
        let t = " \(normTeam(text)) "
        if !(g.league.sdbWords ?? []).contains(where: { t.contains(" \($0) ") }) { return nil }
        return normTeam(g.home.name).split(separator: " ").contains { w in
            w.count >= 4 && Int(w) == nil && !dbCommon.contains(String(w)) && t.contains(" \(w) ")
        } ? 0 : 1
    }

    /// How well [text] names a NASCAR race: nil = not NASCAR, or another of its series; 0 = at this track; 1 = no track named.
    public static func nascarMatch(_ text: String, _ r: HubRace) -> Int? {
        let t = " \(normTeam(text)) "
        if !t.contains(" nascar ") { return nil }
        func series(_ x: String) -> Int? { x.contains(" truck") ? 2 : x.contains(" xfinity ") || x.contains(" reilly ") ? 1 : x.contains(" cup ") ? 0 : nil }
        let mine = series(" \(normTeam(r.gp)) "), named = series(t)
        if let mine, let named, mine != named { return nil }
        let track = normTeam(r.gp.range(of: " at ").map { String(r.gp[$0.upperBound...]) } ?? "")
        return track.count >= 3 && t.contains(" \(track) ") ? 0 : 1
    }

    /// A tour's scoreboard, which comes as whole tournaments with both tours' matches → [day]'s singles of the tour's own.
    /// [HubSide.score]: sets won.
    public static func parseTennis(_ root: JSONValue, league: HubLeague, day: HubDay, _ tz: TimeZone) -> [HubGame] {
        let draw = league.slug == "wta" ? "womens-singles" : "mens-singles"
        return root.ha("events").flatMap { e -> [HubGame] in
            e.ha("groupings").filter { $0.ho("grouping").hs("slug") == draw }.flatMap { $0.ha("competitions") }.compactMap { c -> HubGame? in
                guard let start = time(c.hs("date")), HubDay.of(ms: start, tz) == day else { return nil }
                let cs = c.ha("competitors").hubStableSorted { ($0.hs("homeAway") != "home" ? 1 : 0) < ($1.hs("homeAway") != "home" ? 1 : 0) }
                let sides = cs.compactMap { p -> HubSide? in
                    let a = p.ho("athlete")
                    guard let n = a.hs("displayName"), let id = p.hs("id") else { return nil } // not drawn yet
                    let last = n.split(separator: " ").last.map(String.init) ?? n
                    return HubSide(id: id, name: n, short: a.hs("shortName") ?? n, abbr: String(last.prefix(3)).uppercased(), logo: a.ho("flag").hs("href"),
                                   score: String(p.ha("linescores").filter { $0.hs("winner") == "true" }.count))
                }
                guard sides.count == 2, let id = c.hs("id") else { return nil }
                func sets(_ p: JSONValue) -> [Int] { p.ha("linescores").compactMap { $0.hs("value").flatMap(Double.init).map { Int($0) } } }
                let score = zip(sets(cs[0]), sets(cs[1])).map { "\($0)-\($1)" }.joined(separator: " ")
                let type = c.ho("status").ho("type")
                return HubGame(id: id, league: league, leagueName: [e.hs("name"), league.name].compactMap { $0 }.joined(separator: " · "), leagueLogo: nil,
                               start: start, state: state(type.hs("state")), detail: score.isEmpty ? type.hs("shortDetail") ?? "" : score,
                               home: sides[0], away: sides[1], broadcasts: [], timed: c.hs("timeValid") != "false")
            }
        }
    }

    /// Tennis: the players' match by name, else (1) any tennis: most programmes name only the tournament.
    public static func tennisMatch(_ text: String, _ g: HubGame) -> Int? {
        gameMatch(text, g.home, g.away) ?? (" \(normTeam(text)) ".contains(" tennis ") ? 1 : nil)
    }

    /// ESPN's day is the US Eastern one, so a game after midnight here is in its answer for the day before. True where [l]'s
    /// games can be: not Europe's own leagues in Europe (that's most leagues, and a request each).
    public static func startsTheDayBefore(_ l: HubLeague, offsetHours: Int) -> Bool {
        ![.cricket, .f1, .golf, .nascar, .tennis].contains(l.sport) && !l.sdb &&
            (offsetHours >= 4 || l.region.late && !(l.sport == .rugby && l.region == .international))
    }

    /// How long the day before's answer keeps: while one of its games ([spill], those on the day shown) is on, or about to
    /// be, not at all.
    public static func spillMaxAge(_ spill: [HubGame], now: Int64) -> Int64 {
        if spill.contains(where: { $0.state != .post && $0.start < now + 90_000 }) { return 0 }
        if spill.contains(where: { $0.state != .post }) { return 30 * 60_000 }
        return 6 * 3_600_000
    }

    /// How long TheSportsDB's [games] of [day] keep (nil = none saved): half an hour only where a score is still to come.
    public static func sdbMaxAge(_ games: [HubGame]?, day: HubDay, today: HubDay) -> Int64 {
        guard let games else { return 0 }
        if day < today.adding(days: -1) { return .max }
        if day > today || games.allSatisfy({ $0.state == .post && dbDone.contains($0.detail) }) { return 6 * 3_600_000 }
        return 30 * 60_000
    }

    /// False: the league's next event ([next], TheSportsDB's answer) is well after [day], or there is none. A race's practice
    /// comes before the event it names.
    public static func sdbMayPlay(_ next: JSONValue, day: HubDay) -> Bool {
        let limit = day.adding(days: 3)
        return next.ha("events").contains { e in
            guard let d = e.hs("dateEvent") else { return true }
            guard let parsed = HubDay(iso: d) else { return true }
            return parsed <= limit
        }
    }

    /// The free key gives at most [sdbCap] events a day, but a round whole: the rounds (number, season) a full day's events are in.
    public static func sdbRounds(_ day: JSONValue) -> [HubRound] {
        let events = day.ha("events")
        guard events.count >= sdbCap else { return [] }
        var out: [HubRound] = []
        for e in events {
            guard let r = e.hs("intRound"), !r.isEmpty, r != "0", let s = e.hs("strSeason"), !s.isEmpty else { continue }
            let x = HubRound(round: r, season: s)
            if !out.contains(x) { out.append(x) }
        }
        return out
    }

    /// Every event in a round of its own (boxing: the season's cards in number order): the full day's others have the numbers either side.
    public static func roundPerEvent(_ rounds: [HubRound]) -> Bool { rounds.count >= sdbCap }

    static let sdbCap = 3
    /// More cards than this either side of the three known ones: not looked for.
    static let sdbMoreCards = 4

    /// ESPN marks a level game settled on penalties W or L ("1-1 L"); football counts it as a draw (#68).
    public static func formResult(_ result: String, _ score: String) -> String {
        let p = score.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        return p.count == 2 && !p[0].isEmpty && p[0] == p[1] ? "D" : result
    }

    /// ESPN `keyEvents` (football), newest first; delays and other noise left out.
    public static func parseKeyEvents(_ root: JSONValue) -> [HubKeyEvent] {
        Array(root.ha("keyEvents").compactMap { e -> HubKeyEvent? in
            let type = e.ho("type").hs("type") ?? ""
            let kind: HubEventKind
            if e.hs("scoringPlay") == "true" || type.hasPrefix("goal") || type == "own-goal" { kind = .goal }
            else if type == "kickoff" { kind = .kickoff }
            else if type == "halftime" { kind = .halftime }
            else if type == "start-2nd-half" { kind = .secondHalf }
            else if type == "end-regular-time" || type == "full-time" { kind = .fulltime }
            else if type == "yellow-card" { kind = .yellow }
            else if type == "red-card" || type == "second-yellow-card" { kind = .red }
            else if type == "substitution" { kind = .sub }
            else { return nil }
            return HubKeyEvent(kind: kind, minute: e.ho("clock").hs("displayValue") ?? "", teamId: e.ho("team").hs("id"),
                               who: e.ha("participants").compactMap { $0.ho("athlete").hs("displayName") })
        }.reversed())
    }

    /// A match summary: the game, both team sheets (lineups, form), the box score and the key events.
    public static func parseSummary(_ root: JSONValue, league: HubLeague) -> HubMatch {
        let header = root.ho("header")
        let comp = header.hfirst("competitions")
        let hl = header.ho("league")
        let g = game(header ?? .object([:]), comp, league, hl.hs("name") ?? league.name, hl.hfirst("logos").hs("href"))
        let sides = comp.ha("competitors").compactMap(side)
        var forms: [String: [HubFormGame]] = [:]
        for f in root.ha("lastFiveGames") {
            let games = f.ha("events").compactMap { e -> HubFormGame? in
                guard let r = e.hs("gameResult") else { return nil }
                let score = e.hs("score") ?? ""
                return HubFormGame(result: formResult(r, score), score: score, opponent: e.ho("opponent").hs("displayName") ?? "",
                                   atVs: e.hs("atVs") ?? "", league: e.hs("leagueAbbreviation") ?? "", date: time(e.hs("gameDate")) ?? 0)
            }
            if let id = f.ho("team").hs("id") { forms[id] = games }
        }
        var rosters: [String: JSONValue] = [:]
        for r in root.ha("rosters") { if let id = r.ho("team").hs("id") { rosters[id] = r } }
        let teams = sides.map { side -> HubTeamSheet in
            let r = rosters[side.id]
            let players = r.ha("roster").compactMap { p -> HubPlayer? in
                guard let name = p.ho("athlete").hs("shortName") ?? p.ho("athlete").hs("displayName") else { return nil }
                return HubPlayer(jersey: p.hs("jersey") ?? "", name: name, position: p.ho("position").hs("abbreviation") ?? "",
                                 starter: p.hs("starter") == "true", place: Int(p.hs("formationPlace") ?? "") ?? 0,
                                 subbedIn: p.hs("subbedIn") == "true", subbedOut: p.hs("subbedOut") == "true")
            }
            let formation = r.hs("formation").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            return HubTeamSheet(side: side, formation: formation, starters: players.filter(\.starter), subs: players.filter { !$0.starter }, form: forms[side.id] ?? [])
        }
        // Per team: its statistics by label, in ESPN's order (first position kept, last value wins, like Kotlin's associate).
        var byTeam: [String: (keys: [String], values: [String: String])] = [:]
        for t in root.ho("boxscore").ha("teams") {
            guard let id = t.ho("team").hs("id") else { continue }
            var keys: [String] = [], values: [String: String] = [:]
            for s in t.ha("statistics") {
                let l = s.hs("label") ?? ""
                if values[l] == nil { keys.append(l) }
                values[l] = s.hs("displayValue") ?? ""
            }
            byTeam[id] = (keys, values)
        }
        let home = sides.count > 0 ? byTeam[sides[0].id] : nil
        let away = sides.count > 1 ? byTeam[sides[1].id] : nil
        let stats = (home?.keys ?? []).filter { !$0.isEmpty && away?.values[$0] != nil }
            .map { HubStatLine(label: $0, home: home!.values[$0]!, away: away!.values[$0]!) }
        return HubMatch(game: g, teams: teams, stats: stats, venue: root.ho("gameInfo").ho("venue").hs("fullName"), events: parseKeyEvents(root))
    }

    /// Standings: one table per child (conference, group), or the root's own.
    public static func parseStandings(_ root: JSONValue) -> [HubTable] {
        var children = root.ha("children"); if children.isEmpty { children = [root] }
        return children.compactMap { child -> HubTable? in
            let entries = child.ho("standings").ha("entries")
            if entries.isEmpty { return nil }
            var abbr: [String: String] = [:]
            let rows = entries.compactMap { e -> HubTableRow? in
                guard let team = side(e) else { return nil }
                var st: [String: String] = [:]
                for s in e.ha("stats") {
                    if let n = s.hs("name"), let a = s.hs("abbreviation"), abbr[n] == nil { abbr[n] = a }
                    st[s.hs("name") ?? ""] = s.hs("displayValue") ?? ""
                }
                // NBA/NFL have no rank: their playoff seed orders the conference.
                let zone = e.ho("note").hs("color").map { String($0.drop { $0 == "#" }) }
                return HubTableRow(rank: (st["rank"] ?? st["playoffSeed"]).flatMap { Int($0) } ?? 0, team: team, stats: st, zone: hex(zone))
            }.hubStableSorted { ($0.rank == 0 ? Int.max : $0.rank) < ($1.rank == 0 ? Int.max : $1.rank) }
            return HubTable(name: child.hs("name") ?? root.hs("name") ?? "", rows: rows, abbr: abbr)
        }
    }

    /// A league's team list (the team picker).
    public static func parseTeams(_ root: JSONValue) -> [HubSide] {
        root.hfirst("sports").hfirst("leagues").ha("teams").compactMap { t in t.ho("team").flatMap(side) }
    }

    /// When a finished game most likely ended: kick-off plus the sport's usual length with breaks (ESPN gives no end time).
    public static func usualEnd(_ g: HubGame) -> Int64 {
        let minutes: Int64
        // Darts' "race" is a TheSportsDB event with no teams: its own length.
        switch g.league.sport == .darts ? nil : g.race?.session {
        case .race?: minutes = 120
        case .sprint?: minutes = 45
        case nil:
            switch g.league.sport {
            case .football: minutes = 115
            case .rugby: minutes = 100
            case .americanFootball: minutes = 195
            case .basketball, .hockey: minutes = 150
            case .cricket: minutes = 480
            case .f1: minutes = 120
            case .golf: minutes = 600
            case .baseball: minutes = 190
            case .rugbyLeague: minutes = 105
            case .aussieRules, .tennis: minutes = 150
            case .mma: minutes = 30
            case .nascar: minutes = 240
            case .motorsport: minutes = 120
            case .boxing, .darts: minutes = 240
            case .handball, .gaelic: minutes = 100
            case .wrestling: minutes = 180
            case .lacrosse: minutes = 150
            }
        default: minutes = 60 // practice and qualifying
        }
        return g.start + 60_000 * minutes
    }
}
