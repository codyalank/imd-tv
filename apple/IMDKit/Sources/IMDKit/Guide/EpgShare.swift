import Foundation

public let EPGSHARE_BASE = "https://epgshare01.online/epgshare01/"

private let ripper = GuideRegex(#"^epg_ripper_([A-Z]{2})(\d*)\.xml\.gz$"#)
private let href = GuideRegex(#"href="([^"]+)""#)

/// Country code → its `epg_ripper_<CC><n>.xml.gz` files, by number. Never the all-countries or regional files.
public func parseEpgShareIndex(_ html: String) -> [String: [String]] {
    let ms = href.allGroups(html).compactMap { $0[1] }.compactMap { ripper.matchEntire($0) }.guideDistinct { $0[0] ?? "" }
    var out: [String: [[String?]]] = [:]
    for m in ms { out[m[1] ?? "", default: []].append(m) }
    return out.mapValues { $0.guideSorted { Int($0[2] ?? "") ?? 0 }.map { $0[0] ?? "" } }
}

/// Our category country → epgshare01's code. SA (our Arabic tag) is left out at the user's request.
public func epgShareCode(_ country: String?) -> String? {
    guard let country, !country.hasPrefix("script:"), !country.hasPrefix("lang:"), country != "SA" else { return nil }
    return country == "GB" ? "UK" : country
}

/// epgshare01 files are open-source; a URL the playlist supplies (`own`) is the playlist's; any other was added by the user.
/// `own` nil = not known (tests, callers without the playlist): every non-epgshare01 source counts as the playlist's.
public func guideKindOf(_ s: EpgSource, own: Set<String>?) -> GuideSourceKind {
    if s.origin == EpgSource.originEpgShare { return .openSource }
    if s.origin != EpgSource.originPlaylist || (own != nil && !own!.contains(s.url)) { return .user }
    return .playlist
}

/// Sources used per Guide source order (spec §5.1): all of the first kind by priority, then the next; `off` URLs are skipped.
public func selectSources(_ sources: [EpgSource], order: [GuideSourceKind], own: Set<String>? = nil, off: Set<String> = []) -> [EpgSource] {
    order.flatMap { k in sources.filter { !off.contains($0.url) && guideKindOf($0, own: own) == k }.guideSorted(by: \.priority) }
}

/// Keeps one EPGSHARE source per epgshare01 file for the given countries (spec §5.2): the countries of the provider's
/// shown categories, or the TV language's countries.
public struct EpgShareSources: Sendable {
    let store: GuideStore
    let fetch: @Sendable (String) async throws -> String

    public init(store: GuideStore, fetch: @escaping @Sendable (String) async throws -> String) {
        self.store = store; self.fetch = fetch
    }

    /// Fetches the index with `http`.
    public init(store: GuideStore, http: HTTP = HTTP()) {
        self.init(store: store) { url in
            guard let u = URL(string: url) else { throw SourceError(.badResponse, "Bad URL") }
            let (data, code) = try await http.data(u)
            guard (200..<300).contains(code) else { throw SourceError(.http(code), "epgshare01: HTTP \(code)") }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Returns the number of epgshare01 sources kept. A failed fetch (or a page listing no files) throws and changes nothing.
    @discardableResult
    public func sync(provider: String, countries: [String?]) async throws -> Int {
        let index = parseEpgShareIndex(try await fetch(EPGSHARE_BASE))
        // Answered with some other page (a block or error page sent as 200): that must not remove every open-source guide
        // and its offset (upstream 6a3ae12).
        if index.isEmpty { throw SourceError(.badResponse, "epgshare01: no guide files listed") }
        let codes = Set(countries.compactMap(epgShareCode)).sorted()
        let wanted = codes.flatMap { index[$0] ?? [] }.map { EPGSHARE_BASE + $0 }
        try store.db.transaction {
            let existing = try store.sources(provider: provider).filter { $0.origin == EpgSource.originEpgShare }
            for s in existing where !wanted.contains(s.url) { try store.removeSourceLocked(s.id) }
            let have = Set(existing.map(\.url))
            for (i, url) in wanted.enumerated() where !have.contains(url) {
                let label = url.components(separatedBy: "epg_ripper_").last.map { $0.split(separator: ".", maxSplits: 1).first.map(String.init) ?? $0 } ?? url
                try store.db.run("INSERT INTO epg_source(provider, url, priority, name, origin) VALUES(?,?,?,?,?)",
                                 [.text(provider), .text(url), .of(i), .text("Open-source " + label), .text(EpgSource.originEpgShare)])
            }
        }
        return wanted.count
    }
}
