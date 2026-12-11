import Foundation
import Network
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

    /// Which sources a refresh imports: `force` all (Update now, a sync), `due` all once one is past Update every (launch,
    /// hourly: Android's periodic job), `overdue` only those past it by an hour (back on screen, #84).
    enum Mode { case force, due, overdue }

    /// Why no refresh is running though one is wanted (#113): nil = none waiting; `waitingForNetwork` = no connection
    /// for 10 s; else the time of the next try after a failed one.
    @Published private(set) var waiting: Int64?
    static let waitingForNetwork: Int64 = 0

    /// One refresh at a time (#76): Update now and an automatic run imported the same guide twice when they overlapped.
    private var tail: Task<Void, Never>?
    private var queued: Set<String> = []
    /// The days kept by the last run, so a queued one knows whether a source imported since still has the right days.
    private var lastDays: (Int, Int)?
    private var retries: [String: Task<Void, Never>] = [:]
    private let network = NetworkWatch()

    /// Imports the playlist's guide per `mode`, then matches channels to it. A first run adds the playlist's own guide URLs
    /// (Xtream's xmltv.php, an M3U's x-tvg-url) as sources, like ProviderRepository.add. `attempt` counts tries after a
    /// failed run.
    func refresh(_ p: Provider, epgUrls: [String], login: Login?, channels: [Channel], settings: AppSettings, force: Bool = false,
                 edits: PlaylistEdits = PlaylistEdits(), mode: Mode? = nil, playlistUrl: String? = nil, attempt: Int = 0) async {
        guard let store, !queued.contains(p.id) else { return } // one waiting behind the running one is enough
        let mode = mode ?? (force ? .force : .due)
        let queuedAt = guideNowMs()
        if mode == .force { retries[p.id]?.cancel(); retries[p.id] = nil }
        queued.insert(p.id)
        let prev = tail
        let run = Task { @MainActor in
            await prev?.value
            self.queued.remove(p.id)
            await self.run(p, store: store, epgUrls: epgUrls, login: login, channels: channels, settings: settings, edits: edits, mode: mode,
                           playlistUrl: playlistUrl, queuedAt: queuedAt, attempt: attempt)
        }
        tail = run
        await run.value
    }

    private func run(_ p: Provider, store: GuideStore, epgUrls: [String], login: Login?, channels: [Channel], settings: AppSettings,
                     edits: PlaylistEdits, mode: Mode, playlistUrl: String?, queuedAt: Int64, attempt: Int) async {
        // #113: no connection: say so after 10 s instead of spinning, and go on when it's back.
        if !network.online {
            let w = Task { @MainActor in try? await Task.sleep(nanoseconds: 10_000_000_000); if !Task.isCancelled { self.waiting = Self.waitingForNetwork } }
            await network.waitOnline()
            w.cancel(); if waiting == Self.waitingForNetwork { waiting = nil }
        }
        running.insert(p.id); updating = true; onChange()
        defer { running.remove(p.id); updating = !running.isEmpty; onChange() }
        let id = p.id
        let days = settings.epgDaysToKeep, past = settings.epgPastDays
        let sameDays = lastDays.map { $0 == (days, past) } ?? false
        lastDays = (days, past)
        let interval = settings.epgUpdateIntervalHours
        let order = GuideSourceKind.order(settings.guideOrder), borrow = settings.borrowSiblingGuide
        let wanted = p.epgUrls.isEmpty ? epgUrls : p.epgUrls
        ownUrls[id] = epgUrls
        let own = epgUrls
        let logoRepo = settings.logoOrder.contains(.OPEN_SOURCE) ? logos : nil
        // Catch-up channels keep their guide as far back as their archive (#75).
        let catchUp: [String: Int] = settings.catchUpOn
            ? Dictionary(channels.compactMap { c in c.archiveDays.flatMap { $0 > 0 ? (c.remoteId, $0) : nil } }, uniquingKeysWith: { a, b in max(a, b) }) : [:]
        // tvOS can end the app mid-import: the run's first start is kept, so the next run skips only what that one imported
        // and carries on instead of starting over (#66).
        let startKey = "guide.runStart.\(id)"
        // One left from long ago (the box was off) is no run to carry on.
        let firstStart = ((UserDefaults.standard.object(forKey: startKey) as? NSNumber)?.int64Value)
            .flatMap { guideNowMs() - $0 < Int64(settings.epgUpdateIntervalHours) * 3_600_000 ? $0 : nil }
        if firstStart == nil { UserDefaults.standard.set(NSNumber(value: guideNowMs()), forKey: startKey) }
        let outcome: (attempted: Int, failed: Int, due: Int) = await Task.detached(priority: .utility) {
            var result = (attempted: 0, failed: 0, due: 0)
            do {
                var sources = try store.sources(provider: id)
                if sources.isEmpty {
                    for (i, u) in wanted.enumerated() { _ = try store.addSource(provider: id, url: u, priority: i) }
                    _ = try store.installDefaultNameRules(provider: id)
                    sources = try store.sources(provider: id)
                }
                let now = guideNowMs()
                let late = sources.filter { GuideRefresh.overdue(lastFetched: $0.lastFetched, now: now, intervalHours: interval) }
                let pastInterval = sources.filter { ($0.lastFetched ?? 0) < now - Int64(interval) * 3_600_000 }
                let due: [EpgSource] = switch mode { case .force: sources; case .due: pastInterval.isEmpty ? [] : sources; case .overdue: late }
                let dueIds = Set(due.map(\.id))
                let skip = { (s: EpgSource) -> Bool in
                    !dueIds.contains(s.id) || GuideRefresh.importedThisRun(lastFetched: s.lastFetched, firstStart: firstStart)
                        || GuideRefresh.importedSince(lastFetched: s.lastFetched, queued: queuedAt, sameDays: sameDays)
                }
                let attempted = sources.filter { !skip($0) }.count
                result.due = due.count
                if attempted > 0 {
                    NSLog("HouseTV: guide refresh %@ started (%@, attempt %ld): %ld of %ld sources", p.name, "\(mode)", attempt + 1, attempted, sources.count)
                    let got = await EpgImporter(store: store).importAll(provider: id, login: login, daysToKeep: days, pastDays: past,
                                                                        playlistUrl: playlistUrl, userAgent: p.userAgent, catchUpDays: catchUp, skip: skip)
                    result.attempted = attempted; result.failed = attempted - got.count
                    NSLog("HouseTV: guide %@: %@", p.name, got.map { "source \($0.key): \($0.value) programmes" }.joined(separator: ", "))
                    for s in (try? store.sources(provider: id)) ?? [] { NSLog("HouseTV: guide source %lld: %@", s.id, s.lastStatus ?? "-") }
                }
                // An overdue run where every due guide failed: nothing new to match.
                if mode == .overdue && result.due > 0 && result.failed == result.due { return result }
                // The user's guide links and offsets (kept with the channel edits, so a purged guide gets them back).
                Self.apply(edits, provider: id, own: own, store: store)
                let r = try await EpgMatcher(store: store).rematch(provider: id, channels: channels, order: order, borrow: borrow,
                                                                  ownUrls: Set(wanted))
                NSLog("HouseTV: guide %@ matched %d, unmatched %d, borrowed %d", p.name, r.matched, r.unmatched, r.borrowed)
                if let logoRepo { _ = try? await logoRepo.refreshBuiltin(provider: id, channels: channels) }
            } catch {
                NSLog("HouseTV: guide %@ failed: %@", p.name, "\(error)")
            }
            return result
        }.value
        let again = mode == .overdue ? GuideRefresh.retryOverdue(failed: outcome.failed, attempt: attempt)
            : GuideRefresh.shouldRetry(attempted: outcome.attempted, failed: outcome.failed) && attempt < 8
        if again {
            // A failed run tries again after a back-off (as WorkManager's retry did); the guide says when (#113).
            let wait = min(GuideRefresh.backoffSeconds(attempt: attempt), 5 * 3600)
            waiting = guideNowMs() + Int64(wait * 1000)
            retries[id]?.cancel()
            retries[id] = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if Task.isCancelled { return }
                self.waiting = nil; self.retries[id] = nil
                await self.refresh(p, epgUrls: epgUrls, login: login, channels: channels, settings: settings, edits: edits, mode: mode,
                                   playlistUrl: playlistUrl, attempt: attempt + 1)
            }
        } else {
            UserDefaults.standard.removeObject(forKey: startKey)
            if retries[id] == nil, waiting != nil, waiting != Self.waitingForNetwork { waiting = nil }
        }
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

    /// A row and what its guide says is on now (#48, "Now: …"), nil when nothing.
    enum Choice { case channel(Channel, String?), source(EpgSourceChannel, String?) }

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
            let donors = guideDonors(ch, withGuide: withGuide, query: query)
            let picks = sourceChannelChoices(target: ch.name, rows: rows, labels: labels, query: query)
            // #48: what each guide says is on now, at the time this channel would show it (its own offset, else the source's).
            let wanted = Set(donors.compactMap { keys[$0.remoteId] } + picks.map { epgChannelKey($0.sourceId, $0.xmltvId) })
            let own = (try? store.channelOffsets(provider: provider))?[ch.remoteId]
            let offsets = Dictionary(sources.map { ($0.id, own ?? $0.offsetMinutes) }, uniquingKeysWith: { a, _ in a })
            var onNow: [String: String] = [:]
            let now = guideNowMs()
            for (off, ks) in Dictionary(grouping: wanted, by: { k in offsets[Int64(k.split(separator: "|").first ?? "") ?? -1] ?? 0 }) {
                let t = now - Int64(off) * 60_000
                for r in (try? store.window(keys: Array(ks), from: t, to: t + 1)) ?? [] where r.start <= t && t < r.stop { onNow[r.channelKey] = r.title }
            }
            return donors.map { Choice.channel($0, keys[$0.remoteId].flatMap { onNow[$0] }) }
                + picks.map { Choice.source($0, onNow[epgChannelKey($0.sourceId, $0.xmltvId)]) }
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

/// Whether the box has a network path, and a wait for one (the guide's "waiting for an internet connection", #113).
@MainActor
final class NetworkWatch {
    private let monitor = NWPathMonitor()
    private(set) var online = true
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.online = up
                if up { let w = self.waiters; self.waiters = []; w.forEach { $0.resume() } }
            }
        }
        monitor.start(queue: DispatchQueue(label: "guide-network"))
    }

    func waitOnline() async {
        if online { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
