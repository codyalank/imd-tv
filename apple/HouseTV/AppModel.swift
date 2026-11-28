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
    let defaults = UserDefaults.standard

    init() {
        // tvOS: Caches is the only place with room for a catalogue; it may be purged, and a resync rebuilds it.
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        do { store = try CatalogueStore(path: caches.appendingPathComponent("catalogue.db").path) }
        catch { NSLog("HouseTV: catalogue store failed: %@", "\(error)"); store = nil; lastError = "Couldn't open the catalogue: \(error)" }
        if let d = defaults.data(forKey: "providers"), let p = try? JSONDecoder().decode([Provider].self, from: d) { providers = p }
        currentId = defaults.string(forKey: "currentProvider") ?? providers.first?.id
        provisionFromLaunchArguments()
        Task { await syncStale() }
    }

    var current: Provider? { providers.first { $0.id == currentId } ?? providers.first }

    func secret(_ p: Provider) -> ProviderSecret? {
        Keychain.get(p.id).flatMap { try? JSONDecoder().decode(ProviderSecret.self, from: $0) }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(providers) { defaults.set(d, forKey: "providers") }
        defaults.set(currentId, forKey: "currentProvider")
    }

    func add(_ p: Provider, _ secret: ProviderSecret) async {
        guard let data = try? JSONEncoder().encode(secret), Keychain.set(data, for: p.id) else {
            lastError = "Couldn't save the login"; return
        }
        providers.append(p)
        currentId = p.id
        save()
        await sync(p)
    }

    func remove(_ p: Provider) {
        providers.removeAll { $0.id == p.id }
        Keychain.delete(p.id)
        do { try store?.removeProvider(p.id) } catch { NSLog("HouseTV: remove provider: %@", "\(error)") }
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
        }
    }

    func login(for p: Provider) -> Login? { secret(p)?.login }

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
