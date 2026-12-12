import SwiftUI
import IMDKit

/// Movies/Series home (VodHomeScreen, mockup 02 screen 1): backdrop + hero for the focused title, rows per category or one
/// category's poster grid, the in-category search bar, ← opens the category rail.
struct VodHomeScreen: View {
    let nav: AnyView
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @ObservedObject var vm = VodModel.shared
    @Environment(\.theme) private var theme

    static let gridCols = 7

    private var twoRows: Bool { app.settings.vodTwoRows }
    private var posterH: Double { twoRows ? 90 : 165 }
    private var gap: Double { twoRows ? 8 : 18 }
    /// Title + gap + the row's 6dp focus padding top and bottom + poster with its 3dp frame + `gap` below.
    private var rowHeight: Double { 18 + 6 + 12 + posterH + 6 + gap }
    private var allName: String { S.s(vm.kind == .movie ? "vod_all_movies" : "vod_all_series") }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.colors.vodBg.color
            VodBackdrop(url: vm.focused.flatMap { vm.detail($0)?.backdrop ?? $0.poster })
            nav.padding(.leading, 50.dp).padding(.top, 22.dp)
            categoryPill
            searchBar.padding(.leading, 50.dp).padding(.top, 62.dp)
            if let f = vm.focused {
                VodHero(item: f, detail: vm.detail(f), titleLines: 1).frame(width: 410.dp, alignment: .leading)
                    .padding(.leading, 50.dp).padding(.top, 100.dp)
            }
            content
                .frame(width: 918.dp, height: 280.dp, alignment: .topLeading).clipped()
                .padding(.leading, 42.dp).padding(.top, 260.dp)
            if vm.railOpen { VodRail(vm: vm, allName: S.s("vod_all"), playlist: vm.provider?.name) }
        }
        .onKeys(active: !state.menuFocused) { e in handle(e) }
        .onAppear { vm.attach(app); vm.setKind(kindOf(state.tab)); vm.reload(); vm.focusChanged() }
        .onChange(of: state.tab) { _, t in if t == .MOVIES || t == .SERIES { vm.setKind(kindOf(t)); vm.focusChanged() } }
        .onChange(of: app.revision) { _, _ in vm.reload() }
        .onChange(of: app.settings.vodSort) { _, _ in vm.reload(force: true) }
    }

    private func kindOf(_ t: Tab) -> Kind { t == .SERIES ? .series : .movie }

    // MARK: top line

    private var categoryPill: some View {
        HStack(spacing: 0) {
            if vm.isUpdating(vm.kind) {
                Spinner(size: 14.dp)
                Text(S.s(vm.kind == .movie ? "vod_updating_movies" : "vod_updating_series")).font(.inter(11)).foregroundStyle(.white)
                    .padding(.leading, 6.dp).padding(.trailing, 16.dp)
            }
            Text(S.s("vod_category")).font(.inter(11)).foregroundStyle(theme.colors.muted.color)
            Text(S.s("vod_category_pill", vm.gridCat.map { $0.name.isEmpty ? S.s("vod_uncategorised") : $0.name } ?? allName))
                .font(.inter(11, .medium)).foregroundStyle(.white)
                .padding(.horizontal, 8.dp).padding(.vertical, 3.dp)
                .background(RoundedRectangle(cornerRadius: 10.dp).fill(Color(argb: 0x1AFFFFFF)))
                .padding(.leading, 4.dp)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 50.dp).padding(.top, 66.dp)
    }

    private var searchBar: some View {
        let f = vm.area == .search && !state.menuFocused && !vm.railOpen
        let scope = vm.gridCat.map { $0.name.isEmpty ? S.s("vod_uncategorised") : $0.name } ?? allName
        return HStack(spacing: 0) {
            Image("ic_tab_search").renderingMode(.template).resizable().scaledToFit().frame(width: 14.dp, height: 14.dp).foregroundStyle(.white)
            Text(vm.query.isEmpty ? S.s("vod_search_in", scope) : vm.query).font(.inter(13))
                .foregroundStyle(vm.query.isEmpty ? Color.white.opacity(0.7) : .white).lineLimit(1).padding(.leading, 8.dp)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12.dp).padding(.vertical, 5.dp)
        .frame(width: 410.dp)
        .background(RoundedRectangle(cornerRadius: 14.dp).fill(Color(argb: 0x26FFFFFF)))
        .overlay(RoundedRectangle(cornerRadius: 14.dp).strokeBorder(f ? Color.white : .clear, lineWidth: 2.dp))
    }

    // MARK: rows / grid

    private var contentFocused: Bool { vm.area == .content && !state.menuFocused && !vm.railOpen }

    @ViewBuilder private var content: some View {
        if let list = vm.gridList {
            if vm.matches != nil && list.isEmpty {
                Text(S.s("vod_no_matches")).font(.inter(15)).foregroundStyle(theme.colors.muted.color).padding(.leading, 8.dp)
            } else { posterGrid(list) }
        } else { posterRows }
    }

    /// 7 columns; the focused row sits at the top, whole (rowToTop). The focused tile widens into an expanded card with
    /// plot/meta beside it; tiles after it in the row shift right (and may clip past the content frame's right edge).
    private func posterGrid(_ list: [VodTitle]) -> some View {
        let cell = (918.0 - 8 - 50) / Double(Self.gridCols)
        let pitch = 165.0 + 6 + 14
        let focusRow = vm.gridIndex / Self.gridCols
        let rowsN = (list.count + Self.gridCols - 1) / Self.gridCols
        // The focused row scrolls to the top, as far as the grid's end allows (6dp top, 20dp bottom padding).
        let total = 6 + Double(rowsN) * pitch - 14 + 20
        let scroll = min(Double(focusRow) * pitch, max(0, total - 280))
        let lo = max(0, Int(scroll / pitch) - 2), hi = min(rowsN - 1, Int(scroll / pitch) + 3)
        return ZStack(alignment: .topLeading) {
            if lo <= hi {
                ForEach(lo...hi, id: \.self) { r in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(r * Self.gridCols ..< min(list.count, (r + 1) * Self.gridCols), id: \.self) { i in
                            let f = contentFocused && i == vm.gridIndex
                            if f {
                                VodPosterExpanded(item: list[i], detail: vm.detail(list[i]), progress: progressFor(list[i]))
                            } else {
                                VodPoster(item: list[i], focused: false, progress: progressFor(list[i]))
                                    .frame(width: cell.dp, alignment: .leading)
                            }
                        }
                    }
                    .offset(x: 8.dp, y: (6 + Double(r) * pitch - scroll).dp)
                }
            }
        }
        .animation(AppleFX.page, value: scroll)
        .animation(AppleFX.page, value: vm.gridIndex)
    }

    private func progressFor(_ t: VodTitle) -> Double? {
        vm.gridCat?.remoteId == VodModel.continueId || vm.matches == nil && vm.gridCat == nil ? vm.fraction(t) : nil
    }

    private var posterRows: some View {
        let keys = vm.rowKeys
        // One row beyond each visible edge is kept, so rows glide in instead of appearing.
        let lo = max(0, vm.row - 2), hi = min(keys.count - 1, vm.row + 3)
        return ZStack(alignment: .topLeading) {
            if lo <= hi {
                ForEach(lo...hi, id: \.self) { r in
                    posterRow(keys[r], focusedRow: r == vm.row)
                        .offset(y: (Double(r - vm.row) * rowHeight).dp)
                }
            }
        }
        // Rows slide to the new focus on the page spring (they used to jump a whole row while the poster sprang).
        .animation(AppleFX.page, value: vm.row)
    }

    private func posterRow(_ key: String, focusedRow: Bool) -> some View {
        let items = vm.items(key)
        let col = vm.cols[key] ?? 0
        let cont = key == VodModel.continueId
        return VStack(alignment: .leading, spacing: 0) {
            Text(vm.rowTitle(key)).font(.inter(14, .semibold)).foregroundStyle(.white).lineLimit(1).frame(height: 18.dp)
                .padding(.leading, 8.dp)
            HStack(alignment: .top, spacing: 11.dp) {
                if let items {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                        let f = contentFocused && focusedRow && i == col
                        if f {
                            VodPosterExpanded(item: t, detail: vm.detail(t), height: posterH, progress: cont ? vm.fraction(t) : nil)
                        } else {
                            VodPoster(item: t, focused: false, height: posterH, progress: cont ? vm.fraction(t) : nil)
                        }
                    }
                } else {
                    ForEach(0..<6, id: \.self) { i in VodPoster(item: nil, focused: contentFocused && focusedRow && i == col, height: posterH) }
                }
            }
            .padding(.leading, 8.dp).padding(.vertical, 6.dp).padding(.top, 6.dp)
            .offset(x: -(vm.rowScroll[key] ?? 0).dp)
            .animation(AppleFX.page, value: vm.rowScroll[key] ?? 0)
            .animation(AppleFX.page, value: focusedRow ? col : -1)
            .frame(width: 918.dp, alignment: .leading)
        }
    }

    // MARK: keys

    private func handle(_ e: KeyEvent) -> Bool {
        if vm.railOpen { return railKey(e) }
        if e.key == .back {
            if e.isDown, vm.gridCat != nil || !vm.query.isEmpty {
                if !vm.query.isEmpty { vm.setQuery("") } else { vm.pickCategory(nil) }
                vm.focusChanged()
                return true
            }
            return false
        }
        if vm.area == .search { return searchKey(e) }
        if let list = vm.gridList { return gridKey(e, list) }
        return rowsKey(e)
    }

    private func searchKey(_ e: KeyEvent) -> Bool {
        switch e.key {
        case .up: if e.isDown { state.menuFocused = true }
        case .down: if e.isDown { vm.area = .content; vm.focusChanged() }
        case .right: if e.isDown && e.repeatCount == 0 { openRail() }
        case .select:
            if !e.isDown && e.repeatCount == 0 {
                let scope = vm.gridCat.map { $0.name.isEmpty ? S.s("vod_uncategorised") : $0.name } ?? allName
                Task {
                    if let q = await Remote.shared.editText(vm.query, title: S.s("vod_search_in", scope)) {
                        vm.setQuery(q)
                        if vm.matches?.isEmpty == false { vm.area = .content }
                        vm.focusChanged()
                    }
                }
            }
        case .left: break
        default: return false
        }
        return true
    }

    private func gridKey(_ e: KeyEvent, _ list: [VodTitle]) -> Bool {
        let n = list.count, c = Self.gridCols
        let i = min(vm.gridIndex, max(0, n - 1))
        switch e.key {
        case .up: if e.isDown { if i < c { vm.area = .search } else { vm.gridIndex = i - c } }
        case .down: if e.isDown, n > 0 { let j = i + c; if j < n { vm.gridIndex = j } else if i / c < (n - 1) / c { vm.gridIndex = n - 1 } }
        case .left: if e.isDown { if i % c == 0 { if e.repeatCount == 0 { openRail() } } else { vm.gridIndex = i - 1 } }
        case .right: if e.isDown, i + 1 < n, (i + 1) % c != 0 { vm.gridIndex = i + 1 }
        case .select: if !e.isDown && e.repeatCount == 0, list.indices.contains(i) { vm.open(list[i], state: state) }
        default: return false
        }
        vm.focusChanged()
        return true
    }

    private func rowsKey(_ e: KeyEvent) -> Bool {
        let keys = vm.rowKeys
        guard !keys.isEmpty else {
            switch e.key {
            case .up: if e.isDown { vm.area = .search }
            case .left: if e.isDown && e.repeatCount == 0 { openRail() }
            case .down, .right, .select: break
            default: return false
            }
            return true
        }
        let r = min(vm.row, keys.count - 1)
        let key = keys[r]
        let n = vm.items(key)?.count ?? 6
        let col = min(vm.cols[key] ?? 0, max(0, n - 1))
        switch e.key {
        case .up: if e.isDown { if r == 0 { vm.area = .search } else { vm.row = r - 1 } }
        case .down: if e.isDown, r + 1 < keys.count { vm.row = r + 1 }
        case .left:
            if e.isDown { if col == 0 { if e.repeatCount == 0 { openRail() } } else { setCol(key, col - 1) } }
        case .right: if e.isDown, col + 1 < n { setCol(key, col + 1) }
        case .select:
            if !e.isDown && e.repeatCount == 0, let items = vm.items(key), items.indices.contains(col) { vm.open(items[col], state: state) }
        default: return false
        }
        vm.ensureRows()
        vm.focusChanged()
        return true
    }

    private func setCol(_ key: String, _ c: Int) {
        vm.cols[key] = c
        let w = CGFloat(posterH * 2 / 3 + 6)
        // The focused tile is the expanded card, so its right edge needs the panel's width in view too.
        let expW = w + CGFloat(VodPosterExpanded.gap + VodPosterExpanded.panelWidth)
        let visible: CGFloat = 918 - 8 - 50
        let x = CGFloat(c) * (w + 11)
        var s = vm.rowScroll[key] ?? 0
        if x < s { s = x }
        if x + expW > s + visible { s = x + expW - visible }
        vm.rowScroll[key] = max(0, s)
    }

    // MARK: rail

    private func openRail() {
        let g = vm.gridCat
        vm.railIndex = VodRail.entries(vm).firstIndex { g == nil ? $0.isAll : (!$0.isAll && !$0.header && $0.categoryId == g!.remoteId) } ?? 0
        vm.railOpen = true
    }

    private func railKey(_ e: KeyEvent) -> Bool {
        let entries = VodRail.entries(vm)
        let i = min(vm.railIndex, max(0, entries.count - 1))
        switch e.key {
        case .up: if e.isDown { vm.railIndex = max(0, i - 1) }
        case .down: if e.isDown { vm.railIndex = min(entries.count - 1, i + 1) }
        case .back: if e.isDown { vm.railOpen = false }
        case .left: if e.isDown && e.repeatCount == 0 { vm.railOpen = false }
        case .select, .right:
            let go = e.key == .right ? e.isDown && e.repeatCount == 0 : !e.isDown && e.repeatCount == 0
            if go, entries.indices.contains(i) {
                let en = entries[i]
                if en.header {
                    if e.key == .select {
                        vm.showPlaylist(String(en.categoryId.dropFirst(2)))
                        vm.railIndex = VodRail.entries(vm).firstIndex { $0.categoryId == en.categoryId } ?? i
                    }
                }
                else {
                    vm.pickCategory(en.isAll ? nil : vm.categories.first { $0.remoteId == en.categoryId })
                    vm.railOpen = false
                    vm.focusChanged()
                }
            }
        default: break
        }
        return true
    }
}

/// The category rail (VodRail): All and Continue watching on top, then this playlist as a section header (OK opens or
/// closes it) with its categories under it.
struct VodRail: View {
    @ObservedObject var vm: VodModel
    let allName: String
    let playlist: String?
    @Environment(\.theme) private var theme

    struct Entry: Hashable { var categoryId: String; var title: String; var count: Int?; var header = false; var nested = false; var isAll = false }

    static func entries(_ vm: VodModel) -> [Entry] {
        var out = [Entry(categoryId: "", title: S.s("vod_all"), count: nil, isAll: true)]
        let lead = vm.categories.filter { $0.remoteId == VodModel.continueId }
        let own = vm.categories.filter { $0.remoteId != VodModel.continueId }
        out += lead.map { Entry(categoryId: $0.remoteId, title: $0.name, count: $0.count) }
        if let cur = vm.provider {
            // One section per playlist with movies or series; the open one lists its categories under its header.
            for p in vm.vodProviders {
                out.append(Entry(categoryId: "\u{1}p" + p.id, title: p.name, count: nil, header: true))
                if p.id == cur.id && vm.railPlaylistOpen {
                    out += own.map { Entry(categoryId: $0.remoteId, title: $0.name.isEmpty ? S.s("vod_uncategorised") : $0.name, count: $0.count, nested: true) }
                }
            }
        } else {
            out += own.map { Entry(categoryId: $0.remoteId, title: $0.name.isEmpty ? S.s("vod_uncategorised") : $0.name, count: $0.count) }
        }
        return out
    }

    var body: some View {
        let items = Self.entries(vm)
        let visible = 13
        let index = vm.railIndex
        let first = max(0, min(index - 3, items.count - visible))
        VStack(alignment: .leading, spacing: 0) {
            Text(S.s("vod_categories_header")).font(.inter(12, .semibold)).kerning(2.dp).foregroundStyle(theme.colors.muted.color)
                .padding(.bottom, 12.dp)
            VStack(spacing: 3.dp) {
                ForEach(Array(items.enumerated()).dropFirst(first).prefix(visible), id: \.offset) { i, en in
                    let f = i == index
                    let fg: Color = f ? .black : .white
                    HStack(spacing: 0) {
                        Text(en.title).font(.inter(14, en.header ? .semibold : .regular)).foregroundStyle(fg).lineLimit(1)
                        Spacer(minLength: 4.dp)
                        if en.header { Text(vm.railPlaylistOpen ? "⌃" : "⌄").font(.inter(14)).foregroundStyle(fg) }
                        else if let n = en.count { Text("\(n)").font(.inter(11)).foregroundStyle(f ? fg : theme.colors.muted.color) }
                    }
                    .padding(.leading, (en.nested ? 25 : 11).dp).padding(.trailing, 11.dp).padding(.vertical, 8.dp)
                    .background(RoundedRectangle(cornerRadius: 5.dp, style: .continuous).fill(f ? Color.white : .clear))
                    .appleFocus(f, radius: 5, lift: .row, tilts: false)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20.dp).padding(.vertical, 35.dp)
        .frame(width: 260.dp, height: 540.dp, alignment: .topLeading)
        .background(Color(argb: 0xF515171D).shadow(.drop(color: .black.opacity(0.5), radius: 30.dp)))
    }
}
