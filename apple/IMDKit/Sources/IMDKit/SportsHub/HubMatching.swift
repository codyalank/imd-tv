import Foundation

// Port of data/sports/Espn.kt's ordering and matching (pure): lineups, favourites first, and naming a game in a guide or channel name.

extension SportsHub {
    // MARK: Favourites

    /// Favourites panel: games of a favourite team first, then the followed leagues'; live before upcoming before finished, then by kick-off.
    /// [teamResults] false: a favourite team's finished game is not a favourite (only its followed league can keep it up top).
    public static func favouritesFirst(_ games: [HubGame], teams: Set<String>, leagues: Set<String>, teamResults: Bool = true) -> (favourites: [HubGame], rest: [HubGame]) {
        let teamKeys = Set(teams.map(favouriteTeamKey))
        func ofTeam(_ g: HubGame) -> Bool { teamKeys.contains(where: g.has) }
        let fav = games.filter { g in (ofTeam(g) && (teamResults || g.state != .post)) || leagues.contains(g.league.id) }
            .hubStableSorted { a, b in
                let ka = (ofTeam(a) ? 0 : 1, stateRank(a.state), a.start), kb = (ofTeam(b) ? 0 : 1, stateRank(b.state), b.start)
                return ka < kb
            }
        let ids = Set(fav.map(\.id))
        return (fav, games.filter { !ids.contains($0.id) }.hubStableSorted { $0.start < $1.start })
    }

    static func stateRank(_ s: HubGameState) -> Int { s == .in ? 0 : s == .pre ? 1 : 2 }

    /// A league's row: live games first, then those still to kick off (soonest first), full time last.
    public static func liveFirst(_ games: [HubGame]) -> [HubGame] {
        games.hubStableSorted { (stateRank($0.state), $0.start) < (stateRank($1.state), $1.start) }
    }

    // MARK: Lineups

    static let depthOf: [(String, Int)] = [("G", 0), ("CD", 1), ("CB", 1), ("LB", 1), ("RB", 1), ("SW", 1), ("D", 1), ("LWB", 2), ("RWB", 2), ("DM", 2),
        ("CM", 3), ("LM", 3), ("RM", 3), ("M", 3), ("AM", 4), ("LW", 4), ("RW", 4), ("CF", 5), ("F", 5), ("ST", 5)]

    /// Before kick-off ESPN gives only "D"/"M"/"F", so side and depth come from the formation place, which follows the usual
    /// numbering: 2 right-back, 3 left-back, 5/6 right/left centre-back, 4/8 the deeper midfielders (left/right), 7/11 right/left wide, 9/10 the front.
    static let placeSide: [Int: Int] = [2: 2, 3: -2, 4: -1, 5: 1, 6: -1, 7: 2, 8: 1, 9: 0, 10: 0, 11: -2]
    static func generic(_ pos: String) -> Bool { pos == "D" || pos == "M" || pos == "F" }

    static func depth(_ p: HubPlayer) -> Int {
        let base = p.position.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let d = depthOf.first { $0.0 == base }?.1 ?? 3
        // A generic midfielder at 7, 10 or 11 is the attacking line in a 4-2-3-1.
        return p.position == "M" && [7, 10, 11].contains(p.place) ? 4 : d
    }

    /// Wide (LB, LM, RW...) ±2, inside (CD-L, AM-R...) ±1, centre 0: left of the team to its right.
    static func lateral(_ p: HubPlayer) -> Int {
        let pos = p.position
        if generic(pos) { return placeSide[p.place] ?? 0 }
        if pos.hasSuffix("-L") { return -1 }
        if pos.hasSuffix("-R") { return 1 }
        if pos.hasPrefix("L") && pos.count > 1 { return -2 }
        if pos.hasPrefix("R") && pos.count > 1 { return 2 }
        return 0
    }

    /// Starters in formation lines, keeper first, each line ordered from the team's left to its right.
    /// Lines come from sorting starters by position depth and cutting them by the formation's line sizes ("4-2-3-1").
    public static func lineup(_ formation: String?, _ starters: [HubPlayer]) -> [[HubPlayer]] {
        if starters.isEmpty { return [] }
        let sorted = starters.hubStableSorted { (depth($0), $0.place) < (depth($1), $1.place) }
        let sizes = (formation?.split(separator: "-", omittingEmptySubsequences: false) ?? []).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let keeper = Array(sorted.prefix(1))
        let rest = Array(sorted.dropFirst())
        var lines: [[HubPlayer]]
        if sizes.reduce(0, +) == rest.count && sizes.allSatisfy({ $0 >= 0 }) {
            var at = 0
            lines = sizes.map { n in defer { at += n }; return Array(rest[at..<at + n]) }
        } else {
            // Formation missing or odd: one line per depth.
            let groups = Dictionary(grouping: rest, by: depth)
            lines = groups.keys.sorted().map { groups[$0]! }
        }
        return [keeper] + lines.map { $0.hubStableSorted { (lateral($0), $0.place) < (lateral($1), $1.place) } }
    }

    // MARK: Names

    static let aliases: [String: [String]] = [
        "manchester united": ["man utd", "man united"], "manchester city": ["man city"],
        "tottenham hotspur": ["spurs", "tottenham"], "wolverhampton wanderers": ["wolves"],
        "brighton & hove albion": ["brighton"], "nottingham forest": ["nott'm forest", "forest"],
        "paris saint-germain": ["psg", "paris sg"], "internazionale": ["inter milan", "inter"],
        "afc bournemouth": ["bournemouth"], "west ham united": ["west ham"], "newcastle united": ["newcastle"],
        "sheffield united": ["sheff utd"], "sheffield wednesday": ["sheff wed"], "queens park rangers": ["qpr"],
        "west bromwich albion": ["west brom"], "bayern munich": ["bayern"], "borussia dortmund": ["dortmund"],
    ]

    /// Last words many clubs share: on their own they'd name the wrong team ("Leeds United" isn't any "... United").
    static let genericTeamWords: Set<String> = ["united", "city", "town", "county", "albion", "rovers", "wanderers", "athletic", "rangers",
        "hotspur", "wednesday", "forest", "sporting", "club", "milan", "real", "athletico", "atletico", "olympique", "dynamo", "dinamo"]

    /// Lower case, no accents, no "&"/"FC"/"AFC" and no punctuation: how team names are compared with programme titles.
    public static func normTeam(_ s: String) -> String {
        let decomposed = s.lowercased().decomposedStringWithCanonicalMapping
        var out = String.UnicodeScalarView()
        for u in decomposed.unicodeScalars {
            switch u.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: break
            }
            if u == "&" { out.append(contentsOf: " and ".unicodeScalars); continue }
            let ok = ("a"..."z").contains(u) || ("0"..."9").contains(u) || u == "'" || u == " "
            out.append(ok ? u : " ")
        }
        return String(out).split(separator: " ").filter { $0 != "fc" && $0 != "afc" && $0 != "cf" }.joined(separator: " ")
    }

    /// The names a team may go by in a programme title, normalised (in order, no repeats).
    public static func teamNames(_ side: HubSide) -> [String] {
        let n = ([side.name, side.short] + (aliases[side.name.lowercased()] ?? [])).map(normTeam)
        // "CSU Craiova" → "craiova"
        let last = n.compactMap { name -> String? in
            guard let r = name.range(of: " ", options: .backwards) else { return nil }
            let w = String(name[r.upperBound...])
            return w.count >= 4 && !genericTeamWords.contains(w) ? w : nil
        }
        var seen = Set<String>()
        return (n + last).filter { $0.count >= 3 && seen.insert($0).inserted }
    }

    /// A programme title names both teams (whole words).
    public static func titleNamesGame(_ title: String, _ home: HubSide, _ away: HubSide) -> Bool { gameMatch(title, home, away) != nil }

    // After normTeam ("-", "@", ":" are spaces by then): what may stand between two team names in a fixture.
    static let versus: Set<String> = ["", "v", "vs", "versus", "x", "at", "gegen", "contra", "contre"]

    static func matches(_ pattern: String, _ s: String) -> [NSTextCheckingResult] {
        (try? NSRegularExpression(pattern: pattern))?.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) ?? []
    }

    /// How well [text] names the game: nil = not both teams; 0 = as a fixture ("Arsenal v Dortmund", either order) and the
    /// only fixture named; 1 = both teams loosely, or among several fixtures (a goals show listing the night's games).
    public static func gameMatch(_ text: String, _ home: HubSide, _ away: HubSide) -> Int? {
        let t = " \(normTeam(text)) "
        let ns = t as NSString
        let h = teamNames(home).filter { t.contains(" \($0) ") }
        let a = teamNames(away).filter { t.contains(" \($0) ") }
        if h.isEmpty || a.isEmpty { return nil }
        // Up to two words between "v" and [y]: [y] may be the club's last word only ("Brighton vs Universitatea Craiova").
        func pair(_ x: String, _ y: String) -> Bool {
            let p = " \(NSRegularExpression.escapedPattern(for: x)) (\\S* )?((\\S+ ){0,2})\(NSRegularExpression.escapedPattern(for: y)) "
            return matches(p, t).contains { m in
                func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
                let v = g(1).trimmingCharacters(in: .whitespaces)
                return versus.contains(v) && (!v.isEmpty || g(2).isEmpty)
            }
        }
        let fixture = h.contains { x in a.contains { y in pair(x, y) || pair(y, x) } }
        let fixtures = matches(" (v|vs|versus) ", t).count
        return fixture && fixtures <= 1 ? 0 : 1
    }

    // MARK: F1 and golf

    static let teamAliases: [String: String] = ["rb": "racing bulls", "visa cash app rb": "racing bulls", "kick sauber": "sauber"]

    /// "Haas F1 Team" (Jolpica) and "Haas" (ESPN) are the same team.
    public static func sameTeam(_ a: String, _ b: String) -> Bool {
        func n(_ s: String) -> String {
            var x = normTeam(s)
            if x.hasSuffix(" f1 team") { x.removeLast(" f1 team".count) }
            if x.hasSuffix(" team") { x.removeLast(" team".count) }
            return teamAliases[x] ?? x
        }
        return n(a) == n(b)
    }

    /// The ESPN driver [d] in Jolpica's list: same surname (accents aside), and the first name too when two share it.
    public static func driverTeam(_ d: HubDriver, _ teams: [HubDriverTeam]) -> HubDriverTeam? {
        let name = normTeam(d.name)
        let m = teams.filter { t in
            let full = normTeam(t.name)
            let surname = full.range(of: " ", options: .backwards).map { String(full[$0.upperBound...]) } ?? full
            return name.hasSuffix(surname)
        }
        return m.count == 1 ? m[0] : m.first { normTeam($0.name) == name }
    }

    static let f1Words = ["formula 1", "formula one", "f1", "grand prix"]
    static let sessionWords: [(HubRaceSession, [String])] = [
        (.fp1, ["practice 1", "first practice", "fp1", "practice one"]), (.fp2, ["practice 2", "second practice", "fp2", "practice two"]),
        (.fp3, ["practice 3", "third practice", "fp3", "practice three"]),
        (.sprintQualifying, ["sprint qualifying", "sprint shootout"]), (.sprint, ["sprint"]),
        (.qualifying, ["qualifying"]), (.race, ["race"]),
    ]

    /// How well [text] names the session: nil = not F1 at this place, or another session; 0 = this session; 1 = the weekend only
    /// ("Formula 1: Qatar Grand Prix"). The longest session words win ("Sprint Qualifying" isn't the sprint); "race" only when no other.
    public static func raceMatch(_ text: String, _ r: HubRace) -> Int? {
        let t = " \(normTeam(text)) "
        if !f1Words.contains(where: { t.contains(" \($0) ") }) || !r.place.contains(where: { t.contains(" \($0) ") }) { return nil }
        let found = sessionWords.compactMap { s, ws -> (HubRaceSession, Int)? in
            let n = ws.filter { t.contains(" \($0) ") }.map(\.count).max() ?? 0
            return n > 0 ? (s, n) : nil
        }
        var named: HubRaceSession?
        var best = 0
        for (s, n) in found where s != .race && n > best { named = s; best = n }
        if named == nil, found.contains(where: { $0.0 == .race }) { named = .race }
        guard let named else { return 1 }
        return named == r.session ? 0 : nil
    }

    static let golfWords = ["golf", "pga", "lpga", "dp world tour"]

    /// Golf: nil = not golf; 0 = names this tournament; 1 = golf, another or no tournament named.
    public static func golfMatch(_ text: String, _ r: HubRace) -> Int? {
        let t = " \(normTeam(text)) "
        if !golfWords.contains(where: { t.contains(" \($0) ") }) { return nil }
        return r.place.contains(where: { t.contains(" \($0) ") }) ? 0 : 1
    }
}
