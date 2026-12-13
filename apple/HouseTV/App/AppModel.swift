import Foundation
import Combine
import IMDKit

/// App state: saved playlists, the catalogue store, syncing.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var providers: [Provider] = []
    @Published var currentId: String?
    @Published private(set) var syncing: Set<String> = []
    @Published private(set) var lastError: String?
    /// Bumped after every sync so screens reload.
    @Published private(set) var revision = 0

    let store: CatalogueStore?
    let user = UserStore()
    /// Channel and category edits per playlist (App/ChannelEdits.swift).
    let edits: EditsStore
    let guide = AppGuide()
    let defaults = UserDefaults.standard
    @Published private(set) var settings = AppSettings()

    init() {
        edits = EditsStore(migrating: user)
        // tvOS: Caches is the only place with room for a catalogue; it may be purged, and a resync rebuilds it.
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        do { store = try CatalogueStore(path: caches.appendingPathComponent("catalogue.db").path) }
        catch { NSLog("HouseTV: catalogue store failed: %@", "\(error)"); store = nil; lastError = "Couldn't open the catalogue: \(error)" }
        if let d = defaults.data(forKey: "providers"), let p = try? JSONDecoder().decode([Provider].self, from: d) { providers = p }
        if let d = defaults.data(forKey: "settings") {
            do { settings = try JSONDecoder().decode(AppSettings.self, from: d) } catch { NSLog("HouseTV: settings unreadable, defaults used: %@", "\(error)") }
        }
        use24Hour = settings.clock24h
        catchUpOn = settings.catchUpOn
        currentId = defaults.string(forKey: "currentProvider") ?? providers.first?.id
        OpenLogos.app = self // 1.1.0 port (setup): what the open-source logos ask the app
        provisionFromLaunchArguments()
        // Dev: `-removeplaylist <name>` deletes that playlist (and its catalogue, guide and login).
        if let n = defaults.string(forKey: "removeplaylist"), let p = providers.first(where: { $0.name == n }) {
            NSLog("HouseTV: removing playlist %@", n)
            DispatchQueue.main.async { self.remove(p) }
        }
        // Dev: `-liveonly "USA4K,Dispatcharr"` turns Movies and Series off for those playlists (Settings › Playlist).
        if let names = defaults.string(forKey: "liveonly") {
            let set = Set(names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            for i in providers.indices where set.contains(providers[i].name) {
                providers[i].setLoads(.movie, false); providers[i].setLoads(.series, false)
                for k in [Kind.movie, .series] {
                    do { try store?.clearVod(provider: providers[i].id, kind: k) } catch { NSLog("HouseTV: clear: %@", "\(error)") }
                }
                NSLog("HouseTV: %@ is live-only", providers[i].name)
            }
            save()
        }
        HousePrefs.provisionFromLaunchArguments()
        // Settings/PlaybackLinks.swift: media-server identity, stalker:// and stremio: links resolved at play time.
        MediaServerDefaults.device = Self.mediaDevice
        MediaPlayer.shared.resolveLink = { [weak self] link in try await self?.resolvePlayLink(link) ?? link }
        Task { await boxSync.start() } // Settings › Backup & sync: a master serves from launch
        editsWatch = edits.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    private var editsWatch: Any?

    /// A playlist's channel and category edits as a backup / sync snapshot carries them (Android BackupRepository.export).
    func exportEdits(_ p: Provider, into b: inout BPlaylist) {
        guard let store else { return }
        let cats: [Kind: [IMDKit.Category]] = [
            .live: (try? store.liveCategories(provider: p.id)) ?? [],
            .movie: ((try? store.vodCategories(provider: p.id, kind: .movie)) ?? []).map { IMDKit.Category(remoteId: $0.remoteId, name: $0.name, kind: .movie) },
            .series: ((try? store.vodCategories(provider: p.id, kind: .series)) ?? []).map { IMDKit.Category(remoteId: $0.remoteId, name: $0.name, kind: .series) },
        ]
        var favs = user.favourites(of: p.id).map { BFavourite(kind: "LIVE", remoteId: $0) }
        for k in user.data.vodFavourites {
            let parts = k.components(separatedBy: "\u{1}")
            if parts.count == 3, parts[0] == p.id, let kind = Kind(rawValue: parts[1]) { favs.append(BFavourite(kind: kind.backupName, remoteId: parts[2])) }
        }
        let sec = secret(p)
        let secrets = [sec?.login?.username, sec?.login?.password].compactMap { $0 }.filter { !$0.isEmpty }
        edits.edits(p.id).export(into: &b, categories: cats, favourites: favs, secrets: secrets)
    }

    /// A sync mirror: the master's edits replace this playlist's (a logo picked from a file here stays, as on Android).
    private func importEdits(_ id: String, _ b: BPlaylist) {
        var e = PlaylistEdits.imported(b)
        for (k, v) in edits.edits(id).logos where !v.hasPrefix("http") && e.logos[k] == nil { e.logos[k] = v }
        e.unmerged = edits.edits(id).unmerged
        edits.set(id, e)
        user.replaceFavourites(of: id, live: b.favourites.filter { $0.kind == "LIVE" }.map(\.remoteId),
                               vod: b.favourites.compactMap { f in Kind(backupName: f.kind).flatMap { $0 == .live ? nil : ($0.rawValue, f.remoteId) } })
    }

    /// Box-to-box settings sync (Settings/SyncController.swift).
    lazy var boxSync = AppSync(app: self)
    /// Stalker portal sessions for `stalker://` links, one per playlist.
    lazy var stalkerLinks: StalkerLinks = { let w = WeakApp(self); return StalkerLinks { id in await w.provider(id) } }()
    /// Stremio sources kept between plays (their add-on lists are cached).
    var stremioSources: [String: StremioSource] = [:]

    func updateSettings(_ f: (inout AppSettings) -> Void) {
        var s = settings
        f(&s)
        guard s != settings else { return }
        settings = s
        use24Hour = s.clock24h
        catchUpOn = s.catchUpOn
        do { defaults.set(try JSONEncoder().encode(s), forKey: "settings") } catch { NSLog("HouseTV: settings not saved: %@", "\(error)") }
    }

    var current: Provider? { providers.first { $0.id == currentId } ?? providers.first }

    func secret(_ p: Provider) -> ProviderSecret? {
        Keychain.get(p.id).flatMap { try? JSONDecoder().decode(ProviderSecret.self, from: $0) }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(providers) { defaults.set(d, forKey: "providers") }
        defaults.set(currentId, forKey: "currentProvider")
    }

    /// `select` false: a media server is added without becoming the playlist in use (Android ServerAddFlow.add).
    func add(_ p: Provider, _ secret: ProviderSecret, select: Bool = true) async {
        guard let data = try? JSONEncoder().encode(secret), Keychain.set(data, for: p.id) else {
            lastError = "Couldn't save the login"; return
        }
        providers.append(p)
        if select || currentId == nil { currentId = p.id }
        save()
        await sync(p)
    }

    /// Edit playlist / a media server's name or address: saved, then (when `resync`) loaded again.
    func update(_ p: Provider, _ secret: ProviderSecret? = nil, resync: Bool = true) async {
        guard let i = providers.firstIndex(where: { $0.id == p.id }) else { return }
        if let secret {
            guard let data = try? JSONEncoder().encode(secret), Keychain.set(data, for: p.id) else { lastError = "Couldn't save the login"; return }
        }
        providers[i] = p
        stremioSources[p.id] = nil
        save()
        revision += 1
        if resync { await sync(p) }
    }

    /// Settings › Backup & sync (follower): the master's playlists replace these (SyncMirrorPlan), then new ones load.
    func applyMirror(_ plan: SyncMirrorPlan) async -> [String] {
        for (p, s) in plan.providers {
            if let d = try? JSONEncoder().encode(s) { _ = Keychain.set(d, for: p.id) }
        }
        for (id, b) in plan.playlists { importEdits(id, b) }
        for id in plan.removed {
            edits.remove(id)
            Keychain.delete(id)
            try? store?.removeProvider(id)
            guide.remove(id)
        }
        let old = Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        providers = plan.providers.map { p, _ in
            var n = p
            if let o = old[p.id] { n.skipLibraries = o.skipLibraries; if n.epgUrls.isEmpty { n.epgUrls = o.epgUrls } }
            return n
        }
        if let a = plan.active { currentId = a } else if !providers.contains(where: { $0.id == currentId }) { currentId = providers.first?.id }
        updateSettings { $0 = plan.settings.toAppSettings(keeping: $0) }
        save()
        revision += 1
        for id in plan.added { if let p = providers.first(where: { $0.id == id }) { await sync(p) } }
        return plan.failed
    }

    /// A channel's guide link changed (Use automatic guide): match again without importing.
    func rematchGuide(_ p: Provider) async {
        guard let secret = secret(p), let source = try? makeSource(p, secret) else { return }
        await refreshGuide(p, source: source, force: false)
        revision += 1
    }

    /// TV guide › Update now / a source added or changed: import and match again.
    func refreshGuideNow(_ p: Provider) async {
        guard let secret = secret(p), let source = try? makeSource(p, secret) else { return }
        await refreshGuide(p, source: source, force: true)
        revision += 1
    }

    /// Settings › House › Show House.
    func setHouseOn(_ on: Bool) { objectWillChange.send(); defaults.set(on, forKey: "house.enabled") }

    func remove(_ p: Provider) {
        providers.removeAll { $0.id == p.id }
        stremioSources[p.id] = nil
        Keychain.delete(p.id)
        edits.remove(p.id)
        do { try store?.removeProvider(p.id) } catch { NSLog("HouseTV: remove provider: %@", "\(error)") }
        guide.remove(p.id)
        if currentId == p.id { currentId = nextInUse(providers)?.id } // a playlist before a media server (292c146)
        save()
        revision += 1
    }

    func select(_ p: Provider) { currentId = p.id; save(); revision += 1 }

    func sync(_ p: Provider) async {
        // 1.1.0 port (setup): a sync with the loading screen (mirrorStages) reports its stages.
        if let stages = mirrorStages?(p) { do { try await syncStaged(p, stages: stages) } catch { lastError = "\(p.name): \(error.localizedDescription)" }; return }
        guard let store, let secret = secret(p) else { lastError = "No login saved for \(p.name)"; return }
        syncing.insert(p.id)
        defer { syncing.remove(p.id); revision += 1 }
        do {
            let source = try makeSource(p, secret)
            let info = try await store.syncLive(provider: p.id, from: source)
            NSLog("HouseTV: synced %@: %d channels, %d skipped", p.name, info.channels, info.skipped)
            lastError = nil
            revision += 1
            await refreshGuide(p, source: source, force: true)
            await syncVod(p, source: source)
        } catch {
            NSLog("HouseTV: sync %@ failed: %@", p.name, "\(error)")
            lastError = "\(p.name): \(error.localizedDescription)"
        }
    }

    // 1.1.0 port (setup): the add-playlist flow (Settings/SetupFlow.swift).
    /// Adding / editing a playlist and the first run's loading screen.
    lazy var setup = SetupFlow(app: self)
    /// Set while the first run copies a master: each playlist the mirror loads reports to the loading screen.
    var mirrorStages: ((Provider) -> SyncStageReporter?)?
    /// `-provision` added a playlist at launch: the first run's welcome is skipped.
    private(set) var provisioned = false

    /// A sync for the loading screen (CatalogueSync with onStage): throws what the live sync throws, Movies and Series
    /// after it, and the TV guide after those in the background, so the summary doesn't wait for it (292c146).
    func syncStaged(_ p: Provider, stages: SyncStageReporter) async throws {
        guard let store else { throw SourceError(.notFound, "No catalogue") }
        guard let secret = secret(p) else { throw SourceError(.invalidLogin, "No login saved for \(p.name)") }
        syncing.insert(p.id)
        defer { syncing.remove(p.id); revision += 1 }
        let source = try makeSource(p, secret)
        let info = try await store.syncLive(provider: p.id, from: source, stages: stages)
        NSLog("HouseTV: synced %@: %d channels, %d skipped", p.name, info.channels, info.skipped)
        try Task.checkCancellation()
        lastError = nil
        revision += 1
        await syncVod(p, source: source, stages: stages)
        try Task.checkCancellation()
        Task { await self.refreshGuide(p, source: source, force: true); self.revision += 1 }
    }

    /// Saved (login in the Keychain) and in use, without a sync: the loading screen runs it.
    func addWithoutSync(_ p: Provider, _ secret: ProviderSecret) -> Bool {
        guard let data = try? JSONEncoder().encode(secret), Keychain.set(data, for: p.id) else { lastError = "Couldn't save the login"; return false }
        providers.append(p)
        currentId = p.id
        save()
        return true
    }

    /// On start: anything never synced, purged by the system, or older than 12 h.
    func syncStale() async {
        for p in providers {
            let last = try? store?.lastSync(provider: p.id)
            if last == nil || Date().timeIntervalSince(last!.at) > 12 * 3600 { await sync(p) }
            else if let secret = secret(p), let source = try? makeSource(p, secret) {
                await refreshGuide(p, source: source, force: false)
                await syncVodIfMissing(p, source: source)
            }
        }
    }

    func login(for p: Provider) -> Login? { secret(p)?.login }

    private func refreshGuide(_ p: Provider, source: PlaylistSource, force: Bool, mode: AppGuide.Mode? = nil) async {
        let channels = (try? store?.channels(provider: p.id, category: nil)) ?? []
        guard !channels.isEmpty else { return }
        await guide.refresh(p, epgUrls: source.epgUrls(), login: secret(p)?.login, channels: channels, settings: settings, force: force,
                            edits: edits.edits(p.id), mode: mode, playlistUrl: secret(p)?.url ?? p.server)
    }

    // 1.1.0 port (guide)
    /// #84: the app is back on screen (after standby too): guides past Update every by an hour are fetched now, the active
    /// playlist's first; `.due` is the hourly check standing in for Android's periodic job.
    func refreshGuides(_ mode: AppGuide.Mode) async {
        let ps = providers.filter { !$0.type.mediaServer && !syncing.contains($0.id) }.sorted { ($0.id == currentId ? 0 : 1) < ($1.id == currentId ? 0 : 1) }
        for p in ps {
            guard let secret = secret(p), let source = try? makeSource(p, secret) else { continue }
            await refreshGuide(p, source: source, force: false, mode: mode)
        }
    }

    func userIsFavourite(_ key: String) -> Bool { user.isFavourite(key) }

    /// House TV: the House tab and "Watch on the whole house" (Settings › House).
    var houseOn: Bool { defaults.object(forKey: "house.enabled") as? Bool ?? true }

    /// Follower-only mode: this box is a pure House Channel mirror with no playlists of its own. True when either an
    /// explicit setting / `-follower_only YES` launch flag says so, or no provider is saved at all (then there's
    /// nothing else the app can do — a box without a playlist has to be a follower). Adding a playlist later turns it
    /// back off unless the override is set (Settings › House › Follower only).
    var isFollowerOnly: Bool { HousePrefs().followerOnly || providers.isEmpty }

    /// The House Channel relay ingests `ch` for every room (any playlist channel, not only the relay's own list), with
    /// the full link, login filled in; then House opens (Android LiveViewModel.watchOnHouse).
    func watchOnHouse(_ ch: LiveChannel, vm: LiveModel, state: AppState) {
        guard let req = vm.request(for: ch) else { return }
        Task {
            // Stalker: the relay gets the portal's real link (made for this play), not the saved stalker:// one.
            var url = req.url
            if MediaPlayer.needsResolving(url), let real = try? await resolvePlayLink(url) { url = splitStreamHeaders(real).url }
            if let err = await sendToHouse(name: ch.name, url: url) {
                Menus.shared.show(MenuSpec(title: "House Channel: \(err)", items: [.init(label: "OK") { Menus.shared.close() }]))
            } else {
                MediaPlayer.shared.stop()
                state.selectTab(.HOUSE)
            }
        }
    }

    /// Developer provisioning: `-provision <base64 JSON>` as a launch argument (simulator / devicectl),
    /// `{"name","type":"xtream"|"m3u","server","username","password","url","format":"hls"|"ts"}`. Added once per name.
    private func provisionFromLaunchArguments() {
        guard let b64 = defaults.string(forKey: "provision"), let data = Data(base64Encoded: b64),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: String], let name = o["name"] else { return }
        defaults.removeObject(forKey: "provision")
        if providers.contains(where: { $0.name == name }) { return }
        provisioned = true
        let type = Provider.SourceType(rawValue: o["type"] ?? "") ?? .xtream
        var server = o["server"] ?? ""
        // Stremio add-on list (an AIOStreams manifest): the same "addons:<hash>" address the sign-in flow gives it.
        if type == .stremio, server.isEmpty, let key = o["password"] { server = "addons:\(stableHash(key))" }
        let p = Provider(name: name, type: type, server: server, format: StreamFormat(rawValue: o["format"] ?? "") ?? .hls)
        let s = type == .m3u ? ProviderSecret(url: o["url"])
                             : ProviderSecret(login: Login(username: o["username"] ?? "", password: o["password"] ?? ""))
        // Media servers are added beside the playlist in use, as Settings › Media servers does.
        Task { await add(p, s, select: !type.mediaServer) }
    }
}
