import Foundation
import IMDKit

/// The TV guide behind the live screen (Android's EpgRepository + EpgSyncWorker): one GuideStore file, a playlist's own
/// guide URLs as its first sources, import → match → reload. Store work runs off the main actor.
@MainActor
final class AppGuide: ObservableObject, GuideData {
    let store: GuideStore?
    @Published private(set) var updating = false
    /// Called when an update starts or finishes, so the guide redraws.
    var onChange: () -> Void = {}
    private var running: Set<String> = []

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        do { store = try GuideStore(path: caches.appendingPathComponent("guide.db").path) }
        catch { NSLog("HouseTV: guide store failed: %@", "\(error)"); store = nil }
    }

    func programmes(provider: String, channels: [Channel], from: Int64, to: Int64) async -> [String: [GuideProgramme]] {
        guard let store else { return [:] }
        let ids = channels.map(\.remoteId)
        let m: [String: [IMDKit.GuideProgramme]] = await Task.detached(priority: .userInitiated) {
            do { return try store.programmes(provider: provider, channels: ids, from: from, to: to) }
            catch { NSLog("HouseTV: guide read failed: %@", "\(error)"); return [:] }
        }.value
        return m.mapValues { $0.map { GuideProgramme(start: $0.start, stop: $0.stop, title: $0.title, desc: $0.desc, episode: $0.episodeNum, ageRating: $0.ageRating) } }
    }

    /// Imports the playlist's guide when it is stale (or `force`), then matches channels to it. A first run adds the
    /// playlist's own guide URLs (Xtream's xmltv.php, an M3U's x-tvg-url) as sources, like ProviderRepository.add.
    func refresh(_ p: Provider, epgUrls: [String], login: Login?, channels: [Channel], settings: AppSettings, force: Bool = false) async {
        guard let store, !running.contains(p.id) else { return }
        running.insert(p.id); updating = true; onChange()
        defer { running.remove(p.id); updating = !running.isEmpty; onChange() }
        let id = p.id
        let days = settings.epgDaysToKeep, past = settings.epgPastDays
        let order = GuideSourceKind.order(settings.guideOrder), borrow = settings.borrowSiblingGuide
        let wanted = p.epgUrls.isEmpty ? epgUrls : p.epgUrls
        await Task.detached(priority: .utility) {
            do {
                var sources = try store.sources(provider: id)
                if sources.isEmpty {
                    for (i, u) in wanted.enumerated() { _ = try store.addSource(provider: id, url: u, priority: i) }
                    _ = try store.installDefaultNameRules(provider: id)
                    sources = try store.sources(provider: id)
                }
                let staleAt = guideNowMs() - 12 * 3_600_000
                if force || sources.contains(where: { ($0.lastFetched ?? 0) < staleAt }) {
                    let got = await EpgImporter(store: store).importAll(provider: id, login: login, daysToKeep: days, pastDays: past)
                    NSLog("HouseTV: guide %@: %@", p.name, got.map { "source \($0.key): \($0.value) programmes" }.joined(separator: ", "))
                    for s in (try? store.sources(provider: id)) ?? [] { NSLog("HouseTV: guide source %lld: %@", s.id, s.lastStatus ?? "-") }
                }
                let r = try await EpgMatcher(store: store).rematch(provider: id, channels: channels, order: order, borrow: borrow,
                                                                  ownUrls: Set(wanted))
                NSLog("HouseTV: guide %@ matched %d, unmatched %d, borrowed %d", p.name, r.matched, r.unmatched, r.borrowed)
            } catch {
                NSLog("HouseTV: guide %@ failed: %@", p.name, "\(error)")
            }
        }.value
    }

    func remove(_ provider: String) {
        do { try store?.removeProvider(provider) } catch { NSLog("HouseTV: guide remove: %@", "\(error)") }
    }
}
