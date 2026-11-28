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
        let (name, logo) = leagueHead(root, league)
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

    /// A golf tour's scoreboard → one "game" per tournament: its leaderboard as the race order.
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
            let side = HubSide(id: id, name: name, short: name, abbr: "GOLF", logo: leagueLogo, score: nil)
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
            return l.ha("events").compactMap { e in game(e, e, league, name, nil) }
        }
    }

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
        switch g.race?.session {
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
            case .mma: minutes = 30
            }
        default: minutes = 60 // practice and qualifying
        }
        return g.start + 60_000 * minutes
    }
}
