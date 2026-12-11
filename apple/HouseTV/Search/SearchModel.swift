import SwiftUI
import IMDKit

// Port of data/search (SearchMatch.kt, SearchRepository.kt) and ui/search/SearchViewModel.kt: universal search over the
// active playlist's visible channels, its movies and series, and the TV guide.

/// NFKC (small-letter tags ᴴᴰ ³⁸⁴⁰ᴾ become HD 3840P) then lower case. Accents stay: `tele` doesn't find `Télé`.
func foldForSearch(_ s: String) -> String { s.precomposedStringWithCompatibilityMapping.lowercased() }

/// Folded words of the query; empty for a blank query (which searches nothing).
func searchWords(_ q: String) -> [String] { foldForSearch(q).split(whereSeparator: { $0.isWhitespace }).map(String.init) }

/// Every word appears somewhere in `folded`, in any order.
func matchesAll(_ folded: String, _ words: [String]) -> Bool { words.allSatisfy { folded.contains($0) } }

/// Names starting with the first word first, then by folded name, then by number (none last).
func rankHits<T>(_ hits: [(item: T, folded: String, number: Int?)], _ words: [String]) -> [T] {
    let first = words.first ?? ""
    return hits.enumerated().sorted { a, b in
        let (x, y) = (a.element, b.element)
        let xs = x.folded.hasPrefix(first), ys = y.folded.hasPrefix(first)
        if xs != ys { return xs }
        if x.folded != y.folded { return x.folded < y.folded }
        let xn = x.number ?? Int.max, yn = y.number ?? Int.max
        if xn != yn { return xn < yn }
        return a.offset < b.offset
    }.map(\.element.item)
}

struct SearchSection<T> {
    var items: [T]
    var total: Int
    static var empty: SearchSection<T> { SearchSection(items: [], total: 0) }
}

/// A guide search result: a programme (on the channel's clock) and the channel showing it.
struct GuideHit: Hashable {
    let ch: LiveChannel
    let p: GuideProgramme
}

struct SearchResults {
    var channels: SearchSection<LiveChannel>
    var movies: SearchSection<VodTitle>
    var series: SearchSection<VodTitle>
    static let empty = SearchResults(channels: .empty, movies: .empty, series: .empty)
}

struct GuideResults {
    var today: SearchSection<GuideHit>
    var later: SearchSection<GuideHit>
    static let empty = GuideResults(today: .empty, later: .empty)
}

/// `hits` (soonest first) split at the end of `now`'s day, at most `cap` shown in each.
func guideResults(_ hits: [GuideHit], now: Int64, cap: Int = 50) -> GuideResults {
    let cal = Calendar.current
    let day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(now) / 1000))
    let midnight = Int64((cal.date(byAdding: .day, value: 1, to: day) ?? day).timeIntervalSince1970 * 1000)
    let today = hits.filter { $0.p.start < midnight }, later = hits.filter { $0.p.start >= midnight }
    return GuideResults(today: SearchSection(items: Array(today.prefix(cap)), total: today.count),
                        later: SearchSection(items: Array(later.prefix(cap)), total: later.count))
}

/// The Search tab's data and its focus (kept across full screen and detail, like the activity-long SearchViewModel).
@MainActor
final class SearchModel: ObservableObject {
    static let shared = SearchModel()

    @Published var query = ""
    /// nil = nothing searched.
    @Published private(set) var results: SearchResults?
    /// Guide (EPG) matches, split at midnight; its own task, so the slower guide never holds up the rest.
    @Published private(set) var guide: GuideResults?
    /// Catch-up matches (#75), newest first; empty with catch-up off.
    @Published private(set) var past: SearchSection<GuideHit>?

    /// Focus: -1 = the field, 0 channels, 1 movies, 2 series, 3 guide today, 4 guide later, 5 catch-up.
    @Published var section = -1
    @Published var cols: [Int: Int] = [:]
    @Published var rowScroll: [Int: CGFloat] = [:]
    /// The result opened last (section, index), focused again on return from full screen or detail; nil = a fresh visit.
    var returnTo: (Int, Int)?
    /// The keyboard closed with a query: focus drops to the first result once there is one.
    var dropToResults = false

    private var guideTask: Task<Void, Never>?
    private struct Entry { let ch: LiveChannel; let folded: String }
    private var index: (key: String, entries: [Entry])?

    static let cap = 50

    /// The playlist's searchable channels (not hidden, not in a hidden category, no "####" header rows), folded once.
    private func channelIndex(_ app: AppModel, _ live: LiveModel, _ p: Provider, _ store: CatalogueStore) -> [Entry] {
        let key = "\(p.id)|\(app.revision)|\(app.edits.revision)|\(app.settings.hideHeaderChannels)|\(app.settings.mergeChannels)|\(app.settings.removeNameSymbols)"
        if let index, index.key == key { return index.entries }
        // Hidden channels, channels in a hidden category, ones merged into another and "####" rows are left out.
        let all = live.catalogue(p.id)?.listed ?? []
        let entries: [Entry] = all.compactMap { c in
            if isHeaderChannel(c.name) { return nil }
            let ch = live.liveChannel(p.id, c)
            // Shown name first (ranking reads its start), then the provider name so a renamed channel still matches.
            return Entry(ch: ch, folded: foldForSearch(ch.name) + " " + foldForSearch(c.name))
        }
        index = (key, entries)
        return entries
    }

    /// Builds the channel index while the user starts typing.
    func warm(_ app: AppModel, _ live: LiveModel) {
        guard let p = app.current, let store = app.store else { return }
        _ = channelIndex(app, live, p, store)
    }

    private func vod(_ store: CatalogueStore, _ provider: String, _ kind: Kind, _ words: [String]) -> SearchSection<VodTitle> {
        // SQLite LIKE folds ASCII case only: the longest word narrows in SQL, every word (and non-ASCII case) is checked here.
        guard let longest = words.max(by: { $0.count < $1.count }) else { return .empty }
        let rows = (try? store.searchVod(provider: provider, kind: kind, category: nil, longest, limit: 100_000)) ?? []
        let hits = rows.map { (item: $0, folded: foldForSearch($0.name), number: Int?.none) }.filter { matchesAll($0.folded, words) }
        let ranked = rankHits(hits, words)
        return SearchSection(items: Array(ranked.prefix(Self.cap)), total: ranked.count)
    }

    /// Runs `query` now (the tvOS keyboard hands over the whole text at once, so there is nothing to debounce).
    func run(_ app: AppModel, _ live: LiveModel) {
        guideTask?.cancel()
        let words = searchWords(query)
        guard !words.isEmpty else { results = nil; guide = nil; past = nil; cols = [:]; rowScroll = [:]; return }
        guard let p = app.current, let store = app.store else { results = .empty; guide = .empty; past = .empty; return }
        let entries = channelIndex(app, live, p, store)
        let ch = rankHits(entries.filter { matchesAll($0.folded, words) }.map { (item: $0.ch, folded: $0.folded, number: $0.ch.number) }, words)
        results = SearchResults(channels: SearchSection(items: Array(ch.prefix(Self.cap)), total: ch.count),
                                movies: vod(store, p.id, .movie, words), series: vod(store, p.id, .series, words))
        clamp()
        guideSearch(app, p, entries, words)
        maybeDrop()
    }

    /// Programmes not yet ended whose title has every word, on the searchable channels, soonest first (at most 300). A
    /// programme shown by several channels (HD and SD) lists once, on the first of them in the playlist's order.
    private func guideSearch(_ app: AppModel, _ p: Provider, _ entries: [Entry], _ words: [String]) {
        guard let gstore = app.guide.store, let longest = words.max(by: { $0.count < $1.count }) else {
            guide = .empty; maybeDrop(); dropToResults = false; return
        }
        let ids = entries.map(\.ch.ch.remoteId)
        let byId = Dictionary(entries.map { ($0.ch.ch.remoteId, $0.ch) }, uniquingKeysWith: { a, _ in a })
        let order = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let pid = p.id, now = nowMs()
        guideTask = Task {
            let raw: [GuideSearchHit] = await Task.detached(priority: .userInitiated) {
                do { return try gstore.search(provider: pid, channels: ids, text: longest, now: now, limit: 3000) }
                catch { NSLog("HouseTV: guide search failed: %@", "\(error)"); return [] }
            }.value
            if Task.isCancelled { return }
            // 1.1.0 port (guide): catch-up (#75): programmes that are over, still in their channel's archive.
            let archive = catchUpOn ? entries.filter { $0.ch.hasCatchUp } : []
            let days = Dictionary(archive.map { ($0.ch.ch.remoteId, Int64($0.ch.ch.archiveDays ?? 0)) }, uniquingKeysWith: { a, _ in a })
            let pastRaw: [GuideSearchHit] = archive.isEmpty ? [] : await Task.detached(priority: .userInitiated) {
                let from = now - (days.values.max() ?? 0) * 86_400_000
                do { return try gstore.searchPast(provider: pid, channels: Array(days.keys), text: longest, from: from, now: now) }
                catch { NSLog("HouseTV: catch-up search failed: %@", "\(error)"); return [] }
            }.value
            if Task.isCancelled { return }
            // One result per programme: the channel (HD, SD…) keeping it longest.
            var keep: [String: GuideSearchHit] = [:]
            for h in pastRaw where matchesAll(foldForSearch(h.programme.title), words) && h.programme.start >= now - (days[h.channelId] ?? 0) * 86_400_000 {
                let k = "\(h.programme.start)|\(h.programme.title)"
                if let b = keep[k], (days[b.channelId] ?? 0) >= (days[h.channelId] ?? 0) { continue }
                keep[k] = h
            }
            let pastHits = keep.values.sorted { $0.programme.start > $1.programme.start }.compactMap { h -> GuideHit? in
                guard let ch = byId[h.channelId] else { return nil }
                let g = h.programme
                return GuideHit(ch: ch, p: GuideProgramme(start: g.start, stop: g.stop, title: g.title, desc: g.desc, episode: g.episodeNum, ageRating: g.ageRating))
            }
            self.past = SearchSection(items: Array(pastHits.prefix(Self.cap)), total: pastHits.count)
            var best: [String: GuideSearchHit] = [:]
            for h in raw where h.programme.stop > now && matchesAll(foldForSearch(h.programme.title), words) {
                let k = "\(h.programme.start)|\(h.programme.stop)|\(h.programme.title)"
                if let b = best[k], (order[b.channelId] ?? .max) <= (order[h.channelId] ?? .max) { continue }
                best[k] = h
            }
            let hits = best.values.sorted {
                $0.programme.start != $1.programme.start ? $0.programme.start < $1.programme.start : (order[$0.channelId] ?? .max) < (order[$1.channelId] ?? .max)
            }.prefix(300).compactMap { h -> GuideHit? in
                guard let ch = byId[h.channelId] else { return nil }
                let g = h.programme
                return GuideHit(ch: ch, p: GuideProgramme(start: g.start, stop: g.stop, title: g.title, desc: g.desc, episode: g.episodeNum, ageRating: g.ageRating))
            }
            self.guide = guideResults(hits, now: now)
            self.clamp()
            self.maybeDrop()
            self.dropToResults = false // everything is in: nothing found leaves focus on the field
        }
    }

    // MARK: focus

    func count(_ s: Int) -> Int {
        switch s {
        case 0: return results?.channels.items.count ?? 0
        case 1: return results?.movies.items.count ?? 0
        case 2: return results?.series.items.count ?? 0
        case 3: return results == nil ? 0 : guide?.today.items.count ?? 0
        case 4: return results == nil ? 0 : guide?.later.items.count ?? 0
        case 5: return results == nil ? 0 : past?.items.count ?? 0
        default: return 0
        }
    }

    var firstNonEmpty: Int? { (0...5).first { count($0) > 0 } }

    /// After a new result set: focus stays on something that exists.
    private func clamp() {
        for s in 0...5 { if let c = cols[s], c >= count(s) { cols[s] = max(0, count(s) - 1) } }
        if section >= 0 && count(section) == 0 { section = firstNonEmpty ?? -1 }
    }

    private func maybeDrop() {
        guard dropToResults, section == -1, let f = firstNonEmpty else { return }
        dropToResults = false
        section = f; cols[f] = 0; rowScroll[f] = 0
    }
}
