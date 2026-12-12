import Foundation
import IMDKit

/// What the loading screen is for (AppViewModel.FormJob). Restore isn't here: tvOS has no backup files to open.
enum FormJob { case add, edit, follow }

/// What an import loaded, for the summary (SyncResult).
struct SetupResult: Equatable { var channels = 0, movies = 0, series = 0, hidden = 0, skipped = 0 }

/// The add / edit playlist flow (AppViewModel.FormState and its import, 1.1.0): `load` while it imports (`busy`), then
/// `countries` to show and `popular` channels to pick favourites from (adding), then `result`. Kept on AppModel: an
/// edit left for Settings goes on in the background, and the form may be opened again for another playlist.
@MainActor
final class SetupFlow: ObservableObject {
    @Published private(set) var busy = false
    @Published var error: String?
    @Published private(set) var load: LoadState?
    @Published private(set) var result: SetupResult?
    @Published private(set) var countries: [CountryCount]?
    @Published private(set) var popular: [PopularCountry]?
    @Published private(set) var favourites = 0
    @Published private(set) var job = FormJob.add
    @Published private(set) var notice: String?
    @Published private(set) var name = ""
    @Published private(set) var m3u = false
    @Published private(set) var guide = true
    private(set) var providerId: String?

    private unowned let app: AppModel
    private var task: Task<Void, Never>?
    /// Which import the screens show: one cancelled may still report for a moment.
    private var run = 0

    init(app: AppModel) { self.app = app }

    /// The form opened (AppViewModel.addPlaylist / editPlaylist): an import left running in the background (an edit)
    /// keeps its progress, as on Android.
    func open(job: FormJob) { if !busy { reset(job: job) } }

    /// Anything left from the last import.
    func reset(job: FormJob = .add) {
        run += 1
        busy = false; error = nil; load = nil; result = nil; countries = nil; popular = nil; favourites = 0
        self.job = job; notice = nil; name = ""; m3u = false; guide = true; providerId = nil
    }

    private func start(_ job: FormJob, name: String, m3u: Bool = false, guide: Bool = true, _ work: @escaping (_ live: @escaping () -> Bool) async -> Void) {
        reset(job: job)
        let r = run
        busy = true; load = .of(); self.name = name; self.m3u = m3u; self.guide = guide
        task = Task { await work { r == self.run } }
    }

    /// The sync's stages, onto the loading screen while `r` is the import shown.
    private func reporter(_ r: Int, count: ((Kind, Int) -> Void)? = nil) -> SyncStageReporter {
        SyncStageReporter { [weak self] s in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.run == r else { return }
                    if case .loaded(let k, let n?) = s { count?(k, n) }
                    self.load = self.load?.after(s, nowMs())
                }
            }
        }
    }

    // MARK: add / edit

    /// A new playlist: imported with the loading screen, then its languages and countries and well-known channels.
    func add(_ p: Provider, _ secret: ProviderSecret) {
        start(.add, name: p.name, m3u: p.type == .m3u) { [self] live in
            let r = run
            guard app.addWithoutSync(p, secret) else { if live() { busy = false; load = nil; error = app.lastError }; return }
            var counts: [Kind: Int] = [:]
            do {
                try await app.syncStaged(p, stages: reporter(r) { counts[$0] = $1 })
                try Task.checkCancellation()
                guard live() else { return }
                let sum = summary(p, counts)
                // tvOS rule kept on purpose (Cody, over Android 1.1.0 keeping it): a playlist that loads nothing is no
                // playlist; it's removed and the form says so, the details kept to correct.
                if sum.channels + sum.movies + sum.series == 0 {
                    app.remove(p)
                    reset(); self.error = S.s("set_tv_nothing_loaded"); return
                }
                providerId = p.id
                result = sum
                busy = false; load = nil
                countries = countryCountsOf(p.id)
                if (countries?.count ?? 0) < 2 { chooseCountries(nil) }
            } catch {
                // Cancelled or failed: no half-added playlist; the details are corrected and sent again.
                app.remove(p)
                guard live(), !(error is CancellationError) else { return }
                NSLog("HouseTV: add %@ playlist failed: %@", p.type.rawValue, "\(error)")
                reset(); self.error = loadError(error)
            }
        }
    }

    /// An edit, imported again; when it no longer loads, the old details are put back. A new name alone needs no import.
    /// Returns false when nothing needs importing (the caller goes back).
    func edit(old: Provider, oldSecret: ProviderSecret?, new: Provider, secret: ProviderSecret) -> Bool {
        var renamed = old; renamed.name = new.name
        if renamed == new, oldSecret == secret { Task { await app.update(new, resync: false) }; return false }
        start(.edit, name: new.name, m3u: new.type == .m3u, guide: app.settings.epgUpdateOnPlaylistChange) { [self] live in
            let r = run
            await app.update(new, secret, resync: false)
            var counts: [Kind: Int] = [:]
            do {
                try await app.syncStaged(new, stages: reporter(r) { counts[$0] = $1 })
                guard live() else { return }
                let sum = summary(new, counts)
                // As before 1.1.0 on tvOS: an edit that loads nothing says so (the playlist itself is kept).
                if sum.channels + sum.movies + sum.series == 0 {
                    reset(job: .edit); self.error = S.s("set_tv_nothing_loaded"); return
                }
                providerId = new.id
                result = sum
                busy = false; load = nil
            } catch {
                await app.update(old, oldSecret, resync: false)
                guard live() else { return }
                NSLog("HouseTV: edit %@ playlist failed: %@", new.type.rawValue, "\(error)")
                reset(job: .edit); self.error = loadError(error) + S.s("set_b_not_saved")
            }
        }
        return true
    }

    /// The stages' counts, else (a report still on its way) what the catalogue holds.
    private func summary(_ p: Provider, _ counts: [Kind: Int]) -> SetupResult {
        let info = try? app.store?.lastSync(provider: p.id)
        func vod(_ k: Kind) -> Int { counts[k] ?? ((try? app.store?.vodCategories(provider: p.id, kind: k)) ?? []).reduce(0) { $0 + $1.count } }
        return SetupResult(channels: counts[.live] ?? info?.channels ?? 0, movies: vod(.movie), series: vod(.series), hidden: 0, skipped: info?.skipped ?? 0)
    }

    /// Android's loadError: a login refused, else what went wrong (a web page says so, #113).
    func loadError(_ e: Error) -> String {
        guard let se = e as? SourceError else { return S.s("set_b_load_failed", e.localizedDescription) }
        switch se.code {
        case .authRejected, .invalidLogin, .account: return S.s("set_b_login_failed", se.message)
        case .webPage: return S.s("set_b_load_failed", S.s("set_b_web_page"))
        default: return S.s("set_b_load_failed", se.message)
        }
    }

    /// The loading screen's Cancel / Back: an add is undone; an edit goes on in the background. Finding well-known
    /// channels (already added): only that is skipped.
    func leave() {
        if job == .edit { return }
        run += 1
        task?.cancel()
        if result != nil { busy = false; load = nil; popular = nil } else { let j = job; reset(job: j) }
    }

    // MARK: countries and favourites

    /// Every category of the playlist by country (CategoryDao.countryCounts), hidden as its edits say.
    private func countryCountsOf(_ id: String) -> [CountryCount] {
        guard let store = app.store else { return [] }
        let e = app.edits.edits(id)
        let live = (try? store.channels(provider: id, category: nil)) ?? []
        var per: [String: Int] = [:]
        for c in live { per[c.categoryRemoteId ?? "", default: 0] += 1 }
        var cats: [(name: String, channels: Int, hidden: Bool)] = ((try? store.liveCategories(provider: id)) ?? [])
            .map { ($0.name, per[$0.remoteId] ?? 0, e.isCategoryHidden(.live, $0.remoteId)) }
        for k in [Kind.movie, .series] {
            cats += ((try? store.vodCategories(provider: id, kind: k)) ?? []).map { ($0.name, 0, e.isCategoryHidden(k, $0.remoteId)) }
        }
        return countryCounts(cats)
    }

    /// The new playlist's countries to show (nil = as they are), `matchTv` = also the "Match TV language" setting, for
    /// categories added later; then its well-known channels. Only changed ones are written, so one hidden by a rule stays.
    func chooseCountries(_ shown: Set<String?>?, matchTv: Bool = false) {
        guard let id = providerId else { return }
        let changed = (countries ?? []).filter { c in shown.map { $0.contains(c.country) == c.hidden } ?? false }
        if matchTv { app.updateSettings { $0.matchTvLanguage = true } }
        if !changed.isEmpty, let store = app.store {
            let hide = Dictionary(changed.map { ($0.country ?? "\u{0}", !$0.hidden) }, uniquingKeysWith: { a, _ in a })
            var cats: [(Kind, String, String)] = ((try? store.liveCategories(provider: id)) ?? []).map { (.live, $0.remoteId, $0.name) }
            for k in [Kind.movie, .series] { cats += ((try? store.vodCategories(provider: id, kind: k)) ?? []).map { (k, $0.remoteId, $0.name) } }
            var e = app.edits.edits(id)
            for (k, r, n) in cats { if let h = hide[detectCountry(n) ?? "\u{0}"] { e.setCategoriesHidden(k, [r], h) } }
            app.edits.set(id, e)
            if let i = app.providers.firstIndex(where: { $0.id == id }) { app.select(app.providers[i]) } // screens reload
        }
        let none = result?.channels == 0
        countries = nil
        busy = true; load = .popular(nowMs())
        let r = run
        task = Task { [self] in
            let rows = none ? [] : popularRows(id)
            let tv = tvCountry()
            let found = await Task.detached(priority: .userInitiated) { () -> [PopularCountry] in
                guard let t = Self.table() else { return [] }
                return findPopular(rows, table: t, tvCountry: tv)
            }.value
            guard r == run else { return }
            busy = false; load = nil
            popular = found.isEmpty ? nil : found
        }
    }

    /// Visible channels in visible (or no) categories, in the playlist's order (ChannelDao.popularRows).
    private func popularRows(_ id: String) -> [PopularRow] {
        guard let store = app.store else { return [] }
        let e = app.edits.edits(id)
        let cats = (try? store.liveCategories(provider: id)) ?? []
        let order = Dictionary(cats.enumerated().map { ($1.remoteId, $0) }, uniquingKeysWith: { a, _ in a })
        let names = Dictionary(cats.map { ($0.remoteId, $0.name) }, uniquingKeysWith: { a, _ in a })
        let chans = ((try? store.channels(provider: id, category: nil)) ?? []).enumerated()
            .filter { !e.hidden.contains($0.element.remoteId) && !($0.element.categoryRemoteId.map { e.isCategoryHidden(.live, $0) } ?? false) }
            .sorted { (order[$0.element.categoryRemoteId ?? ""] ?? -1, $0.offset) < (order[$1.element.categoryRemoteId ?? ""] ?? -1, $1.offset) }
        return chans.map { PopularRow(id: $0.element.remoteId, name: $0.element.name, country: $0.element.categoryRemoteId.flatMap { names[$0] }.flatMap(detectCountry)) }
    }

    /// popular_channels.txt, read once.
    nonisolated static func table() -> [PopularChannel]? {
        tableLock.withLock {
            if let t = tableCache { return t }
            guard let url = Bundle.main.url(forResource: "popular_channels", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { NSLog("HouseTV: popular_channels.txt missing"); return nil }
            tableCache = parsePopular(text)
            return tableCache
        }
    }
    nonisolated(unsafe) private static var tableCache: [PopularChannel]?
    nonisolated private static let tableLock = NSLock()

    /// The favourites picked for a new playlist, in the order shown, after any it has.
    func pickFavourites(_ channels: [String]) {
        guard let id = providerId else { return }
        for ch in channels { let k = UserStore.key(id, ch); if !app.user.isFavourite(k) { app.user.toggleFavourite(k) } }
        popular = nil; favourites = channels.count
    }

    // MARK: first run: sync as follower

    /// This box was just paired: copies its master with the loading screen. Nothing loaded (a wrong login there): back to
    /// the page, with nothing half added and the role off again.
    func follow() {
        start(.follow, name: "") { [self] live in
            let r = run
            var counts: [Kind: Int] = [:]
            app.mirrorStages = { [weak self] p in
                guard let self, self.run == r else { return nil }
                self.name = p.name; self.m3u = p.type == .m3u; self.load = .of()
                return self.reporter(r) { counts[$0, default: 0] += $1 }
            }
            await app.boxSync.pull(force: true)
            app.mirrorStages = nil
            let problem = app.boxSync.problem
            guard live(), !Task.isCancelled else { await undoFollow(); return }
            if counts.isEmpty {
                await undoFollow()
                reset(job: .follow); error = problem ?? S.s("pl_nothing_added")
            } else {
                result = SetupResult(channels: counts[.live] ?? 0, movies: counts[.movie] ?? 0, series: counts[.series] ?? 0)
                notice = problem
                busy = false; load = nil
            }
        }
    }

    private func undoFollow() async {
        for p in app.providers { app.remove(p) }
        await app.boxSync.setRole(.OFF)
    }

    /// Cancelling a copy: undone at once (the pull itself may still finish in the background).
    func cancelFollow() { if job == .follow { app.mirrorStages = nil; Task { await undoFollow() } } }
}
