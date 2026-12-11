import Foundation

// The add-playlist flow's non-UI parts (1.1.0 port): the sync's stages (data/repo/CatalogueSync.kt SyncStage), the loading
// screen's lines (ui/PlaylistFlow.kt LoadState), and the languages-and-countries page's options (ui/SetupPages.kt).

/// Where a sync is, for the loading screen; only what the importer knows (`total` nil = not known yet).
public enum SyncStage: Equatable, Sendable {
    case connecting
    case loading(Kind, done: Int? = nil, total: Int? = nil)
    /// `items` nil: this playlist doesn't load that kind.
    case loaded(Kind, items: Int?)
}

/// Reports a sync's stages as CatalogueSync.sync does: the first answer from the provider (its categories; an M3U's whole
/// file) is the connection, so a kind's Loading comes after its categories until then, before them afterwards.
public final class SyncStageReporter: @unchecked Sendable {
    private let report: @Sendable (SyncStage) -> Void
    private let lock = NSLock()
    private var connected = false

    /// Reports Connecting at once.
    public init(_ report: @escaping @Sendable (SyncStage) -> Void) { self.report = report; report(.connecting) }

    /// A kind switched off for this playlist.
    public func off(_ k: Kind) { report(.loaded(k, items: nil)) }
    /// About to ask for `k`'s categories.
    public func willFetch(_ k: Kind) { if lock.withLock({ connected }) { report(.loading(k)) } }
    /// `k`'s categories came: the first answer is the connection.
    public func fetchedCategories(_ k: Kind) {
        let first = lock.withLock { () -> Bool in defer { connected = true }; return !connected }
        if first { report(.loading(k)) }
    }
    public func progress(_ k: Kind, done: Int, total: Int?) { report(.loading(k, done: done, total: total)) }
    public func loaded(_ k: Kind, _ items: Int) { report(.loaded(k, items: items)) }
}

/// A line of the loading screen, in order.
public enum LoadRow: Int, CaseIterable, Comparable, Sendable {
    case connect, channels, movies, series, popular
    public static func < (a: LoadRow, b: LoadRow) -> Bool { a.rawValue < b.rawValue }
}

/// A line of the loading screen: waiting (`startedAt` nil), running, or `finished`.
public struct LoadStep: Equatable, Sendable {
    public var row: LoadRow
    public var startedAt: Int64?
    public var finished = false
    public var done: Int?, total: Int?, count: Int?
    public init(_ row: LoadRow, startedAt: Int64? = nil) { self.row = row; self.startedAt = startedAt }
}

/// The loading screen's lines, as the importer reports them.
public struct LoadState: Equatable, Sendable {
    public var steps: [LoadStep]

    public static func of() -> LoadState { LoadState(steps: LoadRow.allCases.filter { $0 != .popular }.map { LoadStep($0) }) }
    /// A playlist just added: looking for its well-known channels.
    public static func popular(_ now: Int64) -> LoadState { LoadState(steps: [LoadStep(.popular, startedAt: now)]) }

    public subscript(_ r: LoadRow) -> LoadStep? { steps.first { $0.row == r } }

    private func start(_ row: LoadRow, _ now: Int64, _ done: Int? = nil, _ total: Int? = nil) -> LoadState {
        LoadState(steps: steps.map { s in
            var s = s
            if s.row == row { s.startedAt = s.startedAt ?? now; s.done = done; s.total = total }
            else if s.row < row && s.startedAt != nil { s.finished = true }
            return s
        })
    }

    private static func row(_ k: Kind) -> LoadRow { switch k { case .live: .channels; case .movie: .movies; case .series: .series } }

    public func after(_ stage: SyncStage, _ now: Int64) -> LoadState {
        switch stage {
        case .connecting: return start(.connect, now)
        case .loading(let k, let done, let total): return start(Self.row(k), now, done, total)
        case .loaded(let k, let items):
            let r = Self.row(k)
            guard let items else { return LoadState(steps: steps.filter { $0.row != r }) } // not loaded for this playlist
            return LoadState(steps: steps.map { s in var s = s; if s.row == r { s.finished = true; s.count = items }; return s })
        }
    }
}

/// A country a playlist's categories are from (as detectCountry gives it, nil = none detected), with its live channels;
/// `hidden` = all its categories are (Daos.kt CountryCount).
public struct CountryCount: Equatable, Hashable, Sendable {
    public var country: String?
    public var channels: Int
    public var hidden: Bool
    public init(_ country: String?, _ channels: Int, _ hidden: Bool) { self.country = country; self.channels = channels; self.hidden = hidden }
}

/// CategoryDao.countryCounts: every category of every kind by its country (`channels` = its live channels).
public func countryCounts(_ cats: [(name: String, channels: Int, hidden: Bool)]) -> [CountryCount] {
    var order: [String?] = []
    var by: [String?: CountryCount] = [:]
    for c in cats {
        let k = detectCountry(c.name)
        if var e = by[k] { e.channels += c.channels; e.hidden = e.hidden && c.hidden; by[k] = e }
        else { order.append(k); by[k] = CountryCount(k, c.channels, c.hidden) }
    }
    return order.map { by[$0]! }
}

/// A language and its countries, for the chips.
public struct LanguageOption: Equatable, Sendable {
    public var language: String
    public var countries: [CountryCount]
    public var channels: Int { countries.reduce(0) { $0 + $1.channels } }
}

/// The TV's language first, then by channels, what has no language last.
public func languageOptions(_ countries: [CountryCount], tv: String) -> [LanguageOption] {
    var order: [String] = []
    var by: [String: [CountryCount]] = [:]
    for c in countries { let l = languageOf(c.country); if by[l] == nil { order.append(l) }; by[l, default: []].append(c) }
    let opts = order.map { LanguageOption(language: $0, countries: by[$0]!) }
    // Stable: equal ones keep the order they came in, as Kotlin's sortedWith does.
    return opts.enumerated().sorted { a, b in
        let x = a.element, y = b.element
        if (x.language == "Other") != (y.language == "Other") { return y.language == "Other" }
        if (x.language != tv) != (y.language != tv) { return x.language == tv }
        if x.channels != y.channels { return x.channels > y.channels }
        return a.offset < b.offset
    }.map(\.element)
}

/// Select or clear a language: all its countries, unless they all are already. nil stands for "no country".
public func toggled(_ selected: Set<String?>, _ countries: [CountryCount]) -> Set<String?> {
    let cs = Set(countries.map(\.country))
    return cs.isSubset(of: selected) ? selected.subtracting(cs) : selected.union(cs)
}

/// The TV's language as an English name ("English"), the form languageOf returns.
public func tvLanguage(_ locale: Locale = .current) -> String {
    Locale(identifier: "en").localizedString(forLanguageCode: locale.language.languageCode?.identifier ?? "en") ?? "English"
}

/// The first country (with guides) of each language, as Countries.kt lists them: GB for English, SA for Arabic.
private let FIRST_COUNTRY = ["English": "GB", "Arabic": "SA", "French": "FR", "German": "DE", "Spanish": "ES", "Portuguese": "PT",
                             "Italian": "IT", "Dutch": "NL", "Polish": "PL", "Turkish": "TR", "Hindi": "IN", "Urdu": "PK", "Bengali": "BD",
                             "Persian": "IR", "Russian": "RU", "Ukrainian": "UA", "Greek": "GR", "Swedish": "SE", "Norwegian": "NO",
                             "Danish": "DK", "Finnish": "FI", "Romanian": "RO", "Albanian": "AL", "Serbian": "RS", "Croatian": "HR",
                             "Bulgarian": "BG", "Hungarian": "HU", "Czech": "CZ", "Hebrew": "IL", "Chinese": "CN", "Japanese": "JP",
                             "Korean": "KR", "Thai": "TH"]

/// The TV's country (ISO code, as detectCountry): its region setting's, else the first country of its language; nil when
/// neither is known (Countries.kt tvCountry).
public func tvCountry(_ locale: Locale = .current) -> String? {
    if let r = locale.region?.identifier, r.count == 2, r.allSatisfy(\.isLetter) { return r.uppercased() }
    return FIRST_COUNTRY[tvLanguage(locale)]
}

/// The playlist to use after the one in use is deleted (ProviderRepository.remove, 292c146): a playlist before a media
/// server. Android also skips switched-off ones; playlists here can't be switched off.
public func nextInUse(_ providers: [Provider]) -> Provider? { providers.first { !$0.type.mediaServer } ?? providers.first }
