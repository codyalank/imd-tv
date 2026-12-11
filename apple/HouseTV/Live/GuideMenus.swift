import SwiftUI
import IMDKit

/// What the guide is moving: a channel row (arrows carry it, OK drops, Back puts it back) or a rail category.
struct RowMove { var id: String; var order: [LiveChannel]; var start: [LiveChannel] }
struct RailMove { var key: String; var start: Int; var at: Int }

/// The long-press menus of a channel row and a rail category (ui/live/GuideMenus.kt, GuidePicker.kt, LogoPicker.kt).
/// Sub-menus open over their parent, so Back returns to it.
@MainActor
struct GuideMenus {
    let vm: LiveModel
    let app: AppModel
    let state: AppState

    private var menus: Menus { Menus.shared }
    private func close() { menus.close() }

    // MARK: channel

    func channel(_ ch: LiveChannel) {
        let fav = app.userIsFavourite(ch.id)
        let entry = vm.entry
        var items: [MenuSpec.Item] = []
        items.append(.init(label: S.s(fav ? "live_menu_fav_remove" : "live_menu_fav_add")) { vm.toggleFavourite(ch); close() })
        items.append(.init(label: S.s("live_menu_add_to_category"), more: true) { addTo(ch) })
        if let g = entry?.group {
            items.append(.init(label: S.s("live_menu_remove_from_group", g.name)) { vm.removeFromGroup(ch, g.id); close() })
        }
        if app.houseOn { items.append(.init(label: S.s("live_menu_watch_on_house")) { close(); app.watchOnHouse(ch, vm: vm, state: state) }) }
        if ch.hasCatchUp { items.append(.init(label: S.s("live_menu_catchup"), more: true) { catchUp(ch) }) }
        items.append(.init(label: S.s("live_menu_guide_options"), more: true) { guideOptions(ch) })
        items.append(.init(label: S.s("live_menu_merge_options"), more: true) { mergeOptions(ch) })
        items.append(.init(label: S.s("live_menu_change_logo"), more: true) { logo(ch) })
        items.append(.init(label: S.s("live_menu_change_number")) { close(); changeNumber(ch) })
        if app.settings.parentalOn {
            let own = app.edits.edits(ch.provider).locked.contains(ch.ch.remoteId)
            items.append(.init(label: S.s(own ? "live_menu_parental_off" : "live_menu_parental_on")) { vm.setChannelLock(ch, !own); close() })
        }
        // Picks the channel up in place: arrows carry it, OK drops, Back cancels.
        if let e = entry, e != .recent, e != .catchUp {
            items.append(.init(label: S.s("live_menu_move")) {
                if vm.sortOf(e) == .MANUAL { close(); startMove(ch) } else { toManual(e) { startMove(ch) } }
            })
        }
        items.append(.init(label: S.s("live_menu_rename")) {
            close()
            Task {
                let own = app.edits.edits(ch.provider).names[ch.ch.remoteId]
                if let t = await Remote.shared.editText(own ?? ch.name, title: S.s("live_menu_rename_channel") + " — " + S.s("live_menu_rename_hint")) { vm.rename(ch, t) }
            }
        })
        items.append(.init(label: S.s("live_menu_hide")) { vm.hide(ch); close() })
        menus.show(MenuSpec(title: ch.name, items: items))
    }

    /// Catch-up on a channel: its programmes still in the archive, the one on now included (#98), newest first.
    func catchUp(_ ch: LiveChannel) {
        var spec = MenuSpec(title: S.s("live_menu_catchup_on", ch.name), items: [.init(label: S.s("live_looking"), enabled: false) {}])
        let id = spec.id
        menus.push(spec)
        Task {
            let progs = await vm.catchUpProgrammes(ch)
            let today = dayDate(nowMs())
            spec.items = progs.isEmpty ? [.init(label: S.s("live_menu_no_past")) { close() }] : progs.map { p in
                let day = dayDate(p.start) == today ? "" : dayDate(p.start) + " "
                return MenuSpec.Item(label: "\(day)\(clockTime(p.start))  \(p.title)") { close(); vm.playCatchUp(ch, p) }
            }
            menus.replace(id, with: spec)
        }
    }

    private func startMove(_ ch: LiveChannel) {
        let list = vm.channels
        vm.rowMove = RowMove(id: ch.id, order: list, start: list)
    }

    /// Move chosen in a list that isn't sorted Manually: moving sets it to Manual (keeping the order shown).
    private func toManual(_ e: RailEntry, then: @escaping () -> Void) {
        menus.push(MenuSpec(title: S.s("live_manual_confirm_title") + "\n" + S.s("live_manual_confirm_body"), items: [
            .init(label: S.s("set_b_confirm")) { vm.setSort(e, .MANUAL); close(); then() },
            .init(label: S.s("vod_cancel")) { menus.pop() },
        ]))
    }

    private func addTo(_ ch: LiveChannel) {
        let items = vm.groups.map { g in MenuSpec.Item(label: g.name) { vm.addToGroup(ch, g.id); close() } }
            + [.init(label: S.s("live_menu_new_category_item")) {
                close()
                Task {
                    if let n = await Remote.shared.editText("", title: S.s("live_menu_new_category") + " — " + S.s("live_menu_category_name")),
                       !n.trimmingCharacters(in: .whitespaces).isEmpty { vm.addToNewGroup(ch, n.trimmingCharacters(in: .whitespaces)) }
                }
            }]
        menus.push(MenuSpec(title: S.s("live_menu_add_to_title", ch.name), items: items))
    }

    private func changeNumber(_ ch: LiveChannel) {
        Task {
            guard let t = await Remote.shared.editText(ch.number.map(String.init) ?? "", title: S.s("live_menu_change_number") + " — " + S.s("live_menu_number_hint"),
                                                       keyboard: .numberPad),
                  let n = Int(t.trimmingCharacters(in: .whitespaces)), n > 0 else { return }
            vm.changeNumber(ch, n) { holder, to in
                menus.show(MenuSpec(title: S.s("live_number_taken", n, holder.name, to), items: [
                    .init(label: S.s("set_b_confirm")) { vm.changeNumber(ch, n, confirmed: true); close() },
                    .init(label: S.s("live_cancel")) { close() },
                ]))
            }
        }
    }

    // MARK: guide options

    private func offset(_ ch: LiveChannel) -> Int? { app.edits.edits(ch.provider).offsets[ch.ch.remoteId] }

    private func guideOptions(_ ch: LiveChannel) {
        menus.push(MenuSpec(title: S.s("live_menu_guide_options_title", ch.name), items: [
            .init(label: S.s("live_menu_use_guide_from"), more: true) { guidePicker(ch, query: "") },
            .init(label: S.s("live_menu_epg_offset", offset(ch).map(formatOffset) ?? S.s("live_from_the_guide")), more: true) { epgOffset(ch) },
            // Name as guide for this channel (upstream d944150); no padding when off: it lined up off the other rows.
            .init(label: (vm.usesNameGuide(ch) ? "✓  " : "") + S.s("live_menu_name_guide")) { vm.toggleNameGuide(ch); close() },
        ]))
    }

    /// −12 h … +12 h in 30-minute steps; overrides the EPG source's offset for this channel only.
    private func epgOffset(_ ch: LiveChannel) {
        let steps = Array(stride(from: -720, through: 720, by: 30))
        let cur = offset(ch)
        let items = [MenuSpec.Item(label: (cur == nil ? "✓  " : "     ") + S.s("live_menu_use_guide_offset")) { setOffset(ch, nil) }]
            + steps.map { v in MenuSpec.Item(label: (cur == v ? "✓  " : "     ") + formatOffset(v)) { setOffset(ch, v) } }
        // On the current value, else Use guide offset: OK on 0:00 pinned the channel to 0, so the guide's offset no longer
        // reached it (upstream 6a3ae12).
        menus.push(MenuSpec(title: S.s("live_menu_epg_offset_title", ch.name), items: items, focus: cur.map { (steps.firstIndex(of: $0) ?? -1) + 1 } ?? 0))
    }

    private func setOffset(_ ch: LiveChannel, _ v: Int?) {
        app.guide.setOffset(ch.provider, ch.ch.remoteId, v, edits: app.edits)
        close(); vm.reloadProgrammes()
    }

    /// Use guide from… (spec §5.4): Use automatic guide (a manual link), Remove guide (#54), Search…, then same-name
    /// channels (playlist, then Your EPG sources) or the search's matches.
    private func guidePicker(_ ch: LiveChannel, query: String) {
        let link = app.guide.link(ch.provider, ch.ch.remoteId)
        func head() -> [MenuSpec.Item] {
            var h: [MenuSpec.Item] = []
            if link?.manual == true {
                h.append(.init(label: S.s("live_picker_automatic")) {
                    app.guide.useAutomatic(ch.provider, ch.ch.remoteId, edits: app.edits); close()
                    if let p = app.current { Task { await app.rematchGuide(p); vm.reloadProgrammes() } }
                })
            }
            if let l = link, !l.isNoGuide {
                h.append(.init(label: S.s("live_picker_remove_guide")) { app.guide.removeGuide(ch.provider, ch.ch.remoteId, edits: app.edits); close(); vm.reloadProgrammes() })
            }
            h.append(.init(label: S.s("live_picker_search") + "  " + (query.isEmpty ? S.s("live_picker_search_hint") : "“\(query)”")) {
                Task {
                    if let q = await Remote.shared.editText(query, title: S.s("live_picker_search")) { menus.pop(); guidePicker(ch, query: q.trimmingCharacters(in: .whitespaces)) }
                }
            })
            return h
        }
        var spec = MenuSpec(title: S.s("live_picker_title", ch.name), items: head() + [.init(label: S.s("live_looking"), enabled: false) {}])
        let id = spec.id
        menus.push(spec)
        let all = vm.catalogue(ch.provider)?.listed ?? []
        let cats = Dictionary((vm.catalogue(ch.provider)?.categories ?? []).map { ($0.remoteId, $0.name) }, uniquingKeysWith: { a, _ in a })
        Task {
            let choices = await app.guide.choices(ch.provider, for: ch.ch, query: query, channels: all)
            let rows: [MenuSpec.Item] = choices.isEmpty
                ? [.init(label: S.s(query.isEmpty ? "live_picker_none_same" : "live_picker_none_match"), enabled: false) {}]
                : choices.map { c in
                    switch c {
                    case .channel(let d, let on):
                        let n = vm.liveChannel(ch.provider, d).name + (cats[d.categoryRemoteId ?? ""].map { " · \($0)" } ?? "") + nowNote(on)
                        return MenuSpec.Item(label: n) { app.guide.useGuide(ch.provider, ch.ch.remoteId, from: d.remoteId, edits: app.edits); close(); vm.reloadProgrammes() }
                    case .source(let s, let on):
                        return MenuSpec.Item(label: "\(s.name) · \(s.source)" + nowNote(on)) {
                            app.guide.useGuide(ch.provider, ch.ch.remoteId, sourceId: s.sourceId, xmltvId: s.xmltvId, edits: app.edits); close(); vm.reloadProgrammes()
                        }
                    }
                }
            spec.items = head() + rows
            menus.replace(id, with: spec)
        }
    }

    /// #48: "Now: …" after a Use guide from… row (Android's second line; these menus have one).
    private func nowNote(_ title: String?) -> String { title.map { "   —   " + S.s("live_picker_now", $0) } ?? "" }

    // MARK: merges

    private func mergeOptions(_ ch: LiveChannel) {
        let members = vm.mergedMembers(ch)
        var items: [MenuSpec.Item] = []
        // Greyed on a channel that others are merged into: merging it would nest merges.
        items.append(.init(label: S.s("live_menu_merge"), enabled: !ch.mergeHead) { close(); vm.rowMerge = ch })
        if !members.isEmpty { items.append(.init(label: S.s("live_menu_view_merged", members.count), more: true) { merged(ch, members) }) }
        if ch.mergeHead { items.append(.init(label: S.s("live_menu_unmerge")) { vm.unmerge(ch); close() }) }
        menus.push(MenuSpec(title: S.s("live_menu_merge_options_title", ch.name), items: items))
    }

    /// The channels merged into `head`, each with a switch: off unmerges it, on merges it back (listed until the menu closes).
    func merged(_ head: LiveChannel, _ members: [LiveChannel]) {
        var on = Set(members.map(\.id))
        var spec = MenuSpec(title: S.s("live_menu_merged_title", head.name), items: [])
        let id = spec.id
        func items() -> [MenuSpec.Item] {
            members.map { m in
                MenuSpec.Item(label: m.name, toggle: on.contains(m.id)) {
                    let now = !on.contains(m.id)
                    if now { on.insert(m.id) } else { on.remove(m.id) }
                    vm.setMerged(m, head, now)
                    spec.items = items(); menus.replace(id, with: spec)
                }
            }
        }
        spec.items = items()
        menus.push(spec)
    }

    // MARK: logo

    /// Change logo… (spec §4.3): open-source matches, a logo address, Use automatic logo. Picking closes it.
    private func logo(_ ch: LiveChannel) {
        func items(_ found: [String]?) -> [MenuSpec.Item] {
            var r: [MenuSpec.Item] = [.init(label: S.s("live_logo_open_source"), section: true) {}]
            switch found {
            case nil: r.append(.init(label: S.s("live_looking"), enabled: false) {})
            case let f? where f.isEmpty: r.append(.init(label: S.s("live_none_found"), enabled: false) {})
            case let f?: r += f.map { u in .init(label: URL(string: u)?.lastPathComponent ?? u) { vm.setLogo(ch, u); close() } }
            }
            // No files on an Apple TV: a logo picked by its web address instead (the Android box's "on this device").
            r.append(.init(label: S.s("live_logo_web"), section: true) {})
            r.append(.init(label: S.s("live_logo_url")) {
                close()
                Task {
                    let cur = app.edits.edits(ch.provider).logos[ch.ch.remoteId] ?? "https://"
                    if let u = await Remote.shared.editText(cur, title: S.s("live_logo_url"), keyboard: .URL), URL(string: u)?.host != nil { vm.setLogo(ch, u) }
                }
            })
            r.append(.init(label: S.s("live_logo_automatic")) { vm.setLogo(ch, nil); close() })
            return r
        }
        var spec = MenuSpec(title: S.s("live_logo_title", ch.name), items: items(nil), focus: 1)
        let id = spec.id
        menus.push(spec)
        let own = app.edits.edits(ch.provider).names[ch.ch.remoteId]
        Task {
            let found = await app.guide.logos?.candidates(for: ch.ch, customName: own, country: nil) ?? []
            spec.items = items(Array(found.prefix(8)))
            spec.focus = 1
            menus.replace(id, with: spec)
        }
    }

    // MARK: rail

    func rail(_ e: RailEntry, onMove: @escaping (RailMove) -> Void, onHide: @escaping () -> Void) {
        let keys = (vm.rail ?? []).map(\.entry).filter {
            switch (e, $0) { case (.provider, .provider), (.group, .group): return true; default: return false }
        }.map(\.key)
        let at = keys.firstIndex(of: e.key) ?? 0
        switch e {
        case .provider(let c):
            var items: [MenuSpec.Item] = [
                .init(label: S.s("live_menu_move")) { close(); onMove(RailMove(key: e.key, start: at, at: at)) },
                .init(label: S.s("live_menu_hide")) { vm.hideCategory(c); close(); onHide() },
                .init(label: S.s("live_menu_sort_by"), more: true) { sort(e) },
                .init(label: S.s("live_menu_copy_to"), more: true) { copyTo(c) },
            ]
            if app.settings.parentalOn {
                let on = vm.categoryLocked(c)
                items.append(.init(label: S.s(on ? "live_menu_parental_off" : "live_menu_parental_on")) { vm.setCategoryLock(c, !on); close() })
            }
            menus.show(MenuSpec(title: S.s("live_menu_category_title", c.name.isEmpty ? S.s("live_uncategorised") : c.name, at + 1, keys.count), items: items))
        case .group(let g):
            menus.show(MenuSpec(title: g.name, items: [
                .init(label: S.s("live_menu_move")) { close(); onMove(RailMove(key: e.key, start: at, at: at)) },
                .init(label: S.s("live_menu_sort_by"), more: true) { sort(e) },
            ]))
        case .favourites:
            menus.show(MenuSpec(title: e.title, items: [.init(label: S.s("live_menu_sort_by"), more: true) { sort(e) }]))
        case .recent, .catchUp: break
        }
    }

    /// #104 Copy channels to: every channel of `c`, in its order, into one of your categories or a new one.
    private func copyTo(_ c: IMDKit.Category) {
        let name = c.name.isEmpty ? S.s("live_uncategorised") : c.name
        let items = vm.groups.map { g in MenuSpec.Item(label: g.name) { vm.copyCategory(c, to: g.id); close() } }
            + [.init(label: S.s("live_menu_new_category_item")) {
                close()
                Task {
                    if let n = await Remote.shared.editText(c.name, title: S.s("live_menu_new_category") + " — " + S.s("live_menu_category_name")),
                       !n.trimmingCharacters(in: .whitespaces).isEmpty { vm.copyCategory(c, to: nil, newName: n.trimmingCharacters(in: .whitespaces)) }
                }
            }]
        menus.push(MenuSpec(title: S.s("live_menu_copy_to_title", name), items: items))
    }

    /// Sort by (issue #9): Playlist, A–Z and Manual switches (exactly one on) and Sort A–Z once. Leaving Manual replaces
    /// the order made by hand, so that asks first. Shared by the guide and Settings.
    func sort(_ e: RailEntry, push: Bool = true, done: @escaping () -> Void = {}) {
        let cur = vm.sortOf(e)
        func replacing(_ action: @escaping () -> Void) {
            if cur != .MANUAL { action(); return }
            menus.push(MenuSpec(title: S.s("live_sort_confirm_title") + "\n" + S.s("live_sort_confirm_body"), items: [
                .init(label: S.s("set_b_confirm")) { action() },
                .init(label: S.s("vod_cancel")) { menus.pop() },
            ]))
        }
        let labels: [SortBy: String] = [.PLAYLIST: "live_menu_sort_playlist", .AZ: "live_menu_sort_az_switch", .MANUAL: "live_menu_sort_manual"]
        let items = SortBy.allCases.map { by in
            MenuSpec.Item(label: S.s(labels[by]!), toggle: cur == by) {
                if cur == by { return }
                if by == .MANUAL { vm.setSort(e, by); close(); done() } else { replacing { vm.setSort(e, by); close(); done() } }
            }
        } + [.init(label: S.s("live_menu_sort_once")) { replacing { vm.sortOnce(e); close(); done() } }]
        let spec = MenuSpec(title: S.s("live_menu_sort_by"), items: items, focus: SortBy.allCases.firstIndex(of: cur) ?? 0)
        if push { menus.push(spec) } else { menus.show(spec) }
    }
}
