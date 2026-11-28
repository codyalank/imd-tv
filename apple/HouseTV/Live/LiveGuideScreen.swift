import SwiftUI
import IMDKit

/// How a theme draws the timeline grid (GuideGrid.GridStyle) — Celestial Glass's values.
struct GridStyle {
    var rowHeight: Double; var channelCol: Double; var dpPerMin: Double; var windowMin: Int; var gap: Double
    var focusedProgramme: Color = Color(argb: 0x8C7891AA)
    var textScale: Double = 1; var lines = 1

    static let glass = GridStyle(rowHeight: 32, channelCol: 195, dpPerMin: 5.9, windowMin: 150, gap: 4)
    func wideChannels() -> GridStyle { var g = self; g.dpPerMin = (dpPerMin * Double(windowMin) - channelCol) / Double(windowMin); g.channelCol *= 2; return g }
    func forGuide(multiLine: Bool, epgScale: Double) -> GridStyle {
        let fit = (rowHeight - 2) / 33.6
        let two = multiLine && fit >= 0.7
        let shrink = max(min(epgScale, (rowHeight - 4) / 17.5), 0.65)
        var g = self; g.textScale = two ? min(shrink, fit) : shrink; g.lines = two ? 2 : 1
        return g
    }
    func sp(_ s: Double) -> Double { s * textScale }
}

/// The live TV guide (LiveGuideScreen.kt, Celestial Glass with the faded preview): nav, hero, preview, category line, grid.
struct LiveGuideScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @ObservedObject var vm: LiveModel
    @ObservedObject var player = MediaPlayer.shared
    @Environment(\.theme) private var theme
    let nav: AnyView
    let onFullScreen: (LiveChannel) -> Void

    @State private var leftHold = 0
    @State private var rightHold = 0
    @State private var railIndex = 0

    private var settings: AppSettings { app.settings }
    private var shift: Double { headerShiftDp(settings.headerSize) }
    private var gridTop: Double { 306 - shift }
    private var rows: Int { settings.guideRows }
    private var style: GridStyle {
        var g = GridStyle.glass
        g.gap = rows > 5 ? 2 : 4
        if settings.wideGuideNames { g = g.wideChannels() }
        let area = 540 - gridTop - 12 - 25
        g.rowHeight = ((area - g.gap * Double(rows - 1)) / Double(rows)).rounded(.down)
        return g.forGuide(multiLine: settings.multiLineGuide, epgScale: settings.epgTextSize.scale)
    }

    var body: some View {
        let st = style
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            preview
            nav.padding(.leading, 24.dp).padding(.top, 22.dp)
            GuideHero(vm: vm, sky: true, size: settings.headerSize, showName: settings.wideGuideNames)
                .frame(width: 575.dp, alignment: .leading)
                .padding(.leading, 24.dp).padding(.top, 80.dp)
            if vm.rail?.isEmpty == true {
                Text(S.s("live_all_hidden")).font(.inter(16)).foregroundStyle(.white).padding(.leading, 24.dp).padding(.top, 380.dp)
            }
            HStack(spacing: 0) {
                Text("◀ " + (vm.entry?.title ?? "")).font(.inter(11)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 7.dp).padding(.vertical, 2.dp)
                    .background(RoundedRectangle(cornerRadius: 10.dp).fill(theme.colors.cellDim.color))
                Text(S.s("live_press_left")).font(.inter(11)).foregroundStyle(theme.colors.muted.color)
                if vm.guide.updating {
                    Spacer().frame(width: 16.dp)
                    Spinner(size: 11.dp, color: theme.colors.muted.color)
                    Text(S.s("live_updating_guide")).font(.inter(11)).foregroundStyle(theme.colors.muted.color)
                }
            }
            .padding(.leading, 24.dp).padding(.top, (gridTop - 18).dp)
            GuideGrid(vm: vm, style: st, rows: rows, gridFocused: !state.menuFocused && !vm.railOpen && !Menus.shared.isOpen)
                .padding(.leading, 24.dp).padding(.top, gridTop.dp)
            if vm.railOpen { CategoryRail(vm: vm, index: railIndex) }
        }
        .onKeys(active: !state.menuFocused) { e in handle(e, st) }
        .onAppear {
            vm.reload()
            if vm.openRail { vm.openRail = false; openRail() }
            vm.previewing = vm.previewingId != nil
        }
        .onChange(of: vm.focused?.id) { _, _ in autoplay() }
    }

    // MARK: preview

    /// The full corner preview faded into the background (PreviewEdge.FADE), with the LIVE badge.
    private var preview: some View {
        let h = (300 - shift), w = h * 53 / 30
        return ZStack(alignment: .topTrailing) {
            if vm.previewing && player.playingUrl != nil {
                PlayerSurface(fill: false)
                    .frame(width: w.dp, height: h.dp)
                // The background drawn over the picture's left and bottom edges with a transparency gradient.
                ThemeBackground()
                    .frame(width: 960.dp, height: 540.dp)
                    .offset(x: -(960 - w).dp)
                    .frame(width: w.dp, height: h.dp, alignment: .topLeading).clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.45)], startPoint: .leading, endPoint: .trailing))
                ThemeBackground()
                    .frame(width: 960.dp, height: 540.dp)
                    .offset(x: -(960 - w).dp)
                    .frame(width: w.dp, height: h.dp, alignment: .topLeading).clipped()
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0.6), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
                HStack(spacing: 0) {
                    Circle().fill(Color(argb: 0xFFFF3B3B)).frame(width: 5.dp, height: 5.dp)
                    Text(S.s("live_badge_live")).font(.inter(10, .semibold)).foregroundStyle(.white)
                }
                .padding(.horizontal, 7.dp).padding(.vertical, 3.dp)
                .background(RoundedRectangle(cornerRadius: 10.dp).fill(Color(argb: 0x59000000)))
                .padding(.top, 30.dp).padding(.trailing, 45.dp)
                if player.buffering { Spinner(size: 24.dp).frame(width: w.dp, height: h.dp) }
            }
        }
        .frame(width: w.dp, height: h.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    // MARK: keys

    private func handle(_ e: KeyEvent, _ st: GridStyle) -> Bool {
        if vm.railOpen { return railKey(e) }
        if vm.numberKey(e, fullScreen: false) { return true }
        let list = vm.channels
        guard !list.isEmpty else {
            if e.key == .up && e.isDown { state.menuFocused = true; return true }
            if e.key == .left && e.isDown { openRail(); return true }
            return e.key != .back
        }
        let i = min(vm.focusIndex, list.count - 1)
        let ch = list[i]
        let progs = vm.programmes[ch.id] ?? []
        switch e.key {
        case .up:
            if e.isDown {
                if i == 0 { state.menuFocused = true } else { focusRow(i - 1) }
            }
            return true
        case .down:
            if e.isDown, i < list.count - 1 { focusRow(i + 1) }
            return true
        case .channelUp, .channelDown:
            if e.isDown { focusRow(max(0, min(list.count - 1, i + (e.key == .channelUp ? -rows : rows)))) }
            return true
        case .left:
            // Tap steps the cursor back (on key-up); hold opens the rail.
            if e.isDown && e.repeatCount == 0 { leftHold = 1 }
            else if e.isDown { if leftHold == 1 { leftHold = 2; openRail() } }
            else {
                if leftHold == 1 || e.fromSwipe, !vm.moveCursor(progs, -1, st.windowMin, ch.ch.archiveDays) {
                    if ch.hasCatchUp && !vm.inPast { vm.enterPast(ch, st.windowMin) } else { openRail() }
                }
                leftHold = 0
            }
            return true
        case .right:
            if e.isDown && e.repeatCount == 0 { rightHold = 1 }
            else if e.isDown { if rightHold == 1 { rightHold = 2; focusRow(0) } }
            else {
                if rightHold == 1 || e.fromSwipe { vm.moveCursor(progs, 1, st.windowMin, ch.ch.archiveDays) }
                rightHold = 0
            }
            return true
        case .select:
            if e.isLongOk { channelMenu(ch); return true }
            if !e.isDown && e.repeatCount == 0 { ok(ch, progs) }
            return true
        case .playPause:
            if e.isDown { vm.preview(ch); vm.previewing = true }
            return true
        default:
            return false
        }
    }

    private func focusRow(_ j: Int) {
        vm.focusIndex = j
        let n = vm.channels.count
        // Keep the focused row one row below the top (whole rows, like the Android list's scroll spec).
        if j < vm.firstRow + 1 { vm.firstRow = max(0, j - 1) }
        if j > vm.firstRow + rows - 2 { vm.firstRow = max(0, min(n - rows, j - rows + 2)) }
        vm.focused = vm.channels[j]
        if vm.inPast && !vm.channels[j].hasCatchUp { vm.leavePast() }
    }

    private func ok(_ ch: LiveChannel, _ progs: [GuideProgramme]) {
        let n = nowMs()
        let at = Timeline.cursorAt(vm.cursor, n, vm.inPast)
        if vm.inPast, progs.contains(where: { $0.start <= at && at < $0.stop && $0.stop <= n }) { return } // catch-up: phase with the Sources port
        if at > n, let p = progs.first(where: { $0.start <= at && at < $0.stop }) { programmeMenu(ch, p); return }
        // Without autoplay, OK previews and a second OK on the previewing channel goes full screen.
        if settings.autoplayOnScroll || vm.previewingId == ch.id { onFullScreen(ch) }
        else { vm.preview(ch); vm.previewing = true }
    }

    /// Autoplay on: preview after focus has rested ~700 ms.
    private func autoplay() {
        guard settings.autoplayOnScroll, let ch = vm.focused else { return }
        let id = ch.id
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if vm.focused?.id == id && !vm.railOpen { vm.preview(ch); vm.previewing = true }
        }
    }

    // MARK: rail

    private func openRail() {
        railIndex = (vm.rail ?? []).firstIndex { $0.entry.key == vm.entry?.key } ?? 0
        vm.railOpen = true
    }

    private func railKey(_ e: KeyEvent) -> Bool {
        let items = vm.rail ?? []
        switch e.key {
        case .up, .down:
            guard e.isDown, !items.isEmpty else { return true }
            let d = e.key == .up ? -1 : 1
            if e.repeatCount > 2 && settings.railHoldJump { railIndex = d < 0 ? 0 : items.count - 1 }
            else { railIndex = max(0, min(items.count - 1, railIndex + d)) }
        case .right:
            if e.isDown, items.indices.contains(railIndex) { pick(items[railIndex].entry) }
        case .select:
            if e.isLongOk, items.indices.contains(railIndex) { railMenu(items[railIndex].entry); return true }
            if !e.isDown && e.repeatCount == 0, items.indices.contains(railIndex) { pick(items[railIndex].entry) }
        case .left:
            if e.isDown && e.repeatCount == 0 { vm.railOpen = false }
        case .back:
            if e.isDown { vm.railOpen = false }
        default: break
        }
        return true
    }

    private func pick(_ entry: RailEntry) {
        vm.select(entry)
        vm.railOpen = false
        focusRow(min(vm.focusIndex, max(0, vm.channels.count - 1)))
    }

    // MARK: menus

    private func channelMenu(_ ch: LiveChannel) {
        let fav = app.userIsFavourite(ch.id)
        var items: [MenuSpec.Item] = []
        items.append(.init(label: fav ? S.s("live_menu_fav_remove") : S.s("live_menu_fav_add")) { vm.toggleFavourite(ch); Menus.shared.close() })
        if app.houseOn { items.append(.init(label: S.s("live_menu_watch_on_house")) { Menus.shared.close(); app.watchOnHouse(ch, vm: vm, state: state) }) }
        items.append(.init(label: S.s("live_menu_rename")) {
            Menus.shared.close()
            Task {
                if let t = await Remote.shared.editText(ch.name, title: S.s("live_menu_rename_hint")) { vm.rename(ch, t) }
            }
        })
        items.append(.init(label: S.s("live_menu_hide")) { vm.hide(ch); Menus.shared.close() })
        Menus.shared.show(MenuSpec(title: ch.name, items: items))
    }

    private func programmeMenu(_ ch: LiveChannel, _ p: GuideProgramme) {
        Menus.shared.show(MenuSpec(title: "\(clockTime(p.start))  \(p.title)", items: [
            .init(label: S.s("live_cancel")) { Menus.shared.close() },
        ]))
    }

    private func railMenu(_ entry: RailEntry) {
        guard case .provider(let c) = entry else { return }
        Menus.shared.show(MenuSpec(title: c.name, items: [
            .init(label: S.s("live_menu_hide")) { vm.hideCategory(c); Menus.shared.close() },
        ]))
    }
}

/// Header (Today + times), the channel rows and the now line (GuideGrid.kt).
struct GuideGrid: View {
    @ObservedObject var vm: LiveModel
    @EnvironmentObject var app: AppModel
    let style: GridStyle
    let rows: Int
    let gridFocused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let ws = vm.windowStart
        let now = vm.now
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                let label = ws - now > 12 * 3_600_000 ? S.s("live_later")
                    : (vm.inPast && dayDate(ws) != dayDate(now)) ? dayDate(ws) : S.s("live_today")
                Text(label).font(.inter(13 * app.settings.epgTextSize.scale, .semibold)).foregroundStyle(.white)
                    .frame(width: style.channelCol.dp, alignment: .leading).padding(.bottom, 5.dp)
                ForEach(0..<(style.windowMin / 30), id: \.self) { i in
                    Text(clockTime(ws + Int64(i) * Timeline.HALF_HOUR)).font(.inter(11 * app.settings.epgTextSize.scale))
                        .foregroundStyle(theme.colors.muted.color)
                        .frame(width: (style.dpPerMin * 30).dp, alignment: .leading).padding(.bottom, 5.dp)
                }
            }
            .frame(height: 25.dp, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(argb: 0x33FFFFFF)).frame(height: 1.dp) }
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: style.gap.dp) {
                    let list = vm.channels
                    let from = min(vm.firstRow, max(0, list.count - 1))
                    ForEach(Array(list.enumerated()).dropFirst(from).prefix(rows), id: \.element.id) { i, ch in
                        GuideRow(vm: vm, ch: ch, style: style, windowStart: ws, now: now,
                                 isFocused: gridFocused && i == vm.focusIndex,
                                 marked: app.settings.markPlaying && ch.id == vm.previewingId)
                    }
                }
                let nowMin = Double(now - ws) / 60_000
                if nowMin >= 0 && nowMin <= Double(style.windowMin) {
                    Rectangle().fill(Color(argb: 0xB3FFFFFF)).frame(width: 1.dp)
                        .frame(height: (Double(rows) * style.rowHeight + Double(rows - 1) * style.gap).dp)
                        .offset(x: (style.channelCol + style.dpPerMin * nowMin.rounded(.down)).dp)
                }
            }
            .padding(.top, 0)
        }
        .frame(width: 936.dp, alignment: .leading)
        .clipped()
    }
}

struct GuideRow: View {
    @ObservedObject var vm: LiveModel
    let ch: LiveChannel
    let style: GridStyle
    let windowStart: Int64
    let now: Int64
    let isFocused: Bool
    let marked: Bool
    @EnvironmentObject var app: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        let colors = theme.colors
        let fill = isFocused
        let fg: Color = fill ? colors.onFocus.color : .white
        let titleScale = app.settings.titleSize.scale
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Text((marked ? "▶ " : "") + ch.name).font(.inter(style.sp(14) * titleScale, .medium)).foregroundStyle(fg)
                    .lineLimit(style.lines).truncationMode(.tail)
                if ch.hasCatchUp { CatchUpClock(color: fg).padding(.leading, 6.dp) }
                Spacer(minLength: 0)
                if app.settings.showChannelNumbers, let n = ch.number {
                    Text("  \(n)").font(.inter(style.sp(12))).foregroundStyle(fg.opacity(0.85))
                }
            }
            .padding(.horizontal, 11.dp)
            .frame(width: (style.channelCol - 5).dp, height: style.rowHeight.dp)
            .background(RoundedRectangle(cornerRadius: 5.dp).fill(fill ? colors.focus.color : colors.cell.color)
                .shadow(color: fill ? Color(argb: 0xFFA0BEFF).opacity(0.6) : .clear, radius: 14.dp))
            .scaleEffect(fill ? 1.03 : 1)
            .zIndex(1)
            Spacer().frame(width: 5.dp)
            programmes
        }
        .frame(height: style.rowHeight.dp)
    }

    private var programmes: some View {
        let progs = vm.programmes[ch.id] ?? []
        let end = windowStart + Int64(style.windowMin) * 60_000
        let at = Timeline.cursorAt(vm.cursor, now, vm.inPast)
        let colors = theme.colors
        let titleScale = app.settings.titleSize.scale
        return ZStack(alignment: .leading) {
            if !progs.contains(where: { $0.stop > windowStart && $0.start < end }) {
                Text(progs.isEmpty ? S.s("live_no_guide_info") : "").font(.inter(style.sp(12))).foregroundStyle(colors.muted.color)
                    .padding(.horizontal, 10.dp)
                    .frame(width: (style.dpPerMin * Double(style.windowMin) - 2).dp, height: style.rowHeight.dp, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 4.dp).fill(colors.cellDim.color))
            }
            ForEach(cells(progs, end), id: \.0.start) { p, span in
                let past = p.stop <= now
                let focusedNow = isFocused && p.start <= at && at < p.stop
                Text(p.title).font(.inter(style.sp(12.5) * titleScale, focusedNow ? .semibold : .regular))
                    .foregroundStyle(Color.white.opacity(past && !focusedNow ? 0.55 : 1))
                    .lineLimit(style.lines)
                    .padding(.horizontal, 10.dp)
                    .frame(width: max(0, style.dpPerMin * Double(span.lengthMin) - 2).dp, height: style.rowHeight.dp, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 4.dp).fill(focusedNow ? style.focusedProgramme : colors.cellDim.color.opacity(past ? 0.19 : 0.35)))
                    .overlay(RoundedRectangle(cornerRadius: 4.dp).stroke(focusedNow ? Color(argb: 0xCCFFFFFF) : Color.white.opacity(past ? 0.08 : 0.16), lineWidth: 1.dp))
                    .offset(x: (style.dpPerMin * Double(span.offsetMin)).dp)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .clipped()
    }

    /// Overlapping guide entries: a programme starts where the one before it ends, or isn't drawn.
    private func cells(_ progs: [GuideProgramme], _ end: Int64) -> [(GuideProgramme, (offsetMin: Int, lengthMin: Int))] {
        var out: [(GuideProgramme, (offsetMin: Int, lengthMin: Int))] = []
        var drawnTo = Int64.min
        for p in progs {
            let from = max(p.start, drawnTo)
            if from >= p.stop { continue }
            drawnTo = p.stop
            if let s = Timeline.span(from, p.stop, windowStart, end) { out.append((p, s)) }
        }
        return out
    }
}

/// The hero: logo, programme title, time line, description and progress (GuidePreview.Hero, Sky Glass style).
struct GuideHero: View {
    @ObservedObject var vm: LiveModel
    @ObservedObject var player = MediaPlayer.shared
    let sky: Bool
    let size: HeaderSize
    let showName: Bool

    var body: some View {
        if let ch = vm.channels.first(where: { $0.id == vm.focused?.id }) ?? vm.focused {
            let now = vm.now
            let at = Timeline.cursorAt(vm.cursor, now, vm.inPast)
            let progs = vm.programmes[ch.id] ?? []
            let cur = progs.first { $0.start <= at && at < $0.stop }
            let later = cur.map { $0.start > now } ?? false
            let aired = cur.map { $0.stop <= now } ?? false
            let hb = ch.id == vm.previewingId ? badges(player.formats) : []
            VStack(alignment: .leading, spacing: 0) {
                let logo = ChannelLogo(url: ch.ch.logo, name: ch.name).padding(4.dp)
                    .frame(width: 60.dp, height: 43.dp)
                    .background(RoundedRectangle(cornerRadius: 3.dp).fill(Color(argb: 0x33FFFFFF)))
                if size == .SMALL || (sky && size == .MEDIUM) {
                    HStack(spacing: 0) {
                        logo
                        Text(cur?.title ?? ch.name).font(.inter(31)).foregroundStyle(.white).lineLimit(1).padding(.leading, 12.dp)
                    }.padding(.bottom, 5.dp)
                } else {
                    if showName {
                        HStack(spacing: 0) { logo; Text(ch.name).font(.inter(16, .semibold)).foregroundStyle(.white).lineLimit(1).padding(.leading, 12.dp) }
                    } else { logo }
                    Text(cur?.title ?? ch.name).font(.inter(31)).foregroundStyle(.white).lineLimit(1)
                        .padding(.top, 9.dp).padding(.bottom, 5.dp)
                }
                HStack(spacing: 7.dp) {
                    if let cur {
                        let dur = duration(cur.stop - cur.start), t = clockTime(cur.start)
                        let line = later ? S.s("live_hero_starts_at", dur, t) : aired ? S.s("live_hero_aired_at", dur, t) : S.s("live_hero_started_at", dur, t)
                        Text(line + (aired && dayDate(cur.start) != dayDate(now) ? " · \(dayDate(cur.start))" : "") + (hb.isEmpty ? "" : " ·"))
                            .font(.inter(13, .semibold)).foregroundStyle(.white)
                    } else {
                        Text(ch.name).font(.inter(13, .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text(S.s("live_no_guide_info")).font(.inter(13)).foregroundStyle(Color(argb: 0x9EFFFFFF)).lineLimit(1)
                    }
                    ForEach(hb, id: \.self) { Badge(text: $0) }
                }
                if let d = cur?.desc, size == .LARGE || sky {
                    Text(d).font(.inter(14)).lineSpacing(5.dp).foregroundStyle(Color(argb: 0xFFEAF0FF))
                        .lineLimit(!sky ? 3 : size == .SMALL ? 1 : 2)
                        .padding(.top, (sky && size != .LARGE ? 2 : 7).dp)
                }
                if let cur, !later, !aired, size != .SMALL {
                    let f = min(max(Double(now - cur.start) / Double(cur.stop - cur.start), 0), 1)
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2.dp).fill(Color(argb: 0x24FFFFFF))
                        RoundedRectangle(cornerRadius: 2.dp).fill(Color.white).frame(width: (210 * f).dp)
                    }
                    .frame(width: 210.dp, height: 2.5.dp).padding(.top, 9.dp)
                }
            }
        }
    }
}

/// The category rail (CategoryRail.kt): over the guide's left edge.
struct CategoryRail: View {
    @ObservedObject var vm: LiveModel
    let index: Int
    @EnvironmentObject var app: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        let items = vm.rail ?? []
        let visible = 13
        let first = max(0, min(index - 3, items.count - visible))
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(S.s("live_categories_header")).font(.inter(12, .semibold)).kerning(2.dp).foregroundStyle(theme.colors.muted.color)
                Spacer()
                Image("logo").resizable().scaledToFit().frame(width: 60.dp, height: 60.dp)
            }
            .padding(.bottom, 12.dp)
            if app.settings.railHoldJump {
                Text(S.s("live_rail_jump_hint")).font(.inter(11)).foregroundStyle(theme.colors.muted.color).padding(.bottom, 8.dp)
            }
            VStack(spacing: 3.dp) {
                ForEach(Array(items.enumerated()).dropFirst(first).prefix(visible), id: \.element.entry.key) { i, rc in
                    let f = i == index
                    let fg: Color = f ? theme.colors.onFocus.color : .white
                    HStack {
                        Text(rc.entry.title).font(.inter(14)).foregroundStyle(fg).lineLimit(1)
                        Spacer(minLength: 4.dp)
                        Text("\(rc.count)").font(.inter(11)).foregroundStyle(f ? fg : theme.colors.muted.color)
                    }
                    .padding(.horizontal, 11.dp).padding(.vertical, 8.dp)
                    .background(RoundedRectangle(cornerRadius: 5.dp).fill(f ? theme.colors.focus.color : .clear))
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20.dp).padding(.vertical, 35.dp)
        .frame(width: 260.dp, height: 540.dp, alignment: .topLeading)
        .background(theme.colors.panel.color.shadow(.drop(color: .black.opacity(0.5), radius: 30.dp)))
    }
}
