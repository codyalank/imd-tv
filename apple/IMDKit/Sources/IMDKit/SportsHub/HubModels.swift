import Foundation

// SportsHub (#26): ESPN's public site API (undocumented, no key). Port of data/sports/Espn.kt (models and league list).
// Every type is prefixed `Hub` (the app also imports HouseChannelKit, which has its own League/Game/ESPN...).

/// In Kotlin's Sport.entries order (Change sport and Settings list them so). Motorsport to wrestling aren't on ESPN:
/// TheSportsDB (#68).
public enum HubSport: String, CaseIterable, Sendable, Hashable {
    case football = "soccer", americanFootball = "football", basketball = "basketball", hockey = "hockey", baseball = "baseball",
         rugby = "rugby", rugbyLeague = "rugby-league", aussieRules = "australian-football", cricket = "cricket", f1 = "racing",
         golf = "golf", tennis = "tennis", mma = "mma", nascar = "nascar",
         motorsport = "motorsport", boxing = "boxing", darts = "darts", handball = "handball", gaelic = "gaelic", wrestling = "wrestling",
         lacrosse = "lacrosse"
    /// The prefix of team keys and the settings' sport key ("soccer").
    public var key: String { rawValue }
    /// ESPN's own name for it in links (NASCAR is under "racing", as F1).
    public var path: String { self == .nascar ? "racing" : rawValue }
}

/// [country]: its ISO code, for the system's name for it. [late]: its games can kick off after midnight in Europe.
public enum HubRegion: String, CaseIterable, Sendable, Hashable {
    case none, england, scotland, ireland, spain, germany, italy, france, netherlands, portugal, belgium, turkey, greece, austria, denmark,
         norway, sweden, usa, mexico, brazil, argentina, australia, japan, china, india, southAfrica, saudiArabia, europe, asia, international
    public var country: String? {
        switch self {
        case .ireland: "IE"; case .spain: "ES"; case .germany: "DE"; case .italy: "IT"; case .france: "FR"; case .netherlands: "NL"
        case .portugal: "PT"; case .belgium: "BE"; case .turkey: "TR"; case .greece: "GR"; case .austria: "AT"; case .denmark: "DK"
        case .norway: "NO"; case .sweden: "SE"; case .usa: "US"; case .mexico: "MX"; case .brazil: "BR"; case .argentina: "AR"
        case .australia: "AU"; case .japan: "JP"; case .china: "CN"; case .india: "IN"; case .southAfrica: "ZA"; case .saudiArabia: "SA"
        case .none, .england, .scotland, .europe, .asia, .international: nil
        }
    }
    public var late: Bool {
        switch self {
        case .none, .usa, .mexico, .brazil, .argentina, .australia, .japan, .china, .india, .asia, .international: true
        default: false
        }
    }
}

/// [slug] is ESPN's league path, e.g. "eng.1"; [id] = "soccer/eng.1", the form settings keep.
/// [region] groups Followed competitions (.none = no heading); [cup] puts it in the cup column; [table] = ESPN has standings for it.
/// [optIn]: fetched for the day's games only once followed (every league is a request per refresh).
/// [sdbWords]: from TheSportsDB ([slug] is its league id); programmes on TV name it by one of these words (#68).
/// [query]: added to its day's request.
public struct HubLeague: Sendable, Hashable, Identifiable {
    public var sport: HubSport
    public var slug: String
    public var name: String
    public var region: HubRegion
    public var cup: Bool
    public var table: Bool
    public var optIn: Bool
    public var sdbWords: [String]?
    public var query: String
    public init(sport: HubSport, slug: String, name: String, region: HubRegion = .none, cup: Bool = false, table: Bool? = nil, optIn: Bool = false,
                sdbWords: [String]? = nil, query: String = "") {
        self.sport = sport; self.slug = slug; self.name = name; self.region = region; self.cup = cup; self.table = table ?? !cup; self.optIn = optIn
        self.sdbWords = sdbWords; self.query = query
    }
    public var id: String { "\(sport.key)/\(slug)" }
    public var sdb: Bool { sdbWords != nil }
}

public enum HubGameState: String, Sendable, Hashable { case pre, `in`, post }

/// [color] / [altColor]: ESPN's home and away colours, "660e36". [form]: ESPN's last results, newest first ("DWWLW").
public struct HubSide: Sendable, Hashable {
    public var id: String, name: String, short: String, abbr: String
    public var logo: String?, score: String?
    public var color: String?, altColor: String?, form: String?
    public init(id: String, name: String, short: String, abbr: String, logo: String?, score: String?,
                color: String? = nil, altColor: String? = nil, form: String? = nil) {
        self.id = id; self.name = name; self.short = short; self.abbr = abbr; self.logo = logo; self.score = score
        self.color = color; self.altColor = altColor; self.form = form
    }
    /// Cricket's score carries its overs ("78 (23.2/50 ov, target 224)"), which fit only small print (#70).
    public var shortScore: String { score.map { s in s.range(of: " (").map { String(s[..<$0.lowerBound]) } ?? s } ?? "" }
    public var overs: String {
        guard let s = score, let r = s.range(of: " (") else { return "" }
        let rest = s[r.upperBound...]
        return String(rest.hasSuffix(")") ? rest.dropLast() : rest)
    }
}

public enum HubRaceSession: String, CaseIterable, Sendable, Hashable { case fp1, fp2, fp3, sprintQualifying, sprint, qualifying, race }

/// [score]: golf's to-par total ("-12"); F1 has none.
public struct HubDriver: Sendable, Hashable {
    public var id: String, name: String, short: String, flag: String?, score: String?
    public init(id: String, name: String, short: String, flag: String?, score: String? = nil) {
        self.id = id; self.name = name; self.short = short; self.flag = flag; self.score = score
    }
}

/// One session of a race weekend: [gp] "Qatar Grand Prix", [place] the words a guide may name it by, [order] the drivers in finishing
/// (or running) order. Golf uses it for a tournament: [note] then stands in for the session ("Round 2 - In Progress").
public struct HubRace: Sendable, Hashable {
    public var gp: String, session: HubRaceSession, place: Set<String>, order: [HubDriver], note: String?
    public init(gp: String, session: HubRaceSession, place: Set<String>, order: [HubDriver], note: String? = nil) {
        self.gp = gp; self.session = session; self.place = place; self.order = order; self.note = note
    }
}

public struct HubGame: Sendable, Hashable, Identifiable {
    public var id: String
    public var league: HubLeague
    public var leagueName: String
    public var leagueLogo: String?
    /// Kick-off, epoch ms.
    public var start: Int64
    public var state: HubGameState
    /// "FT", "63'", "Q3 4:12"; for PRE the screen shows the local kick-off time instead.
    public var detail: String
    public var home: HubSide
    public var away: HubSide
    public var broadcasts: [String]
    /// F1: the session; [home] and [away] are then both the Grand Prix. Golf: the tournament.
    public var race: HubRace?
    /// Cricket: ESPN's id of the series, which its match page is asked for by (#70: not "header").
    public var series: String?
    /// False: the day is known, the time isn't (TheSportsDB).
    public var timed: Bool
    public init(id: String, league: HubLeague, leagueName: String, leagueLogo: String?, start: Int64, state: HubGameState, detail: String,
                home: HubSide, away: HubSide, broadcasts: [String], race: HubRace? = nil, series: String? = nil, timed: Bool = true) {
        self.id = id; self.league = league; self.leagueName = leagueName; self.leagueLogo = leagueLogo; self.start = start; self.state = state
        self.detail = detail; self.home = home; self.away = away; self.broadcasts = broadcasts; self.race = race
        self.series = series; self.timed = timed
    }
    /// Whether the team ("soccer:362" or a favourite "soccer:362:Aston Villa"'s key) plays. Every F1 team is in every session.
    public func has(_ teamKey: String) -> Bool {
        if race != nil { return teamKey.hasPrefix(league.sport.key + ":") }
        return teamKey == SportsHub.teamKey(league.sport, home.id) || teamKey == SportsHub.teamKey(league.sport, away.id)
    }
}

/// An F1 driver's team and number (Jolpica: ESPN's feed has no teams for drivers).
public struct HubDriverTeam: Sendable, Hashable {
    public var name: String, code: String, number: String?, team: String, points: String
    public init(name: String, code: String, number: String?, team: String, points: String) {
        self.name = name; self.code = code; self.number = number; self.team = team; self.points = points
    }
}

public struct HubPlayer: Sendable, Hashable {
    public var jersey: String, name: String, position: String, starter: Bool, place: Int, subbedIn: Bool, subbedOut: Bool
    public init(jersey: String, name: String, position: String, starter: Bool, place: Int, subbedIn: Bool, subbedOut: Bool) {
        self.jersey = jersey; self.name = name; self.position = position; self.starter = starter; self.place = place
        self.subbedIn = subbedIn; self.subbedOut = subbedOut
    }
}

public struct HubFormGame: Sendable, Hashable {
    public var result: String, score: String, opponent: String, atVs: String, league: String, date: Int64
}

public struct HubTeamSheet: Sendable, Hashable {
    public var side: HubSide, formation: String?, starters: [HubPlayer], subs: [HubPlayer], form: [HubFormGame]
}

public struct HubStatLine: Sendable, Hashable { public var label: String, home: String, away: String }

public enum HubEventKind: String, Sendable, Hashable { case kickoff, halftime, secondHalf, fulltime, goal, yellow, red, sub }

/// One line of the match page's events panel; [who] = scorer / booked player, or (in, out) for a substitution.
public struct HubKeyEvent: Sendable, Hashable { public var kind: HubEventKind, minute: String, teamId: String?, who: [String] }

public struct HubMatch: Sendable, Hashable {
    public var game: HubGame?, teams: [HubTeamSheet], stats: [HubStatLine], venue: String?, events: [HubKeyEvent]
    public init(game: HubGame?, teams: [HubTeamSheet], stats: [HubStatLine], venue: String?, events: [HubKeyEvent] = []) {
        self.game = game; self.teams = teams; self.stats = stats; self.venue = venue; self.events = events
    }
    /// SportsHub › Spoiler-free (#90): no stats, events, scores or recent form.
    public func spoilerFree() -> HubMatch {
        var m = self
        m.game = game?.spoilerFree(); m.stats = []; m.events = []
        m.teams = teams.map { t in var t = t; t.side.score = nil; t.side.form = nil; t.form = []; return t }
        return m
    }
}

extension HubGame {
    /// SportsHub › Spoiler-free (#90): no scores, results or finishing order; a finished game only says it's over. A live
    /// game keeps its clock ("63'") but not a sentence ("India need 45 runs").
    public func spoilerFree() -> HubGame {
        var g = self
        g.home.score = nil; g.home.form = nil; g.away.score = nil; g.away.form = nil
        g.detail = state == .post ? "FT" : state == .in && race == nil && !detail.contains(where: { $0.isLetter && $0.isLowercase }) ? detail : ""
        g.race?.order = []
        return g
    }
}

/// [stats]: ESPN's figures by name ("wins", "points"); [zone]: its colour for the place ("81D6AC", Champions League; "FF7F84", relegation).
public struct HubTableRow: Sendable, Hashable { public var rank: Int, team: HubSide, stats: [String: String], zone: String? }

/// [abbr]: ESPN's short heading for each stat name ("winPercent" → "PCT").
public struct HubTable: Sendable, Hashable { public var name: String, rows: [HubTableRow], abbr: [String: String] }

/// A cached or fresh answer; [stale] = the network failed and this is the last good copy from [updatedAt] (epoch ms).
public struct HubFetched<T: Sendable>: Sendable {
    public var value: T, updatedAt: Int64, stale: Bool
    public init(value: T, updatedAt: Int64, stale: Bool) { self.value = value; self.updatedAt = updatedAt; self.stale = stale }
}
extension HubFetched: Equatable where T: Equatable {}

/// A calendar day (local), the unit ESPN's scoreboards are asked for.
public struct HubDay: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var year: Int, month: Int, day: Int
    public init(year: Int, month: Int, day: Int) { self.year = year; self.month = month; self.day = day }
    /// "2026-12-05" (TheSportsDB's dateEvent); nil when it isn't one.
    public init?(iso: String) {
        let p = iso.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 3, let y = p[0], let m = p[1], let d = p[2], (1...12).contains(m), (1...31).contains(d) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    static func calendar(_ tz: TimeZone) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }

    public static func today(_ tz: TimeZone = .current, now: Date = Date()) -> HubDay { of(now, tz) }
    public static func of(_ date: Date, _ tz: TimeZone = .current) -> HubDay {
        let c = calendar(tz).dateComponents([.year, .month, .day], from: date)
        return HubDay(year: c.year!, month: c.month!, day: c.day!)
    }
    public static func of(ms: Int64, _ tz: TimeZone = .current) -> HubDay { of(Date(timeIntervalSince1970: Double(ms) / 1000), tz) }

    public func adding(days n: Int) -> HubDay {
        let c = HubDay.calendar(TimeZone(identifier: "UTC")!)
        let d = c.date(from: DateComponents(year: year, month: month, day: day))!
        return HubDay.of(c.date(byAdding: .day, value: n, to: d)!, TimeZone(identifier: "UTC")!)
    }
    /// "20261124", ESPN's dates= form.
    public var basic: String { String(format: "%04d%02d%02d", year, month, day) }
    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public static func < (a: HubDay, b: HubDay) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
}

/// A TheSportsDB round of a league's season (its free key's day is cut at three events, a round isn't).
public struct HubRound: Sendable, Hashable { public var round: String, season: String }

/// Namespace for SportsHub's pure functions (parsers, matching, ordering).
public enum SportsHub {
    static func soccer(_ slug: String, _ name: String, _ r: HubRegion, cup: Bool = false, table: Bool? = nil) -> HubLeague {
        HubLeague(sport: .football, slug: slug, name: name, region: r, cup: cup, table: table)
    }
    static func extra(_ slug: String, _ name: String, _ r: HubRegion, cup: Bool = false, table: Bool? = nil) -> HubLeague {
        HubLeague(sport: .football, slug: slug, name: name, region: r, cup: cup, table: table, optIn: true)
    }
    static func sdb(_ sport: HubSport, _ id: String, _ name: String, _ words: String...) -> HubLeague {
        HubLeague(sport: sport, slug: id, name: name, table: false, sdbWords: words)
    }
    /// ESPN's college basketball day is only the top 25 teams' games (11 of 121 on 5 Dec 2026) unless asked for all of Division I.
    static let allColleges = "&groups=50&limit=300"

    /// Every competition SportsHub knows, in display order.
    public static let leagues: [HubLeague] = [
        soccer("eng.1", "Premier League", .england), soccer("eng.2", "Championship", .england),
        soccer("eng.fa", "FA Cup", .england, cup: true), soccer("eng.league_cup", "League Cup", .england, cup: true),
        soccer("eng.trophy", "EFL Trophy", .england, cup: true), soccer("eng.charity", "Community Shield", .england, cup: true),
        soccer("sco.1", "Scottish Premiership", .scotland),
        soccer("sco.tennents", "Scottish Cup", .scotland, cup: true), soccer("sco.cis", "Scottish League Cup", .scotland, cup: true),
        soccer("esp.1", "LaLiga", .spain), soccer("esp.copa_del_rey", "Copa del Rey", .spain, cup: true), soccer("esp.super_cup", "Supercopa", .spain, cup: true),
        soccer("ger.1", "Bundesliga", .germany), soccer("ger.dfb_pokal", "DFB-Pokal", .germany, cup: true), soccer("ger.super_cup", "Supercup", .germany, cup: true),
        soccer("ita.1", "Serie A", .italy), soccer("ita.coppa_italia", "Coppa Italia", .italy, cup: true), soccer("ita.super_cup", "Supercoppa", .italy, cup: true),
        soccer("fra.1", "Ligue 1", .france), soccer("fra.coupe_de_france", "Coupe de France", .france, cup: true),
        soccer("fra.super_cup", "Trophée des Champions", .france, cup: true),
        soccer("uefa.champions", "Champions League", .europe, cup: true, table: true), soccer("uefa.europa", "Europa League", .europe, cup: true, table: true),
        soccer("uefa.europa.conf", "Conference League", .europe, cup: true, table: true),
        // #68: Ireland, Saudi Arabia, Asia and national teams, fetched once followed.
        extra("eng.3", "League One", .england), extra("eng.4", "League Two", .england), extra("eng.5", "National League", .england),
        extra("irl.1", "League of Ireland Premier Division", .ireland),
        extra("ksa.1", "Saudi Pro League", .saudiArabia), extra("ksa.kings.cup", "King's Cup", .saudiArabia, cup: true),
        extra("afc.champions", "AFC Champions League Elite", .asia, cup: true, table: true),
        extra("fifa.world", "World Cup", .international, cup: true, table: true),
        extra("fifa.worldq.uefa", "World Cup Qualifying (Europe)", .international, cup: true, table: true),
        extra("uefa.euro", "European Championship", .international, cup: true, table: true),
        extra("uefa.euroq", "Euro Qualifying", .international, cup: true, table: true),
        extra("uefa.nations", "Nations League", .international, cup: true, table: true),
        extra("fifa.friendly", "International Friendlies", .international, cup: true),
        extra("concacaf.gold", "Gold Cup", .international, cup: true, table: true),
        extra("concacaf.nations.league", "CONCACAF Nations League", .international, cup: true, table: true),
        extra("conmebol.america", "Copa América", .international, cup: true, table: true),
        extra("afc.asian.cup", "AFC Asian Cup", .international, cup: true, table: true),
        extra("caf.nations", "Africa Cup of Nations", .international, cup: true, table: true),
        // Followed only, like those above. Swiss, Romanian, Polish and Albanian leagues: ESPN's feeds stopped in 2025 or don't exist.
        extra("eng.w.1", "Women's Super League", .england), extra("esp.2", "LaLiga 2", .spain), extra("ger.2", "2. Bundesliga", .germany),
        extra("ita.2", "Serie B", .italy), extra("fra.2", "Ligue 2", .france),
        extra("ned.1", "Eredivisie", .netherlands), extra("por.1", "Primeira Liga", .portugal), extra("por.taca.portugal", "Taça de Portugal", .portugal, cup: true),
        extra("bel.1", "Belgian Pro League", .belgium), extra("tur.1", "Süper Lig", .turkey), extra("gre.1", "Greek Super League", .greece),
        extra("aut.1", "Austrian Bundesliga", .austria), extra("den.1", "Danish Superliga", .denmark), extra("nor.1", "Eliteserien", .norway), extra("swe.1", "Allsvenskan", .sweden),
        extra("usa.1", "MLS", .usa), extra("usa.nwsl", "NWSL", .usa), extra("mex.1", "Liga MX", .mexico),
        extra("bra.1", "Brasileirão", .brazil), extra("arg.1", "Argentine Liga Profesional", .argentina),
        extra("aus.1", "A-League Men", .australia), extra("jpn.1", "J.League", .japan), extra("chn.1", "Chinese Super League", .china),
        extra("ind.1", "Indian Super League", .india), extra("rsa.1", "South African Premiership", .southAfrica),
        extra("uefa.wchampions", "Women's Champions League", .europe, cup: true, table: true), extra("uefa.super_cup", "UEFA Super Cup", .europe, cup: true),
        extra("conmebol.libertadores", "Copa Libertadores", .international, cup: true, table: true),
        extra("conmebol.sudamericana", "Copa Sudamericana", .international, cup: true, table: true),
        extra("concacaf.champions", "CONCACAF Champions Cup", .international, cup: true),
        extra("caf.champions", "CAF Champions League", .international, cup: true, table: true),
        HubLeague(sport: .americanFootball, slug: "nfl", name: "NFL"), HubLeague(sport: .basketball, slug: "nba", name: "NBA"),
        HubLeague(sport: .hockey, slug: "nhl", name: "NHL"), HubLeague(sport: .baseball, slug: "mlb", name: "MLB"),
        HubLeague(sport: .rugby, slug: "267979", name: "Premiership Rugby", region: .england), HubLeague(sport: .rugby, slug: "270559", name: "Top 14", region: .france),
        HubLeague(sport: .rugby, slug: "270557", name: "United Rugby Championship", region: .europe),
        HubLeague(sport: .rugby, slug: "271937", name: "Champions Cup", region: .europe, cup: true),
        HubLeague(sport: .rugby, slug: "272073", name: "Challenge Cup", region: .europe, cup: true),
        HubLeague(sport: .rugby, slug: "180659", name: "Six Nations", region: .international, cup: true, table: true),
        HubLeague(sport: .rugby, slug: "244293", name: "The Rugby Championship", region: .international, cup: true, table: true),
        HubLeague(sport: .rugby, slug: "164205", name: "Rugby World Cup", region: .international, cup: true, table: true),
        HubLeague(sport: .rugbyLeague, slug: "3", name: "NRL"), HubLeague(sport: .aussieRules, slug: "afl", name: "AFL"),
        HubLeague(sport: .f1, slug: "f1", name: "Formula 1", table: true),
        // #68: US college sports (followed only), golf tours (a leaderboard, like F1) and UFC (a card of fights).
        // #87: the whole of Division I (FBS + FCS, 104 games on 31 Oct 2026); ESPN's default day is FBS only (47).
        HubLeague(sport: .americanFootball, slug: "college-football", name: "College Football", table: false, optIn: true, query: "&groups=90&limit=400"),
        HubLeague(sport: .basketball, slug: "mens-college-basketball", name: "Men's College Basketball", table: false, optIn: true, query: allColleges),
        HubLeague(sport: .basketball, slug: "fiba", name: "FIBA World Cup", region: .international, cup: true, optIn: true),
        HubLeague(sport: .basketball, slug: "womens-college-basketball", name: "Women's College Basketball", table: false, optIn: true, query: allColleges),
        // #89: more NCAA sports; ESPN's default day already has every game of these.
        HubLeague(sport: .hockey, slug: "mens-college-hockey", name: "Men's College Hockey", table: false, optIn: true),
        HubLeague(sport: .hockey, slug: "womens-college-hockey", name: "Women's College Hockey", table: false, optIn: true),
        HubLeague(sport: .baseball, slug: "college-baseball", name: "College Baseball", table: false, optIn: true),
        HubLeague(sport: .football, slug: "usa.ncaa.m.1", name: "NCAA Men's Soccer", region: .usa, table: false, optIn: true),
        HubLeague(sport: .football, slug: "usa.ncaa.w.1", name: "NCAA Women's Soccer", region: .usa, table: false, optIn: true),
        // #89: ESPN lists no lacrosse teams out of season, so Favourite teams may be empty until it starts (February).
        HubLeague(sport: .lacrosse, slug: "mens-college-lacrosse", name: "Men's College Lacrosse", table: false, optIn: true),
        HubLeague(sport: .lacrosse, slug: "womens-college-lacrosse", name: "Women's College Lacrosse", table: false, optIn: true),
        HubLeague(sport: .golf, slug: "pga", name: "PGA Tour", table: false), HubLeague(sport: .golf, slug: "eur", name: "DP World Tour", table: false),
        HubLeague(sport: .golf, slug: "lpga", name: "LPGA Tour", table: false),
        HubLeague(sport: .tennis, slug: "atp", name: "ATP", table: false), HubLeague(sport: .tennis, slug: "wta", name: "WTA", table: false),
        HubLeague(sport: .mma, slug: "ufc", name: "UFC", table: false), HubLeague(sport: .mma, slug: "pfl", name: "PFL", table: false),
        HubLeague(sport: .nascar, slug: "nascar-premier", name: "NASCAR Cup Series", table: false),
        HubLeague(sport: .nascar, slug: "nascar-secondary", name: "NASCAR O'Reilly Auto Parts Series", table: false),
        HubLeague(sport: .nascar, slug: "nascar-truck", name: "NASCAR Truck Series", table: false),
        sdb(.motorsport, "4407", "MotoGP", "motogp", "moto gp"), sdb(.motorsport, "4371", "Formula E", "formula e"), sdb(.motorsport, "4489", "Supercars", "supercars"),
        sdb(.boxing, "4445", "Boxing", "boxing"), sdb(.wrestling, "4444", "WWE", "wwe", "raw", "smackdown"), sdb(.darts, "4554", "PDC Darts", "darts"),
        sdb(.handball, "4533", "Handball-Bundesliga", "handball"), sdb(.handball, "4536", "French LNH Division 1", "handball"),
        sdb(.handball, "4980", "EHF Champions League", "handball"), sdb(.handball, "5275", "EHF European League", "handball"),
        sdb(.gaelic, "5564", "All-Ireland Senior Football Championship", "gaa"), sdb(.gaelic, "5565", "All-Ireland Senior Hurling Championship", "gaa"),
        sdb(.gaelic, "5566", "Connacht Senior Football Championship", "gaa"), sdb(.gaelic, "5567", "Leinster Senior Football Championship", "gaa"),
        sdb(.gaelic, "5568", "Munster Senior Football Championship", "gaa"), sdb(.gaelic, "5569", "Ulster Senior Football Championship", "gaa"),
        sdb(.gaelic, "5570", "Munster Senior Hurling Championship", "gaa"), sdb(.gaelic, "5571", "Leinster Senior Hurling Championship", "gaa"),
        // Cricket has no league list: one header feed of the current series.
        HubLeague(sport: .cricket, slug: "header", name: "Cricket"),
    ]

    public static func league(id: String) -> HubLeague? { leagues.first { $0.id == id } }

    /// Favourite teams are kept as "soccer:362:Aston Villa" (ESPN team ids are per sport).
    public static func teamKey(_ sport: HubSport, _ id: String) -> String { "\(sport.key):\(id)" }
    public static func favouriteKey(_ sport: HubSport, _ id: String, _ name: String) -> String { "\(teamKey(sport, id)):\(name)" }
    public static func favouriteName(_ fav: String) -> String {
        let p = fav.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        return p.count > 2 ? String(p[2]) : ""
    }
    public static func favouriteTeamKey(_ fav: String) -> String {
        fav.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).prefix(2).joined(separator: ":")
    }

    /// The standings columns for [s]: ESPN stat names in order (each sport's own table).
    public static func tableColumns(_ s: HubSport) -> [String] {
        switch s {
        case .football: return ["gamesPlayed", "wins", "ties", "losses", "pointsFor", "pointsAgainst", "pointDifferential", "points"]
        case .americanFootball: return ["wins", "losses", "ties", "winPercent", "pointsFor", "pointsAgainst", "differential"]
        case .basketball: return ["wins", "losses", "winPercent", "gamesBehind", "streak"]
        case .hockey: return ["gamesPlayed", "wins", "losses", "otLosses", "pointsFor", "pointsAgainst", "points"]
        case .rugby: return ["gamesPlayed", "gamesWon", "gamesDrawn", "gamesLost", "pointsFor", "pointsAgainst", "pointsDifference", "bonusPoints", "points"]
        case .baseball: return ["wins", "losses", "winPercent", "gamesBehind", "streak"]
        case .rugbyLeague: return ["gamesPlayed", "gamesWon", "gamesDrawn", "gamesLost", "pointsFor", "pointsAgainst", "pointsDifference", "points"]
        case .aussieRules: return ["gamesPlayed", "wins", "losses", "ties", "pointsFor", "pointsAgainst", "percentage", "points"]
        case .f1: return ["championshipPts"]
        case .cricket, .golf, .tennis, .mma, .nascar, .motorsport, .boxing, .darts, .handball, .gaelic, .wrestling, .lacrosse: return []
        }
    }

    /// A standings figure as the table shows it: AFL's percentage to one decimal ("137.200" is too wide for its column).
    public static func tableCell(_ column: String, _ value: String) -> String {
        guard column == "percentage", let r = value.range(of: #"(\.\d)\d+$"#, options: .regularExpression) else { return value }
        return String(value[..<r.lowerBound]) + String(value[r].prefix(2))
    }

    /// Golfers, fighters, players and drivers aren't teams, and TheSportsDB's lists aren't read.
    public static func hasTeams(_ l: HubLeague) -> Bool { ![.golf, .tennis, .mma, .nascar].contains(l.sport) && !l.sdb }

    /// The sports that start with a kick-off; the others just start.
    public static func kicksOff(_ s: HubSport) -> Bool { [.football, .americanFootball, .rugby, .rugbyLeague].contains(s) }

    /// ESPN has no cricket team list: the Test nations by their ESPNcricinfo ids, which its scoreboards use (#68).
    public static let cricketNations: [HubSide] = [("1", "England"), ("2", "Australia"), ("3", "South Africa"), ("4", "West Indies"), ("5", "New Zealand"),
        ("6", "India"), ("7", "Pakistan"), ("8", "Sri Lanka"), ("9", "Zimbabwe"), ("25", "Bangladesh"), ("29", "Ireland"), ("40", "Afghanistan")]
        .map { HubSide(id: $0.0, name: $0.1, short: $0.1, abbr: $0.1, logo: "https://a.espncdn.com/i/teamlogos/cricket/500/\($0.0).png", score: nil) }

    /// ESPN's image resizer: badges come as 500 px PNGs; the screens draw them small.
    public static func smallLogo(_ url: String?, px: Int = 96) -> String? {
        guard let url else { return nil }
        guard let r = url.range(of: "https://a.espncdn.com") else { return url }
        let path = url[r.upperBound...]
        return path.hasPrefix("/i/") ? "https://a.espncdn.com/combiner/i?img=\(path)&w=\(px)&h=\(px)" : url
    }
}
