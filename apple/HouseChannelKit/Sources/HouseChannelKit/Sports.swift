import Foundation

// Port of the Android SportsTicker's data side (League, Game, ScoreFetcher, buildScores/buildLines)
// so the Apple TV's built-in ticker shows exactly what the Android tickers show.

public struct League: Equatable {
    public let key, label, path: String
    /// Badge colour (classic look) and LED colour (Vegas look), 0xAARRGGBB.
    public let color, led: UInt32

    public static let all: [League] = [
        League(key: "nfl", label: "NFL", path: "football/nfl", color: 0xFF1565C0, led: 0xFF4FC3FF),
        League(key: "ncaaf", label: "NCAAF", path: "football/college-football", color: 0xFF8E1B1B, led: 0xFFFF6B6B),
        League(key: "nba", label: "NBA", path: "basketball/nba", color: 0xFFC9082A, led: 0xFFFF4D6D),
        League(key: "wnba", label: "WNBA", path: "basketball/wnba", color: 0xFFE65100, led: 0xFFFFA040),
        League(key: "ncaab", label: "NCAAB", path: "basketball/mens-college-basketball", color: 0xFF00695C, led: 0xFF3CFFD0),
        League(key: "nhl", label: "NHL", path: "hockey/nhl", color: 0xFF455A64, led: 0xFFE6ECFF),
        League(key: "mlb", label: "MLB", path: "baseball/mlb", color: 0xFF2E7D32, led: 0xFF7CFF6B),
        League(key: "mls", label: "MLS", path: "soccer/usa.1", color: 0xFF6A1B9A, led: 0xFFE08CFF),
        League(key: "epl", label: "EPL", path: "soccer/eng.1", color: 0xFF4527A0, led: 0xFFB98CFF),
    ]
    /// Leagues that play daily: also pull tomorrow's slate so lines exist after tonight's games start.
    public static let daily: Set<String> = ["nba", "wnba", "ncaab", "nhl", "mlb", "mls", "epl"]
    public static func byKey(_ k: String) -> League? { all.first { $0.key == k } }

    public func scoreboardURL(dates: String? = nil) -> URL {
        URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard" + (dates.map { "?dates=\($0)" } ?? ""))!
    }
}

public struct Game: Equatable {
    public var league: League
    public var id = ""
    public var awayAbbr = "", homeAbbr = "", awayScore = "", homeScore = ""
    public var state = "pre", detail = ""
    public var situation: String?
    public var awayPoss = false, homePoss = false, awayWin = false, homeWin = false
    public var startMs: Int64 = 0
    public var hasOdds = false
    public var awaySpread: String?, homeSpread: String?, homeSpreadOpen: String?
    public var awayML: String?, homeML: String?, total: String?, provider: String?
    public init(league: League) { self.league = league }
}

public enum ESPN {
    public static func parse(_ data: Data, league: League) throws -> [Game] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProtocolError("espn: not an object")
        }
        guard let events = root["events"] as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        let isoNoSec = DateFormatter()          // ESPN sends "2026-11-26T18:00Z" (no seconds)
        isoNoSec.locale = Locale(identifier: "en_US_POSIX"); isoNoSec.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        var out: [Game] = []
        for e in events {
            guard let comp = (e["competitions"] as? [[String: Any]])?.first,
                  let st = (e["status"] as? [String: Any])?["type"] as? [String: Any],
                  let cs = comp["competitors"] as? [[String: Any]] else { continue }
            var g = Game(league: league)
            g.id = e["id"] as? String ?? ""
            g.state = st["state"] as? String ?? "pre"
            g.detail = st["shortDetail"] as? String ?? ""
            if let ds = e["date"] as? String, let d = iso.date(from: ds) ?? isoNoSec.date(from: ds) {
                g.startMs = Int64(d.timeIntervalSince1970 * 1000)
            }
            let sit = comp["situation"] as? [String: Any]
            let possId = sit?["possession"] as? String ?? ""
            if g.state == "in", let dd = sit?["shortDownDistanceText"] as? String, !dd.isEmpty { g.situation = dd }
            var home = false, away = false
            for c in cs {
                guard let t = c["team"] as? [String: Any] else { continue }
                let abbr = t["abbreviation"] as? String ?? t["shortDisplayName"] as? String ?? "?"
                let poss = !possId.isEmpty && possId == (t["id"] as? String)
                let win = c["winner"] as? Bool ?? false
                let score = c["score"] as? String ?? ""
                if c["homeAway"] as? String == "home" {
                    g.homeAbbr = abbr; g.homeScore = score; g.homePoss = poss; g.homeWin = win; home = true
                } else {
                    g.awayAbbr = abbr; g.awayScore = score; g.awayPoss = poss; g.awayWin = win; away = true
                }
            }
            parseOdds(&g, comp["odds"] as? [[String: Any]])
            if home && away { out.append(g) }
        }
        return out
    }

    private static func parseOdds(_ g: inout Game, _ arr: [[String: Any]]?) {
        guard let o = arr?.first else { return }
        let ps = o["pointSpread"] as? [String: Any], ml = o["moneyline"] as? [String: Any]
        g.homeSpread = pick(ps, "home", "close", "line")
        g.awaySpread = pick(ps, "away", "close", "line")
        g.homeSpreadOpen = pick(ps, "home", "open", "line")
        g.homeML = pick(ml, "home", "close", "odds")
        g.awayML = pick(ml, "away", "close", "odds")
        if let ou = (o["overUnder"] as? NSNumber)?.doubleValue { g.total = num(ou) }
        if g.homeSpread == nil, let sp = (o["spread"] as? NSNumber)?.doubleValue {
            g.homeSpread = signed(sp); g.awaySpread = signed(-sp)
        }
        g.provider = (o["provider"] as? [String: Any])?["name"] as? String ?? ""
        g.hasOdds = g.homeSpread != nil || g.homeML != nil || g.total != nil
    }

    static func num(_ v: Double) -> String { v == v.rounded() ? String(Int64(v)) : String(v) }
    static func signed(_ v: Double) -> String { v > 0 ? "+" + num(v) : num(v) }

    private static func pick(_ root: [String: Any]?, _ side: String, _ when: String, _ field: String) -> String? {
        guard let b = (root?[side] as? [String: Any])?[when] as? [String: Any] else { return nil }
        let raw: String?
        if let s = b[field] as? String { raw = s } else if let n = b[field] as? NSNumber { raw = n.stringValue } else { raw = nil }
        guard let v = raw?.trimmingCharacters(in: .whitespaces), !v.isEmpty, v != "null" else { return nil }
        return v
    }
}

/// One run of styled text on a ticker row. badge != 0 marks a league tag (badge = classic colour).
public struct Seg: Equatable {
    public let text: String
    public let color: UInt32
    public let bold: Bool
    public let badge: UInt32
    public init(_ text: String, _ color: UInt32, _ bold: Bool = false, _ badge: UInt32 = 0) {
        self.text = text; self.color = color; self.bold = bold; self.badge = badge
    }
}

public struct TickerFilter {
    public var favs: Set<String> = []
    public var favOnly = false
    public var hideFinal = false
    public init(favs: Set<String> = [], favOnly: Bool = false, hideFinal: Bool = false) {
        self.favs = favs; self.favOnly = favOnly; self.hideFinal = hideFinal
    }
    /// "KC, dal lal" -> ["KC", "DAL", "LAL"]
    public static func favs(_ raw: String) -> Set<String> {
        Set(raw.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { $0.uppercased() })
    }
}

/// TickerService.refresh/buildScores/buildLines, minus the networking.
public enum Board {
    // palette (TickerService.java)
    public static let white: UInt32 = 0xFFFFFFFF, grey: UInt32 = 0xFF90A4AE, dim: UInt32 = 0xFF546E7A,
        gold: UInt32 = 0xFFFFC107, live: UInt32 = 0xFFFF5252, green: UInt32 = 0xFF69F0AE
    public static let amber: UInt32 = 0xFFFFB000, ledRed: UInt32 = 0xFFFF3B2F, ledGreen: UInt32 = 0xFF3CFF5A,
        ledWhite: UInt32 = 0xFFFFF4D6, ledDim: UInt32 = 0xFFB07A10, ledFav: UInt32 = 0xFFFFE066

    public static func isFav(_ g: Game, _ favs: Set<String>) -> Bool {
        favs.contains(g.homeAbbr.uppercased()) || favs.contains(g.awayAbbr.uppercased())
    }

    /// Live first, then upcoming by start, then finals; lines = pre-game games with odds, by start.
    /// `tomorrow` adds next-day odds for daily leagues (not already in today's list).
    public static func compose(today: [Game], tomorrow: [Game] = [], filter: TickerFilter) -> (games: [Game], lines: [Game], live: Int) {
        let favOnly = filter.favOnly && !filter.favs.isEmpty
        var live: [Game] = [], pre: [Game] = [], post: [Game] = []
        var odds: [String: Game] = [:], order: [String] = []
        func addOdds(_ g: Game) {
            let k = g.league.key + g.id
            if g.state == "pre", g.hasOdds, odds[k] == nil { odds[k] = g; order.append(k) }
        }
        for g in today where !favOnly || isFav(g, filter.favs) {
            switch g.state {
            case "in": live.append(g)
            case "post": if !filter.hideFinal { post.append(g) }
            default: pre.append(g)
            }
            addOdds(g)
        }
        for g in tomorrow where !favOnly || isFav(g, filter.favs) { addOdds(g) }
        pre.sort { $0.startMs < $1.startMs }
        let lines = order.compactMap { odds[$0] }.sorted { $0.startMs < $1.startMs }
        return (live + pre + post, lines, live.count)
    }

    public static func scores(_ games: [Game], favs: Set<String>, led: Bool, now: Date = Date(),
                              tz: TimeZone = .current) -> [Seg] {
        let cTeam = led ? amber : white, cScore = led ? ledWhite : white, cLead = led ? ledGreen : gold,
            cDim = led ? ledDim : grey, cLive = led ? ledRed : live, cSit = led ? ledGreen : green,
            cFav = led ? ledFav : gold
        var s: [Seg] = []
        for g in games {
            s.append(Seg(g.league.label, g.league.led, true, g.league.color))
            s.append(Seg(" ", white))
            let isLive = g.state == "in"
            if g.state == "pre" {
                team(&s, g.awayAbbr, favs, false, cTeam, cFav, led)
                s.append(Seg(" @ ", cDim))
                team(&s, g.homeAbbr, favs, false, cTeam, cFav, led)
                s.append(Seg("  " + when(g, board: led, now: now, tz: tz), cDim))
            } else {
                let a = Int(g.awayScore.trimmingCharacters(in: .whitespaces)) ?? 0
                let h = Int(g.homeScore.trimmingCharacters(in: .whitespaces)) ?? 0
                let awayUp = g.awayWin || (isLive && a > h), homeUp = g.homeWin || (isLive && h > a)
                team(&s, g.awayAbbr, favs, g.awayPoss, cTeam, cFav, led)
                s.append(Seg(" " + g.awayScore, awayUp ? cLead : cScore, true))
                s.append(Seg("  ", cScore))
                team(&s, g.homeAbbr, favs, g.homePoss, cTeam, cFav, led)
                s.append(Seg(" " + g.homeScore, homeUp ? cLead : cScore, true))
                s.append(Seg("  " + (led ? g.detail.uppercased() : g.detail), isLive ? cLive : cDim, isLive))
                if isLive, let sit = g.situation { s.append(Seg("  " + (led ? sit.uppercased() : sit), cSit)) }
            }
            s.append(Seg(led ? "   \u{2022}   " : "      ", led ? ledRed : dim))
        }
        return s
    }

    /// Sportsbook board: NFL  LAC +4.5 +185  BAL -4.5▼ -225  O/U 38.5  SUN 12:00P
    public static func lines(_ games: [Game], favs: Set<String>, now: Date = Date(), tz: TimeZone = .current) -> [Seg] {
        var s: [Seg] = []
        for g in games {
            s.append(Seg(g.league.label, g.league.led, true, g.league.color))
            s.append(Seg(" ", amber))
            side(&s, g.awayAbbr, g.awaySpread, nil, g.awayML, favs)
            s.append(Seg("  ", amber))
            side(&s, g.homeAbbr, g.homeSpread, g.homeSpreadOpen, g.homeML, favs)
            if let t = g.total {
                s.append(Seg("  O/U ", ledDim))
                s.append(Seg(t, ledWhite, true))
            }
            s.append(Seg("  " + when(g, board: true, now: now, tz: tz), ledDim))
            s.append(Seg("   \u{2022}   ", ledRed))
        }
        if let prov = games.first?.provider, !prov.isEmpty {
            s.append(Seg("ODDS: " + prov.uppercased(), ledDim))
            s.append(Seg("   \u{2022}   ", ledRed))
        }
        return s
    }

    public static func messageColor(_ name: String, led: Bool) -> UInt32 {
        switch name {
        case "red": return led ? ledRed : live
        case "amber": return amber
        case "green": return led ? ledGreen : green
        case "yellow": return led ? ledFav : gold
        default: return led ? ledWhite : white
        }
    }

    private static func side(_ s: inout [Seg], _ abbr: String, _ spread: String?, _ open: String?, _ ml: String?, _ favs: Set<String>) {
        let fav = favs.contains(abbr.uppercased())
        s.append(Seg((fav ? "*" : "") + abbr, fav ? ledFav : amber, true))
        if let spread {
            s.append(Seg(" " + spread, lineColor(spread), true))
            if let c = parse(spread), let o = parse(open), c != o { s.append(Seg(c > o ? "\u{25B2}" : "\u{25BC}", ledWhite)) }
        }
        if let ml { s.append(Seg(" " + ml, lineColor(ml))) }
    }

    static func lineColor(_ v: String) -> UInt32 {
        let t = v.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("-") { return ledRed }
        if t.hasPrefix("+") { return ledGreen }
        return ledWhite      // PK / EVEN
    }

    private static func parse(_ v: String?) -> Double? {
        guard let v else { return nil }
        return Double(v.replacingOccurrences(of: "+", with: "").trimmingCharacters(in: .whitespaces))
    }

    private static func team(_ s: inout [Seg], _ abbr: String, _ favs: Set<String>, _ poss: Bool,
                             _ base: UInt32, _ favCol: UInt32, _ led: Bool) {
        let fav = favs.contains(abbr.uppercased())
        let star = fav ? (led ? "*" : "\u{2605}") : ""
        s.append(Seg(star + abbr + (poss ? " \u{25C0}" : ""), fav ? favCol : base, fav || led))
    }

    static func when(_ g: Game, board: Bool, now: Date, tz: TimeZone) -> String {
        guard g.startMs > 0 else { return g.detail }
        let d = Date(timeIntervalSince1970: Double(g.startMs) / 1000)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let same = cal.isDate(d, inSameDayAs: now)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
        f.dateFormat = board ? (same ? "h:mma" : "EEE h:mma") : (same ? "h:mm a" : "EEE h:mm a")
        let out = f.string(from: d)
        return board ? out.uppercased().replacingOccurrences(of: "AM", with: "A").replacingOccurrences(of: "PM", with: "P") : out
    }

    /// yyyyMMdd for tomorrow (ESPN `dates=`).
    public static func tomorrowKey(now: Date = Date(), tz: TimeZone = .current) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyyMMdd"
        return f.string(from: now.addingTimeInterval(86_400))
    }
}
