import Foundation

// Between the backup / snapshot playlists and the Apple TV's Provider + ProviderSecret (Keychain), plus the
// login helpers from data/security/Secrets.kt that the backup uses (m3uLogin, m3uBackupUrl, withoutLogin, urlHoldsAny).

public enum BackupLogins {
    /// OkHttp-style query pairs: percent-decoded, `+` as space.
    static func query(_ c: URLComponents) -> [(String, String?)] {
        (c.percentEncodedQueryItems ?? []).map { item in
            func dec(_ s: String) -> String { s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s }
            return (dec(item.name), item.value.map(dec))
        }
    }

    static func httpComponents(_ url: String) -> URLComponents? {
        guard let c = URLComponents(string: url), let s = c.scheme?.lowercased(), s == "http" || s == "https", c.host?.isEmpty == false else { return nil }
        return c
    }

    /// An M3U address's login when it uses the common `?username=…&password=…` form; nil otherwise.
    public static func m3uLogin(_ url: String) -> Login? {
        guard let c = httpComponents(url) else { return nil }
        let q = query(c)
        let name = q.first { $0.0 == "username" }?.1, pass = q.first { $0.0 == "password" }?.1
        guard let name, let pass, !name.isEmpty, !pass.isEmpty, name != USER_TOKEN else { return nil }
        return Login(username: name, password: pass)
    }

    /// The M3U address as a backup stores it: its login replaced by placeholders, asked for again on restore.
    public static func m3uBackupUrl(_ url: String) -> String { m3uLogin(url).map { withoutLogin(url, $0) } ?? url }

    /// The login's path segment pair / query values become `~iptvu~` / `~iptvp~`.
    public static func withoutLogin(_ url: String, _ login: Login) -> String {
        guard var c = httpComponents(url) else { return url }
        var segs = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let raw = segs.map { $0.removingPercentEncoding ?? $0 }
        if segs.count > 2 {
            for i in 1..<(segs.count - 1) where raw[i] == login.username && raw[i + 1] == login.password {
                segs[i] = USER_TOKEN; segs[i + 1] = PASS_TOKEN; break
            }
        }
        c.percentEncodedPath = segs.joined(separator: "/")
        if let items = c.percentEncodedQueryItems {
            let decoded = query(c)
            c.percentEncodedQueryItems = zip(items, decoded).map { item, d in
                if d.0 == "username" && d.1 == login.username { return URLQueryItem(name: item.name, value: USER_TOKEN) }
                if d.0 == "password" && d.1 == login.password { return URLQueryItem(name: item.name, value: PASS_TOKEN) }
                return item
            }
        }
        return c.string ?? url
    }

    /// True when one of `secrets` is in `url`: a whole decoded path segment, query value or user-info part, or — for
    /// secrets of 5+ characters — anywhere in the decoded URL. Unparsable → plain substring check.
    public static func urlHoldsAny(_ url: String, _ secrets: [String]) -> Bool {
        guard let c = httpComponents(url) else { return secrets.contains { url.contains($0) } }
        let segs = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            .map { String($0).removingPercentEncoding ?? String($0) }
        let parts = segs + query(c).compactMap(\.1) + [c.user ?? "", c.password ?? ""]
        let decoded = parts.joined(separator: "/")
        return secrets.contains { s in parts.contains(s) || (s.count >= 5 && decoded.contains(s)) }
    }
}

extension Provider.SourceType {
    /// The Android ProviderType name ("XTREAM", "M3U", …).
    public var backupName: String { rawValue.uppercased() }
    public init?(backupName: String) {
        guard backupName == backupName.uppercased() else { return nil }
        self.init(rawValue: backupName.lowercased())
    }
}

extension BPlaylist {
    /// A backup / snapshot entry for an Apple TV provider. Never holds the login: an M3U link keeps placeholders,
    /// and a guide address carrying the login is left out. The playlist's own guide is the `url: nil` entry.
    public init(provider p: Provider, secret: ProviderSecret) {
        let m3u = p.type == .m3u
        let link = secret.url ?? ""
        let fromLink = m3u ? BackupLogins.m3uLogin(link) : nil
        let login = [secret.login?.username, secret.login?.password, fromLink?.username, fromLink?.password]
            .compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var sources = [BEpgSource(url: nil, name: nil, priority: 0, offsetMinutes: 0)]
        for (i, u) in p.epgUrls.enumerated() where !BackupLogins.urlHoldsAny(u, login) {
            sources.append(BEpgSource(url: u, name: nil, priority: i + 1, offsetMinutes: 0))
        }
        self.init(name: p.name, type: p.type.backupName, url: m3u ? BackupLogins.m3uBackupUrl(link) : p.server, userAgent: p.userAgent,
                  streamFormat: p.format.rawValue.uppercased(), nameStrip: "", epgSources: sources)
        contentOff = p.contentOff
    }

    /// True when `p` is this playlist (Android: same type and address, or the address as a backup stores it).
    public func matches(_ p: Provider, _ secret: ProviderSecret) -> Bool {
        guard p.type.backupName == type else { return false }
        if p.type == .m3u { let l = secret.url ?? ""; return l == url || BackupLogins.m3uBackupUrl(l) == url }
        return p.server == url
    }

    /// The Apple TV provider for this entry with `login` (a sync snapshot's, or one typed in after a file restore).
    /// M3U: the login goes back into the link. nil for a type this build doesn't know.
    public func provider(login: SLogin?, id: String = UUID().uuidString) -> (provider: Provider, secret: ProviderSecret)? {
        guard let t = Provider.SourceType(backupName: type) else { return nil }
        let format = StreamFormat(rawValue: streamFormat.lowercased()) ?? .ts
        let epg = epgSources.filter { $0.url != nil }.sorted { $0.priority < $1.priority }.compactMap(\.url)
        let p = Provider(id: id, name: name, type: t, server: t == .m3u ? "" : url, format: format, userAgent: userAgent, epgUrls: epg,
                         contentOff: contentOff)
        if t == .m3u { return (p, ProviderSecret(login: nil, url: login.map { withLogin(url, $0.login) } ?? url)) }
        return (p, ProviderSecret(login: login?.login, url: nil))
    }

    /// True when the entry can't be used without a login (a file restore asks for one).
    public var needsLogin: Bool {
        type == "XTREAM" || type == "STALKER" || url.contains("iptvu") || url.contains("iptvp")
    }
}

extension SyncSnapshot {
    /// Hosts of playlists that must never travel between boxes (the Dispatcharr instance on CodyLab). A follower learns
    /// what the relay reports for the house channel; it does not inherit the master's curated Dispatcharr playlist.
    public static let syncExcludedHosts: Set<String> = [
        "dispatcharr.codylab.net",
        "10.0.0.208",
    ]

    /// True when `url`'s host matches one in `syncExcludedHosts`. Case-insensitive.
    static func isExcludedByHost(_ url: String?) -> Bool {
        guard let url, let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        return syncExcludedHosts.contains(host)
    }

    /// A master's snapshot of the Apple TV's playlists. `active`: the provider in use.
    /// `edits` fills a playlist's channel and category edits (PlaylistEdits.export) before it goes out.
    ///
    /// House TV: box-to-box sync is about house state, so playlists hosted on Dispatcharr are left out (the follower
    /// never copies the master's curated list). Within Cody's own house we DO want the non-Dispatcharr logins to ride
    /// along — a follower needs USA4K's XC login to actually watch the full channel list. A follower using its own
    /// provider (Dad's XC, say) signs in with that; sync just carries whatever the master has. Dispatcharr's own login
    /// never travels because its playlist is dropped above, so its secret is never looked up.
    public static func make(providers: [(provider: Provider, secret: ProviderSecret)], settings: BSettings, active: String?,
                            edits: ((Provider, inout BPlaylist) -> Void)? = nil) -> SyncSnapshot {
        let kept = providers.filter { p, s in
            !isExcludedByHost(s.url) && !isExcludedByHost(p.server)
        }
        let logins: [SLogin?] = kept.map { _, s in s.login.map { SLogin(username: $0.username, password: $0.password) } }
        let playlists = kept.map { p, s in
            var b = BPlaylist(provider: p, secret: s)
            edits?(p, &b)
            return b
        }
        return SyncSnapshot(backup: Backup(playlists: playlists, settings: settings),
                            logins: logins, active: kept.firstIndex { $0.provider.id == active })
    }
}

/// What a follower does to match a snapshot (Android BackupRepository.mirror, for the Apple TV's provider list):
/// playlists already here keep their id (and catalogue) and get the master's name, login and settings; new ones are
/// added; the rest are removed. The app then saves `providers` (+ secrets in the Keychain), deletes `removed`, syncs
/// `added`, applies `settings` via `BSettings.toAppSettings(keeping:)` and switches to `active` when non-nil.
public struct SyncMirrorPlan: Sendable {
    public var providers: [(provider: Provider, secret: ProviderSecret)]
    public var added: [String]
    public var removed: [String]
    /// The provider to switch to (the one in use here is going); nil = keep the current one.
    public var active: String?
    /// Playlists left out, with why (a type this build can't use).
    public var failed: [String]
    public var settings: BSettings
    /// Provider id → the snapshot's entry for it, whose channel and category edits replace this box's
    /// (`PlaylistEdits.imported`).
    public var playlists: [String: BPlaylist] = [:]

    public static func make(_ s: SyncSnapshot, existing: [(provider: Provider, secret: ProviderSecret)], active current: String?) -> SyncMirrorPlan {
        var out: [(provider: Provider, secret: ProviderSecret)] = []
        var added: [String] = [], failed: [String] = []
        var byIndex: [Int: String] = [:]
        var entries: [String: BPlaylist] = [:]
        var taken = Set<String>()
        for (i, b) in s.backup.playlists.enumerated() {
            let login = i < s.logins.count ? s.logins[i] : nil
            let old = existing.first { !taken.contains($0.provider.id) && b.matches($0.provider, $0.secret) }
            guard var made = b.provider(login: login, id: old?.provider.id ?? UUID().uuidString) else {
                failed.append("\(b.name) (Unknown playlist type \(b.type))"); continue
            }
            if let old {
                // Android keeps the stored login when the snapshot has none for it.
                if login == nil { made.secret = old.secret }
            } else { added.append(made.provider.id) }
            taken.insert(made.provider.id)
            byIndex[i] = made.provider.id
            entries[made.provider.id] = b
            out.append(made)
        }
        let removed = existing.map(\.provider.id).filter { !taken.contains($0) }
        let switchTo = current.map(taken.contains) == true ? nil : s.active.flatMap { byIndex[$0] }
        return SyncMirrorPlan(providers: out, added: added, removed: removed, active: switchTo, failed: failed, settings: s.backup.settings, playlists: entries)
    }
}
