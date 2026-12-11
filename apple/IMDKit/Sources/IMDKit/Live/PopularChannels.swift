import Foundation

// 1.1.0 port (setup): data/catalogue/PopularChannels.kt — well-known channels per country (HouseTV/Resources/popular_channels.txt,
// a copy of the Android app's assets/popular_channels.txt), matched to a playlist for "Pick your favourites".

/// The categories of popular_channels.txt, in the order shown.
public enum PopularKind: String, CaseIterable, Comparable, Sendable {
    case ENTERTAINMENT, SPORTS, NEWS, KIDS, MOVIES, DOCUMENTARIES, MUSIC
    public static func < (a: PopularKind, b: PopularKind) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// One line of popular_channels.txt; `logo` is a tv-logos path (`countries/…`).
public final class PopularChannel: Hashable, @unchecked Sendable {
    public let country: String, kind: PopularKind, name: String, keys: [String], logo: String?
    init(country: String, kind: PopularKind, name: String, keys: [String], logo: String?) {
        self.country = country; self.kind = kind; self.name = name; self.keys = keys; self.logo = logo
    }
    public static func == (a: PopularChannel, b: PopularChannel) -> Bool { a === b }
    public func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}

/// A well-known channel the playlist has: its best copy (`channelId` = the channel's remoteId).
public struct PopularPick: Equatable, Sendable {
    public var channelId: String, kind: PopularKind, name: String, logo: String?
    public init(channelId: String, kind: PopularKind, name: String, logo: String?) { self.channelId = channelId; self.kind = kind; self.name = name; self.logo = logo }
}
public struct PopularCountry: Equatable, Sendable {
    public var country: String
    public var picks: [PopularPick]
    public init(country: String, picks: [PopularPick]) { self.country = country; self.picks = picks }
}

/// A channel for `findPopular`; `country` is its category's.
public struct PopularRow: Equatable, Sendable {
    public var id: String, name: String, country: String?
    public init(id: String, name: String, country: String?) { self.id = id; self.name = name; self.country = country }
}

public func parsePopular(_ text: String) -> [PopularChannel] {
    var country = ""
    var out: [PopularChannel] = []
    for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard let c = line.first, c != "#" else { continue }
        if c == "[" { country = line.trimmingCharacters(in: CharacterSet(charactersIn: "[]")); continue }
        let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 4, let kind = PopularKind(rawValue: p[0].uppercased()) else { continue }
        var seen = Set<String>()
        let keys = ([p[1]] + p[2].split(separator: ",", omittingEmptySubsequences: false).map(String.init))
            .compactMap { compactKey($0) }.filter { seen.insert($0).inserted }
        out.append(PopularChannel(country: country, kind: kind, name: p[1], keys: keys, logo: p[3].isEmpty ? nil : "countries/" + p[3]))
    }
    return out
}

/// The `table`'s channels that `rows` (in the playlist's order) has, by country: the TV's country first, then the ones with
/// most matches. A channel's country is its own prefix's ("UK: BBC One"), else its category's. Without one it counts for
/// the TV's country, else for the only country that has such a channel.
public func findPopular(_ rows: [PopularRow], table: [PopularChannel], tvCountry: String?) -> [PopularCountry] {
    var byCountry: [String: [String: PopularChannel]] = [:]
    for c in table { for k in c.keys where byCountry[c.country]?[k] == nil { byCountry[c.country, default: [:]][k] = c } }
    func iso(_ c: String?) -> String? { c.flatMap { $0.contains(":") ? nil : $0 } }
    func unplaced(_ key: String) -> PopularChannel? {
        if let t = tvCountry, let hit = byCountry[t]?[key] { return hit }
        // Short names ("5", "Max") mean too many things elsewhere.
        guard key.count >= 4 else { return nil }
        let hits = byCountry.values.compactMap { $0[key] }
        return hits.count == 1 ? hits[0] : nil
    }
    // The names on every core (47k took 20 s on one of a Chromecast's); the choosing below in the playlist's order.
    var named = [(row: PopularRow, country: String?, key: LogoKey)?](repeating: nil, count: rows.count)
    named.withUnsafeMutableBufferPointer { out in
        let buf = out
        DispatchQueue.concurrentPerform(iterations: rows.count) { i in
            let r = rows[i]
            if isHeaderChannel(r.name) { return }
            let country = iso(detectCountry(r.name)) ?? iso(r.country)
            if let country, byCountry[country] == nil { return }
            if let k = logoKey(r.name) { buf[i] = (r, country, k) }
        }
    }
    var best: [PopularChannel: (rank: Int, id: String)] = [:]
    for n in named {
        guard let (r, country, k) = n else { continue }
        let key = k.key.replacingOccurrences(of: "-", with: "")
        guard let hit = country != nil ? byCountry[country!]?[key] : unplaced(key) else { continue }
        // HD first: 4K copies are the ones a small box can't play.
        let rank = k.quality == "hd" ? 0 : k.quality == nil ? 1 : 2
        if rank < (best[hit]?.rank ?? Int.max) { best[hit] = (rank, r.id) }
    }
    var order: [String] = []
    var by: [String: [PopularPick]] = [:]
    for c in table {
        guard let b = best[c] else { continue }
        if by[c.country] == nil { order.append(c.country) }
        by[c.country, default: []].append(PopularPick(channelId: b.id, kind: c.kind, name: c.name, logo: c.logo))
    }
    return order.enumerated().map { (i: $0.offset, c: PopularCountry(country: $0.element, picks: by[$0.element]!)) }
        .sorted { a, b in
            if (a.c.country == tvCountry) != (b.c.country == tvCountry) { return a.c.country == tvCountry }
            if a.c.picks.count != b.c.picks.count { return a.c.picks.count > b.c.picks.count }
            return a.i < b.i
        }.map(\.c)
}
