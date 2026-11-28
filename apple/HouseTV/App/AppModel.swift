import Foundation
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
    let guide = AppGuide()
    let defaults = UserDefaults.standard
    @Published private(set) var settings = AppSettings()

    init() {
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
        provisionFromLaunchArguments()
        HousePrefs.provisionFromLaunchArguments()
        // Settings/PlaybackLinks.swift: media-server identity, stalker:// and stremio: links resolved at play time.
        MediaServerDefaults.device = Self.mediaDevice
        MediaPlayer.shared.resolveLink = { [weak self] link in try await self?.resolvePlayLink(link) ?? link }
        Task { await boxSync.start() } // Settings › Backup & sync: a master serves from launch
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
        for id in plan.removed {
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
        do { try store?.removeProvider(p.id) } catch { NSLog("HouseTV: remove provider: %@", "\(error)") }
        guide.remove(p.id)
        if currentId == p.id { currentId = providers.first?.id }
        save()
        revision += 1
    }

    func select(_ p: Provider) { currentId = p.id; save(); revision += 1 }

    func sync(_ p: Provider) async {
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

    private func refreshGuide(_ p: Provider, source: PlaylistSource, force: Bool) async {
        let channels = (try? store?.channels(provider: p.id, category: nil)) ?? []
        guard !channels.isEmpty else { return }
        await guide.refresh(p, epgUrls: source.epgUrls(), login: secret(p)?.login, channels: channels, settings: settings, force: force)
    }

    func userIsFavourite(_ key: String) -> Bool { user.isFavourite(key) }

    /// House TV: the House tab and "Watch on the whole house" (Settings › House).
    var houseOn: Bool { defaults.object(forKey: "house.enabled") as? Bool ?? true }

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
        let type = Provider.SourceType(rawValue: o["type"] ?? "") ?? .xtream
        let p = Provider(name: name, type: type, server: o["server"] ?? "", format: StreamFormat(rawValue: o["format"] ?? "") ?? .hls)
        let s = type == .xtream ? ProviderSecret(login: Login(username: o["username"] ?? "", password: o["password"] ?? ""))
                                : ProviderSecret(url: o["url"])
        Task { await add(p, s) }
    }
}
