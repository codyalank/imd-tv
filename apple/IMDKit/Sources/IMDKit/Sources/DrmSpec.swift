import Foundation

/// Playlist DRM read at play time (port of data/source/Drm.kt).
///
/// The playlist gives Kodi-style `license_type` / `license_key` (see `Drm`). Android plays ClearKey and Widevine DASH;
/// tvOS (AVPlayer) only does FairPlay HLS, so on Apple TV every such channel is unplayable. The parsing is kept so the
/// app can say *why* (and for a future FairPlay path); use `drmBlocker(_:)` / `Channel.isDrmUnplayable` to decide.

public enum DrmScheme: String, Sendable, Equatable { case clearKey, widevine }

/// What a player needs: a licence server, or ClearKey keys as a JWK set (`keysJson`).
public struct DrmSpec: Equatable, Sendable {
    public var scheme: DrmScheme
    public var licenseUrl: String?
    public var headers: [String: String]
    public var keysJson: String?
    public init(scheme: DrmScheme, licenseUrl: String?, headers: [String: String], keysJson: String?) {
        self.scheme = scheme; self.licenseUrl = licenseUrl; self.headers = headers; self.keysJson = keysJson
    }
}

/// A playlist DRM entry that can't be used; `message` is meant for the screen.
public struct DrmError: LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public func drmSpec(_ d: Drm) throws -> DrmSpec {
    let t = d.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let scheme: DrmScheme
    if t.contains("clearkey") { scheme = .clearKey }
    else if t.contains("widevine") { scheme = .widevine }
    else { throw DrmError("Unsupported DRM type “\(d.type)”") }
    let key = (d.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = key.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
        // Kodi: url|Header=v&Header2=v|postdata|response — only the URL and headers matter here.
        let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return DrmSpec(scheme: scheme, licenseUrl: parts[0], headers: parts.count > 1 ? drmParseHeaders(parts[1]) : [:], keysJson: nil)
    }
    if scheme == .widevine {
        if key.isEmpty { return DrmSpec(scheme: scheme, licenseUrl: nil, headers: [:], keysJson: nil) } // the manifest's own licence URL
        throw DrmError("Widevine needs a licence URL, not keys")
    }
    if key.isEmpty { throw DrmError("ClearKey channel without keys") }
    return DrmSpec(scheme: scheme, licenseUrl: nil, headers: [:], keysJson: try clearKeysJson(key))
}

/// Why `drm` can't play on Apple TV (for the screen), or nil when the channel has no DRM.
/// AVPlayer only supports FairPlay; Kodi ClearKey/Widevine/PlayReady entries are all refused.
public func drmBlocker(_ drm: Drm?) -> String? {
    guard let drm else { return nil }
    do {
        let s = try drmSpec(drm)
        return s.scheme == .widevine ? "This channel uses Widevine DRM, which Apple TV can't play"
                                     : "This channel uses ClearKey DRM, which Apple TV can't play"
    } catch let e as DrmError { return e.message } catch { return error.localizedDescription }
}

public extension Channel {
    /// True when the playlist marks this channel as DRM-protected (never playable with AVPlayer).
    var isDrmUnplayable: Bool { drm != nil }
}

/// `kid:key,kid:key` (hex or base64), a JWK set `{"keys":[…]}` or a `{"kid":"key"}` map → a JWK set.
fileprivate func clearKeysJson(_ key: String) throws -> String {
    var pairs: [(String, String)] = []
    if key.hasPrefix("{") {
        guard let data = key.data(using: .utf8), let o = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object else {
            throw DrmError("ClearKey keys aren't valid JSON")
        }
        if let keys = o["keys"] {
            for k in keys.array ?? [] {
                func need(_ n: String) throws -> String {
                    guard let v = k[n]?.text else { throw DrmError("ClearKey key set without “\(n)”") }
                    return v
                }
                pairs.append((try need("kid"), try need("k")))
            }
        } else {
            // JSON object order isn't kept by the decoder; sort for a stable result.
            pairs = o.sorted { $0.key < $1.key }.compactMap { kv in kv.value.text.map { (kv.key, $0) } }
        }
    } else {
        for item in key.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }) where !item.trimmingCharacters(in: .whitespaces).isEmpty {
            let kv = item.split(separator: ":", omittingEmptySubsequences: false)
            if kv.count != 2 { throw DrmError("ClearKey keys must be KID:KEY pairs") }
            pairs.append((String(kv[0]), String(kv[1])))
        }
    }
    if pairs.isEmpty { throw DrmError("ClearKey channel without keys") }
    let keys = try pairs.map { kid, k in "{\"kty\":\"oct\",\"kid\":\"\(try b64url(kid))\",\"k\":\"\(try b64url(k))\"}" }
    return "{\"keys\":[" + keys.joined(separator: ",") + "],\"type\":\"temporary\"}"
}

/// A 16-byte key or key id, hex (dashes allowed) or base64/base64url, as unpadded base64url.
fileprivate func b64url(_ s: String) throws -> String {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") { t = String(t.dropFirst().dropLast()) }
    var bytes: [UInt8]?
    let hex = t.replacingOccurrences(of: "-", with: "")
    if hex.count == 32, hex.allSatisfy(\.isHexDigit) {
        let chars = Array(hex)
        bytes = stride(from: 0, to: 32, by: 2).map { UInt8(String(chars[$0...$0 + 1]), radix: 16)! }
    } else {
        var b = t.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.hasSuffix("=") { b.removeLast() }
        if b.count % 4 != 0 { b += String(repeating: "=", count: 4 - b.count % 4) }
        bytes = Data(base64Encoded: b).map { [UInt8]($0) }
    }
    guard let bytes else { throw DrmError("ClearKey key “\(t)” is neither hex nor base64") }
    if bytes.count != 16 { throw DrmError("ClearKey keys and key ids must be 16 bytes") }
    var out = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    while out.hasSuffix("=") { out.removeLast() }
    return out
}

/// `Header=v&Header2=v`, values percent-encoded or plain (`+` stays `+`).
fileprivate func drmParseHeaders(_ s: String) -> [String: String] {
    var out: [String: String] = [:]
    for kv in s.split(separator: "&", omittingEmptySubsequences: false) {
        let p = kv.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard p.count == 2, !p[0].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        let v = String(p[1])
        out[p[0].trimmingCharacters(in: .whitespaces)] = v.removingPercentEncoding ?? v
    }
    return out
}
