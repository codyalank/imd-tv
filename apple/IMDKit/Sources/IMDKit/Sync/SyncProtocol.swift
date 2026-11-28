import CryptoKit
import Foundation

// Port of data/sync/SyncProtocol.kt: the LAN sync wire protocol between House TV boxes (Android and Apple TV).
//
// Discovery: the master advertises DNS-SD `_imdtv-sync._tcp` named "<box name> (IMD TV)".
// Transport: plain HTTP/1.1 on the advertised port, one request per connection:
//   POST /imd-tv/sync/v1/hello     X-Name: <url-encoded follower name>     → 200; the master shows a 6-digit code
//   POST /imd-tv/sync/v1/pair      X-Code: <code>, X-Name                   → 200 body "<followerId> <64 hex key>" | 403
//   GET  /imd-tv/sync/v1/snapshot  X-Follower: <id>, X-Hash: <last hash>    → 304 | 403 | 200 sealed snapshot + X-Hash
// Encryption: AES-256-GCM over the snapshot JSON, body = 12-byte nonce ‖ ciphertext ‖ 16-byte tag (Java's iv + doFinal).
// X-Hash: lowercase hex SHA-256 of the plain snapshot JSON.

/// DNS-SD service type the master advertises; the service name is the box's name + `SYNC_SERVICE_SUFFIX`.
public let SYNC_SERVICE = "_imdtv-sync._tcp"
/// Android 14 wants advertised names unique across types; the suffix is stripped when shown.
public let SYNC_SERVICE_SUFFIX = " (IMD TV)"
public let PAIR_TRIES = 5
public let PAIR_MS: Int64 = 120_000

public func syncNowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

private func randomBytes(_ n: Int) -> Data {
    var g = SystemRandomNumberGenerator() // arc4random: cryptographically secure on Apple platforms
    return Data((0..<n).map { _ in UInt8.random(in: .min ... .max, using: &g) })
}

public func newSyncKey() -> Data { randomBytes(32) }
public func newFollowerId() -> String { randomBytes(12).syncHex }
public func newPairCode() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }

public enum SyncCrypto {
    /// AES-256-GCM: 12-byte IV then ciphertext+tag.
    public static func seal(key: Data, _ plain: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plain, using: SymmetricKey(data: key)).combined else { throw CryptoKitError.incorrectParameterSize }
        return combined
    }

    /// Throws for a wrong key or a changed message.
    public static func open(key: Data, _ sealed: Data) throws -> Data {
        guard sealed.count >= 28 else { throw CryptoKitError.incorrectParameterSize }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key))
    }

    public static func sha256(_ b: Data) -> String { Data(SHA256.hash(data: b)).syncHex }
}

public enum SyncPath: String, CaseIterable, Sendable {
    /// Follower asks to pair; header X-Name. The master shows a code.
    case hello = "HELLO"
    /// Follower sends X-Code (+ X-Name); the answer body is "<followerId> <key hex>".
    case pair = "PAIR"
    /// Follower sends X-Follower and X-Hash (its last); 304 when unchanged, else the sealed snapshot.
    case snapshot = "SNAPSHOT"

    public var method: String { self == .snapshot ? "GET" : "POST" }
    public var path: String {
        switch self {
        case .hello: "/imd-tv/sync/v1/hello"
        case .pair: "/imd-tv/sync/v1/pair"
        case .snapshot: "/imd-tv/sync/v1/snapshot"
        }
    }
}

/// `headers` keys are lower case.
public struct SyncRequest: Equatable, Sendable {
    public var path: SyncPath
    public var headers: [String: String]
}

/// Exact request line match (no query string); nil for anything else.
public func parseSyncRequest(_ head: String) -> SyncRequest? {
    let lines = head.components(separatedBy: "\r\n")
    let p = lines[0].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    guard p.count == 3, p[2].hasPrefix("HTTP/1."),
          let path = SyncPath.allCases.first(where: { $0.method == p[0] && $0.path == p[1] }) else { return nil }
    var headers: [String: String] = [:]
    for l in lines.dropFirst() {
        guard let i = l.firstIndex(of: ":"), i > l.startIndex else { continue }
        headers[l[..<i].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
    }
    return SyncRequest(path: path, headers: headers)
}

/// One pairing on the master: the code shown on screen, at most `PAIR_TRIES` guesses, for `PAIR_MS`.
public final class Pairing: @unchecked Sendable {
    public let followerName: String
    public let code: String
    private let startedAt: Int64
    private var tries = 0
    private let lock = NSLock()

    public init(_ followerName: String, code: String = newPairCode(), startedAt: Int64 = syncNowMs()) {
        self.followerName = followerName; self.code = code; self.startedAt = startedAt
    }

    public var open: Bool { lock.lock(); defer { lock.unlock() }; return isOpen }
    private var isOpen: Bool { tries < PAIR_TRIES && syncNowMs() - startedAt < PAIR_MS }

    public func tryCode(_ guess: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !isOpen { return false }
        tries += 1
        let a = Array(guess.utf8), b = Array(code.utf8)
        var diff = a.count == b.count ? 0 : 1
        for i in 0..<min(a.count, b.count) { diff |= Int(a[i] ^ b[i]) } // constant time, like MessageDigest.isEqual
        if diff == 0 { tries = PAIR_TRIES }
        return diff == 0
    }
}

/// Shown on the master's screen: printable, one line, short.
public func syncCleanName(_ s: String?, fallback: String = "A box") -> String {
    let printable = String(String.UnicodeScalarView((s ?? "").unicodeScalars.filter { $0.properties.generalCategory != .control }))
    let t = String(printable.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    return t.isEmpty ? fallback : t
}

extension Data {
    /// Lowercase hex, as the Android side writes keys, ids and hashes.
    public var syncHex: String { map { String(format: "%02x", $0) }.joined() }

    /// Parses lowercase/uppercase hex; nil for odd length or a bad digit.
    public init?(syncHex s: String) {
        let u = Array(s.utf8)
        guard u.count % 2 == 0 else { return nil }
        var out = Data(capacity: u.count / 2)
        var i = 0
        while i < u.count {
            guard let b = UInt8(String(decoding: u[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            out.append(b); i += 2
        }
        self = out
    }
}

// MARK: - java.net.URLEncoder / URLDecoder ("UTF-8"), used for X-Name and the phone form

/// URLEncoder.encode(s, "UTF-8"): letters, digits and `.-*_` kept, space → `+`, the rest %XX (upper case).
public func javaURLEncode(_ s: String) -> String {
    var out = ""
    for b in s.utf8 {
        switch b {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "_"):
            out.unicodeScalars.append(UnicodeScalar(b))
        case UInt8(ascii: " "): out += "+"
        default: out += String(format: "%%%02X", b)
        }
    }
    return out
}

/// URLDecoder.decode(s, "UTF-8"): `+` → space, %XX bytes as UTF-8. nil where Java throws (a bad % escape).
public func javaURLDecode(_ s: String) -> String? {
    var bytes: [UInt8] = []
    let u = Array(s.utf8)
    var i = 0
    while i < u.count {
        let c = u[i]
        if c == UInt8(ascii: "+") { bytes.append(0x20); i += 1 }
        else if c == UInt8(ascii: "%") {
            guard i + 2 < u.count, let b = UInt8(String(decoding: u[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b); i += 3
        } else { bytes.append(c); i += 1 }
    }
    return String(decoding: bytes, as: UTF8.self)
}
