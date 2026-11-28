import Foundation

private let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]

/// Channel id → pack file name (spec §4.2): a file named after the channel's tvgId (case-insensitive), else a file
/// whose logo key equals the channel's, preferring the channel's quality hint, then no quality, then the first by name.
public func matchPack(files: [String], channels: [Channel]) -> [String: String] {
    let byBase = Dictionary(grouping: files) { $0.guideBeforeLast(".").lowercased() }
    var byKey: [String: [(LogoKey, String)]] = [:]
    for f in files { if let k = logoKey(f.guideBeforeLast(".")) { byKey[k.key, default: []].append((k, f)) } }
    var out: [String: String] = [:]
    for ch in channels {
        let byTvg = ch.tvgId.flatMap { byBase[$0.lowercased()]?.min() }
        let file = byTvg ?? logoKey(ch.name).flatMap { k -> String? in
            let hits = byKey[k.key] ?? []
            var pool = hits.filter { $0.0.quality == k.quality }
            if pool.isEmpty { pool = hits.filter { $0.0.quality == nil } }
            if pool.isEmpty { pool = hits }
            return pool.map(\.1).min()
        }
        if let file { out[ch.remoteId] = file }
    }
    return out
}

public struct PackResult: Equatable, Sendable {
    public var images: Int
    public var matched: Int
    public init(images: Int, matched: Int) { self.images = images; self.matched = matched }
}

/// A logo-pack import failure; `message` is the English text for the screen and logs.
public struct LogoPackError: LocalizedError, Equatable, Sendable {
    public enum Code: Sendable { case noImages, noSpace, unreadable }
    public var code: Code
    public var message: String
    public var errorDescription: String? { message }
    static let noImages = LogoPackError(code: .noImages, message: "No images in this zip")
    static let noSpace = LogoPackError(code: .noSpace, message: "Not enough space to import this pack")
    static let unreadable = LogoPackError(code: .unreadable, message: "This zip could not be read")
}

/// The user's logo pack per playlist, unpacked into `dir/<provider>/<stamp>/` (a new stamp per import, so image caches
/// never show an old image). An actor: one pack change at a time (a second import would delete the first one's folder).
public actor LogoPackRepository {
    let store: GuideStore
    let dir: URL
    let now: @Sendable () -> Int64

    public init(store: GuideStore, dir: URL, now: @escaping @Sendable () -> Int64 = guideNowMs) {
        self.store = store; self.dir = dir; self.now = now
    }

    nonisolated func providerDir(_ provider: String) -> URL {
        dir.appendingPathComponent(String(provider.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }))
    }

    /// The current pack folder: the newest stamp.
    func current(_ provider: String) -> URL? {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: providerDir(provider), includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .max { (Int64($0.lastPathComponent) ?? -1) < (Int64($1.lastPathComponent) ?? -1) }
    }

    /// Unpacks a zip of images and points the provider's channels at them.
    @discardableResult
    public func importPack(provider: String, channels: [Channel], zip: Data) throws -> PackResult {
        let target = try unpack(provider, zip)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).sorted()
        let matches: [String: String]
        do {
            matches = matchPack(files: files, channels: channels)
            try store.db.transaction {
                try store.clearPackLogos(provider: provider)
                for (id, f) in matches { try store.setPackLogo(provider: provider, channel: id, path: target.appendingPathComponent(f).path) }
            }
        } catch {
            // Not applied: the folder must go, or the next rematch would take it as the current pack.
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        for f in (try? FileManager.default.contentsOfDirectory(at: providerDir(provider), includingPropertiesForKeys: nil)) ?? []
        where f.lastPathComponent != target.lastPathComponent {
            try? FileManager.default.removeItem(at: f)
        }
        return PackResult(images: files.count, matched: Set(matches.values).count)
    }

    public func importPack(provider: String, channels: [Channel], zipFile: URL) throws -> PackResult {
        guard let data = try? Data(contentsOf: zipFile, options: .mappedIfSafe) else { throw LogoPackError.unreadable }
        return try importPack(provider: provider, channels: channels, zip: data)
    }

    private func unpack(_ provider: String, _ zip: Data) throws -> URL {
        let fm = FileManager.default
        var stamp = now()
        while fm.fileExists(atPath: providerDir(provider).appendingPathComponent("\(stamp)").path) { stamp += 1 }
        let target = providerDir(provider).appendingPathComponent("\(stamp)")
        do { try fm.createDirectory(at: target, withIntermediateDirectories: true) } catch { throw LogoPackError.noSpace }
        do {
            guard let z = try? GuideZip(zip) else { throw LogoPackError.unreadable }
            var images = 0
            for e in z.entries {
                let base = e.name.guideAfterLast("/").guideAfterLast("\\")
                if e.name.hasSuffix("/") || e.name.contains("__MACOSX/") || base.hasPrefix("._") || base.isEmpty { continue }
                guard imageExtensions.contains(base.guideAfterLast(".", missing: "").lowercased()) else { continue }
                let bytes: Data
                do { bytes = try z.contents(e) } catch { throw LogoPackError.unreadable }
                do { try bytes.write(to: target.appendingPathComponent(base)) } catch { throw LogoPackError.noSpace }
                images += 1
            }
            if images == 0 { throw LogoPackError.noImages }
            return target
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }

    /// After a sync: new channels get their pack logo without a re-import. No pack → nothing.
    public func rematch(provider: String, channels: [Channel]) throws {
        guard let folder = current(provider) else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let matches = matchPack(files: files, channels: channels)
        let logos = try store.channelLogos(provider: provider)
        try store.db.transaction {
            for ch in channels {
                let path = matches[ch.remoteId].map { folder.appendingPathComponent($0).path }
                if path != logos[ch.remoteId]?.packLogo { try store.setPackLogo(provider: provider, channel: ch.remoteId, path: path) }
            }
        }
    }

    public func remove(provider: String) throws {
        try store.clearPackLogos(provider: provider)
        try? FileManager.default.removeItem(at: providerDir(provider))
    }

    /// Distinct pack images in use.
    public nonisolated func count(provider: String) throws -> Int { try store.packCount(provider: provider) }
}
