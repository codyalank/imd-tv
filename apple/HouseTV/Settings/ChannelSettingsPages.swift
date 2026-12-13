import SwiftUI
import IMDKit

// Settings › Channels & categories (ui/settings/ChannelSettings.kt): Channels › (Manage channels, Merge channels and
// its options, Channel logos, Channel name clean-up, …) and Categories › (Your categories, Manage provider
// categories, Category name clean-up, …). Every edit goes to the playlist in use (EditsStore) and shows at once in
// the guide, zapping, search and Sports.

extension SettingsBuilder {
    private var pid: String? { app.current?.id }
    private var edits: PlaylistEdits { pid.map { app.edits.edits($0) } ?? PlaylistEdits() }
    private func edit(_ f: (inout PlaylistEdits) -> Void) { if let pid { app.edits.update(pid, f); live.reload() } }
    private var menus: GuideMenus { GuideMenus(vm: live, app: app, state: state) }

    func channelTitle(_ s: SettingsPage.Sub) -> String {
        switch s {
        case .channelLogos: return S.s("set_a_page_channel_logos")
        case .openLogos: return S.s("set_a_logo_open_source") // 1.1.0 port (setup)
        case .channelCleanup: return S.s("set_a_page_channel_cleanup")
        case .manageChannels, .manageCategory: return S.s("set_a_page_manage_channels")
        case .mergeOptions: return S.s("set_a_page_merge_options")
        case .mergePlaylists: return S.s("set_a_page_merge_playlists")
        case .categories: return S.s("set_a_page_categories")
        case .languages: return S.s("set_a_page_languages")
        case .yourCategories: return S.s("set_a_page_your_categories")
        case .categoryCleanup: return S.s("set_a_page_category_cleanup")
        case .providerCategories: return S.s("set_a_page_provider_categories")
        case .categoryList(let k): return S.s(k == .live ? "set_a_page_live_categories" : k == .movie ? "set_a_page_movie_categories" : "set_a_page_series_categories")
        case .channelOrder(let id): return id.flatMap { g in edits.groups.first { $0.id == g }?.name } ?? S.s("set_a_favourites")
        default: return ""
        }
    }

    func channelRows(_ s: SettingsPage.Sub) -> [SRow] {
        guard app.current != nil else { return [.note("ch.none", S.s("set_a_no_categories"))] }
        switch s {
        case .channelLogos: return channelLogosPage()
        case .openLogos: return openLogosPage() // 1.1.0 port (setup)
        case .channelCleanup: return cleanupPage(category: false)
        case .categoryCleanup: return cleanupPage(category: true)
        case .manageChannels: return manageChannelsPage()
        case .manageCategory(let c): return manageCategoryPage(c)
        case .mergeOptions: return mergeOptionsPage()
        case .mergePlaylists: return mergePlaylistsPage()
        case .categories: return categoriesPage()
        case .languages: return languagesPage()
        case .yourCategories: return yourCategoriesPage()
        case .providerCategories:
            return [
                Rows.page("pc.live", S.s("set_a_page_live_categories"), S.s("set_a_page_live_categories_expl")) { m.push(.sub(.categoryList(.live))) },
                Rows.page("pc.movie", S.s("set_a_page_movie_categories"), S.s("set_a_page_movie_categories_expl")) { m.push(.sub(.categoryList(.movie))) },
                Rows.page("pc.series", S.s("set_a_page_series_categories"), S.s("set_a_page_series_categories_expl")) { m.push(.sub(.categoryList(.series))) },
            ]
        case .categoryList(let k): return categoryListPage(k)
        case .channelOrder(let id): return channelOrderPage(id)
        default: return []
        }
    }

    // MARK: Channels ›

    private func logoShort(_ k: LogoKind) -> String { S.s("set_a_logo_short_" + k.rawValue.lowercased()) }

    func channelsPage() -> [SRow] {
        var r = [Rows.page("ch.manage", S.s("set_a_page_manage_channels"), S.s("set_a_page_manage_channels_expl")) { m.push(.sub(.manageChannels)) }]
        r.append(Rows.toggle("ch.merge", S.s("set_a_merge_dupes"), S.s("set_a_merge_dupes_expl"), s.mergeChannels) { on in set { $0.mergeChannels = on }; live.reload() })
        if s.mergeChannels {
            r.append(Rows.page("ch.mergeopts", S.s("set_a_page_merge_options"), S.s("set_a_page_merge_options_expl")) { m.push(.sub(.mergeOptions)) })
        }
        r.append(Rows.page("ch.logos", S.s("set_a_page_channel_logos"), S.s("set_a_page_channel_logos_expl"), value: s.logoOrder.map(logoShort).joined(separator: " → ")) {
            m.push(.sub(.channelLogos))
        })
        let strip = edits.nameStrip
        r.append(Rows.page("ch.cleanup", S.s("set_a_page_channel_cleanup"), S.s("set_a_page_channel_cleanup_expl"), value: strip.isEmpty ? S.s("set_a_none") : strip) {
            m.push(.sub(.channelCleanup))
        })
        r.append(Rows.toggle("ch.symbols", S.s("set_a_remove_symbols"), S.s("set_a_remove_symbols_expl"), s.removeNameSymbols) { on in set { $0.removeNameSymbols = on }; live.reload() })
        r.append(Rows.toggle("ch.header", S.s("set_a_hide_header"), S.s("set_a_hide_header_expl"), s.hideHeaderChannels) { on in set { $0.hideHeaderChannels = on }; live.reload() })
        r.append(Rows.toggle("ch.numbers", S.s("set_a_channel_numbers"), S.s("set_a_channel_numbers_expl"), s.showChannelNumbers) { on in set { $0.showChannelNumbers = on } })
        r.append(Rows.choice("ch.display", S.s("set_a_guide_logos"), S.s("set_a_guide_logos_expl"), GuideChannelDisplay.allCases, s.guideDisplay,
                             label: { S.s("set_a_guide_display_" + $0.rawValue.lowercased()) }, default: AppSettings().guideDisplay) { v in set { $0.guideDisplay = v } })
        return r
    }

    /// Logo priorities (Priority.kt), as the guide source priorities on the TV guide page.
    private func channelLogosPage() -> [SRow] {
        let names = ["set_a_priority_first", "set_a_priority_second", "set_a_priority_third", "set_a_priority_fourth"]
        let order = s.logoOrder, all = LogoKind.allCases, defaults = AppSettings().logoOrder
        var r: [SRow] = []
        for level in 0..<min(4, order.count + 1, all.count) {
            let current: LogoKind? = level < order.count ? order[level] : nil
            r.append(Rows.choice("lg.prio.\(level)", S.s(names[level]), level == 0 ? S.s("set_a_priority_where_logos") : S.s("set_a_priority_used_when"),
                                 priorityChoices(order, level, all), current,
                                 label: { $0.map { S.s("set_a_logo_" + $0.rawValue.lowercased()) } ?? S.s("set_a_none") },
                                 default: level < defaults.count ? defaults[level] : nil) { k in
                set { $0.logoOrder = withPriority($0.logoOrder, level, k) }
                // Open-source logos are matched when the guide next updates.
                if k == .OPEN_SOURCE, let p = app.current { Task { await app.rematchGuide(p); live.reload() } } else { live.reload() }
            })
        }
        r.append(openLogosRow()) // 1.1.0 port (setup): on or off, and which countries
        if order.contains(.PACK) {
            r.append(.heading("lg.pack", S.s("set_a_my_logo_pack")))
            r.append(.note("lg.packnote", S.s("set_tv_logo_pack_note")))
        }
        return r
    }

    /// One saved list: plain entries remove, "find=replace" entries rename (parseStripList); a preview of what changes.
    private func cleanupPage(category: Bool) -> [SRow] {
        let strip = category ? edits.categoryStrip : edits.nameStrip
        let list = parseStripList(strip)
        let renames = list.filter { $0.contains("=") }, removes = list.filter { !$0.contains("=") }
        func join(_ a: [String], _ b: String) -> String { (a + parseStripList(b)).joined(separator: ", ") }
        func save(_ v: String) { edit { if category { $0.categoryStrip = v } else { $0.nameStrip = v } } }
        let removeText = removes.joined(separator: ", "), renameText = renames.joined(separator: ", ")
        var r = [
            Rows.edit("cl.remove", S.s("set_a_strip_remove"), S.s("set_a_strip_remove_expl"), value: removeText.isEmpty ? S.s("set_a_none") : removeText, initial: removeText) { save(join(renames, $0)) },
            Rows.edit("cl.rename", S.s("set_a_strip_rename"), S.s("set_a_strip_rename_expl"), value: renameText.isEmpty ? S.s("set_a_none") : renameText, initial: renameText) { save(join(removes, $0)) },
            SRow.heading("cl.preview", S.s("set_a_preview")),
        ]
        var changes: [(String, String)] = []
        if !list.isEmpty, let p = pid, let store = app.store {
            if category {
                let names = ((try? store.liveCategories(provider: p)) ?? []).map(\.name)
                    + [Kind.movie, .series].flatMap { k in ((try? store.vodCategories(provider: p, kind: k)) ?? []).map(\.name) }
                var seen = Set<String>()
                for n in names where seen.insert(n).inserted {
                    let a = categoryName(n, strip: list)
                    if a != n { changes.append((n, a)) }
                    if changes.count == 8 { break }
                }
            } else {
                let e = edits
                for c in (live.catalogue(p)?.listed ?? []) where e.names[c.remoteId] == nil {
                    let a = displayName(c.name, customName: nil, strip: list)
                    if a != c.name { changes.append((c.name, a)) }
                    if changes.count == 8 { break }
                }
            }
        }
        if changes.isEmpty { r.append(.note("cl.none", S.s(category ? "set_a_no_category_names_change" : "set_a_no_channel_names_change"))) }
        for (i, c) in changes.enumerated() { r.append(.note("cl.p\(i)", "\(c.0)  →  \(c.1)")) }
        return r
    }

    private func mergeOptionsPage() -> [SRow] {
        [
            Rows.choice("mo.across", S.s("set_a_merge_scope"), S.s("set_a_merge_scope_expl"), [false, true], s.mergeAcross,
                        label: { S.s($0 ? "set_a_merge_scope_across" : "set_a_merge_scope_same") }, default: false) { v in set { $0.mergeAcross = v }; live.reload() },
            Rows.choice("mo.by", S.s("set_a_merge_by"), S.s("set_a_merge_by_expl"), MergeBy.allCases, s.mergeBy,
                        label: { S.s("set_a_merge_by_" + $0.rawValue.lowercased()) }, default: AppSettings().mergeBy) { v in set { $0.mergeBy = v }; live.reload() },
            Rows.page("mo.playlists", S.s("set_a_page_merge_playlists"), S.s("set_a_page_merge_playlists_expl")) { m.push(.sub(.mergePlaylists)) },
        ]
    }

    private func mergePlaylistsPage() -> [SRow] {
        app.providers.filter { !$0.type.mediaServer }.map { p in
            Rows.toggle("mp.\(p.id)", p.name, S.s("set_a_merge_playlist_expl"), app.edits.edits(p.id).mergeOn) { on in
                app.edits.update(p.id) { $0.mergeOn = on }; live.reload()
            }
        }
    }

    // MARK: Manage channels

    private func catLabel(_ name: String) -> String { name.isEmpty ? S.s("set_a_uncategorised") : name }

    /// Live categories (hidden ones too); OK opens one's channels.
    private func manageChannelsPage() -> [SRow] {
        guard let p = pid, let v = live.catalogue(p) else { return [] }
        if v.categories.isEmpty { return [.note("mc.none", S.s("set_a_no_categories"))] }
        let strip = parseStripList(edits.categoryStrip)
        return v.categories.map { c in
            Rows.page("mc.\(c.remoteId)", catLabel(categoryName(c.name, strip: strip)), S.s("set_a_n_shown", v.shown(in: c.remoteId).count)) {
                m.push(.sub(.manageCategory(c.remoteId)))
            }
        }
    }

    /// One category's channels as the guide lists them (Sort by): OK shows / hides, hold OK moves, a quick second OK on a
    /// merged channel views its channels; Select channels ticks many to hide or show at once.
    private func manageCategoryPage(_ cat: String) -> [SRow] {
        guard let p = pid, let v = live.catalogue(p), let c = v.categories.first(where: { $0.remoteId == cat }) else { return [] }
        let page = SettingsPage.sub(.manageCategory(cat))
        let e = edits
        let entry = RailEntry.provider(c)
        let by = live.sortOf(entry)
        // Hidden ones too, so they can be shown again; merged-in ones show under their channel's View merged channels.
        let all = (v.channelsByCategory[cat] ?? []).filter { v.mergedInto[$0.remoteId] == nil }
        let named = Dictionary(all.map { ($0.remoteId, live.liveChannel(p, $0)) }, uniquingKeysWith: { a, _ in a })
        let list = (by == .MANUAL ? all : PlaylistEdits.sorted(all, by: by, playlistIndex: v.playlistIndex, name: { named[$0.remoteId]?.name ?? $0.name }))
            .compactMap { named[$0.remoteId] }
        let selecting = m.selecting == cat
        let n = m.ticked.count
        var r: [SRow] = [.note("mcc.title", catLabel(categoryName(c.name, strip: parseStripList(e.categoryStrip))))]
        r.append(Rows.action("mcc.sort", S.s("live_menu_sort_by"), S.s("set_a_sort_by_expl"), value: sortLabel(by) + "  ›") { menus.sort(entry, push: false) })
        r.append(Rows.action("mcc.select", S.s(selecting ? "set_a_hide_or_show" : "set_a_select_channels"),
                             !selecting ? S.s("set_a_select_channels_expl") : n == 0 ? S.s("set_a_tick_channels_hint") : S.p("set_a_hide_or_show_ticked", n)) {
            if !selecting { m.selecting = cat; m.ticked = []; return }
            if n == 0 {
                Menus.shared.show(MenuSpec(title: S.s("set_a_no_channels_selected"), items: [.init(label: S.s("set_a_ok")) { Menus.shared.close() }]))
                return
            }
            @MainActor func apply(_ hide: Bool) {
                let ids = list.filter { m.ticked.contains($0.id) && e.hidden.contains($0.ch.remoteId) != hide }.map(\.ch.remoteId)
                if !ids.isEmpty { live.setHidden(ids, hide) }
                m.say(hide ? S.p("set_a_channels_hidden", ids.count) : S.p("set_a_channels_shown", ids.count))
                m.selecting = nil; m.ticked = []; Menus.shared.close()
            }
            Menus.shared.show(MenuSpec(title: S.p("set_a_channels_ticked", n), items: [
                .init(label: S.s("set_a_hide_channels")) { apply(true) }, .init(label: S.s("set_a_show_channels")) { apply(false) },
            ]))
        })
        if selecting {
            r.append(Rows.action("mcc.all", S.s("set_a_select_all"), S.s("set_a_select_all_expl")) { m.ticked = Set(list.map(\.id)) })
            r.append(Rows.action("mcc.none", S.s("set_a_unselect_all"), S.s("set_a_unselect_all_expl")) { m.ticked = [] })
        }
        let moving = m.move?.id
        for ch in list {
            let id = "mcc.ch.\(ch.ch.remoteId)"
            let hidden = e.hidden.contains(ch.ch.remoteId)
            let merged = v.members[ch.ch.remoteId]?.count ?? 0
            let isMoving = moving == id
            let hint = isMoving ? S.s("set_a_move_hint") : selecting ? S.s(hidden ? "set_a_hidden" : "set_a_shown")
                : merged > 0 ? S.s("set_a_merged_row_hint", S.p("set_a_n_merged", merged)) : S.s("set_a_channel_row_hint")
            var row = SRow(id: id, title: ch.name, expl: hint, toggle: selecting ? nil : !hidden, ok: {
                if selecting { if m.ticked.contains(ch.id) { m.ticked.remove(ch.id) } else { m.ticked.insert(ch.id) }; return }
                guard merged > 0 else { live.setHidden([ch.ch.remoteId], !hidden); return }
                // A second OK within 400 ms views the channels merged into it instead.
                if let t = m.tap, t.id == ch.id { t.task.cancel(); m.tap = nil; menus.merged(ch, live.mergedMembers(ch)); return }
                m.tap?.task.cancel()
                m.tap = (ch.id, Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    if Task.isCancelled { return }
                    m.tap = nil; live.setHidden([ch.ch.remoteId], !hidden)
                })
            })
            row.tick = selecting ? m.ticked.contains(ch.id) : nil
            row.moving = isMoving
            if !selecting {
                row.longOk = {
                    let start = list.map(\.ch.remoteId)
                    let begin = {
                        var order = start
                        m.focus[page.key] = id
                        m.move = SettingsMove(id: id, step: { d in
                            guard let i = order.firstIndex(of: ch.ch.remoteId), order.indices.contains(i + d) else { return }
                            order.swapAt(i, i + d)
                            live.saveOrder(entry, order)
                        }, drop: {}, cancel: { live.saveOrder(entry, start) })
                    }
                    // Moving sets the list to Manual (keeping the order shown): asked first when it isn't.
                    if by == .MANUAL { begin() } else { toManual { live.setSort(entry, .MANUAL); begin() } }
                }
            }
            r.append(row)
        }
        return r
    }

    private func toManual(_ then: @escaping () -> Void) {
        Menus.shared.show(MenuSpec(title: S.s("live_manual_confirm_title") + "\n" + S.s("live_manual_confirm_body"), items: [
            .init(label: S.s("set_b_confirm")) { Menus.shared.close(); then() },
            .init(label: S.s("vod_cancel")) { Menus.shared.close() },
        ]))
    }

    private func sortLabel(_ by: SortBy) -> String {
        S.s(by == .PLAYLIST ? "live_menu_sort_playlist" : by == .AZ ? "live_menu_sort_az_switch" : "live_menu_sort_manual")
    }

    // MARK: Categories ›

    private func categoriesPage() -> [SRow] {
        let confirmClear = m.confirm.contains("ca.recent.clear")
        return [
            Rows.page("ca.langs", S.s("set_a_page_languages"), S.s("set_a_page_languages_expl")) { m.push(.sub(.languages)) },
            Rows.page("ca.yours", S.s("set_a_page_your_categories"), S.s("set_a_page_your_categories_expl"), value: "\(edits.groups.count)") { m.push(.sub(.yourCategories)) },
            Rows.page("ca.provider", S.s("set_a_page_provider_categories"), S.s("set_a_page_provider_categories_expl")) { m.push(.sub(.providerCategories)) },
            Rows.page("ca.cleanup", S.s("set_a_page_category_cleanup"), S.s("set_a_page_category_cleanup_expl")) { m.push(.sub(.categoryCleanup)) },
            Rows.toggle("ca.recent", S.s("set_a_recently_watched"), S.s("set_a_recently_watched_expl"), s.showRecent) { on in set { $0.showRecent = on }; live.reload() },
            Rows.action("ca.recent.clear", "Clear recently watched",
                        confirmClear ? "Press OK again to clear every recently-watched channel." : "Empty the Recently watched rail.",
                        value: confirmClear ? "Confirm" : nil) {
                if confirmClear { m.confirm.remove("ca.recent.clear"); live.clearRecents(); m.say("Recently watched cleared") }
                else { m.confirm.insert("ca.recent.clear") }
            },
            Rows.toggle("ca.jump", S.s("set_a_rail_hold_jump"), S.s("set_a_rail_hold_jump_expl"), s.railHoldJump) { on in set { $0.railHoldJump = on } },
        ]
    }

    /// Every kind's categories (Languages & countries works on all of them).
    private func allCategories() -> [(Kind, IMDKit.Category)] {
        [Kind.live, .movie, .series].flatMap { k in kindCategories(k).map { (k, $0.0) } }
    }

    /// The TV's language as an English name ("English"), the form languageOf returns.
    private var tvLanguage: String {
        Locale(identifier: "en").localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "en") ?? "English"
    }

    private func setCountriesShown(_ countries: [String?], _ shown: Bool) {
        let set = Set(countries.map { $0 ?? "\u{0}" })
        let cats = allCategories()
        edit { e in for (k, c) in cats where set.contains(detectCountry(c.name) ?? "\u{0}") { e.setCategoriesHidden(k, [c.remoteId], !shown) } }
    }

    /// Match TV language, then each language (OK shows or hides all its countries) and, when it has several, each country.
    private func languagesPage() -> [SRow] {
        let tv = tvLanguage
        let e = edits
        let cats = allCategories()
        var r = [Rows.toggle("lang.match", S.s("set_a_match_tv_language"), S.s("set_a_match_tv_language_expl", tv), s.matchTvLanguage) { on in
            set { $0.matchTvLanguage = on }
            // On: only that language (and categories with none detected) stays; off shows them all.
            edit { e in for (k, c) in cats { e.setCategoriesHidden(k, [c.remoteId], on && !matchesLanguage(detectCountry(c.name), tv)) } }
        }]
        let rows = languageRows(cats.map { (name: $0.1.name, hidden: e.isCategoryHidden($0.0, $0.1.remoteId)) })
        if rows.isEmpty { r.append(.note("lang.none", S.s("set_a_no_categories"))) }
        for l in rows {
            let shown = l.countries.filter(\.shown).count
            let value = shown == l.countries.count ? S.s("set_a_shown") : shown == 0 ? S.s("set_a_hidden") : S.s("set_a_partly")
            let expl = l.countries.count == 1 ? l.countries[0].label : S.p("set_a_n_countries", l.countries.count)
            r.append(Rows.action("lang.\(l.language)", l.language, expl, value: value) { setCountriesShown(l.countries.map(\.country), shown != l.countries.count) })
            if l.countries.count > 1 {
                for c in l.countries {
                    r.append(Rows.toggle("lang.\(l.language).\(c.country ?? "-")", "      " + c.label, S.s("set_a_every_category_as", c.label), c.shown) { on in
                        setCountriesShown([c.country], on)
                    })
                }
            }
        }
        return r
    }

    /// A kind's provider categories, all of them in the user's order, with how many titles each holds.
    private func kindCategories(_ k: Kind) -> [(IMDKit.Category, Int)] {
        guard let p = pid, let store = app.store else { return [] }
        if k == .live {
            guard let v = live.catalogue(p) else { return [] }
            return v.categories.map { ($0, (v.channelsByCategory[$0.remoteId] ?? []).count) }
        }
        let cats = ((try? store.vodCategories(provider: p, kind: k)) ?? [])
        let list = cats.map { IMDKit.Category(remoteId: $0.remoteId, name: $0.name, kind: k) }
        let counts = Dictionary(cats.map { ($0.remoteId, $0.count) }, uniquingKeysWith: { a, _ in a })
        return edits.ordered(list, kind: k).map { ($0, counts[$0.remoteId] ?? 0) }
    }

    /// Show all / Hide all, then each category: OK shows / hides it, hold OK picks it up to move.
    private func categoryListPage(_ k: Kind) -> [SRow] {
        let rows = kindCategories(k)
        let page = SettingsPage.sub(.categoryList(k))
        let suffix = k == .live ? "live" : k == .movie ? "movies" : "series"
        let hint = k == .live ? "set_a_cat_hint_channels" : k == .movie ? "set_a_cat_hint_movies" : "set_a_cat_hint_series"
        let e = edits
        var r = [
            Rows.action("cl.showall", S.s("set_a_show_all"), S.s("set_a_show_all_" + suffix)) { edit { $0.setCategoriesHidden(k, rows.map(\.0.remoteId), false) } },
            Rows.action("cl.hideall", S.s("set_a_hide_all"), S.s("set_a_hide_all_" + suffix)) { edit { $0.setCategoriesHidden(k, rows.map(\.0.remoteId), true) } },
        ]
        if rows.isEmpty { r.append(.note("cl.empty", S.s("set_a_no_categories"))) }
        let strip = parseStripList(e.categoryStrip)
        for (c, n) in rows {
            let id = "cl.c.\(c.remoteId)"
            let hidden = e.isCategoryHidden(k, c.remoteId)
            let isMoving = m.move?.id == id
            var row = SRow(id: id, title: catLabel(categoryName(c.name, strip: strip)), expl: isMoving ? S.s("set_a_move_hint") : S.p(hint, n), toggle: !hidden, ok: {
                edit { $0.setCategoriesHidden(k, [c.remoteId], !hidden) }
            })
            row.moving = isMoving
            row.longOk = {
                let all = rows.map(\.0)
                let start = rows.map(\.0.remoteId)
                m.focus[page.key] = id
                m.move = SettingsMove(id: id, step: { d in edit { $0.moveCategory(k, c.remoteId, d, all: all) } }, drop: {},
                                      cancel: { edit { $0.setCategoryOrder(k, start) } })
            }
            r.append(row)
        }
        return r
    }

    // MARK: Your categories

    private func placementLabel(_ p: GroupPlacement) -> String {
        S.s(p == .TOP ? "set_a_place_top" : p == .NORMAL ? "set_a_place_above" : "set_a_place_below")
    }

    /// Add category, then each of your categories: OK opens Options (rename, delete, priority, channel order), hold OK moves it.
    private func yourCategoriesPage() -> [SRow] {
        let page = SettingsPage.sub(.yourCategories)
        var r = [
            Rows.edit("yc.add", S.s("set_a_add_category"), S.s("set_a_add_category_expl"), value: nil, initial: "") { n in
                if !n.isEmpty { edit { _ = $0.createGroup(n) } }
            },
            SRow.note("yc.hint", S.s("set_a_add_channels_hint")),
            Rows.page("yc.fav", S.s("set_a_favourites_star"), S.s("set_a_favourites_expl")) { m.push(.sub(.channelOrder(nil))) },
        ]
        let groups = edits.orderedGroups
        for g in groups {
            let id = "yc.g.\(g.id)"
            let isMoving = m.move?.id == id
            var row = SRow(id: id, title: g.name, expl: isMoving ? S.s("set_a_move_hint") : S.s("set_a_group_row_hint", placementLabel(g.placement)), ok: { groupOptions(g) })
            row.moving = isMoving
            row.longOk = {
                let start = groups.map(\.id)
                m.focus[page.key] = id
                m.move = SettingsMove(id: id, step: { d in
                    let now = edits.orderedGroups
                    guard let i = now.firstIndex(where: { $0.id == g.id }), let o = moveWithin(now, i, d, placement: { $0.placement }) else { return }
                    edit { $0.setGroupOrder(o.map(\.id)) }
                }, drop: {}, cancel: { edit { $0.setGroupOrder(start) } })
            }
            r.append(row)
        }
        return r
    }

    private func groupOptions(_ g: ChannelGroup) {
        let page = SettingsPage.sub(.yourCategories)
        Menus.shared.show(MenuSpec(title: S.s("set_a_quoted", g.name), items: [
            .init(label: S.s("set_a_rename_ellipsis")) {
                Menus.shared.close()
                Task {
                    if let n = await Remote.shared.editText(g.name, title: S.s("set_a_rename_title", g.name) + " — " + S.s("set_a_name_hint")),
                       !n.trimmingCharacters(in: .whitespaces).isEmpty { edit { $0.editGroup(g.id) { $0.name = n.trimmingCharacters(in: .whitespaces) } } }
                }
            },
            .init(label: S.s("set_a_delete")) {
                Menus.shared.push(MenuSpec(title: S.s("set_a_delete_group_title", g.name), items: [
                    .init(label: S.s("set_a_delete")) { Menus.shared.close(); m.focus[page.key] = "yc.add"; edit { $0.deleteGroup(g.id) } },
                    .init(label: S.s("set_a_cancel")) { Menus.shared.pop() },
                ]))
            },
            .init(label: S.s("set_a_priority_arrow")) {
                Menus.shared.push(MenuSpec(title: S.s("set_a_priority"), items: GroupPlacement.allCases.map { p in
                    .init(label: (p == g.placement ? "✓ " : "    ") + placementLabel(p)) { Menus.shared.close(); edit { $0.editGroup(g.id) { $0.placement = p } } }
                }))
            },
            .init(label: S.s("set_a_channel_order_arrow")) { Menus.shared.close(); m.push(.sub(.channelOrder(g.id))) },
        ]))
    }

    /// The channels of Favourites (nil) or one of your categories: OK picks one up, Up/Down moves it, OK drops it.
    private func channelOrderPage(_ groupId: String?) -> [SRow] {
        let page = SettingsPage.sub(.channelOrder(groupId))
        let entry: RailEntry
        if let groupId { guard let g = edits.groups.first(where: { $0.id == groupId }) else { return [] }; entry = .group(g) } else { entry = .favourites }
        let by = live.sortOf(entry)
        let list = live.channels(of: entry)
        var r: [SRow] = [.note("co.hint", S.s("set_a_order_hint", channelTitle(.channelOrder(groupId))))]
        r.append(Rows.action("co.sort", S.s("live_menu_sort_by"), S.s("set_a_sort_by_expl"), value: sortLabel(by) + "  ›") { menus.sort(entry, push: false) })
        for ch in list {
            let id = "co.ch.\(ch.ch.remoteId)"
            let isMoving = m.move?.id == id
            var row = Rows.action(id, ch.name, isMoving ? S.s("set_a_move_hint") : "") {
                let start = list.map(\.ch.remoteId)
                let begin = {
                    var order = start
                    m.focus[page.key] = id
                    m.move = SettingsMove(id: id, step: { d in
                        guard let i = order.firstIndex(of: ch.ch.remoteId), order.indices.contains(i + d) else { return }
                        order.swapAt(i, i + d)
                        live.saveOrder(entry, order)
                    }, drop: {}, cancel: { live.saveOrder(entry, start) })
                }
                if by == .MANUAL { begin() } else { toManual { live.setSort(entry, .MANUAL); begin() } }
            }
            row.moving = isMoving
            r.append(row)
        }
        return r
    }
}
