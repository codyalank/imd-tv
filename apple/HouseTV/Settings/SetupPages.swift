import SwiftUI
import IMDKit

// The add-playlist flow's pages (ui/PlaylistFlow.kt and ui/SetupPages.kt, IMD TV 1.1.0): welcome, loading, languages
// and countries, favourites, summary, and the first run's Sync as follower. D-pad by index, as the rest of the app.
// Restore backup isn't offered: tvOS has no backup files to open (Settings › Backup & sync is sync only).

/// What a heading leaves free on its right for `SetupLogo`.
let SETUP_LOGO_ROOM: CGFloat = 80.dp

/// The logo top right, where Settings has it (dfb2e24, 0b68b89).
struct SetupLogo: View {
    var body: some View {
        Image("logo").resizable().scaledToFit().frame(width: 64.dp, height: 64.dp)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 24.dp).padding(.trailing, 48.dp)
    }
}

struct SetupHeading: View {
    let title: String
    let text: String
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4.dp) {
            Text(title).font(.inter(24)).foregroundStyle(.white)
            if !text.isEmpty { Text(text).font(.inter(14)).foregroundStyle(theme.colors.muted.color).frame(maxWidth: 800.dp, alignment: .leading) }
        }
        .padding(.trailing, SETUP_LOGO_ROOM)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A pill button as Settings' (PillButton).
struct SetupPill: View {
    let text: String
    let focused: Bool
    var wide = false
    var body: some View {
        Text(text).font(.inter(16)).foregroundStyle(focused ? Color.black : .white).lineLimit(1)
            .padding(.vertical, 9.dp).padding(.horizontal, 20.dp)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(Capsule().fill(focused ? Color.white : Color(argb: 0x29FFFFFF)))
            .appleFocus(focused, radius: 16, lift: .tile)
    }
}

/// A chip: the tick has its own place, so a chip changing doesn't move the ones after it.
struct SetupChip: View {
    let text: String
    let focused: Bool
    let on: Bool
    var part = false
    @Environment(\.theme) private var theme
    var body: some View {
        let fg = focused ? Color.black : on ? Color.white : theme.colors.muted.color
        HStack(spacing: 0) {
            Text(on ? "✓" : part ? "–" : "").font(.inter(13, .bold)).foregroundStyle(fg).frame(width: 17.dp, alignment: .leading)
            Text(text).font(.inter(14, .medium)).foregroundStyle(fg).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.leading, 10.dp).padding(.trailing, 14.dp).padding(.vertical, 6.dp)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16.dp).fill(focused ? Color.white : on ? theme.colors.vodCard.color : Color(argb: 0x14FFFFFF)))
        .overlay(RoundedRectangle(cornerRadius: 16.dp).stroke(on || part ? theme.colors.accent.color : .clear, lineWidth: 1.5.dp))
    }
}

func setupCount(_ n: Int) -> String { n.formatted(.number.grouping(.automatic)) }

// MARK: - Welcome

/// First run: the phone's QR code, or on with the remote; or another box, instead.
struct WelcomeView<Phone: View>: View {
    let phone: Phone
    let onRemote: () -> Void
    let onFollow: () -> Void
    @State private var focus = 0
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 56.dp) {
            VStack(alignment: .leading, spacing: 14.dp) {
                Image("logo").resizable().scaledToFit().frame(width: 72.dp, height: 72.dp)
                Text(S.s("pl_welcome_tv")).font(.inter(32)).foregroundStyle(.white)
                Text(S.s("pl_welcome_expl")).font(.inter(16)).foregroundStyle(theme.colors.muted.color)
                VStack(alignment: .leading, spacing: 10.dp) {
                    SetupPill(text: S.s("pl_enter_remote"), focused: focus == 0)
                    SetupPill(text: S.s("pl_sync_follower"), focused: focus == 1)
                }
                .padding(.top, 10.dp)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            phone.frame(width: 280.dp)
        }
        .padding(.horizontal, 72.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onKeys { e in
            guard e.isDown || e.key == .select else { return e.key != .back }
            switch e.key {
            case .up: focus = 0
            case .down: focus = 1
            case .select: if !e.isDown { if focus == 0 { onRemote() } else { onFollow() } }
            case .back: return false // first run: Back leaves the app
            default: break
            }
            return true
        }
    }
}

// MARK: - Loading

/// A playlist being added or imported again. Back is as the button; Cancel undoes the import, so one press only asks.
struct LoadingView: View {
    @ObservedObject var flow: SetupFlow
    @ObservedObject var guide: AppGuide
    let onLeave: () -> Void
    @Environment(\.theme) private var theme

    /// Leaving an edit, or skipping the well-known channels, loses nothing.
    private var undoes: Bool { flow.job != .edit && flow.result == nil }
    private var finding: Bool { flow.result != nil } // the playlist is added

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeading(title: title, text: finding ? flow.name : S.s("pl_loading_expl"))
            TimelineView(.periodic(from: .now, by: 0.5)) { t in
                VStack(alignment: .leading, spacing: 14.dp) {
                    ForEach(flow.load?.steps ?? [], id: \.row) { s in
                        line(label(s.row), value(s, Int64(t.date.timeIntervalSince1970 * 1000)), running: s.startedAt != nil && !s.finished, done: s.finished)
                    }
                    if flow.guide && !finding { line(S.s("pl_guide"), S.s("pl_background"), running: false, done: false) }
                }
            }
            .frame(width: 560.dp, alignment: .leading).padding(.vertical, 26.dp)
            SetupPill(text: finding ? S.s("set_b_skip") : flow.job == .edit ? S.s("pl_continue_background") : S.s("set_b_cancel"), focused: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 48.dp).padding(.vertical, 28.dp).padding(.top, 36.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeys { e in
            guard e.isDown || e.key == .select else { return true }
            switch e.key {
            case .select: if !e.isDown { leave() }
            case .back: leave()
            default: break
            }
            return true
        }
    }

    private var title: String {
        if finding || flow.job == .add { return S.s("pl_loading_title") }
        if flow.job == .edit { return S.s("pl_updating_title", flow.name).trimmingCharacters(in: .whitespaces) }
        return S.s("pl_copying_title", flow.name).trimmingCharacters(in: .whitespaces)
    }

    private func leave() {
        guard undoes else { onLeave(); return }
        Menus.shared.show(MenuSpec(title: S.s(flow.job == .follow ? "pl_cancel_copy_q" : "pl_cancel_add_q") + "\n" + S.s("pl_cancel_expl"), items: [
            .init(label: S.s("pl_keep_loading")) { Menus.shared.close() },
            .init(label: S.s("pl_yes_cancel")) { Menus.shared.close(); onLeave() },
        ]))
    }

    private func label(_ r: LoadRow) -> String {
        switch r {
        case .connect: S.s(flow.m3u ? "pl_download" : "pl_connect") // an M3U comes whole, before anything in it is known
        case .channels: S.s("pl_channels"); case .movies: S.s("pl_movies"); case .series: S.s("pl_series"); case .popular: S.s("pl_popular")
        }
    }

    private func value(_ s: LoadStep, _ now: Int64) -> String? {
        if let c = s.count { return setupCount(c) }
        guard !s.finished, let at = s.startedAt else { return nil }
        if let d = s.done, let t = s.total { return S.s("pl_of", setupCount(d), setupCount(t)) }
        if let d = s.done { return setupCount(d) }
        let secs = max(0, (now - at) / 1000)
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }

    private func line(_ label: String, _ value: String?, running: Bool, done: Bool) -> some View {
        HStack(spacing: 12.dp) {
            ZStack {
                if done { Text("✓").font(.inter(16, .bold)).foregroundStyle(theme.colors.accent.color) }
                else if running { Spinner(size: 16.dp) }
                else { RoundedRectangle(cornerRadius: 5.dp).stroke(theme.colors.muted.color, lineWidth: 1.5.dp).frame(width: 10.dp, height: 10.dp) }
            }
            .frame(width: 20.dp, height: 20.dp)
            Text(label).font(.inter(18)).foregroundStyle(done || running ? Color.white : theme.colors.muted.color)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let value { Text(value).font(.inter(16)).foregroundStyle(theme.colors.muted.color) }
        }
    }
}

// MARK: - Languages and countries

/// A new playlist's languages and countries: the ones switched off are hidden. Buttons above the chips (0b2243a), so a long
/// list never has to be crossed; up from any chip lands on Continue. Back goes to Continue, then on.
struct CountriesView: View {
    let countries: [CountryCount]
    let onDone: (_ shown: Set<String?>?, _ matchTv: Bool) -> Void
    @Environment(\.theme) private var theme

    private enum Zone { case buttons, languages, countries }
    @State private var selected: Set<String?> = []
    @State private var zone = Zone.buttons
    @State private var index = 0
    @State private var matched = false
    @State private var started = false
    /// Chips per row: a grid, so Up and Down go straight.
    private let columns = 4

    private var tvLang: String { tvLanguage() }
    private var languages: [LanguageOption] { languageOptions(countries, tv: tvLang) }
    private var sorted: [CountryCount] { countries.enumerated().sorted { ($1.element.channels, $1.offset) < ($0.element.channels, $0.offset) }.map(\.element) }
    private var tv: Set<String?> { Set(countries.map(\.country).filter { matchesLanguage($0, tvLang) }) }
    /// Match TV language (when there is any), Continue, Select all, Select none.
    private var buttons: [String] {
        (tv.isEmpty ? [] : ["match"]) + ["continue", "all", "none"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeading(title: S.s("pl_countries_title"), text: S.s("pl_countries_expl"))
            HStack(spacing: 10.dp) {
                ForEach(Array(buttons.enumerated()), id: \.offset) { i, b in SetupPill(text: buttonLabel(b), focused: zone == .buttons && index == i) }
                Text(selected.isEmpty ? S.s("pl_choose_one") : S.s("pl_selected", selected.count)).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
            }
            .padding(.top, 14.dp)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8.dp) {
                        title("pl_languages")
                        grid(languages.enumerated().map { i, l in
                            let on = l.countries.filter { selected.contains($0.country) }.count
                            return ("l\(i)", languageName(l.language) + "  " + setupCount(l.channels), on == l.countries.count, on > 0, zone == .languages && index == i)
                        })
                        title("pl_countries")
                        grid(sorted.enumerated().map { i, o in
                            ("c\(i)", countryName(o.country) + (o.channels > 0 ? "  " + setupCount(o.channels) : ""), selected.contains(o.country), false, zone == .countries && index == i)
                        })
                    }
                    .padding(.vertical, 6.dp)
                }
                .onChange(of: focusId) { _, id in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
            }
            .padding(.top, 10.dp)
        }
        .padding(.horizontal, 48.dp).padding(.vertical, 24.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            guard !started else { return }
            started = true
            selected = Set(countries.filter { !$0.hidden }.map(\.country))
            index = 0 // Match TV language, else (nothing in the TV's language) Continue
        }
        .onKeys { e in key(e) }
    }

    private var focusId: String { zone == .languages ? "l\(index)" : zone == .countries ? "c\(index)" : "top" }

    private func title(_ k: String) -> some View {
        Text(S.s(k)).font(.inter(15, .semibold)).foregroundStyle(.white).padding(.top, 6.dp)
    }

    private func grid(_ chips: [(id: String, text: String, on: Bool, part: Bool, focused: Bool)]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8.dp), count: columns), alignment: .leading, spacing: 8.dp) {
            ForEach(chips, id: \.id) { c in SetupChip(text: c.text, focused: c.focused, on: c.on, part: c.part).id(c.id) }
        }
    }

    private func buttonLabel(_ b: String) -> String {
        switch b {
        case "match": S.s("set_a_match_tv_language") + " (" + languageName(tvLang) + ")"
        case "continue": S.s("pl_continue"); case "all": S.s("pl_select_all"); default: S.s("pl_select_none")
        }
    }

    /// languageOf's English name, in the app's language.
    private func languageName(_ english: String) -> String {
        if english == "Other" { return S.s("pl_other") }
        let code = Locale.LanguageCode.isoLanguageCodes.first { Locale(identifier: "en").localizedString(forLanguageCode: $0.identifier) == english }
        return code.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier)?.capitalized(with: .current) } ?? english
    }

    /// "lang:" has no country of its own: named by its language, as more than one can be listed.
    private func countryName(_ code: String?) -> String {
        guard let code else { return S.s("pl_other") }
        if code.hasPrefix("lang:") { return languageName(languageOf(code)) }
        if code.contains(":") { return countryLabel(code) }
        return Locale.current.localizedString(forRegionCode: code) ?? countryLabel(code)
    }

    private func continueIndex() -> Int { buttons.firstIndex(of: "continue") ?? 0 }
    /// Chips changed since: no longer the TV's language.
    private func done() { onDone(selected.isEmpty ? nil : selected, matched && selected == tv) }

    private func key(_ e: KeyEvent) -> Bool {
        guard e.isDown || e.key == .select else { return e.key != .back }
        let nl = languages.count, nc = sorted.count
        switch (e.key, zone) {
        case (.left, _): index = max(0, index - 1)
        case (.right, .buttons): index = min(buttons.count - 1, index + 1)
        case (.right, .languages): index = min(nl - 1, index + 1)
        case (.right, .countries): index = min(nc - 1, index + 1)
        case (.down, .buttons): if nl > 0 { zone = .languages; index = 0 } else if nc > 0 { zone = .countries; index = 0 }
        case (.down, .languages):
            if index + columns < nl { index += columns } else if nc > 0 { zone = .countries; index = min(index % columns, nc - 1) }
        case (.down, .countries): if index + columns < nc { index += columns }
        // Up from the first row of chips lands on Continue.
        case (.up, .languages): if index >= columns { index -= columns } else { zone = .buttons; index = continueIndex() }
        case (.up, .countries):
            if index >= columns { index -= columns }
            else if nl > 0 { zone = .languages; index = min(((nl - 1) / columns) * columns + index, nl - 1) }
            else { zone = .buttons; index = continueIndex() }
        case (.up, .buttons): break
        case (.select, _):
            guard !e.isDown else { return true }
            switch zone {
            case .buttons:
                switch buttons[index] {
                case "match": selected = tv; matched = true; index = continueIndex()
                case "continue": if !selected.isEmpty { done() }
                case "all": selected = Set(countries.map(\.country))
                default: selected = []
                }
            case .languages: selected = toggled(selected, languages[index].countries)
            case .countries: selected = toggled(selected, [sorted[index]])
            }
        case (.back, _):
            if zone == .buttons && index == continueIndex() { done() } else { zone = .buttons; index = continueIndex() }
        default: return false
        }
        return true
    }
}

// MARK: - Favourites

/// Well-known channels of the new playlist, by country and category; `onDone` gets the chosen channels. Back goes to
/// Continue, then on.
struct FavouritesView: View {
    let countries: [PopularCountry]
    let onDone: ([String]) -> Void
    @Environment(\.theme) private var theme

    private enum Zone { case chips, cards, bottom }
    @State private var country = 0
    @State private var picked: [String] = []
    @State private var zone = Zone.cards
    @State private var row = 0
    @State private var col = 0
    @State private var chip = 0
    @State private var bottom = 0

    private var rows: [(kind: PopularKind, picks: [PopularPick])] {
        Dictionary(grouping: countries[country].picks, by: \.kind).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
    /// In the order shown, whichever order they were picked in.
    private func chosen() -> [String] { countries.flatMap(\.picks).map(\.channelId).filter { picked.contains($0) } }

    var body: some View {
        let rows = self.rows
        VStack(alignment: .leading, spacing: 0) {
            SetupHeading(title: S.s("pl_fav_title"), text: S.s("pl_fav_expl")).frame(minHeight: 64.dp, alignment: .topLeading).padding(.horizontal, 48.dp)
            if countries.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8.dp) {
                            ForEach(Array(countries.enumerated()), id: \.offset) { i, p in
                                let on = i == country, f = zone == .chips && chip == i
                                Text((Locale.current.localizedString(forRegionCode: p.country) ?? p.country) + "  \(p.picks.count)")
                                    .font(.inter(14, on ? .bold : .regular)).foregroundStyle(f ? Color.black : on ? .white : theme.colors.muted.color)
                                    .padding(.horizontal, 14.dp).padding(.vertical, 6.dp)
                                    .background(RoundedRectangle(cornerRadius: 16.dp).fill(f ? Color.white : on ? theme.colors.vodCard.color : Color(argb: 0x14FFFFFF)))
                                    .overlay(RoundedRectangle(cornerRadius: 16.dp).stroke(on ? theme.colors.accent.color : .clear, lineWidth: 1.5.dp))
                                    .id(i)
                            }
                        }
                        .padding(.horizontal, 48.dp)
                    }
                    .onChange(of: chip) { _, i in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(i, anchor: .center) } }
                }
                .padding(.top, 12.dp)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10.dp) {
                        ForEach(Array(rows.enumerated()), id: \.element.kind) { r, item in
                            VStack(alignment: .leading, spacing: 6.dp) {
                                Text(kindLabel(item.kind)).font(.inter(15, .semibold)).foregroundStyle(.white).padding(.leading, 48.dp)
                                ScrollViewReader { h in
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 10.dp) {
                                            ForEach(Array(item.picks.enumerated()), id: \.element.channelId) { c, p in
                                                card(p, focused: zone == .cards && row == r && col == c).id(c)
                                            }
                                        }
                                        .padding(.horizontal, 48.dp).padding(.vertical, 4.dp)
                                    }
                                    .onChange(of: col) { _, c in if row == r { withAnimation(.easeOut(duration: 0.15)) { h.scrollTo(c, anchor: .center) } } }
                                }
                            }
                            .id(r)
                        }
                    }
                    .padding(.vertical, 8.dp)
                }
                .onChange(of: row) { _, r in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(r, anchor: .center) } }
            }
            .id(country)
            .padding(.top, 10.dp)
            HStack(spacing: 10.dp) {
                SetupPill(text: S.s("pl_continue"), focused: zone == .bottom && bottom == 0)
                SetupPill(text: S.s("set_b_skip"), focused: zone == .bottom && bottom == 1)
                Text(S.s("pl_selected", picked.count)).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
            }
            .padding(.leading, 48.dp).padding(.top, 8.dp)
        }
        .padding(.vertical, 24.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeys { e in key(e) }
    }

    /// The open-source logo whatever the Channel logos setting says; the name while it loads or when it can't.
    private func card(_ p: PopularPick, focused f: Bool) -> some View {
        let on = picked.contains(p.channelId)
        let name = Text(p.name).font(.inter(14, .semibold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2).padding(8.dp)
        return VStack(alignment: .leading, spacing: 3.dp) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10.dp).fill(theme.colors.vodCard.color)
                if f { RoundedRectangle(cornerRadius: 10.dp).fill(Color(argb: 0x33FFFFFF)) }
                Group {
                    if let logo = p.logo { RemoteImage(url: TV_LOGOS_RAW + logo) { name }.padding(.horizontal, 18.dp).padding(.vertical, 12.dp) } else { name }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if on {
                    Text("✓").font(.inter(13, .bold)).foregroundStyle(.black).padding(.horizontal, 5.dp)
                        .background(RoundedRectangle(cornerRadius: 9.dp).fill(theme.colors.accent.color)).padding(6.dp)
                }
            }
            .frame(width: 128.dp, height: 70.dp)
            .overlay(RoundedRectangle(cornerRadius: 10.dp).stroke(f ? theme.colors.focus.color : on ? theme.colors.accent.color : .clear, lineWidth: f ? 3.dp : 1.5.dp))
            .appleFocus(f, radius: 10, lift: .tile)
            Text(p.name).font(.inter(12)).foregroundStyle(f ? Color.white : theme.colors.muted.color).lineLimit(1).frame(width: 128.dp, alignment: .leading)
        }
    }

    private func kindLabel(_ k: PopularKind) -> String {
        switch k {
        case .ENTERTAINMENT: S.s("pl_kind_entertainment"); case .SPORTS: S.s("sports_sports_title"); case .NEWS: S.s("pl_kind_news")
        case .KIDS: S.s("pl_kind_kids"); case .MOVIES: S.s("live_tab_movies"); case .DOCUMENTARIES: S.s("pl_kind_documentaries")
        case .MUSIC: S.s("pl_kind_music")
        }
    }

    private func key(_ e: KeyEvent) -> Bool {
        guard e.isDown || e.key == .select else { return e.key != .back }
        let rows = self.rows
        switch (e.key, zone) {
        case (.left, .chips): chip = max(0, chip - 1)
        case (.right, .chips): chip = min(countries.count - 1, chip + 1)
        case (.left, .cards): col = max(0, col - 1)
        case (.right, .cards): col = min(rows[row].picks.count - 1, col + 1) // the end stays put
        case (.left, .bottom): bottom = 0
        case (.right, .bottom): bottom = 1
        // Up from the cards lands on the chosen country, not the nearest one.
        case (.up, .cards): if row > 0 { row -= 1; col = min(col, rows[row].picks.count - 1) } else if countries.count > 1 { zone = .chips; chip = country }
        case (.down, .chips): zone = .cards; row = 0; col = 0
        // Down from any card lands on Continue, never on Skip.
        case (.down, .cards): if row + 1 < rows.count { row += 1; col = min(col, rows[row].picks.count - 1) } else { zone = .bottom; bottom = 0 }
        case (.up, .bottom): zone = .cards; row = max(0, rows.count - 1); col = min(col, (rows.last?.picks.count ?? 1) - 1)
        case (.select, _):
            guard !e.isDown else { return true }
            switch zone {
            case .chips: if chip != country { country = chip; row = 0; col = 0 }
            case .cards:
                let id = rows[row].picks[col].channelId
                if let i = picked.firstIndex(of: id) { picked.remove(at: i) } else { picked.append(id) }
            case .bottom: onDone(bottom == 0 ? chosen() : [])
            }
        case (.back, _): if zone == .bottom && bottom == 0 { onDone(chosen()) } else { zone = .bottom; bottom = 0 }
        case (.up, .chips), (.down, .bottom): break
        default: return false
        }
        return true
    }
}

// MARK: - Summary

/// What was loaded, then on to watching (or back to Settings after an edit).
struct PlaylistDoneView: View {
    @ObservedObject var flow: SetupFlow
    @ObservedObject var guide: AppGuide
    let onFinish: () -> Void
    /// nil: Back as everywhere else.
    let onBack: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        let r = flow.result ?? SetupResult()
        VStack(alignment: .leading, spacing: 0) {
            SetupHeading(title: S.s(flow.job == .add ? "pl_done_title" : flow.job == .edit ? "pl_updated_title" : "pl_following_title"),
                         text: flow.job == .follow ? "" : flow.name)
            HStack(spacing: 48.dp) {
                ForEach([("set_a_page_channels", r.channels), ("live_tab_movies", r.movies), ("live_tab_series", r.series),
                         ("set_a_favourites", flow.favourites)].filter { $0.1 > 0 }, id: \.0) { label, n in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(setupCount(n)).font(.inter(30, .bold)).foregroundStyle(.white)
                        Text(S.s(label)).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
                    }
                }
            }
            .padding(.vertical, 28.dp)
            VStack(alignment: .leading, spacing: 4.dp) {
                if let n = flow.notice { Text(n).font(.inter(14)).foregroundStyle(theme.colors.muted.color).frame(maxWidth: 800.dp, alignment: .leading) }
                if r.hidden > 0 { Text(S.s("pl_hidden", setupCount(r.hidden))).font(.inter(14)).foregroundStyle(theme.colors.muted.color) }
                if r.skipped > 0 { Text(S.s("pl_skipped", setupCount(r.skipped))).font(.inter(14)).foregroundStyle(theme.colors.muted.color) }
                if flow.guide && guide.updating {
                    HStack(spacing: 10.dp) {
                        Spinner(size: 16.dp)
                        Text(S.s("set_b_guide_loading").trimmingCharacters(in: .whitespaces)).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
                    }
                }
            }
            SetupPill(text: S.s(flow.job != .edit ? "set_b_watch" : "set_b_finish"), focused: true).padding(.top, 22.dp)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 48.dp).padding(.vertical, 28.dp).padding(.top, 36.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeys { e in
            guard e.isDown || e.key == .select else { return e.key != .back }
            switch e.key {
            case .select: if !e.isDown { onFinish() }
            case .back: if let onBack { onBack() } else { return false }
            default: break
            }
            return true
        }
    }
}

// MARK: - Sync as follower

/// First run: this box copies another one (Settings › Backup & sync › Sync on both). Rows that come and go: focus parks
/// on Cancel, which stays.
struct FollowerView: View {
    @ObservedObject var sync: AppSync
    let error: String?
    let onPaired: () -> Void
    let onBack: () -> Void
    @Environment(\.theme) private var theme

    @State private var chosen: FoundSyncBox?
    @State private var message: String?
    @State private var busy = false
    @State private var focus = 0

    /// Masters found, then the code row once one is chosen, then Cancel.
    private var count: Int { sync.found.count + (chosen != nil ? 1 : 0) + 1 }
    private var cancelIndex: Int { count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeading(title: S.s("pl_sync_follower"), text: S.s("pl_follow_expl"))
            if let m = message ?? error { Text(m).font(.inter(14)).foregroundStyle(Color(argb: 0xFFFF8A80)).padding(.top, 8.dp) }
            VStack(alignment: .leading, spacing: 6.dp) {
                ForEach(Array(sync.found.enumerated()), id: \.element.name) { i, b in
                    SettingRowView(row: Rows.action("f.\(b.name)", b.name, S.s("set_b_master_on_network")) {}, focused: focus == i)
                }
                if sync.found.isEmpty {
                    HStack(spacing: 10.dp) {
                        Spinner(size: 16.dp)
                        Text(S.s("set_b_looking")).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
                    }
                }
                if let b = chosen {
                    SettingRowView(row: Rows.action("code", S.s("set_b_code_shown", b.name), S.s("set_b_code_expl"), value: S.s("set_b_pair")) {},
                                   focused: focus == sync.found.count)
                }
            }
            .frame(width: 720.dp, alignment: .leading).padding(.top, 14.dp)
            Spacer(minLength: 0)
            SetupPill(text: S.s("set_b_cancel"), focused: focus == cancelIndex).padding(.top, 10.dp)
        }
        .padding(.horizontal, 48.dp).padding(.vertical, 28.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(busy ? 0.6 : 1)
        .onAppear { focus = 0; sync.startBrowsing() }
        .onDisappear { sync.stopBrowsing() }
        .onChange(of: sync.found.count) { old, _ in if focus == old + (chosen != nil ? 1 : 0) { focus = cancelIndex } } // Cancel stays focused
        .onKeys { e in key(e) }
    }

    private func key(_ e: KeyEvent) -> Bool {
        guard e.isDown || e.key == .select else { return e.key != .back }
        switch e.key {
        case .up: focus = max(0, min(focus, cancelIndex) - 1)
        case .down: focus = min(cancelIndex, focus + 1)
        case .back: if !busy { onBack() } // not in the middle of pairing
        case .select:
            guard !e.isDown, !busy else { return true }
            let i = min(focus, cancelIndex)
            if i == cancelIndex { onBack() }
            else if i < sync.found.count {
                let b = sync.found[i]
                busy = true; message = nil
                Task {
                    if await sync.hello(b) { chosen = b; focus = sync.found.count } else { chosen = nil; message = S.s("set_b_cant_reach", b.name) }
                    busy = false
                }
            } else if let b = chosen {
                Task {
                    guard let code = await Remote.shared.editText("", title: S.s("set_b_code_shown", b.name), keyboard: .numberPad) else { return }
                    busy = true
                    await sync.setRole(.FOLLOWER)
                    if await sync.pair(b, code: code.trimmingCharacters(in: .whitespaces), pullNow: false) { onPaired() }
                    else { await sync.setRole(.OFF); chosen = nil; message = S.s("set_b_wrong_code") }
                    busy = false
                    focus = cancelIndex
                }
            }
        default: return false
        }
        return true
    }
}
