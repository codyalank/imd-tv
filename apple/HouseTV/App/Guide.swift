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
    /// tv-logos matching and Change logo's candidates.
    let logos: LogoRepository?
    /// Each playlist's own guide addresses (its "own:N" sources in a backup), as the last refresh saw them.
    private var ownUrls: [String: [String]] = [:]

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        do { store = try GuideStore(path: caches.appendingPathComponent("guide.db").path) }
        catch { NSLog("HouseTV: guide store failed: %@", "\(error)"); store = nil }
        // 1.1.0 port (setup): only the chosen countries' lists (Settings › Channel logos › Open-source logos).
        logos = store.map { LogoRepository(store: $0, dir: caches.appendingPathComponent("logos"), tvCountry: { tvCountry() },
                                           chosen: { await OpenLogos.chosen() }, playlistCountries: { await OpenLogos.playlistCountries($0) }) }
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
    func refresh(_ p: Provider, epgUrls: [String], login: Login?, channels: [Channel], settings: AppSettings, force: Bool = false,
                 edits: PlaylistEdits = PlaylistEdits()) async {
        guard let store, !running.contains(p.id) else { return }
        running.insert(p.id); updating = true; onChange()
        defer { running.remove(p.id); updating = !running.isEmpty; onChange() }
        let id = p.id
        let days = settings.epgDaysToKeep, past = settings.epgPastDays
        let order = GuideSourceKind.order(settings.guideOrder), borrow = settings.borrowSiblingGuide
        let wanted = p.epgUrls.isEmpty ? epgUrls : p.epgUrls
        ownUrls[id] = epgUrls
        let own = epgUrls
        let logoRepo = settings.logoOrder.contains(.OPEN_SOURCE) ? logos : nil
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
                // The user's guide links and offsets (kept with the channel edits, so a purged guide gets them back).
                Self.apply(edits, provider: id, own: own, store: store)
                let r = try await EpgMatcher(store: store).rematch(provider: id, channels: channels, order: order, borrow: borrow,
                                                                  ownUrls: Set(wanted))
                NSLog("HouseTV: guide %@ matched %d, unmatched %d, borrowed %d", p.name, r.matched, r.unmatched, r.borrowed)
                if let logoRepo { _ = try? await logoRepo.refreshBuiltin(provider: id, channels: channels) }
            } catch {
                NSLog("HouseTV: guide %@ failed: %@", p.name, "\(error)")
            }
        }.value
    }

    /// Manual links and channel offsets from `edits` into the store: missing or different ones are written, manual links
    /// and offsets the edits no longer have are dropped.
    nonisolated static func apply(_ edits: PlaylistEdits, provider id: String, own: [String], store: GuideStore) {
        do {
            let sources = try store.sources(provider: id)
            let byUrl = Dictionary(sources.map { ($0.url, $0.id) }, uniquingKeysWith: { a, _ in a })
            let have = Dictionary(try store.links(provider: id).filter(\.manual).map { ($0.channelId, $0) }, uniquingKeysWith: { a, _ in a })
            for (ch, l) in edits.guideLinks {
                if l.isNoGuide { if have[ch].map({ !$0.xmltvId.isEmpty }) ?? true { try store.setNoGuide(provider: id, channel: ch) }; continue }
                let url = l.source.hasPrefix("own:") ? Int(l.source.dropFirst(4)).flatMap { own.indices.contains($0) ? own[$0] : nil } : l.source
                guard let url, let sid = byUrl[url] else { continue } // a guide this box hasn't listed yet: a later refresh
                if have[ch]?.sourceId != sid || have[ch]?.xmltvId != l.xmltvId { try store.setManualLink(provider: id, channel: ch, sourceId: sid, xmltvId: l.xmltvId) }
            }
            for ch in have.keys where edits.guideLinks[ch] == nil { try store.deleteLink(provider: id, channel: ch) }
            let offsets = try store.channelOffsets(provider: id)
            for (ch, m) in edits.offsets where offsets[ch] != m { try store.setChannelOffset(provider: id, channel: ch, minutes: m) }
            for ch in offsets.keys where edits.offsets[ch] == nil { try store.setChannelOffset(provider: id, channel: ch, minutes: nil) }
        } catch { NSLog("HouseTV: guide edits not applied: %@", "\(error)") }
    }

    // MARK: Guide options (Use guide from…, Remove guide, guide time offset)

    enum Choice { case channel(Channel), source(EpgSourceChannel) }

    func link(_ provider: String, _ channel: String) -> EpgLink? { try? store?.link(provider: provider, channel: channel) }

    /// A source as a backup names it: "own:N" for the playlist's own guide N, else its address.
    private func sourceRef(_ provider: String, _ sourceId: Int64) -> String? {
        guard let src = (try? store?.source(id: sourceId)) ?? nil else { return nil }
        let url = src.url
        if let i = ownUrls[provider]?.firstIndex(of: url) { return "own:\(i)" }
        return url
    }

    /// Playlist channels with a guide still to come (same-name ones first), then channels of the playlist's guides.
    func choices(_ provider: String, for ch: Channel, query: String, channels: [Channel]) async -> [Choice] {
        guard let store else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let live = (try? store.liveKeys(now: guideNowMs())) ?? []
            let keys = Dictionary(((try? store.links(provider: provider)) ?? []).map { ($0.channelId, epgChannelKey($0.sourceId, $0.xmltvId)) }, uniquingKeysWith: { a, _ in a })
            let useful = { (k: String?) -> Bool in k != nil && k != keys[ch.remoteId] && live.contains(k!) }
            let withGuide = channels.filter { useful(keys[$0.remoteId]) }
            let sources = (try? store.sources(provider: provider)) ?? []
            let rows = sources.flatMap { (try? store.epgChannels(sourceId: $0.id)) ?? [] }.filter { useful(epgChannelKey($0.sourceId, $0.xmltvId)) }
            let labels = Dictionary(sources.map { ($0.id, $0.name ?? URL(string: $0.url)?.host ?? $0.url) }, uniquingKeysWith: { a, _ in a })
            return guideDonors(ch, withGuide: withGuide, query: query).map { Choice.channel($0) }
                + sourceChannelChoices(target: ch.name, rows: rows, labels: labels, query: query).map { Choice.source($0) }
        }.value
    }

    /// A manual link the matcher never touches; kept in the edits too.
    func useGuide(_ provider: String, _ channel: String, sourceId: Int64, xmltvId: String, edits: EditsStore) {
        try? store?.setManualLink(provider: provider, channel: channel, sourceId: sourceId, xmltvId: xmltvId)
        if let ref = sourceRef(provider, sourceId) { edits.update(provider) { $0.guideLinks[channel] = GuideLinkEdit(source: ref, xmltvId: xmltvId) } }
        onChange()
    }

    func useGuide(_ provider: String, _ channel: String, from donor: String, edits: EditsStore) {
        guard let l = link(provider, donor), !l.xmltvId.isEmpty else { return }
        useGuide(provider, channel, sourceId: l.sourceId, xmltvId: l.xmltvId, edits: edits)
    }

    /// #54 Remove guide.
    func removeGuide(_ provider: String, _ channel: String, edits: EditsStore) {
        try? store?.setNoGuide(provider: provider, channel: channel)
        edits.update(provider) { $0.guideLinks[channel] = .noGuide }
        onChange()
    }

    /// Use automatic guide: the link goes; the caller rematches.
    func useAutomatic(_ provider: String, _ channel: String, edits: EditsStore) {
        try? store?.deleteLink(provider: provider, channel: channel)
        edits.update(provider) { $0.guideLinks[channel] = nil }
    }

    /// The channel's own guide offset (nil = the source's).
    func setOffset(_ provider: String, _ channel: String, _ minutes: Int?, edits: EditsStore) {
        try? store?.setChannelOffset(provider: provider, channel: channel, minutes: minutes)
        edits.update(provider) { $0.offsets[channel] = minutes }
        onChange()
    }

    func remove(_ provider: String) {
        do { try store?.removeProvider(provider) } catch { NSLog("HouseTV: guide remove: %@", "\(error)") }
    }
}
