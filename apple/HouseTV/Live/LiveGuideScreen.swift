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
    @State private var railMove: RailMove?
    private var menus: GuideMenus { GuideMenus(vm: vm, app: app, state: state) }

    private var settings: AppSettings { app.settings }
    /// #101: the category list docked on the left of the grid, which moves right to make room.
    private var docked: Bool { settings.railDocked }
    private var gridStart: Double { docked ? 24 + 260 + 8 : 24 }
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
                // A playlist with no live channels at all isn't "everything hidden" (#113).
                Text(S.s(vm.hasChannels ? "live_all_hidden" : "live_no_channels")).font(.inter(16)).foregroundStyle(.white).padding(.leading, 24.dp).padding(.top, 380.dp)
            }
            HStack(spacing: 0) {
                Text("◀ " + (vm.entry?.title ?? "")).font(.inter(11)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 7.dp).padding(.vertical, 2.dp)
                    .background(RoundedRectangle(cornerRadius: 10.dp).fill(theme.colors.cellDim.color))
                Text(S.s("live_press_left")).font(.inter(11)).foregroundStyle(theme.colors.muted.color)
                // #113: an update waiting for the network or a retry says so instead of spinning.
                if let w = app.guide.waiting {
                    Text(w == AppGuide.waitingForNetwork ? S.s("live_guide_waiting") : S.s("live_guide_retry", clockTime(w)))
                        .font(.inter(11)).foregroundStyle(theme.colors.muted.color).lineLimit(1)
                } else if vm.guide.updating {
                    Spacer().frame(width: 16.dp)
                    Spinner(size: 11.dp, color: theme.colors.muted.color)
                    Text(S.s("live_updating_guide")).font(.inter(11)).foregroundStyle(theme.colors.muted.color)
                }
            }
            .padding(.leading, gridStart.dp).padding(.top, (gridTop - 18).dp)
            GuideGrid(vm: vm, style: st, rows: rows, gridFocused: !state.menuFocused && !vm.railOpen && !Menus.shared.isOpen, width: 960 - gridStart)
                .padding(.leading, gridStart.dp).padding(.top, gridTop.dp)
            if docked {
                CategoryRail(vm: vm, index: vm.railOpen ? railIndex : -1, movingKey: railMove?.key, docked: true)
                    .frame(height: (540 - (gridTop - 18) - 12).dp)
                    .padding(.leading, 24.dp).padding(.top, (gridTop - 18).dp)
            } else if vm.railOpen { CategoryRail(vm: vm, index: railIndex, movingKey: railMove?.key) }
            if let hint = vm.rowMerge.map({ S.s("live_row_merge_hint", $0.name) }) ?? (vm.rowMove != nil ? S.s("live_row_move_hint") : railMove != nil ? S.s("live_rail_move_hint") : nil) {
                InfoBar(text: hint).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 40.dp)
            }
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
        if vm.rowMove != nil { return moveKey(e) }
        if vm.rowMerge != nil { return mergeKey(e) }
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

    /// A channel being moved: Up/Down carry it, OK drops it (saved as the list's own order), Back puts it back.
    private func moveKey(_ e: KeyEvent) -> Bool {
        guard var m = vm.rowMove, let i = m.order.firstIndex(where: { $0.id == m.id }) else { vm.rowMove = nil; return true }
        switch e.key {
        case .up, .down:
            guard e.isDown else { return true }
            let j = i + (e.key == .up ? -1 : 1)
            guard m.order.indices.contains(j) else { return true }
            m.order.swapAt(i, j)
            vm.rowMove = m
            focusRow(j, list: m.order)
        case .select:
            if !e.isDown && e.repeatCount == 0, let entry = vm.entry {
                vm.rowMove = nil
                vm.saveOrder(entry, m.order.map(\.ch.remoteId))
                focusRow(vm.channels.firstIndex { $0.id == m.id } ?? 0)
            }
        case .back:
            if e.isDown { vm.rowMove = nil; focusRow(m.start.firstIndex { $0.id == m.id } ?? 0) }
        default: break
        }
        return true
    }

    /// Merge: arrows pick the channel to merge into, OK merges, Back cancels.
    private func mergeKey(_ e: KeyEvent) -> Bool {
        guard let src = vm.rowMerge else { return true }
        let list = vm.channels
        let i = min(vm.focusIndex, max(0, list.count - 1))
        switch e.key {
        case .up: if e.isDown, i > 0 { focusRow(i - 1) }
        case .down: if e.isDown, i < list.count - 1 { focusRow(i + 1) }
        case .channelUp, .channelDown: if e.isDown, !list.isEmpty { focusRow(max(0, min(list.count - 1, i + (e.key == .channelUp ? -rows : rows)))) }
        case .select:
            if !e.isDown && e.repeatCount == 0, list.indices.contains(i), list[i].id != src.id {
                vm.rowMerge = nil
                vm.merge(src, into: list[i])
                focusRow(min(vm.channels.firstIndex { $0.id == list[i].id } ?? i, max(0, vm.channels.count - 1)))
            }
        case .back: if e.isDown { vm.rowMerge = nil }
        default: break
        }
        return true
    }

    private func focusRow(_ j: Int, list: [LiveChannel]? = nil) {
        let all = list ?? vm.channels
        guard all.indices.contains(j) else { return }
        vm.focusIndex = j
        let n = all.count
        // Keep the focused row one row below the top (whole rows, like the Android list's scroll spec).
        if j < vm.firstRow + 1 { vm.firstRow = max(0, j - 1) }
        if j > vm.firstRow + rows - 2 { vm.firstRow = max(0, min(n - rows, j - rows + 2)) }
        vm.focused = all[j]
        if vm.inPast && !all[j].hasCatchUp { vm.leavePast() }
    }

    private func ok(_ ch: LiveChannel, _ progs: [GuideProgramme]) {
        let n = nowMs()
        let at = Timeline.cursorAt(vm.cursor, n, vm.inPast)
        // A past programme highlighted (catch-up): OK plays it.
        if vm.inPast, let p = progs.first(where: { $0.start <= at && at < $0.stop && $0.stop <= n }) { vm.playCatchUp(ch, p); return }
        if at > n, let p = progs.first(where: { $0.start <= at && at < $0.stop }) { programmeMenu(ch, p); return }
        // Without autoplay, OK previews and a second OK on the previewing channel goes full screen; Playback › OK opens
        // full screen (#97) skips the preview.
        if settings.autoplayOnScroll || settings.okFullScreen || vm.previewingId == ch.id { onFullScreen(ch) }
        else { vm.preview(ch); vm.previewing = true }
    }

    /// Autoplay on: preview after focus has rested ~700 ms.
    private func autoplay() {
        guard settings.autoplayOnScroll, let ch = vm.focused else { return }
        let id = ch.id
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if vm.focused?.id == id && !vm.railOpen { vm.preview(ch, ask: false); vm.previewing = true }
        }
    }

    // MARK: rail

    private func openRail() {
        railIndex = (vm.rail ?? []).firstIndex { $0.entry.key == vm.entry?.key } ?? 0
        vm.railOpen = true
    }

    private func railKey(_ e: KeyEvent) -> Bool {
        let items = vm.rail ?? []
        if let m = railMove { return railMoveKey(e, m, items) }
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
            if e.isDown && e.repeatCount == 0 && !docked { vm.railOpen = false } // docked: Left has nowhere to go
        case .back:
            if e.isDown { vm.railOpen = false }
        default: break
        }
        return true
    }

    /// A category being moved in the rail: Up/Down move it among its kind (saved at once), OK drops, Back puts it back.
    private func railMoveKey(_ e: KeyEvent, _ m: RailMove, _ items: [RailItem]) -> Bool {
        guard let entry = items.first(where: { $0.entry.key == m.key })?.entry else { railMove = nil; return true }
        func follow() { railIndex = (vm.rail ?? []).firstIndex { $0.entry.key == m.key } ?? railIndex }
        switch e.key {
        case .up, .down:
            if e.isDown { let d = e.key == .up ? -1 : 1; vm.moveRail(entry, d); railMove?.at += d; follow() }
        case .select: if !e.isDown && e.repeatCount == 0 { railMove = nil }
        case .back:
            if e.isDown { if m.at != m.start { vm.moveRail(entry, m.start - m.at) }; railMove = nil; follow() }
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

    private func channelMenu(_ ch: LiveChannel) { menus.channel(ch) }

    private func programmeMenu(_ ch: LiveChannel, _ p: GuideProgramme) {
        Menus.shared.show(MenuSpec(title: "\(clockTime(p.start))  \(p.title)", items: [
            .init(label: S.s("live_cancel")) { Menus.shared.close() },
        ]))
    }

    private func railMenu(_ entry: RailEntry) {
        menus.rail(entry, onMove: { m in railMove = m }, onHide: {
            railIndex = min(railIndex, max(0, (vm.rail ?? []).count - 1))
            if vm.rail?.isEmpty ?? true { vm.railOpen = false }
        })
    }
}

/// Header (Today + times), the channel rows and the now line (GuideGrid.kt).
struct GuideGrid: View {
    @ObservedObject var vm: LiveModel
    @EnvironmentObject var app: AppModel
    let style: GridStyle
    let rows: Int
    let gridFocused: Bool
    /// dp: narrower beside a docked category list (#101).
    var width: Double = 936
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
                    let list = vm.listShown
                    let from = min(vm.firstRow, max(0, list.count - 1))
                    ForEach(Array(list.enumerated()).dropFirst(from).prefix(rows), id: \.element.id) { i, ch in
                        GuideRow(vm: vm, ch: ch, style: style, windowStart: ws, now: now,
                                 isFocused: gridFocused && i == vm.focusIndex, moving: vm.rowMove?.id == ch.id || (vm.rowMerge != nil && gridFocused && i == vm.focusIndex),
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
        .frame(width: width.dp, alignment: .leading)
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
    /// Being moved, or the merge's target: drawn gold.
    var moving = false
    let marked: Bool
    @EnvironmentObject var app: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        let colors = theme.colors
        let fill = isFocused || moving
        let fg: Color = moving ? .black : fill ? colors.onFocus.color : .white
        let titleScale = app.settings.titleSize.scale
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Text((moving ? "↕ " : marked ? "▶ " : "") + ch.name).font(.inter(style.sp(14) * titleScale, .medium)).foregroundStyle(fg)
                    .lineLimit(style.lines).truncationMode(.tail)
                if ch.hasCatchUp { CatchUpClock(color: fg).padding(.leading, 6.dp) }
                Spacer(minLength: 0)
                if app.settings.showChannelNumbers, let n = ch.number {
                    Text("  \(n)").font(.inter(style.sp(12))).foregroundStyle(fg.opacity(0.85))
                }
            }
            .padding(.horizontal, 11.dp)
            .frame(width: (style.channelCol - 5).dp, height: style.rowHeight.dp)
            .background(RoundedRectangle(cornerRadius: 5.dp).fill(moving ? SETTINGS_MOVING : fill ? colors.focus.color : colors.cell.color)
                .shadow(color: fill ? Color(argb: 0xFFA0BEFF).opacity(0.6) : .clear, radius: 14.dp))
            .appleFocus(fill, radius: 5, lift: .row)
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
                    .background(RoundedRectangle(cornerRadius: 4.dp, style: .continuous).fill(focusedNow ? style.focusedProgramme : colors.cellDim.color.opacity(past ? 0.19 : 0.35)))
                    .appleFocus(focusedNow, radius: 4, lift: .row, tilts: false)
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
    @EnvironmentObject var app: AppModel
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
                // Channel logo size (#80), no grey box: the header's height is fixed, so Medium has room for Large, Small for no more.
                let k = logoScale(app.settings.logoSize.scale, room: size == .LARGE ? .greatestFiniteMagnitude : size == .MEDIUM ? 1.35 : 1)
                let logo = ChannelLogo(url: ch.logo, name: ch.name).padding(4.dp)
                    .frame(width: (60 * k).dp, height: (43 * k).dp)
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
                    if cur?.fromName == true {
                        // Name as guide: its title is the channel name, no made-up day-long times under it.
                    } else if let cur {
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
                    // A long description scrolls down to its end and back instead of being cut off (upstream 20fe690).
                    ScrollingText(text: d, maxLines: !sky ? (app.settings.logoSize.scale > 1.35 ? 2 : 3) : size == .SMALL ? 1 : 2,
                                  pauseSec: app.settings.descScrollSec) {
                        Text(d).font(.inter(14)).lineSpacing(5.dp).foregroundStyle(Color(argb: 0xFFEAF0FF))
                    }
                    .padding(.top, (sky && size != .LARGE ? 2 : 7).dp)
                }
                if let cur, !cur.fromName, !later, !aired, size != .SMALL {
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
    /// The focused entry; -1 = none (docked while focus is in the grid).
    let index: Int
    var movingKey: String? = nil
    /// #101: always beside the grid, without its header, in the grid cells' look; the current category in bold.
    var docked = false
    @EnvironmentObject var app: AppModel
    @Environment(\.theme) private var theme
    @State private var height: CGFloat = 0

    var body: some View {
        let items = vm.rail ?? []
        // Row renders ~85 pts (14-pt text + 8.dp vertical padding + 3.dp spacing); each dp = 2 pts, so ~42.5 dp per row.
        // Header + hint + outer padding eats ~100 dp undocked, ~24 dp docked.
        let overhead: CGFloat = docked ? 24 : 100
        let perRow: CGFloat = 42
        let visible = max(1, Int((height / 2 - overhead) / perRow))
        let current = items.firstIndex { $0.entry.key == vm.entry?.key } ?? 0
        let first = max(0, min((index >= 0 ? index : current) - 3, items.count - visible))
        VStack(alignment: .leading, spacing: 0) {
            if !docked {
                HStack {
                    Text(S.s("live_categories_header")).font(.inter(12, .semibold)).kerning(2.dp).foregroundStyle(theme.colors.muted.color)
                    Spacer()
                    Image("logo").resizable().scaledToFit().frame(width: 60.dp, height: 60.dp)
                }
                .padding(.bottom, 12.dp)
                if app.settings.railHoldJump {
                    Text(S.s("live_rail_jump_hint")).font(.inter(11)).foregroundStyle(theme.colors.muted.color).padding(.bottom, 8.dp)
                }
            }
            VStack(spacing: 3.dp) {
                ForEach(Array(items.enumerated()).dropFirst(first).prefix(visible), id: \.element.entry.key) { i, rc in
                    let moving = rc.entry.key == movingKey
                    let f = i == index
                    let fg: Color = moving ? .black : f ? theme.colors.onFocus.color : .white
                    HStack {
                        Text((moving ? "↕ " : "") + rc.entry.title).font(.inter(14, docked && i == current ? .semibold : .regular)).foregroundStyle(fg).lineLimit(1)
                        Spacer(minLength: 4.dp)
                        Text("\(rc.count)").font(.inter(11)).foregroundStyle(f ? fg : theme.colors.muted.color)
                    }
                    .padding(.horizontal, 11.dp).padding(.vertical, 8.dp)
                    .background(RoundedRectangle(cornerRadius: 5.dp).fill(moving ? SETTINGS_MOVING : f ? theme.colors.focus.color : .clear))
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20.dp).padding(.vertical, (docked ? 12 : 35).dp)
        .frame(width: 260.dp, alignment: .topLeading)
        .frame(maxHeight: docked ? .infinity : 540.dp, alignment: .topLeading)
        .background(GeometryReader { g in Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h } })
        .background {
            if docked {
                // Docked beside the grid it takes the grid cells' look (#101): their colour and faint edge.
                RoundedRectangle(cornerRadius: 4.dp).fill(theme.colors.cellDim.color)
                    .overlay(RoundedRectangle(cornerRadius: 4.dp).stroke(Color.white.opacity(0.16), lineWidth: 1.dp))
            } else {
                ZStack { Rectangle().fill(.ultraThinMaterial); theme.colors.panel.color.opacity(0.78) }
                    .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.12)).frame(width: 1) }
                    .shadow(color: .black.opacity(0.5), radius: 30.dp)
            }
        }
    }
}

/// Text cut to `maxLines` that, when it's longer, scrolls slowly down to its end and back, pausing `pauseSec` at each end
/// (Appearance › Live TV › Description time to scroll), so a long programme description can be read in the guide's
/// header (Common.kt ScrollingText, upstream 20fe690, 57d26e8).
struct ScrollingText<T: View>: View {
    let text: String
    let maxLines: Int
    let pauseSec: Int
    @ViewBuilder let label: () -> T
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        // The cut copy sets the size; the whole text slides inside it.
        label().lineLimit(maxLines).opacity(0)
            .background(GeometryReader { g in Color.clear.onAppear { shown = g.size.height }.onChange(of: g.size.height) { _, h in shown = h } })
            .overlay(alignment: .top) {
                label().fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { g in Color.clear.onAppear { full = g.size.height }.onChange(of: g.size.height) { _, h in full = h } })
                    .offset(y: -offset)
            }
            .clipped()
            .task(id: "\(text)|\(Int(full))|\(Int(shown))|\(pauseSec)") {
                offset = 0
                let px = full - shown
                guard px > 1 else { return }
                let run = Double(px) * 0.025 // Android's 25 ms a pixel; a point here is a 1080p TV's pixel
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(pauseSec) * 1_000_000_000)
                    if Task.isCancelled { return }
                    withAnimation(.linear(duration: run)) { offset = px }
                    try? await Task.sleep(nanoseconds: UInt64((run + Double(pauseSec)) * 1_000_000_000))
                    if Task.isCancelled { return }
                    withAnimation(.easeInOut(duration: 0.6)) { offset = 0 }
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
            }
    }
}
