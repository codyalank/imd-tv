import Foundation

/// Resolves each channel's EPG link (spec §4.4), first hit wins: manual link (never touched) → exact tvg-id across
/// sources by priority → names across sources by priority (exact, then rule-normalised, then compact logo key) → a
/// one-letter spelling difference. Among the hits, the first whose guide is still on air wins (a guide that has run out
/// gives way to a later source that still has one). Auto links are rewritten on every run.
public struct EpgMatcher: Sendable {
    let store: GuideStore
    let now: @Sendable () -> Int64

    public init(store: GuideStore, now: @escaping @Sendable () -> Int64 = guideNowMs) { self.store = store; self.now = now }

    /// - Parameters:
    ///   - channels: the provider's live channels, in playlist order (`Channel.remoteId` is the link's channel id).
    ///   - order: Guide source order (settings `guideOrder`).
    ///   - borrow: settings `borrowSiblingGuide`: unlinked channels take a same-name sibling's guide.
    ///   - off: source URLs turned off in EPG sources.
    ///   - ownUrls: the guide URLs the playlist supplies, which tell Playlist from Your EPG sources; nil = all Playlist.
    ///   - countryOf: the channel's category country (ISO code), for sibling borrowing.
    @discardableResult
    public func rematch(provider: String, channels: [Channel], order: [GuideSourceKind] = GuideSourceKind.defaultOrder,
                        borrow: Bool = true, off: Set<String> = [], ownUrls: Set<String>? = nil,
                        countryOf: @escaping (Channel) -> String? = { _ in nil }) async throws -> EpgMatchResult {
        try await GuideWork.run { [self] in
            try rematchNow(provider: provider, channels: channels, order: order, borrow: borrow, off: off, ownUrls: ownUrls, countryOf: countryOf)
        }
    }

    private struct Candidate { let xmltvId: String; let plusOne: Bool }

    private final class NameIndex {
        let sourceId: Int64
        var exact: [String: String] = [:]
        var ruled: [String: [Candidate]] = [:]
        /// Last resort: number words as digits, tags and spacing ignored (open-source files name channels differently).
        var compact: [String: String] = [:]
        /// Built on first use: most channels match before it.
        lazy var near: NearKeys<String> = NearKeys(compact)
        init(_ id: Int64) { sourceId = id }
    }

    private struct NameKeys {
        let exact: String, ruled: String?, plusOne: Bool, compact: String?
        init(_ name: String, _ n: NameNormaliser) {
            exact = EpgImporter.simpleNormalise(name)
            let r = n.normalise(name)
            ruled = r.isEmpty ? nil : r
            plusOne = matcherPlusOne.contains(name)
            compact = compactKey(name)
        }
    }

    /// Matching runs outside any transaction, so other writes (favourites, manual links) aren't queued behind it; only
    /// replacing the automatic links is one short transaction.
    func rematchNow(provider: String, channels: [Channel], order: [GuideSourceKind], borrow: Bool, off: Set<String>,
                    ownUrls: Set<String>?, countryOf: (Channel) -> String?) throws -> EpgMatchResult {
        let normaliser = NameNormaliser(try store.nameRules(provider: provider))
        let sources = selectSources(try store.sources(provider: provider), order: order, own: ownUrls, off: off)

        // Per source, in priority order: xmltv ids, exact (lightly normalised) names, and rule-normalised names.
        var ids: [(Int64, Set<String>)] = []
        var names: [NameIndex] = []
        for s in sources {
            let rows = try store.epgChannels(sourceId: s.id)
            ids.append((s.id, Set(rows.map(\.xmltvId))))
            let index = NameIndex(s.id)
            for r in rows {
                let e = EpgImporter.simpleNormalise(r.displayName)
                if index.exact[e] == nil { index.exact[e] = r.xmltvId }
                index.ruled[normaliser.normalise(r.displayName), default: []].append(Candidate(xmltvId: r.xmltvId, plusOne: matcherPlusOne.contains(r.displayName)))
                if let k = compactKey(r.displayName, dropCountry: false), index.compact[k] == nil { index.compact[k] = r.xmltvId }
            }
            names.append(index)
        }

        let present = Set(channels.map(\.remoteId))
        let manualLinks = try store.links(provider: provider).filter { $0.manual && present.contains($0.channelId) }
        let manual = Set(manualLinks.map(\.channelId))
        let live = try store.liveKeys(now: now())

        var links: [EpgLink] = []
        for c in channels where !manual.contains(c.remoteId) {
            let keys = NameKeys(c.name, normaliser) // once per channel, not once per source
            var first: EpgLink?
            func consider(_ l: EpgLink) -> Bool {
                if first == nil { first = l }
                if live.contains(epgChannelKey(l.sourceId, l.xmltvId)) { first = l; return true }
                return false
            }
            func search() {
                for i in ids { if let l = byId(c, i), consider(l) { return } }
                for n in names { if let l = byName(c, keys, n), consider(l) { return } }
                // Last: a one-letter spelling difference ("Sky Cinema Premier" / "Premiere", #19), only after every exact key.
                if let k = keys.compact {
                    for n in names {
                        if let id = n.near.find(k), consider(EpgLink(channelId: c.remoteId, sourceId: n.sourceId, xmltvId: id, manual: false)) { return }
                    }
                }
            }
            search()
            if let first { links.append(first) }
        }
        let borrowed = borrow ? borrowSiblings(channels, countryOf: countryOf, links: links + manualLinks) : []
        links += borrowed
        try store.db.transaction {
            // A manual link made while matching ran wins over the automatic one computed for that channel.
            let manualNow = Set(try store.links(provider: provider).filter(\.manual).map(\.channelId))
            try store.db.run("DELETE FROM epg_link WHERE provider=? AND manual=0", [.text(provider)])
            try store.upsertLinksLocked(provider: provider, links.filter { !manualNow.contains($0.channelId) })
        }
        let matched = links.count + manual.count
        return EpgMatchResult(matched: matched, unmatched: channels.count - matched, borrowed: borrowed.count)
    }

    private func byId(_ c: Channel, _ ids: (Int64, Set<String>)) -> EpgLink? {
        guard let t = c.tvgId, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ids.1.contains(t) else { return nil }
        return EpgLink(channelId: c.remoteId, sourceId: ids.0, xmltvId: t, manual: false)
    }

    /// Per source: an exact name match first, then rule-normalised equality. Rules strip "+1", so "Channel 4" and
    /// "Channel 4 +1" share a key; prefer the candidate whose +1-ness matches the channel, falling back to the other
    /// (a +1 channel with no +1 guide uses the main guide). Then the compact logo key.
    private func byName(_ c: Channel, _ k: NameKeys, _ n: NameIndex) -> EpgLink? {
        guard let ruled = k.ruled else { return nil }
        let id = n.exact[k.exact]
            ?? n.ruled[ruled].map { cands in (cands.first { $0.plusOne == k.plusOne } ?? cands[0]).xmltvId }
            ?? k.compact.flatMap { n.compact[$0] }
        return id.map { EpgLink(channelId: c.remoteId, sourceId: n.sourceId, xmltvId: $0, manual: false) }
    }
}

private let matcherPlusOne = GuideRegex(#"\+\s*1(?!\d)"#)

public extension GuideStore {
    /// Convenience for `EpgMatcher(store:).rematch(…)`.
    @discardableResult
    func rematch(provider: String, channels: [Channel], order: [GuideSourceKind] = GuideSourceKind.defaultOrder, borrow: Bool = true,
                 off: Set<String> = [], ownUrls: Set<String>? = nil, countryOf: @escaping (Channel) -> String? = { _ in nil }) async throws -> EpgMatchResult {
        try await EpgMatcher(store: self).rematch(provider: provider, channels: channels, order: order, borrow: borrow, off: off,
                                                  ownUrls: ownUrls, countryOf: countryOf)
    }
}
