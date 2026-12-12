import SwiftUI
import IMDKit

/// Movie detail (mockup 02 screen 3) and series detail with season tabs and episode cards (screen 2) — VodDetailScreen.
struct VodDetailScreen: View {
    let ref: VodRef
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @ObservedObject var vm = VodModel.shared
    @Environment(\.theme) private var theme

    enum Area: Equatable { case buttons, more, seasons, episodes }
    @State private var area: Area = .buttons
    @State private var button = 0
    @State private var moreIndex = 0
    @State private var moreScroll: CGFloat = 0
    @State private var season: Int?
    @State private var seasonIndex = 0
    @State private var episodeIndex = 0
    @State private var episodeScroll: CGFloat = 0
    @State private var more: [VodTitle] = []
    /// Season chips' widths (points) and the row's scroll (#73): many seasons scroll instead of squeezing past the edge.
    @State private var seasonWidths: [Int: CGFloat] = [:]
    @State private var seasonScroll: CGFloat = 0
    /// The focused button's id: Play / Resume is one button whose label changes, so focus stays on it when the episodes or
    /// the resume position arrive (it fell to Favourite on Android, 4d40510), and any other button keeps its focus too.
    @State private var buttonId: String?

    private struct Action { var id: String; var label: String; var run: () -> Void }

    var body: some View {
        let item = vm.title(ref)
        let d = vm.detail(item)
        ZStack(alignment: .topLeading) {
            theme.colors.vodBg.color
            VodBackdrop(url: d?.backdrop ?? item.poster)
            if item.kind == .movie { movie(item, d) } else { series(item, d) }
        }
        .onKeys(active: !state.menuFocused) { e in handle(e, item, d) }
        .onAppear {
            vm.attach(app)
            vm.loadDetail(item)
            more = item.kind == .movie ? vm.inCategory(item.categoryRemoteId).filter { $0.remoteId != item.remoteId } : []
        }
    }

    // MARK: movie

    private func movieActions(_ item: VodTitle) -> [Action] {
        let row = vm.progress(item)
        let at = resumeAt(row)
        var out: [Action] = []
        if at > 0 {
            out.append(Action(id: "play", label: S.s("vod_btn_resume_from", duration(at))) { playMovie(item, at) })
            out.append(Action(id: "start", label: S.s("vod_btn_from_start")) { playMovie(item, 0) })
        } else {
            out.append(Action(id: "play", label: S.s("vod_btn_play")) { playMovie(item, 0) })
        }
        if app.houseOn, let url = item.streamUrl {
            out.append(Action(id: "everywhere", label: S.s("vod_btn_play_everywhere")) { vm.playEverywhere(url, item: item, title: item.name, startMs: at, state: state) })
        }
        out.append(Action(id: "fav", label: S.s(vm.isFavourite(item) ? "vod_btn_favourited" : "vod_btn_favourite")) { vm.toggleFavourite(item) })
        let watched = row?.completed == true
        out.append(Action(id: "watched", label: S.s(watched ? "vod_btn_watched" : "vod_btn_mark_watched")) { vm.setWatched(item, !watched) })
        return out
    }

    private func playMovie(_ item: VodTitle, _ at: Int64) {
        guard let url = item.streamUrl else { return }
        vm.play(url, item: item, title: item.name, startMs: at, state: state)
    }

    private func movie(_ item: VodTitle, _ d: VodDetail?) -> some View {
        let actions = movieActions(item)
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                VodHero(item: item, detail: d, resolution: d?.height.map(resolutionLabel))
                let credits = [d?.director.map { S.s("vod_director", $0) }, d?.cast.map { S.s("vod_cast", $0) }].compactMap { $0 }
                if !credits.isEmpty {
                    Text(credits.joined(separator: "  ·  ")).font(.inter(10.5)).foregroundStyle(theme.colors.muted.color).lineLimit(1).padding(.top, 9.dp)
                }
                buttons(actions).padding(.top, 16.dp)
            }
            .frame(width: 430.dp, alignment: .leading)
            .padding(.leading, 50.dp).padding(.top, 55.dp)
            if !more.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text(S.s("vod_more_like_this")).font(.inter(14, .semibold)).foregroundStyle(.white).padding(.bottom, 2.dp)
                    HStack(spacing: 11.dp) {
                        ForEach(Array(more.enumerated()), id: \.offset) { i, m in
                            VodPoster(item: m, focused: area == .more && i == moreIndex)
                        }
                    }
                    .padding(.leading, 8.dp).padding(.vertical, 6.dp)
                    .offset(x: -moreScroll.dp)
                    .frame(width: 918.dp, alignment: .leading)
                    .padding(.leading, -8.dp)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, 50.dp).padding(.bottom, 20.dp)
            }
        }
    }

    private func buttons(_ actions: [Action]) -> some View {
        let at = focusedButton(actions)
        return HStack(spacing: 8.dp) {
            ForEach(Array(actions.enumerated()), id: \.offset) { i, a in VodButton(text: a.label, focused: area == .buttons && i == at) }
        }
        .fixedSize()
    }

    /// The focused button's index now: the one with the id focused last when it's still there (4d40510).
    private func focusedButton(_ actions: [Action]) -> Int {
        if let id = buttonId, let i = actions.firstIndex(where: { $0.id == id }) { return i }
        return min(button, max(0, actions.count - 1))
    }

    // MARK: series

    private func episodeTitle(_ item: VodTitle, _ ep: Episode) -> String { S.s("vod_episode_title", item.name, ep.season, ep.number) }

    private func seasons(_ d: VodDetail?) -> [Int] { Array(Set((d?.episodes ?? []).map(\.season))).sorted() }

    private func selectedSeason(_ item: VodTitle, _ d: VodDetail?) -> Int? {
        season ?? nextEpisode(d?.episodes ?? [], vm.seriesRows(item))?.episode.season ?? seasons(d).first
    }

    private func episodes(_ item: VodTitle, _ d: VodDetail?) -> [Episode] {
        let sel = selectedSeason(item, d)
        return (d?.episodes ?? []).filter { $0.season == sel }
    }

    private func playEpisode(_ item: VodTitle, _ ep: Episode, _ at: Int64) {
        vm.play(ep.streamUrl, item: item, episode: ep.remoteId, title: episodeTitle(item, ep), startMs: at, state: state)
    }

    private func seriesActions(_ item: VodTitle, _ d: VodDetail?) -> [Action] {
        let next = nextEpisode(d?.episodes ?? [], vm.seriesRows(item))
        var out: [Action] = []
        if let next {
            let ne = next.episode
            if next.resume {
                out.append(Action(id: "play", label: S.s("vod_btn_resume_episode", ne.season, ne.number)) { playEpisode(item, ne, next.startMs) })
                out.append(Action(id: "start", label: S.s("vod_btn_from_start")) { playEpisode(item, ne, 0) })
            } else {
                out.append(Action(id: "play", label: S.s("vod_btn_play_episode", ne.season, ne.number)) { playEpisode(item, ne, 0) })
            }
        } else {
            out.append(Action(id: "play", label: S.s("vod_btn_play")) {})
        }
        if app.houseOn, let next {
            let ne = next.episode, at = next.resume ? next.startMs : 0
            out.append(Action(id: "everywhere", label: S.s("vod_btn_play_everywhere")) {
                vm.playEverywhere(ne.streamUrl, item: item, episode: ne.remoteId, title: episodeTitle(item, ne), startMs: at, state: state, season: ne.season, number: ne.number)
            })
        }
        out.append(Action(id: "fav", label: S.s(vm.isFavourite(item) ? "vod_btn_favourited" : "vod_btn_favourite")) { vm.toggleFavourite(item) })
        if let ne = next?.episode {
            out.append(Action(id: "epwatched", label: S.s("vod_btn_mark_episode_watched", ne.number)) { vm.setWatched(item, true, episode: ne.remoteId) })
        }
        return out
    }

    private func series(_ item: VodTitle, _ d: VodDetail?) -> some View {
        let ss = seasons(d)
        let sel = selectedSeason(item, d)
        let eps = episodes(item, d)
        let rows = vm.seriesRows(item)
        let n = ss.count
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                VodHero(item: item, detail: d, extra: n > 0 ? "\(n) " + (n == 1 ? "Season" : "Seasons") : nil)
                buttons(seriesActions(item, d)).padding(.top, 16.dp)
            }
            .frame(width: 430.dp, alignment: .leading)
            .padding(.leading, 50.dp).padding(.top, 55.dp)
            VStack(alignment: .leading, spacing: 0) {
                if d == nil { Text(S.s("vod_loading_episodes")).font(.inter(12)).foregroundStyle(theme.colors.muted.color) }
                // Scrolls (#73): chips keep their size (one line) and the row slides to keep the focused one in view.
                HStack(spacing: 6.dp) {
                    ForEach(Array(ss.enumerated()), id: \.offset) { i, s in
                        let f = area == .seasons && i == seasonIndex
                        Text(S.s("vod_season_tab", s)).font(.inter(11.5, .medium)).lineLimit(1).fixedSize()
                            .foregroundStyle(s == sel ? Color.black : theme.colors.muted.color)
                            .padding(.horizontal, 13.dp).padding(.vertical, 5.dp)
                            .background(RoundedRectangle(cornerRadius: 15.dp).fill(s == sel ? Color.white : Color(argb: 0x14FFFFFF)))
                            .padding(2.dp)
                            .overlay(RoundedRectangle(cornerRadius: 17.dp).strokeBorder(f ? Color.white : .clear, lineWidth: 1.5.dp))
                            .background(GeometryReader { g in Color.clear.preference(key: SeasonWidths.self, value: [i: g.size.width]) })
                    }
                }
                .fixedSize()
                .offset(x: -seasonScroll)
                .frame(width: 910.dp, alignment: .leading)
                .onPreferenceChange(SeasonWidths.self) { w in
                    seasonWidths = w
                    // The season shown (the next episode's) is in view before the row gets the focus.
                    if let i = ss.firstIndex(of: sel ?? -1) { scrollSeasons(to: i) }
                }
                .padding(.bottom, 13.dp)
                HStack(alignment: .top, spacing: 13.dp) {
                    ForEach(Array(eps.enumerated()), id: \.offset) { i, ep in
                        episodeCard(ep, row: rows.first { $0.episode == ep.remoteId }, backdrop: d?.backdrop, focused: area == .episodes && i == episodeIndex)
                    }
                }
                .offset(x: -episodeScroll.dp)
                .frame(width: 910.dp, alignment: .leading)
            }
            .padding(.leading, 50.dp).padding(.top, 300.dp)
        }
    }

    private func episodeCard(_ ep: Episode, row r: WatchRow?, backdrop: String?, focused f: Bool) -> some View {
        let scale = app.settings.vodTitleSize.scale
        return VStack(alignment: .leading, spacing: 0) {
            ZStack {
                theme.colors.vodCard.color
                if let u = ep.thumb ?? backdrop { RemoteImage(url: u, fill: true) { Color.clear }.frame(width: 210.dp, height: 118.dp).clipped() }
                VodChip(text: S.s("vod_episode_short", ep.number)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                if let s = ep.durationSecs, s > 0 {
                    VodChip(text: duration(Int64(s) * 1000)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                if let r, !r.completed, r.durationMs > 0 {
                    ProgressLine(fraction: Double(r.positionMs) / Double(r.durationMs)).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if r?.completed == true { VodChip(text: "✓").frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
            }
            .frame(width: 210.dp, height: 118.dp)
            .clipShape(RoundedRectangle(cornerRadius: 6.dp))
            .padding(3.dp)
            .overlay(RoundedRectangle(cornerRadius: 8.dp, style: .continuous).strokeBorder(f ? Color.white.opacity(0.9) : .clear, lineWidth: 1.5.dp))
            .appleFocus(f, radius: 8, lift: .poster)
            Text(ep.title).font(.inter(12 * scale, .semibold)).foregroundStyle(.white).lineLimit(1).padding(.top, 8.dp).padding(.bottom, 3.dp)
            if let plot = ep.plot {
                Text(plot).font(.inter(9.5)).lineSpacing(2.dp).foregroundStyle(theme.colors.muted.color).lineLimit(2)
            }
        }
        .frame(width: 216.dp, alignment: .leading)
        .animation(.easeOut(duration: 0.12), value: f)
    }

    private func episodeMenu(_ item: VodTitle, _ ep: Episode) {
        let r = vm.seriesRows(item).first { $0.episode == ep.remoteId }
        var items: [MenuSpec.Item] = []
        if let r, !r.completed, r.positionMs > 0 {
            items.append(.init(label: S.s("vod_menu_play_from_start")) { Menus.shared.close(); playEpisode(item, ep, 0) })
        }
        if app.houseOn {
            let at: Int64 = (r.map { !$0.completed && $0.positionMs > 0 } ?? false) ? r!.positionMs : 0
            items.append(.init(label: S.s("vod_btn_play_everywhere")) {
                Menus.shared.close()
                vm.playEverywhere(ep.streamUrl, item: item, episode: ep.remoteId, title: episodeTitle(item, ep), startMs: at, state: state, season: ep.season, number: ep.number)
            })
        }
        if r?.completed == true {
            items.append(.init(label: S.s("vod_menu_mark_unwatched")) { Menus.shared.close(); vm.setWatched(item, false, episode: ep.remoteId) })
        } else {
            items.append(.init(label: S.s("vod_btn_mark_watched")) { Menus.shared.close(); vm.setWatched(item, true, episode: ep.remoteId) })
        }
        Menus.shared.show(MenuSpec(title: S.s("vod_season_episode", ep.season, ep.number), items: items))
    }

    // MARK: keys

    private func handle(_ e: KeyEvent, _ item: VodTitle, _ d: VodDetail?) -> Bool {
        if e.key == .back { return false } // the root pops the page
        let actions = item.kind == .movie ? movieActions(item) : seriesActions(item, d)
        let ss = seasons(d)
        let eps = episodes(item, d)
        let fresh = e.repeatCount == 0
        switch area {
        case .buttons:
            switch e.key {
            case .left: if e.isDown { button = max(0, focusedButton(actions) - 1) }
            case .right: if e.isDown { button = min(actions.count - 1, focusedButton(actions) + 1) }
            case .down:
                if e.isDown {
                    if item.kind == .movie { if !more.isEmpty { area = .more } }
                    else if !ss.isEmpty { area = .seasons; seasonIndex = max(0, ss.firstIndex(of: selectedSeason(item, d) ?? -1) ?? 0); scrollSeasons(to: seasonIndex) }
                }
            case .select: if !e.isDown && fresh { let i = focusedButton(actions); if actions.indices.contains(i) { actions[i].run() } }
            case .up: break
            default: return false
            }
            if e.key == .left || e.key == .right { button = min(button, max(0, actions.count - 1)); buttonId = actions.indices.contains(button) ? actions[button].id : nil }
        case .more:
            switch e.key {
            case .left: if e.isDown { setMore(max(0, moreIndex - 1)) }
            case .right: if e.isDown { setMore(min(more.count - 1, moreIndex + 1)) }
            case .up: if e.isDown { area = .buttons }
            case .select: if !e.isDown && fresh, more.indices.contains(moreIndex) { vm.open(more[moreIndex], state: state) }
            case .down: break
            default: return false
            }
        case .seasons:
            switch e.key {
            // Focusing a season tab picks it (onFocused), as on Android.
            case .left: if e.isDown, seasonIndex > 0 { seasonIndex -= 1; pickSeason(ss[seasonIndex]); scrollSeasons(to: seasonIndex) }
            case .right: if e.isDown, seasonIndex + 1 < ss.count { seasonIndex += 1; pickSeason(ss[seasonIndex]); scrollSeasons(to: seasonIndex) }
            case .up: if e.isDown { area = .buttons }
            case .down: if e.isDown, !eps.isEmpty { area = .episodes; episodeIndex = min(episodeIndex, eps.count - 1) }
            case .select: if !e.isDown && fresh, ss.indices.contains(seasonIndex) { pickSeason(ss[seasonIndex]) }
            default: return false
            }
        case .episodes:
            switch e.key {
            case .left: if e.isDown { setEpisode(max(0, episodeIndex - 1)) }
            case .right: if e.isDown { setEpisode(min(eps.count - 1, episodeIndex + 1)) }
            case .up: if e.isDown { area = .seasons }
            case .select:
                if e.isLongOk, eps.indices.contains(episodeIndex) { episodeMenu(item, eps[episodeIndex]) }
                else if !e.isDown && fresh, eps.indices.contains(episodeIndex) {
                    let ep = eps[episodeIndex]
                    playEpisode(item, ep, resumeAt(vm.seriesRows(item).first { $0.episode == ep.remoteId }))
                }
            case .down: break
            default: return false
            }
        }
        return true
    }

    private func pickSeason(_ s: Int) {
        guard season != s else { return }
        season = s; episodeIndex = 0; episodeScroll = 0
    }

    private func setMore(_ i: Int) {
        moreIndex = max(0, i)
        moreScroll = keepInView(moreScroll, index: moreIndex, item: 116, gap: 11, visible: 910 - 50)
    }

    /// Keeps season chip `i` inside the row's 860 dp (as the episodes below), by the measured chip widths.
    private func scrollSeasons(to i: Int) {
        let gap = 6.dp, visible = (910 - 50).dp
        let x = (0..<i).reduce(CGFloat(0)) { $0 + (seasonWidths[$1] ?? 0) + gap }
        let w = seasonWidths[i] ?? 0
        if x < seasonScroll { seasonScroll = x } else if x + w > seasonScroll + visible { seasonScroll = x + w - visible }
    }

    private func setEpisode(_ i: Int) {
        episodeIndex = max(0, i)
        episodeScroll = keepInView(episodeScroll, index: episodeIndex, item: 216, gap: 13, visible: 910 - 50)
    }
}

/// Season chip widths by index (#73).
private struct SeasonWidths: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue()) { $1 } }
}
