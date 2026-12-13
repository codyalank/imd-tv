import SwiftUI
import IMDKit

// Every Settings page's rows, ported from ui/settings/*.kt. Pages tvOS can't have are left out: recordings, start on
// boot, self-update, Send logs, USB/SMB backup files, the app language (tvOS follows the system), the Xcube /
// Celestial Retro / Gamestation menu styles and SMB shares. Channels & categories: ChannelSettingsPages.swift.

@MainActor
struct SettingsBuilder {
    let app: AppModel
    let m: SettingsModel
    let state: AppState
    let live: LiveModel
    let guide: AppGuide
    let sync: AppSync

    var s: AppSettings { app.settings }
    func set(_ f: @escaping (inout AppSettings) -> Void) { app.updateSettings(f) }

    // MARK: titles

    func title(_ p: SettingsPage) -> String {
        switch p {
        case .group(let g): return g.label
        case .playlist(let id): return app.providers.first { $0.id == id }?.name ?? ""
        case .server(let t): return serverName(t)
        case .epgSources: return S.s("set_a_epg_sources")
        case .epgSourcesOf(let id):
            let ps = guideProviders
            return ps.count == 1 ? S.s("set_a_epg_sources") : S.s("set_a_epg_sources_of", ps.first { $0.id == id }?.name ?? "")
        case .sync: return S.s("set_b_sync_title")
        case .sub(let s):
            switch s {
            case .appearanceApp: return S.s("set_a_page_app"); case .appearanceLive: return S.s("set_b_live_tv")
            case .appearanceVod: return S.s("set_b_movies_series"); case .dateTime: return S.s("set_a_page_date_time")
            case .parental: return S.s("set_b_parental"); case .subtitles: return S.s("set_a_page_subtitles")
            case .channels: return S.s("set_a_page_channels")
            default: return channelTitle(s)
            }
        }
    }

    func rows(_ p: SettingsPage) -> [SRow] {
        switch p {
        case .group(let g):
            switch g {
            case .PLAYLISTS: return playlistGroup()
            case .MEDIA_SERVERS: return mediaServerGroup()
            case .CHANNELS: return [
                Rows.page("ch.channels", S.s("set_a_page_channels"), S.s("set_a_page_channels_expl")) { m.push(.sub(.channels)) },
                Rows.page("ch.categories", S.s("set_a_page_categories"), S.s("set_a_page_categories_expl")) { m.push(.sub(.categories)) },
            ]
            case .EPG: return epgGroup()
            case .VOD:
                // 1.1.0 port (vod): Show Movies & Series tabs (#95).
                return [Rows.toggle("vod.tabs", S.s("set_b_vod_tabs"), S.s("set_b_vod_tabs_expl"), s.vodTabs) { on in set { $0.vodTabs = on } },
                        Rows.choice("vod.sort", S.s("set_b_vod_sort"), S.s("set_b_vod_sort_expl"), VodSort.allCases, s.vodSort,
                                    label: vodSortLabel, default: AppSettings().vodSort) { v in set { $0.vodSort = v } }]
            case .PLAYBACK: return playbackGroup()
            case .APPEARANCE:
                return [
                    Rows.page("ap.app", S.s("set_a_page_app"), S.s("set_a_page_app_expl")) { m.push(.sub(.appearanceApp)) },
                    Rows.page("ap.live", S.s("set_b_live_tv"), S.s("set_a_page_live_tv_expl")) { m.push(.sub(.appearanceLive)) },
                    Rows.page("ap.vod", S.s("set_b_movies_series"), S.s("set_a_page_vod_expl")) { m.push(.sub(.appearanceVod)) },
                ]
            case .BEHAVIOUR: return behaviourGroup()
            case .HOUSE: return houseGroup()
            case .SPORTS: return sportsGroup()
            case .BACKUP:
                return [Rows.page("bk.sync", S.s("set_b_sync"), S.s("set_b_sync_expl"), value: roleLabel(sync.state.role)) { m.push(.sync) }]
            case .ABOUT: return aboutGroup()
            }
        case .playlist(let id): return playlistPage(id)
        case .server(let t): return serverPage(t)
        case .epgSources: return epgSourcesPage()
        case .epgSourcesOf(let id): return epgSourcesOf(id)
        case .sync: return syncPage()
        case .sub(let sub):
            switch sub {
            case .appearanceApp: return appearanceApp()
            case .appearanceLive: return appearanceLive()
            case .appearanceVod: return appearanceVod()
            case .dateTime: return dateTime()
            case .parental: return parental()
            case .subtitles: return subtitles()
            case .channels: return channelsPage()
            default: return channelRows(sub)
            }
        }
    }

    // MARK: Playlists

    private func lastSync(_ p: Provider) -> Date? {
        if let d = try? app.store?.lastSync(provider: p.id)?.at { return d }
        return (try? app.store?.lastVodSync(provider: p.id, kind: .movie)) ?? nil
    }

    private func playlistRow(_ p: Provider) -> SRow {
        let use = p.id == app.current?.id
        let expl = app.syncing.contains(p.id) ? S.s("set_b_updating")
            : S.s(use ? "set_a_playlist_row_in_use" : "set_a_playlist_row", p.type.label, updatedLabel(lastSync(p)))
        return Rows.page("pl.\(p.id)", p.name, expl) { m.push(.playlist(p.id)) }
    }

    private func updateEveryRow() -> SRow {
        Rows.choice("pl.every", S.s("set_a_update_playlists_every"), S.s("set_a_update_playlists_every_expl"), EPG_INTERVALS,
                    s.playlistUpdateHours, label: hoursLabel, default: AppSettings().playlistUpdateHours) { h in set { $0.playlistUpdateHours = h } }
    }

    private func playlistGroup() -> [SRow] {
        [Rows.action("pl.add", S.s("set_a_add_playlist"), S.s("set_a_add_playlist_expl")) { state.push(.setup(editId: nil)) }, updateEveryRow()]
            + app.providers.map(playlistRow)
    }

    private func playlistPage(_ id: String) -> [SRow] {
        guard let p = app.providers.first(where: { $0.id == id }) else { return [.note("pl.gone", S.s("set_a_deleting"))] }
        var r: [SRow] = []
        if !p.type.mediaServer {
            r.append(Rows.action("p.edit", S.s("set_a_edit"), S.s("set_a_edit_expl")) { state.push(.setup(editId: id)) })
        } else {
            // Media servers: edited here, not deleted and added again; their sign-ins stay as they are.
            r.append(Rows.edit("p.name", S.s("set_a_name_hint"), "", value: p.name, initial: p.name) { n in
                guard !n.isEmpty else { return }
                var q = p; q.name = n
                Task { await app.update(q, resync: false) }
            })
            // 1.1.0 port (vod): the add-ons-by-address playlist takes more add-ons (#42).
            if p.server == STREMIO_ADDONS_URL, let sec = app.secret(p) {
                r.append(Rows.edit("p.addon", S.s("set_b_stremio_addon_another"), "", value: nil, initial: "https://", keyboard: .URL) { u in
                    guard let url = stremioAddonManifest(u) else { return }
                    var s = sec; s.login = Login(username: "", password: stremioAddonsKey(sec.login?.password ?? "", adding: url))
                    Task { await app.update(p, s) }
                })
            }
            if p.type != .stremio {
                r.append(Rows.edit("p.url", S.s("set_b_jf_address_row"), "", value: p.server, initial: p.server, keyboard: .URL) { u in
                    guard !u.isEmpty else { return }
                    var q = p; q.server = u
                    Task { await app.update(q) }
                })
            }
        }
        let inUse = p.id == app.current?.id
        r.append(Rows.toggle("p.use", S.s("set_a_use_playlist"), S.s(inUse ? "set_a_use_playlist_on" : "set_a_use_playlist_listed"), inUse) { on in
            if on { app.select(p); live.reload() }
        })
        let busy = app.syncing.contains(p.id)
        r.append(Rows.action("p.update", S.s("set_a_update_playlist"), busy ? S.s("set_b_updating") : (app.lastError?.hasPrefix(p.name + ":") == true ? app.lastError! : updatedLabel(lastSync(p))),
                             busy: busy) {
            Task { await app.sync(p); live.reload() }
        })
        if p.type.mediaServer, !p.skipLibraries.isEmpty {
            r.append(.note("p.skip", "\(p.skipLibraries.count) \(p.skipLibraries.count == 1 ? "library" : "libraries") left out"))
        }
        let confirming = m.confirm.contains("p.delete")
        // Load Movies / Series from this playlist (Android PlaylistSettings, Kind switches). Off drops what was loaded.
        for (kind, key) in [(Kind.movie, "set_a_kind_movies"), (Kind.series, "set_a_kind_series")] {
            let on = p.loads(kind), label = S.s(key)
            r.append(Rows.toggle("p.load.\(kind.rawValue)", label,
                                 on ? S.s("set_a_load_from_playlist", label) : S.s("set_a_not_loaded_from_playlist"), on) { v in
                var q = p; q.setLoads(kind, v)
                Task {
                    await app.update(q, resync: false)
                    if v, let secret = app.secret(q), let source = try? makeSource(q, secret) { await app.syncVod(q, source: source) }
                    else if !v {
                        do { try app.store?.clearVod(provider: q.id, kind: kind) } catch { NSLog("HouseTV: clear %@: %@", kind.rawValue, "\(error)") }
                        VodModel.shared.catalogueChanged()
                    }
                }
            })
        }
        r.append(Rows.action("p.delete", S.s("set_a_delete_playlist"),
                             confirming ? S.s("set_a_delete_playlist_confirm", p.name) : S.s("set_a_delete_playlist_expl")) {
            if confirming {
                m.confirm.remove("p.delete")
                _ = m.pop()
                app.remove(p); live.reload()
                if app.providers.isEmpty {
                    // The last playlist is gone: the box is now follower-only (AppModel.isFollowerOnly treats an
                    // empty provider list as follower). If a room name is already saved, open House; otherwise go to
                    // the two-field follower-setup screen (no Add-playlist gate).
                    if HousePrefs().roomName != nil {
                        state.stack = [.live]; state.selectTab(.HOUSE)
                    } else {
                        state.stack = [.followerSetup]
                    }
                }
            } else { m.confirm.insert("p.delete") }
        })
        return r
    }

    // MARK: Media servers

    static let serverTypes: [Provider.SourceType] = [.plex, .jellyfin, .emby, .stremio]
    private func serverName(_ t: Provider.SourceType) -> String { t.label }
    private func addTitle(_ t: Provider.SourceType) -> String {
        switch t { case .plex: S.s("set_b_plex_add"); case .jellyfin: S.s("set_b_jf_add"); case .emby: S.s("set_b_emby_add"); default: S.s("set_b_stremio_add") }
    }
    private func addExpl(_ t: Provider.SourceType) -> String {
        switch t { case .plex: S.s("set_b_plex_add_expl"); case .jellyfin: S.s("set_b_jf_add_expl"); case .emby: S.s("set_b_emby_add_expl"); default: S.s("set_b_stremio_add_expl") }
    }

    private func mediaServerGroup() -> [SRow] {
        Self.serverTypes.map { t in
            let names = app.providers.filter { $0.type == t }.map(\.name).joined(separator: ", ")
            return Rows.page("ms.\(t.rawValue)", serverName(t), names.isEmpty ? addExpl(t) : names) { m.push(.server(t)) }
        } + [updateEveryRow()]
    }

    private func serverPage(_ t: Provider.SourceType) -> [SRow] {
        let f = m.flow(t, app)
        let step = f.step
        var r: [SRow] = []
        // One top row for every step, so the cursor always has somewhere to stay.
        let (title, expl): (String, String) = {
            switch step {
            case nil: return (addTitle(t), addExpl(t))
            case .code(let c, let e, _)?: return (S.s("set_b_plex_code", c), e)
            case .working(let w)?: return (w, "")
            case .servers?: return (S.s("set_b_plex_pick_server"), "")
            case .address? where t == .stremio: return (S.s("set_b_stremio_addon"), S.s("set_b_stremio_addon_expl")) // 1.1.0 port (vod), #42
            case .addons(let names, let err)?: return (S.s("set_b_stremio_addons"), err ?? names.joined(separator: ", ")) // 1.1.0 port (vod)
            case .address?: return (S.s(t == .emby ? "set_b_emby_address" : "set_b_jf_address"), S.s(t == .emby ? "set_b_emby_address_expl" : "set_b_jf_address_expl"))
            case .signIn(let n, _, _, let err)?:
                return (S.s("set_b_jf_sign_in_title", n), err ?? S.s(t == .stremio ? "set_b_stremio_sign_in_expl" : t == .emby ? "set_b_emby_sign_in_expl" : "set_b_jf_sign_in_expl"))
            case .libraries(let n, _, _, _, _)?: return (S.s("set_b_plex_pick_libraries", n), "")
            case .adding(let a)?: return (S.s("set_b_plex_adding"), a)
            case .done(let d)?: return (S.s("set_b_plex_added"), d)
            case .failed(let e)?: return (S.s("set_b_plex_failed_title"), e)
            }
        }()
        let busy: Bool = { switch step { case .working?, .adding?: return true; default: return false } }()
        r.append(Rows.action("sv.top", title, expl, busy: busy) {
            switch step {
            case nil: f.start()
            case .code?, .address?, .addons?, .signIn?, .done?, .failed?: f.cancel()
            default: break
            }
        })
        let top = { m.focus[SettingsPage.server(t).key] = "sv.top" }
        switch step {
        case .code(_, _, let qr)?:
            if let qr { r.append(.qr("sv.qr", qrImage(qr), qr)) }
            if f.usesPassword {
                r.append(Rows.action("sv.pw", S.s(t == .stremio ? "set_b_stremio_use_password" : "set_b_jf_use_password")) { top(); f.usePassword() })
            }
        case .servers(let list)?:
            for srv in list { r.append(Rows.action("sv.srv.\(srv.clientId)", srv.name) { top(); f.pick(srv) }) }
        // 1.1.0 port (vod): Stremio add-ons by address (#42).
        case .address? where t == .stremio:
            r.append(Rows.edit("sv.addr", S.s("set_b_stremio_addon"), "", value: nil, initial: "https://", keyboard: .URL) { typed in top(); f.addAddon(typed) })
        case .addons(let names, _)?:
            r.append(Rows.edit("sv.addon", S.s("set_b_stremio_addon_another"), "", value: nil, initial: "https://", keyboard: .URL) { typed in top(); f.addAddon(typed) })
            if !names.isEmpty { r.append(Rows.action("sv.addons.done", S.s("set_b_stremio_addons_done")) { top(); f.addonsDone() }) }
        case .address?:
            r.append(Rows.edit("sv.addr", S.s("set_b_jf_address_row"), "", value: nil, initial: "http://", keyboard: .URL) { typed in top(); f.connect(typed) })
        case .signIn(_, let user, let pw, _)?:
            r.append(Rows.edit("sv.user", S.s(t == .stremio ? "set_b_email" : "set_b_username"), "", value: user.isEmpty ? nil : user, initial: user,
                               keyboard: t == .stremio ? .emailAddress : .default) { f.setUser($0) })
            r.append(Rows.edit("sv.pass", S.s("set_b_password"), "", value: pw.isEmpty ? nil : "••••", initial: "", secure: true) { f.setPassword($0) })
            r.append(Rows.action("sv.signin", S.s("set_b_jf_sign_in")) { top(); f.signIn() })
        case .libraries(_, let libs, let skip, _, _)?:
            for l in libs {
                r.append(Rows.toggle("sv.lib.\(l.key)", l.title, S.s(l.kind == .movie ? "set_a_kind_movies" : "set_a_kind_series"), !skip.contains(l.key)) { _ in f.toggle(l.key) })
            }
            r.append(Rows.action("sv.add", S.s("set_b_plex_add_server"), S.s("set_b_plex_add_server_expl")) { top(); f.add() })
        default: break
        }
        switch step {
        case nil, .adding?, .done?, .failed?: break
        default: r.append(Rows.action("sv.cancel", S.s("live_cancel")) { top(); f.cancel() })
        }
        // 1.1.0 port (vod): one add-ons-by-address playlist (#42); more add-ons join it from its playlist page.
        if t == .stremio, step == nil, !app.providers.contains(where: { $0.server == STREMIO_ADDONS_URL }) {
            r.append(Rows.action("sv.addons", S.s("set_b_stremio_addon_add"), S.s("set_b_stremio_addon_add_expl")) { top(); f.startAddons() })
        }
        if t == .stremio, step == nil { r.append(.note("sv.limit", S.s("set_b_stremio_limit"))) }
        let idle: Bool = { switch step { case nil, .done?, .failed?: return true; default: return false } }()
        if idle { r += app.providers.filter { $0.type == t }.map(playlistRow) }
        return r
    }

    // MARK: TV guide

    /// Plex, Jellyfin, Stremio…: no live TV, so no guide.
    private var guideProviders: [Provider] { app.providers.filter { !$0.type.mediaServer } }

    private func sources(_ id: String) -> [EpgSource] { (try? guide.store?.sources(provider: id)) ?? [] }

    private func guideStatus(_ ss: [EpgSource]) -> String? {
        let all = ss.compactMap(\.lastStatus)
        return all.first { !$0.hasPrefix("OK") } ?? all.first
    }

    /// 1.1.0 port (guide): why an update isn't running (#113), as the guide's status line says it.
    private func guideWaitText(_ w: Int64) -> String {
        (w == AppGuide.waitingForNetwork ? S.s("live_guide_waiting") : S.s("live_guide_retry", clockTime(w))).trimmingCharacters(in: .whitespaces)
    }

    private func refresh(_ ps: [Provider]) {
        Task { for p in ps { await app.refreshGuideNow(p) }; live.reload() }
    }

    private func epgGroup() -> [SRow] {
        let cur = app.current.flatMap { $0.type.mediaServer ? nil : $0 } ?? guideProviders.first
        let srcs = cur.map { sources($0.id) } ?? []
        let all = guideProviders.reduce(0) { $0 + sources($1.id).count }
        var r: [SRow] = [
            Rows.action("epg.now", S.s("set_a_update_now"), guide.waiting.map(guideWaitText) ?? (guide.updating ? S.s("set_a_updating_guide") : guideStatus(srcs) ?? S.s("set_a_download_guide")),
                        busy: guide.updating) { if let cur { refresh([cur]) } },
            Rows.page("epg.sources", S.s("set_a_epg_sources"), S.s("set_a_epg_sources_expl"), value: "\(all)") {
                let ps = guideProviders
                m.push(ps.count == 1 ? .epgSourcesOf(ps[0].id) : .epgSources)
            },
        ]
        let names = ["set_a_priority_first", "set_a_priority_second", "set_a_priority_third"]
        let order = s.guideOrder, allKinds = GuideKind.allCases, defaults = AppSettings().guideOrder
        for level in 0..<min(3, order.count + 1, allKinds.count) {
            let current: GuideKind? = level < order.count ? order[level] : nil
            r.append(Rows.choice("epg.prio.\(level)", S.s(names[level]), level == 0 ? S.s("set_a_priority_where_guides") : S.s("set_a_priority_used_when"),
                                 priorityChoices(order, level, allKinds), current,
                                 label: { $0.map(guideKindLabel) ?? S.s("set_a_none") }, default: level < defaults.count ? defaults[level] : nil) { k in
                set { $0.guideOrder = withPriority($0.guideOrder, level, k) }
                refresh(guideProviders)
            })
        }
        r.append(Rows.toggle("epg.borrow", S.s("set_a_borrow_guide"), S.s("set_a_borrow_guide_expl"), s.borrowSiblingGuide) { on in
            set { $0.borrowSiblingGuide = on }; refresh(guideProviders)
        })
        // 1.1.0 port (guide): channel name as guide for event channels
        r.append(Rows.toggle("epg.nameguide", S.s("set_a_name_guide"), S.s("set_a_name_guide_expl"), s.nameGuideAuto) { on in
            set { $0.nameGuideAuto = on }; live.reloadProgrammes()
        })
        let confirming = m.confirm.contains("epg.clear")
        r.append(Rows.action("epg.clear", S.s("set_a_clear_guide"), confirming ? S.s("set_a_clear_guide_confirm") : S.s("set_a_clear_guide_expl")) {
            if confirming { m.confirm.remove("epg.clear"); try? guide.store?.clearGuide(); live.reload(); m.say(S.s("set_a_clear_guide")) }
            else { m.confirm.insert("epg.clear") }
        })
        r.append(Rows.choice("epg.every", S.s("set_a_update_every"), S.s("set_a_update_every_expl"), EPG_INTERVALS, s.epgUpdateIntervalHours,
                             label: hoursLabel, default: AppSettings().epgUpdateIntervalHours) { h in set { $0.epgUpdateIntervalHours = h } })
        r.append(Rows.toggle("epg.start", S.s("set_a_update_on_start"), S.s("set_a_update_on_start_expl"), s.epgUpdateOnStart) { on in set { $0.epgUpdateOnStart = on } })
        r.append(Rows.toggle("epg.onpl", S.s("set_a_update_on_playlist"), S.s("set_a_update_on_playlist_expl"), s.epgUpdateOnPlaylistChange) { on in set { $0.epgUpdateOnPlaylistChange = on } })
        r.append(Rows.stepper("epg.days", S.s("set_a_days_keep"), S.s("set_a_days_keep_expl"), Array(1...14), s.epgDaysToKeep, label: { "\($0)" }) { n in set { $0.epgDaysToKeep = n } })
        r.append(Rows.stepper("epg.past", S.s("set_a_past_days_keep"), S.s("set_a_past_days_keep_expl"), Array(0...7), s.epgPastDays, label: { "\($0)" }) { n in set { $0.epgPastDays = n } })
        return r
    }

    private func epgSourcesPage() -> [SRow] {
        guideProviders.map { p in
            Rows.page("es.\(p.id)", p.name, S.s("set_a_epg_sources_playlist_expl"), value: "\(sources(p.id).count)") { m.push(.epgSourcesOf(p.id)) }
        }
    }

    private func sourceLabel(_ s: EpgSource) -> String { s.name ?? URL(string: s.url)?.host ?? s.url }

    private func addSource(_ p: Provider, _ url: String) {
        guard let store = guide.store, URL(string: url)?.host != nil else { return }
        _ = try? store.addSource(provider: p.id, url: url)
        app.objectWillChange.send()
        refresh([p])
    }

    private func epgSourcesOf(_ id: String) -> [SRow] {
        guard let p = app.providers.first(where: { $0.id == id }), let store = guide.store else { return [] }
        let ss = sources(id)
        var r: [SRow] = [Rows.edit("src.add", S.s("set_a_add_source"), S.s("set_a_add_source_expl"), value: nil, initial: "", keyboard: .URL) { addSource(p, $0) }]
        // The same phone form as Add playlist; each address sent (several: spaces or commas between) is added as if typed.
        let phoneOn = m.open.contains("epg.phone")
        r.append(Rows.action("src.phone", S.s("set_b_use_phone"), S.s("set_a_add_source_expl")) {
            if phoneOn { m.open.remove("epg.phone"); m.epgPhone.stop() } else {
                m.open.insert("epg.phone")
                m.epgPhone.start({ ("addepg", S.s("set_a_add_source"), [], "", [PhoneField(key: "url", label: S.s("set_b_epg_urls"))]) },
                                 done: S.s("set_a_phone_epg_done")) { form in
                    for u in (form["url"] ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "," }) { addSource(p, String(u)) }
                }
            }
        })
        if phoneOn { r.append(m.epgPhone.row("src.qr")) }
        for (i, src) in ss.enumerated() {
            r.append(Rows.stepper("src.off.\(src.id)", S.s("set_a_time_offset", sourceLabel(src)), src.lastStatus ?? S.s("set_a_not_updated_yet"),
                                  epgOffsetSteps, src.offsetMinutes, label: formatOffset) { v in
                try? store.setSourceOffset(id: src.id, minutes: v); app.objectWillChange.send()
            })
            if ss.count > 1 {
                // Guide priority order between this playlist's sources: ‹ moves it up, › down.
                r.append(Rows.stepper("src.prio.\(src.id)", S.s("set_a_priority") + ": " + sourceLabel(src), S.s("set_a_order_hint"),
                                      Array(1...ss.count), i + 1, label: { "\($0)" }) { n in
                    var ids = ss.map(\.id)
                    ids.remove(at: i); ids.insert(src.id, at: n - 1)
                    try? store.reorderSources(ids)
                    m.focus[SettingsPage.epgSourcesOf(id).key] = "src.prio.\(src.id)"
                    app.objectWillChange.send()
                })
            }
            if src.origin == EpgSource.originEpgShare {
                r.append(Rows.toggle("src.use.\(src.id)", S.s("set_a_use_source", sourceLabel(src)), S.s("set_a_use_source_expl"), !s.guidesOff.contains(src.url)) { on in
                    set { if on { $0.guidesOff.remove(src.url) } else { $0.guidesOff.insert(src.url) } }
                    refresh([p])
                })
            } else {
                r.append(Rows.edit("src.name.\(src.id)", S.s("set_a_rename"), S.s("set_a_rename_expl", sourceLabel(src)), value: nil, initial: src.name ?? "") { n in
                    try? store.renameSource(id: src.id, name: n.isEmpty ? nil : n); app.objectWillChange.send()
                })
                let key = "src.rm.\(src.id)", confirming = m.confirm.contains(key)
                r.append(Rows.action(key, S.s("set_a_remove_source"), confirming ? S.s("set_a_remove_source_confirm") : EpgImporter.logUrl(src.url)) {
                    if confirming {
                        m.confirm.remove(key)
                        m.focus[SettingsPage.epgSourcesOf(id).key] = "src.add"
                        try? store.removeSource(id: src.id)
                        refresh([p])
                    } else { m.confirm.insert(key) }
                })
            }
        }
        return r
    }

    // MARK: Playback

    private func playbackGroup() -> [SRow] {
        var r: [SRow] = [
            Rows.toggle("pb.autoplay", S.s("set_b_autoplay_title"), S.s("set_b_autoplay_expl"), s.autoplayOnScroll) { on in set { $0.autoplayOnScroll = on } },
            // 1.1.0 port (guide): #97
            Rows.toggle("pb.okfull", S.s("set_b_ok_full"), S.s("set_b_ok_full_expl"), s.okFullScreen) { on in set { $0.okFullScreen = on } },
            Rows.choice("pb.decoder", S.s("set_b_audio_decoder"), S.s("set_b_audio_decoder_expl"), [AudioDecoder.SOFTWARE, .HARDWARE], s.audioDecoder,
                        label: { S.s($0 == .HARDWARE ? "set_b_hardware" : "set_b_software") }, default: AppSettings().audioDecoder) { d in set { $0.audioDecoder = d } },
            Rows.choice("pb.sync", S.s("set_b_audio_sync"), S.s("set_b_audio_sync_expl"), Array(stride(from: -1000, through: 1000, by: 50)), s.audioDelayMs,
                        label: { $0 == 0 ? S.s("set_b_audio_sync_off") : S.s("set_b_audio_sync_ms", ($0 > 0 ? "+" : "") + "\($0)") }, default: 0) { v in set { $0.audioDelayMs = v } },
            Rows.choice("pb.buffer", S.s("set_b_buffer"), S.s("set_b_buffer_expl"), [0, 5, 10, 15, 30], s.bufferSeconds,
                        label: { $0 == 0 ? S.s("set_b_buffer_default") : S.s("set_b_buffer_s", $0) }) { v in set { $0.bufferSeconds = v } },
            // 1.1.0 port (player): Match frame rate (#100) and Live pause and rewind (#79), with what differs on Apple TV.
            Rows.toggle("pb.matchfps", S.s("set_b_match_fps"), S.s("set_b_match_fps_expl") + "\n" + S.s("set_tv_match_fps_note"), s.matchFrameRate) { on in set { $0.matchFrameRate = on } },
            Rows.choice("pb.timeshift", S.s("set_b_timeshift"), S.s("set_b_timeshift_expl") + "\n" + S.s("set_tv_timeshift_note"), LivePause.choices, s.timeshiftMinutes,
                        label: { $0 == 0 ? S.s("set_b_off") : S.s("set_b_timeshift_min", $0) }, default: AppSettings().timeshiftMinutes) { v in set { $0.timeshiftMinutes = v } },
        ]
        // Each arrow's own action; the default pair is tagged (Default).
        let custom = parseDpadKeys(s.dpadKeys)
        for (k, t) in [(Dpad.UP, "set_b_dpad_up"), (.DOWN, "set_b_dpad_down"), (.LEFT, "set_b_dpad_left"), (.RIGHT, "set_b_dpad_right")] {
            r.append(Rows.choice("pb.dpad.\(k.rawValue)", S.s(t), S.s("set_b_dpad_expl"), DpadAction.choices, dpadAction(k, zapLeftRight: s.zapLeftRight, custom: custom),
                                 label: dpadLabel, default: dpadAction(k, zapLeftRight: AppSettings().zapLeftRight, custom: [:])) { a in
                set { var d = parseDpadKeys($0.dpadKeys); d[k] = a; $0.dpadKeys = encodeDpadKeys(d) }
            })
        }
        // 1.1.0 port (vod): Auto-play next episode (#71), after the arrow actions as on Android.
        r.append(Rows.toggle("pb.autonext", S.s("set_b_autoplay_next"), S.s("set_b_autoplay_next_expl"), s.autoplayNext) { on in set { $0.autoplayNext = on } })
        // Home screen cards (#67): the Top Shelf here.
        r.append(Rows.toggle("pb.homelive", S.s("set_b_home_live"), S.s("tvos_home_live_expl"), s.homeLive) { on in set { $0.homeLive = on } })
        r.append(Rows.toggle("pb.homevod", S.s("set_b_home_vod"), S.s("tvos_home_vod_expl"), s.homeVod) { on in set { $0.homeVod = on } })
        r.append(Rows.toggle("pb.catchup", S.s("set_b_catch_up"), S.s("set_b_catch_up_expl"), s.catchUpOn) { on in set { $0.catchUpOn = on } })
        r.append(Rows.page("pb.subs", S.s("set_a_page_subtitles"), S.s("set_a_page_subtitles_expl")) { m.push(.sub(.subtitles)) })
        return r
    }

    private func subtitles() -> [SRow] {
        var r = [Rows.toggle("sub.vod", S.s("set_b_movies_series"), S.s("set_b_movies_series_expl"), s.subtitlesOn) { on in set { $0.subtitlesOn = on } }]
        if s.subtitlesOn {
            let tv = Locale.current.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "en") ?? "English"
            let langs: [String?] = [nil] + SUBTITLE_LANGUAGES.sorted { lang($0) < lang($1) }.map { Optional($0) }
            r.append(Rows.choice("sub.lang", S.s("set_b_movies_series_lang"), S.s("set_b_movies_series_lang_expl"), langs, s.subtitleLanguage,
                                 label: { $0.map(lang) ?? S.s("set_b_tv_language", tv) }, default: AppSettings().subtitleLanguage) { l in set { $0.subtitleLanguage = l } })
        }
        r.append(Rows.toggle("sub.live", S.s("set_b_live_tv"), S.s("set_b_live_tv_expl"), s.liveSubtitlesOn) { on in set { $0.liveSubtitlesOn = on } })
        return r
    }

    private func lang(_ code: String) -> String { Locale.current.localizedString(forLanguageCode: code) ?? code }

    // MARK: Channels

    // MARK: Appearance

    /// The themes this app draws (the Xcube, Retro and Gamestation menu styles are Android-only).
    static let themes: [ThemeId] = [.CELESTIAL_GLASS, .CELESTIAL_PLUS, .LIQUID_GLASS]
    private func themeLabel(_ t: ThemeId) -> String {
        switch t {
        case .CELESTIAL_GLASS: S.s("set_a_theme_celestial_glass"); case .CELESTIAL_PLUS: S.s("set_a_theme_celestial_plus")
        case .CELESTIAL_RETRO: S.s("set_a_theme_celestial_retro"); case .LIQUID_GLASS: S.s("set_a_theme_liquid_glass")
        case .XCUBE_180: S.s("set_a_theme_xcube"); case .GAMESTATION: S.s("set_a_theme_gamestation")
        }
    }
    private var glass: Bool { s.theme == .CELESTIAL_GLASS || s.theme == .LIQUID_GLASS }
    private func sizeLabel(_ raw: String) -> String { S.s("set_a_size_" + raw.lowercased()) }

    private func appearanceApp() -> [SRow] {
        var r = [Rows.choice("ap.theme", S.s("set_a_theme"), S.s("set_a_theme_expl"), Self.themes.contains(s.theme) ? Self.themes : Self.themes + [s.theme], s.theme,
                             label: themeLabel, default: AppSettings().theme) { t in set { $0 = $0.withTheme(t) } }]
        if glass {
            r.append(Rows.choice("ap.colour", S.s("set_a_theme_colour"), S.s("set_a_theme_colour_expl", themeLabel(s.theme)), ThemeColour.allCases, s.themeColour,
                                 label: { S.s("set_a_colour_" + $0.rawValue.lowercased()) }, default: AppSettings().themeColour) { c in set { $0.themeColour = c } })
            r.append(Rows.choice("ap.mode", S.s("set_a_theme_mode"), S.s("set_a_theme_mode_expl"), [false, true], s.themeDark,
                                 label: { S.s($0 ? "set_a_mode_dark" : "set_a_mode_light") }, default: AppSettings().themeDark) { d in set { $0.themeDark = d } })
        }
        r.append(Rows.page("ap.dt", S.s("set_a_page_date_time"), S.s("set_a_page_date_time_expl")) { m.push(.sub(.dateTime)) })
        let confirming = m.confirm.contains("ap.reset")
        r.append(Rows.action("ap.reset", S.s("set_a_reset_appearance"), confirming ? S.s("set_a_reset_appearance_confirm") : S.s("set_a_reset_appearance_expl")) {
            if confirming { m.confirm.remove("ap.reset"); set { $0 = $0.resetAppearance() }; m.say(S.s("set_b_appearance_reset")) }
            else { m.confirm.insert("ap.reset") }
        })
        return r
    }

    private func appearanceLive() -> [SRow] {
        var r: [SRow] = []
        if glass {
            let choices = guideRowChoices(s.headerSize, liquid: s.theme == .LIQUID_GLASS)
            r.append(Rows.choice("al.rows", S.s("set_a_guide_rows"), S.s("set_a_guide_rows_expl"), choices, s.guideRows, label: { "\($0)" }, default: choices.first) { n in set { $0.guideRows = n } })
            r.append(Rows.choice("al.header", S.s("set_a_header_size"), S.s("set_a_header_size_expl"), HeaderSize.allCases, s.headerSize,
                                 label: { sizeLabel($0.rawValue) }, default: AppSettings().headerSize) { h in set { $0 = $0.withHeader(h) } })
            if s.theme == .CELESTIAL_GLASS {
                r.append(Rows.toggle("al.fade", S.s("set_a_preview_fade"), S.s("set_a_preview_fade_expl"), s.previewFade) { on in set { $0.previewFade = on } })
            }
        }
        r.append(Rows.toggle("al.multi", S.s("set_a_multi_line"), S.s("set_a_multi_line_expl"), s.multiLineGuide) { on in set { $0.multiLineGuide = on } })
        r.append(Rows.toggle("al.wide", S.s("set_a_wide_names"), S.s("set_a_wide_names_expl"), s.wideGuideNames) { on in set { $0.wideGuideNames = on } })
        r.append(Rows.toggle("al.mark", S.s("set_a_mark_playing"), S.s("set_a_mark_playing_expl"), s.markPlaying) { on in set { $0.markPlaying = on } })
        r.append(Rows.choice("al.title", S.s("set_a_title_size"), S.s("set_a_title_size_live_expl"), TitleSize.allCases, s.titleSize,
                             label: { sizeLabel($0.rawValue) }, default: AppSettings().titleSize) { v in set { $0.titleSize = v } })
        r.append(Rows.choice("al.epgtext", S.s("set_a_epg_text_size"), S.s("set_a_epg_text_size_expl"), EpgTextSize.allCases, s.epgTextSize,
                             label: { sizeLabel($0.rawValue) }, default: AppSettings().epgTextSize) { v in set { $0.epgTextSize = v } })
        // 1.1.0 port (guide): docked categories (#101, glass themes), playlist name (#105, #106), logo size (#80), description scroll
        if glass {
            r.append(Rows.toggle("al.docked", S.s("set_a_rail_docked"), S.s("set_a_rail_docked_expl"), s.railDocked) { on in set { $0.railDocked = on } })
        }
        r.append(Rows.toggle("al.plguide", S.s("set_a_playlist_guide"), S.s("set_a_playlist_guide_expl"), s.playlistInGuide) { on in set { $0.playlistInGuide = on } })
        r.append(Rows.toggle("al.plplayer", S.s("set_a_playlist_player"), S.s("set_a_playlist_player_expl"), s.playlistInPlayer) { on in set { $0.playlistInPlayer = on } })
        r.append(Rows.choice("al.logo", S.s("set_a_logo_size"), S.s("set_a_logo_size_expl"), LogoSize.allCases, s.logoSize,
                             label: { sizeLabel($0.rawValue) }, default: AppSettings().logoSize) { v in set { $0.logoSize = v } })
        r.append(Rows.choice("al.descscroll", S.s("set_a_desc_scroll"), S.s("set_a_desc_scroll_expl"), [5, 3, 2], s.descScrollSec,
                             label: { S.s("set_a_desc_scroll_sec", $0) }, default: AppSettings().descScrollSec) { v in set { $0.descScrollSec = v } })
        return r
    }

    private func appearanceVod() -> [SRow] {
        [
            Rows.choice("av.rows", S.s("set_a_vod_rows"), S.s("set_a_vod_rows_expl"), [false, true], s.vodTwoRows,
                        label: { S.s($0 ? "set_a_vod_rows_2" : "set_a_vod_rows_1") }, default: AppSettings().vodTwoRows) { v in set { $0.vodTwoRows = v } },
            Rows.choice("av.title", S.s("set_a_title_size"), S.s("set_a_title_size_vod_expl"), TitleSize.allCases, s.vodTitleSize,
                        label: { sizeLabel($0.rawValue) }, default: AppSettings().vodTitleSize) { v in set { $0.vodTitleSize = v } },
        ]
    }

    private func dateTime() -> [SRow] {
        [
            Rows.toggle("dt.clock", S.s("set_a_clock"), S.s("set_a_clock_expl"), s.showDateTime) { on in set { $0.showDateTime = on } },
            Rows.toggle("dt.date", S.s("set_a_date"), S.s("set_a_date_expl"), s.showDate) { on in set { $0.showDate = on } },
            Rows.toggle("dt.24h", S.s("set_a_clock_24h"), S.s("set_a_clock_24h_expl"), s.clock24h) { on in set { $0.clock24h = on } },
            Rows.choice("dt.player", S.s("set_a_player_clock"), S.s("set_a_player_clock_expl"), PlayerClock.allCases, s.playerClock,
                        label: { S.s("set_a_clock_" + $0.rawValue.lowercased()) }, default: AppSettings().playerClock) { c in set { $0.playerClock = c } },
        ]
    }

    // MARK: App behaviour

    private func behaviourGroup() -> [SRow] {
        [
            Rows.toggle("bh.last", S.s("set_b_last_channel"), S.s("set_b_last_channel_expl"), s.lastChannelOnStart) { on in set { $0.lastChannelOnStart = on } },
            Rows.choice("bh.back", S.s("set_b_back_guide"), S.s("set_b_back_guide_expl"), [0, 1, 2], s.backToFullScreen ? 2 : s.backToCategories ? 1 : 0,
                        label: { S.s($0 == 2 ? "set_b_go_fullscreen" : $0 == 1 ? "set_b_go_categories" : "set_b_go_menu") }, default: 0) { v in
                set { $0.backToFullScreen = v == 2; $0.backToCategories = v == 1 }
            },
            Rows.toggle("bh.hold", S.s("set_b_hold_back"), S.s("set_b_hold_back_expl"), s.holdBackOther) { on in set { $0.holdBackOther = on } },
            Rows.choice("bh.timeout", S.s("set_b_guide_timeout"), S.s("set_b_guide_timeout_expl"), [0, 1, 2, 5, 10, 30], s.guideTimeoutMin,
                        label: { $0 == 0 ? S.s("set_b_off") : S.s("set_b_minutes", $0) }, default: 0) { v in set { $0.guideTimeoutMin = v } },
            // Once on, the page itself takes the PIN (or backup word): it can turn the controls off.
            Rows.page("bh.parental", S.s("set_b_parental"), S.s("set_b_parental_expl"), value: S.s(s.parentalOn ? "set_b_on_arrow" : "set_b_off_arrow").replacingOccurrences(of: " ›", with: "")) {
                if !s.parentalOn { m.push(.sub(.parental)); return }
                Task { if await askPin() { m.push(.sub(.parental)) } }
            },
            Rows.toggle("bh.exit", S.s("set_b_confirm_exit"), S.s("set_b_confirm_exit_expl"), s.confirmExit) { on in set { $0.confirmExit = on } },
            Rows.toggle("bh.ping", S.s("set_b_show_ping"), S.s("set_b_show_ping_expl"), s.showPing) { on in set { $0.showPing = on } },
        ]
    }

    /// The parental PIN (or the backup word) before the controls open.
    private func askPin() async -> Bool {
        guard let t = await Remote.shared.editText("", title: S.s("live_parental_pin"), secure: true, keyboard: .numberPad) else { return false }
        if Pin.matches(t, s.parentalPin) || Pin.matches(t, s.parentalWord) { return true }
        m.say(S.s("set_b_parental_bad_pin"))
        return false
    }

    private func parental() -> [SRow] {
        var r = [Rows.toggle("pa.on", S.s("set_b_parental"), S.s("set_b_parental_switch_expl"), s.parentalOn) { on in
            if on { Task { await newPin() } } else { set { $0.parentalOn = false; $0.parentalPin = nil; $0.parentalWord = nil } }
        }]
        if s.parentalOn {
            r.append(Rows.choice("pa.age", S.s("set_b_age_limit"), S.s("set_b_age_limit_expl"), AgeLimit.allCases, s.ageLimit,
                                 label: ageLabel, default: AppSettings().ageLimit) { v in set { $0.ageLimit = v } })
            r.append(Rows.choice("pa.unlock", S.s("set_b_unlock_for"), S.s("set_b_unlock_for_expl"), UnlockFor.allCases, s.unlockFor,
                                 label: unlockLabel, default: AppSettings().unlockFor) { v in set { $0.unlockFor = v } })
            r.append(Rows.action("pa.change", S.s("set_b_change_pin"), S.s("set_b_change_pin_expl")) { Task { await newPin() } })
        }
        return r
    }

    /// Turning on: PIN, confirm it, then a backup word (ParentalSettings.kt).
    private func newPin() async {
        guard let pin = await Remote.shared.editText("", title: S.s("set_b_parental_new_pin"), secure: true, keyboard: .numberPad) else { return }
        guard pin.count == 4, pin.allSatisfy(\.isNumber) else { m.say(S.s("set_b_parental_bad_pin")); return }
        guard let again = await Remote.shared.editText("", title: S.s("set_b_parental_confirm_pin"), secure: true, keyboard: .numberPad) else { return }
        guard again == pin else { m.say(S.s("set_b_parental_mismatch")); return }
        guard let word = await Remote.shared.editText("", title: S.s("set_b_parental_word") + " — " + S.s("set_b_parental_word_hint")),
              !word.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let p = Pin.hash(pin), w = Pin.hash(word)
        set { $0.parentalOn = true; $0.parentalPin = p; $0.parentalWord = w }
    }

    // MARK: House (House TV)

    private func houseGroup() -> [SRow] {
        let prefs = HousePrefs()
        return [
            Rows.toggle("hs.on", "Show House", "The House tab and Watch on the whole house", app.houseOn) { on in app.setHouseOn(on) },
            Rows.edit("hs.room", "Room name", "Which room this TV is in, as the House Channel relay shows it", value: prefs.roomName ?? S.s("set_b_not_set"),
                      initial: prefs.roomName ?? "") { n in
                let v = String(n.prefix(40)); guard !v.isEmpty else { return }
                prefs.roomName = v; app.objectWillChange.send()
            },
            Rows.edit("hs.server", "Server", "The House Channel relay, e.g. http://10.0.0.129:8000. Blank: \(HousePrefs.defaultServer)",
                      value: prefs.serverOverride ?? S.s("set_b_automatic"), initial: prefs.serverOverride ?? "", keyboard: .URL) { u in
                prefs.serverOverride = u; app.objectWillChange.send()
            },
            Rows.toggle("hs.start", "Open House when the app starts", "Start in House instead of the last channel", prefs.openOnStart) { on in
                prefs.openOnStart = on; app.objectWillChange.send()
            },
        ]
    }

    // MARK: SportsHub

    private func sportsGroup() -> [SRow] {
        var r = [
            Rows.toggle("sp.tab", S.s("sports_show_tab"), S.s("sports_show_tab_expl"), s.sportsTab) { on in set { $0.sportsTab = on } },
            // 1.1.0 port (sports): Game reminders (#96), Spoiler-free (#90)
            Rows.toggle("sp.remind", S.s("sports_reminders"), S.s("sports_reminders_expl"), s.sportsReminders) { on in set { $0.sportsReminders = on } },
            Rows.toggle("sp.spoiler", S.s("sports_spoiler_free"), S.s("sports_spoiler_free_expl"), s.spoilerFree) { on in set { $0.spoilerFree = on } },
            Rows.toggle("sp.fade", S.s("sports_preview_fade"), S.s("sports_preview_fade_expl"), s.sportsPreviewFade) { on in set { $0.sportsPreviewFade = on } },
            Rows.toggle("sp.results", S.s("sports_team_results"), S.s("sports_team_results_expl"), s.sportsTeamResults) { on in set { $0.sportsTeamResults = on } },
            Rows.toggle("sp.focus", S.s("sports_focus_preview"), S.s("sports_focus_preview_expl"), s.sportsFocusPreview) { on in set { $0.sportsFocusPreview = on } },
            .heading("sp.title", S.s("sports_sports_title")),
        ]
        // An empty set means every sport (BSettings default).
        let shown = s.sports.isEmpty ? Set(BSettings.allSportKeys) : s.sports
        for k in BSettings.allSportKeys {
            let on = shown.contains(k)
            r.append(Rows.toggle("sp.s.\(k)", sportName(k), S.s("sports_sport_shown_expl"), on, enabled: !on || shown.count > 1) { v in
                set { var cur = $0.sports.isEmpty ? Set(BSettings.allSportKeys) : $0.sports; if v { cur.insert(k) } else { cur.remove(k) }; $0.sports = cur }
            })
        }
        return r
    }

    private func sportName(_ k: String) -> String {
        switch k {
        case "soccer": S.s("sports_sport_football"); case "football": S.s("sports_sport_american_football"); case "racing": S.s("sports_sport_f1")
        case "rugby-league": S.s("sports_sport_rugby_league"); case "australian-football": S.s("sports_sport_aussie_rules") // 1.1.0 port (sports)
        default: S.s("sports_sport_" + k)
        }
    }

    // MARK: Backup & sync › Sync

    private func roleLabel(_ r: SyncRole) -> String {
        switch r { case .OFF: S.s("set_b_role_off"); case .MASTER: S.s("set_b_role_master"); case .FOLLOWER: S.s("set_b_role_follower") }
    }

    private func whenText(_ t: Int64) -> String { "\(dayDate(t)) \(clockTime(t))" }

    private func syncPage() -> [SRow] {
        let st = sync.state
        let explKey = st.role == .OFF ? "set_b_role_off_expl" : st.role == .MASTER ? "set_b_role_master_expl" : "set_b_role_follower_expl"
        var r = [Rows.choice("sy.role", S.s("set_b_role"), S.s(explKey), [SyncRole.OFF, .MASTER, .FOLLOWER], st.role, label: roleLabel) { role in
            m.open.remove("sy.list"); m.chosenMaster = nil; sync.stopBrowsing()
            if role == .OFF { m.setupHint = nil; Task { await sync.setRole(.OFF) }; return }
            Menus.shared.show(MenuSpec(title: S.s("set_b_before_sync"), items: [
                .init(label: S.s("set_b_turn_on")) { Menus.shared.close(); m.setupHint = role; Task { await sync.setRole(role) } },
                .init(label: S.s("set_b_cancel")) { Menus.shared.close() },
            ]))
        }]
        if st.role == .OFF { r.append(.note("sy.limits", S.s("set_b_sync_limits"))) }
        if let h = m.setupHint, h == st.role {
            r.append(.note("sy.steps", S.s(h == .MASTER ? "set_b_master_steps" : "set_b_follower_steps")))
        }
        if st.role == .MASTER {
            r.append(.heading("sy.fh", S.s("set_b_followers")))
            for f in st.followers {
                r.append(Rows.action("sy.f.\(f.id)", f.name, f.lastSynced.map { S.s("set_b_last_synced", whenText($0)) } ?? S.s("set_b_not_synced"),
                                     value: S.s("set_b_remove")) {
                    Menus.shared.show(MenuSpec(title: S.s("set_b_remove_q", f.name), items: [
                        .init(label: S.s("set_b_remove")) { Menus.shared.close(); m.focus[SettingsPage.sync.key] = "sy.role"; sync.removeFollower(f.id) },
                        .init(label: S.s("set_b_cancel")) { Menus.shared.close() },
                    ]))
                })
            }
            if st.followers.isEmpty { r.append(.note("sy.none", S.s("set_b_no_followers"))) }
        }
        if st.role == .FOLLOWER {
            let listing = m.open.contains("sy.list")
            let master = st.master
            r.append(Rows.action("sy.master", S.s("set_b_master"),
                                 sync.problem ?? master?.lastSynced.map { S.s("set_b_last_synced", whenText($0)) } ?? (master != nil ? S.s("set_b_not_synced") : S.s("set_b_not_paired")),
                                 value: (master?.name ?? S.s("set_b_choose_box")) + (listing ? " ▾" : " ›")) {
                if listing { m.open.remove("sy.list"); m.chosenMaster = nil; sync.stopBrowsing() } else { m.open.insert("sy.list"); sync.startBrowsing() }
            })
            if listing {
                for b in sync.found {
                    r.append(Rows.action("sy.b.\(b.name)", b.name, S.s("set_b_master_on_network")) {
                        Task {
                            if await sync.hello(b) { m.chosenMaster = b; m.focus[SettingsPage.sync.key] = "sy.code" }
                            else { m.chosenMaster = nil; m.say(S.s("set_b_cant_reach", b.name)) }
                        }
                    })
                }
                if sync.found.isEmpty { r.append(.note("sy.looking", S.s("set_b_looking"))) }
                if let b = m.chosenMaster {
                    r.append(Rows.edit("sy.code", S.s("set_b_code_shown", b.name), S.s("set_b_code_expl"), value: S.s("set_b_not_set"), initial: "", keyboard: .numberPad) { code in
                        Task {
                            if await sync.pair(b, code: code.trimmingCharacters(in: .whitespaces)) {
                                m.focus[SettingsPage.sync.key] = "sy.master"; m.open.remove("sy.list"); m.chosenMaster = nil; sync.stopBrowsing()
                                m.say(S.s("set_b_paired", b.name)); live.reload()
                            } else { m.say(S.s("set_b_wrong_code")) }
                        }
                    })
                }
            }
            if let master {
                r.append(Rows.action("sy.now", S.s("set_b_sync_now"), S.s("set_b_sync_now_expl"), busy: sync.pulling) {
                    Task { await sync.pull(force: true); live.reload() }
                })
                r.append(Rows.action("sy.forget", S.s("set_b_forget_master"), S.s("set_b_forget_master_expl", master.name)) {
                    m.focus[SettingsPage.sync.key] = "sy.master"; sync.forgetMaster()
                })
            }
        }
        return r
    }

    // MARK: About

    private func aboutGroup() -> [SRow] {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let fullVersion = "\(v)+house.\(build)"
        var r = [Rows.action("ab.version", S.s("set_b_version"), "House TV for Apple TV (\(build))", value: fullVersion) {}]
        func qr(_ id: String, _ title: String, _ expl: String, _ value: String?, _ url: String, _ label: String) {
            let on = m.open.contains(id)
            r.append(Rows.action(id, title, expl, value: value) { if on { m.open.remove(id) } else { m.open.insert(id) } })
            if on { r.append(.qr(id + ".qr", qrImage(url), S.s("set_b_scan_visit", label))) }
        }
        qr("about.web", S.s("set_b_website"), S.s("set_b_website_expl"), "codylab.net", "https://codylab.net/", "codylab.net")
        qr("about.src", S.s("set_b_source"), S.s("set_b_source_expl"), "github.com/codyalank/imd-tv", "https://github.com/codyalank/imd-tv", "github.com/codyalank/imd-tv")
        r.append(Rows.action("ab.licence", S.s("set_b_licence"), S.s("set_b_licence_expl"), value: "GPL-3.0") {})
        let email = "cody@codylab.net"
        r.append(Rows.action("ab.contact", S.s("set_b_contact"), S.s("set_b_contact_expl"), value: email) {
            Menus.shared.show(MenuSpec(title: email, items: [.init(label: "OK") { Menus.shared.close() }]))
        })
        qr("about.based_on", S.s("set_b_based_on"), S.s("set_b_based_on_expl"), "imd-tv.com", "https://imd-tv.com/", "imd-tv.com")
        return r
    }

    // MARK: labels

    private func vodSortLabel(_ v: VodSort) -> String { S.s("set_b_vod_sort_" + v.rawValue.lowercased()) }
    private func guideKindLabel(_ k: GuideKind) -> String { S.s("set_a_guide_" + k.rawValue.lowercased()) }
    private func ageLabel(_ a: AgeLimit) -> String {
        switch a { case .PG: S.s("set_b_age_pg"); case .A12: S.s("set_b_age_12a"); case .A15: S.s("set_b_age_15"); case .A18: S.s("set_b_age_18") }
    }
    private func unlockLabel(_ u: UnlockFor) -> String { S.s("set_b_unlock_" + u.rawValue.lowercased()) }
    private func dpadLabel(_ a: DpadAction) -> String {
        switch a {
        case .GUIDE: S.s("live_tv_guide"); case .CATEGORIES: S.s("set_a_page_categories"); case .SETTINGS: S.s("set_b_settings")
        default: S.s("set_b_dpad_" + a.rawValue.lowercased())
        }
    }
}
