import SwiftUI
import IMDKit

// Shared SportsHub pieces (SportsScreen.kt / RaceUi.kt): panel, pills, badges, game cards, score cards, names.

func sportName(_ s: HubSport) -> String {
    switch s {
    case .football: S.s("sports_sport_football"); case .americanFootball: S.s("sports_sport_american_football")
    case .basketball: S.s("sports_sport_basketball"); case .hockey: S.s("sports_sport_hockey")
    case .rugby: S.s("sports_sport_rugby"); case .cricket: S.s("sports_sport_cricket")
    case .f1: S.s("sports_sport_f1"); case .golf: S.s("sports_sport_golf"); case .mma: S.s("sports_sport_mma")
    case .nascar: S.s("sports_sport_nascar"); case .motorsport: S.s("sports_sport_motorsport"); case .boxing: S.s("sports_sport_boxing")
    case .darts: S.s("sports_sport_darts"); case .handball: S.s("sports_sport_handball"); case .gaelic: S.s("sports_sport_gaelic")
    case .wrestling: S.s("sports_sport_wrestling"); case .lacrosse: S.s("sports_sport_lacrosse"); case .baseball: S.s("sports_sport_baseball")
    case .rugbyLeague: S.s("sports_sport_rugby_league"); case .aussieRules: S.s("sports_sport_aussie_rules"); case .tennis: S.s("sports_sport_tennis")
    }
}

func regionName(_ r: HubRegion) -> String {
    func country(_ c: String) -> String { Locale.current.localizedString(forRegionCode: c) ?? c }
    switch r {
    case .none: return ""
    case .england: return S.s("sports_region_england")
    case .scotland: return S.s("sports_region_scotland")
    case .europe: return S.s("sports_region_europe")
    case .international: return S.s("sports_region_international")
    case .asia: return S.s("sports_region_asia")
    // Real countries: the system's own name for them, in the app's language.
    default: return r.country.map(country) ?? ""
    }
}

/// F1: the session's name, e.g. "Practice 2"; golf's round ("Round 2 - In Progress") instead.
func sessionName(_ r: HubRace) -> String {
    if let n = r.note { return n }
    switch r.session {
    case .fp1: return S.s("sports_f1_practice", 1)
    case .fp2: return S.s("sports_f1_practice", 2)
    case .fp3: return S.s("sports_f1_practice", 3)
    case .sprintQualifying: return S.s("sports_f1_sprint_qualifying")
    case .sprint: return S.s("sports_f1_sprint")
    case .qualifying: return S.s("sports_f1_qualifying")
    case .race: return S.s("sports_f1_race")
    }
}

func raceTitle(_ g: HubGame) -> String { g.race.map { $0.gp + " · " + sessionName($0) } ?? "" }

/// The time it starts; its day when the time isn't known (TheSportsDB, #68).
func startTime(_ g: HubGame) -> String { g.timed ? clockTime(g.start) : dayDate(g.start) }

/// Before kick-off: the day too, when the time is known ("Sat 5 Dec 15:00"); else just the day.
func startLine(_ g: HubGame) -> String { (g.timed ? dayDate(g.start) + " " : "") + startTime(g) }

/// "19:45" before kick-off, ESPN's "63'" / "FT" after; a game on another local day says which ("Wed 00:00").
func gameStatus(_ g: HubGame, day: HubDay? = nil) -> String {
    // Five sets don't fit a card: the set being played (the sets won are by the names).
    if g.league.sport == .tennis && g.state != .pre {
        return g.state == .in ? (g.detail.split(separator: " ").last.map(String.init) ?? g.detail) : "Final"
    }
    if g.state != .pre { return g.detail }
    if !g.timed { return dayDate(g.start).split(separator: " ").first.map(String.init) ?? "" }
    if let day, HubDay.of(ms: g.start) != day {
        return (dayDate(g.start).split(separator: " ").first.map(String.init) ?? "") + " " + clockTime(g.start)
    }
    return clockTime(g.start)
}

/// ESPN's "660e36" as a colour.
func hubColour(_ hex: String?) -> Color? { hex.flatMap { UInt32($0, radix: 16) }.map { Color(argb: 0xFF000000 | $0) } }
func hubLuminance(_ hex: String?) -> Double {
    guard let v = hex.flatMap({ UInt32($0, radix: 16) }) else { return 0 }
    func lin(_ c: UInt32) -> Double { let x = Double(c) / 255; return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin((v >> 16) & 0xFF) + 0.7152 * lin((v >> 8) & 0xFF) + 0.0722 * lin(v & 0xFF)
}

let PANEL_TINT = Color(argb: 0x12FFFFFF)

extension View {
    /// A rounded panel: a faint tint and a hairline rim (Celestial Glass).
    func hubPanel() -> some View {
        background(RoundedRectangle(cornerRadius: 20.dp).fill(PANEL_TINT))
            .overlay(RoundedRectangle(cornerRadius: 20.dp).stroke(Color(argb: 0x22FFFFFF), lineWidth: 1.dp))
            .clipShape(RoundedRectangle(cornerRadius: 20.dp))
    }
}

struct HubPill: View {
    let text: String
    var selected = false
    var focused = false
    var small = false
    var fill = false
    @Environment(\.theme) private var theme
    var body: some View {
        Text(text).font(.inter(small ? 11 : 12, .medium)).lineLimit(1)
            .foregroundStyle(focused ? Color.black : selected ? .white : theme.colors.muted.color)
            .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, (small ? 10 : 14).dp).padding(.vertical, (small ? 4 : 6).dp)
            .background(RoundedRectangle(cornerRadius: 15.dp, style: .continuous).fill(focused ? Color.white : selected ? Color(argb: 0x33FFFFFF) : Color(argb: 0x14FFFFFF)))
            .appleFocus(focused, radius: 15, lift: .tile)
    }
}

/// A team / league badge, fetched at the size drawn (rounded up to 40 px steps so sizes share cache entries).
struct HubBadge: View {
    let url: String?
    let size: CGFloat
    var body: some View {
        let px = (Int(size.rounded(.up)) + 39) / 40 * 40
        RemoteImage(url: SportsHub.smallLogo(url, px: px)) { Color.clear }
            .frame(width: size, height: size)
            .id(url)
    }
}

/// Settings' slider switch (TiviMate style): the accent fills the track when on.
struct HubToggle: View {
    let on: Bool
    let focused: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 12.dp).fill(on ? theme.colors.accent.color : focused ? Color(argb: 0xFFB0B0B0) : Color(argb: 0x40FFFFFF))
            Circle().fill(Color.white).frame(width: 18.dp, height: 18.dp).padding(3.dp)
        }
        .frame(width: 44.dp, height: 24.dp)
    }
}

/// A Settings row with a switch (SettingRow with toggle).
struct HubSwitchRow: View {
    let title: String
    let explanation: String
    let on: Bool
    var enabled = true
    let focused: Bool
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.inter(16)).foregroundStyle(focused ? Color.black : .white)
                Text(explanation).font(.inter(12)).foregroundStyle(focused ? Color(argb: 0xFF555555) : Color(argb: 0x9EFFFFFF))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer().frame(width: 16.dp)
            HubToggle(on: on, focused: focused)
        }
        .padding(.horizontal, 18.dp).padding(.vertical, 12.dp)
        .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(focused ? Color.white : Color(argb: 0x14FFFFFF)))
        .appleFocus(focused, radius: 10, lift: .tile)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// A game in a league's row: both teams (badge, name, score) and the time or state.
struct GameCard: View {
    let g: HubGame
    let favTeams: Set<String>
    let focused: Bool
    var day: HubDay? = nil
    var width: CGFloat = 206.dp
    @Environment(\.theme) private var theme

    var body: some View {
        let colors = theme.colors
        let fg: Color = focused ? colors.onFocus.color : .white
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3.dp) {
                if g.race != nil { RaceCardLines(g: g, fg: fg) }
                else {
                    ForEach(Array([g.home, g.away].enumerated()), id: \.offset) { _, side in
                        let fav = favTeams.contains(SportsHub.teamKey(g.league.sport, side.id))
                        HStack(spacing: 0) {
                            HubBadge(url: side.logo, size: 16.dp)
                            // Two innings ("356 & 307/5d") leave no room for the name (#70).
                            Text(side.shortScore.contains("&") ? side.abbr : side.short).font(.inter(12, fav ? .bold : .regular)).foregroundStyle(fg).lineLimit(1)
                                .padding(.leading, 6.dp).frame(maxWidth: .infinity, alignment: .leading)
                            if g.state != .pre { Text(side.shortScore).font(.inter(13, .bold)).foregroundStyle(fg).lineLimit(1).fixedSize() }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(gameStatus(g, day: day)).font(.inter(10, g.state == .in ? .bold : .regular)).lineLimit(2).multilineTextAlignment(.trailing)
                .foregroundStyle(g.state == .in ? (focused ? Color(argb: 0xFFC62828) : colors.accent.color) : focused ? colors.onFocus.color : colors.muted.color)
                .frame(width: 44.dp, alignment: .trailing).padding(.leading, 6.dp)
        }
        .padding(.horizontal, 9.dp)
        .frame(width: width, height: 56.dp)
        .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(focused ? Color.white : colors.cell.color))
        .appleFocus(focused, radius: 10, lift: .tile)
    }
}

/// A session card's two lines: the Grand Prix, then the session (and the leader once it has started).
struct RaceCardLines: View {
    let g: HubGame
    let fg: Color
    var body: some View {
        if let r = g.race {
            Text(r.gp).font(.inter(12)).foregroundStyle(fg).lineLimit(1)
            let lead = r.order.first.flatMap { g.state != .pre ? " · " + SportsHub.withScore($0.short, $0) : nil } ?? ""
            Text(sessionName(r) + lead).font(.inter(12, .medium)).foregroundStyle(fg).lineLimit(1)
        }
    }
}

/// The pane without a channel: both badges, the score (or kick-off) and the league.
struct ScoreCard: View {
    let g: HubGame
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HubBadge(url: g.leagueLogo, size: 16.dp)
                Text(g.leagueName).font(.inter(11)).foregroundStyle(colors.muted.color).lineLimit(1).padding(.leading, 6.dp)
            }
            if let r = g.race {
                Text(r.gp).font(.inter(16, .bold)).foregroundStyle(.white).lineLimit(1).padding(.top, 8.dp)
                Text(sessionName(r)).font(.inter(13)).foregroundStyle(.white).lineLimit(1)
                if g.state == .pre {
                    Text(startTime(g)).font(.inter(24, .bold)).foregroundStyle(.white).padding(.top, 6.dp)
                } else {
                    ForEach(Array(r.order.prefix(3).enumerated()), id: \.offset) { i, d in
                        Text(SportsHub.withScore("\(i + 1). \(d.name)", d)).font(.inter(12)).foregroundStyle(.white).lineLimit(1)
                    }
                }
            } else {
                // A cricket score ("356 & 307/5d") goes one side a line, smaller (#70).
                let cricket = g.league.sport == .cricket
                HStack(spacing: 0) {
                    side(g.home)
                    Text(g.state == .pre ? startTime(g) : cricket ? "\(g.home.shortScore)\n\(g.away.shortScore)" : "\(g.home.shortScore) – \(g.away.shortScore)")
                        .font(.inter(cricket && g.state != .pre ? 14 : 24, .bold)).foregroundStyle(.white).multilineTextAlignment(.center)
                        .lineLimit(cricket ? 2 : 1).minimumScaleFactor(0.6).frame(width: (cricket ? 100 : 80).dp)
                    side(g.away)
                }
                .padding(.top, 10.dp)
            }
            if g.state != .pre {
                Text(g.detail).font(.inter(11)).foregroundStyle(g.state == .in ? colors.accent.color : colors.muted.color).padding(.top, 6.dp)
            }
        }
        .padding(14.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hubPanel()
    }

    private func side(_ s: HubSide) -> some View {
        VStack(spacing: 0) {
            HubBadge(url: s.logo, size: 46.dp)
            Text(s.short).font(.inter(12)).foregroundStyle(.white).lineLimit(1).padding(.top, 4.dp)
        }
        .frame(width: 110.dp)
    }
}

/// A countdown ticking once a second ("1:02:03", "2d 4h").
struct HubCountdown: View {
    let to: Int64
    let key: String
    let font: Font
    let color: Color
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, (to - Int64(ctx.date.timeIntervalSince1970 * 1000)) / 1000)
            let text = left >= 86_400 ? "\(left / 86_400)d \(left % 86_400 / 3600)h"
                : String(format: "%d:%02d:%02d", left / 3600, left % 3600 / 60, left % 60)
            Text(S.s(key, text)).font(font).foregroundStyle(color)
        }
    }
}
