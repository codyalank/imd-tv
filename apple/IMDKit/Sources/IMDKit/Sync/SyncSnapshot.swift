import Foundation

// Port of data/sync/SyncSnapshot.kt.

/// One login per playlist, by `Backup.playlists` index; nil = the playlist has none.
public struct SLogin: BackupWireCodable, Equatable, Sendable {
    public var username = "", password = ""
    public init(username: String, password: String) { self.username = username; self.password = password }
    public init(_ l: Login) { self.init(username: l.username, password: l.password) }
    public var login: Login { Login(username: username, password: password) }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<SLogin>] = [.init("username", \.username, required: true), .init("password", \.password, required: true)]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// What a master sends a follower: the backup plus the logins a backup never holds, and `active` = the playlist in use
/// (index). Only ever sent encrypted.
public struct SyncSnapshot: BackupWireCodable, Equatable, Sendable {
    public var backup: Backup
    public var logins: [SLogin?]
    public var active: Int? = nil
    public init(backup: Backup, logins: [SLogin?], active: Int? = nil) { self.backup = backup; self.logins = logins; self.active = active }
    init(wireDefaults: Void) { backup = Backup(playlists: [], settings: BSettings()); logins = [] }
    static let wireFields: [BackupWireField<SyncSnapshot>] = [
        .init("backup", \.backup, required: true), .init("logins", \.logins, required: true), .init("active", \.active),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }

    /// The playlists as Apple TV providers with their secrets, in snapshot order (see `BPlaylist.provider`).
    public func providers() -> [(provider: Provider, secret: ProviderSecret)?] {
        backup.playlists.enumerated().map { i, p in p.provider(login: i < logins.count ? logins[i] : nil) }
    }
}

/// Compact, sorted keys: the same snapshot always gives the same bytes, so the X-Hash check (304) works.
public func encodeSnapshot(_ s: SyncSnapshot) throws -> String { String(decoding: try encodeSnapshotData(s), as: UTF8.self) }

public func encodeSnapshotData(_ s: SyncSnapshot) throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try e.encode(s)
}

public func decodeSnapshot(_ s: String) throws -> SyncSnapshot { try decodeSnapshot(Data(s.utf8)) }
public func decodeSnapshot(_ d: Data) throws -> SyncSnapshot { try JSONDecoder().decode(SyncSnapshot.self, from: d) }
