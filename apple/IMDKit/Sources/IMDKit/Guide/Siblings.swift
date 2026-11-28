import Foundation

/// Swift `Channel`s have no database row id; where the Kotlin code ranks by `ChannelEntity.id` (insertion = playlist
/// order) these functions use the order of the list they are given, so pass channels in playlist order.

private struct SiblingKey: Hashable { let key: String; let country: String? }

/// Spec §5.3: each channel without a link takes the link of a same-name channel (logo key: no country prefix,
/// quality or encoding tags) in the same category country. Donors are only channels already linked in `links`,
/// so borrowed links never donate. Donor: a manual link first, else the earliest channel. Returns new automatic links.
/// `countryOf` gives the channel's category country; nil (a mixed category like "SPORTS") falls back to the name's prefix.
public func borrowSiblings(_ channels: [Channel], countryOf: (Channel) -> String?, links: [EpgLink]) -> [EpgLink] {
    let byChannel = Dictionary(links.map { ($0.channelId, $0) }, uniquingKeysWith: { _, b in b })
    var keyOf: [String: String] = [:], country: [String: String] = [:]
    for c in channels {
        keyOf[c.remoteId] = logoKey(c.name)?.key
        country[c.remoteId] = countryOf(c) ?? GuideCountries.detect(c.name)
    }
    var groups: [SiblingKey: [Channel]] = [:], groupOrder: [SiblingKey] = []
    for c in channels {
        guard let l = byChannel[c.remoteId], !l.isNoGuide, let k = keyOf[c.remoteId] else { continue }
        let g = SiblingKey(key: k, country: country[c.remoteId])
        if groups[g] == nil { groupOrder.append(g) }
        groups[g, default: []].append(c)
    }
    var donors: [SiblingKey: EpgLink] = [:]
    for (g, cs) in groups {
        let donor = cs.first { byChannel[$0.remoteId]!.manual } ?? cs[0]
        donors[g] = byChannel[donor.remoteId]
    }
    return channels.compactMap { c in
        if byChannel[c.remoteId] != nil { return nil }
        guard let k = keyOf[c.remoteId], let d = donors[SiblingKey(key: k, country: country[c.remoteId])] else { return nil }
        return EpgLink(channelId: c.remoteId, sourceId: d.sourceId, xmltvId: d.xmltvId, manual: false)
    }
}

/// Same-name (logo key) channels with a guide, in list order: the slow part of `guideDonors`, worked out once per picker.
public func guideSiblings(_ target: Channel, withGuide: [Channel]) -> [Channel] {
    guard let key = logoKey(target.name)?.key else { return [] }
    return withGuide.filter { $0.remoteId != target.remoteId && logoKey($0.name)?.key == key }
}

/// "Use guide from…" (spec §5.4): same-name channels first, then channels whose name has every word of `query`, by name.
public func guideDonors(_ target: Channel, withGuide: [Channel], query: String, limit: Int = 50, siblings: [Channel]? = nil) -> [Channel] {
    let siblings = siblings ?? guideSiblings(target, withGuide: withGuide)
    let others = withGuide.filter { $0.remoteId != target.remoteId }
    let words = queryWords(query)
    let found = words.isEmpty ? [] : others.filter { c in let n = c.name.lowercased(); return words.allSatisfy { n.contains($0) } }.guideSorted(by: \.name)
    return Array((siblings + found).guideDistinct(by: \.remoteId).prefix(limit))
}

private func queryWords(_ q: String) -> [String] {
    q.lowercased().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// An XMLTV channel in one of Your EPG sources, offered by "Use guide from…"; `source` is the source's shown name.
public struct EpgSourceChannel: Equatable, Hashable, Sendable {
    public var sourceId: Int64
    public var xmltvId: String
    public var name: String
    public var source: String
    public init(sourceId: Int64, xmltvId: String, name: String, source: String) {
        self.sourceId = sourceId; self.xmltvId = xmltvId; self.name = name; self.source = source
    }
}

private struct SourceXmltv: Hashable { let sourceId: Int64; let xmltvId: String }

/// "Use guide from…" rows from Your EPG sources (`rows` in source priority order, `labels` by source id): with no `query`
/// the channels named like `target` (logo key, as `guideSiblings`), else those with every word of it, by name.
/// One row per (source, xmltv id), under its first matching display name.
public func sourceChannelChoices(target: String, rows: [EpgChannelRow], labels: [Int64: String], query: String, limit: Int = 50) -> [EpgSourceChannel] {
    let words = queryWords(query)
    let hits: [EpgChannelRow]
    if words.isEmpty {
        guard let key = logoKey(target)?.key else { return [] }
        hits = rows.filter { logoKey($0.displayName)?.key == key }
    } else {
        hits = rows.filter { r in let n = r.displayName.lowercased(); return words.allSatisfy { n.contains($0) } }.guideSorted { $0.displayName.lowercased() }
    }
    return hits.guideDistinct { SourceXmltv(sourceId: $0.sourceId, xmltvId: $0.xmltvId) }.prefix(limit)
        .map { EpgSourceChannel(sourceId: $0.sourceId, xmltvId: $0.xmltvId, name: $0.displayName, source: labels[$0.sourceId] ?? "") }
}
