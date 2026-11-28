import Foundation

/// Stand-ins for the Xtream login in saved stream and guide links; `withLogin` puts the real one back at use time
/// (port of data/security/Secrets.kt + data/source/StreamHeaders.kt).
public let USER_TOKEN = "~iptvu~"
public let PASS_TOKEN = "~iptvp~"

public struct Login: Equatable, Codable, Sendable {
    public var username: String
    public var password: String
    public init(username: String, password: String) { self.username = username; self.password = password }
}

/// Path segment percent-encoding as OkHttp's addPathSegment does it (keeps `~`, encodes `/ ? # %` and spaces).
let pathSegmentAllowed: CharacterSet = {
    var s = CharacterSet.urlPathAllowed
    s.remove(charactersIn: "/?#%;")
    return s
}()

/// Query value encoding: everything but unreserved characters, as OkHttp's addQueryParameter does (`/` → %2F).
let queryValueAllowed: CharacterSet = {
    var s = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    s.insert(charactersIn: "-._*")
    return s
}()

func encodeSegment(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? s }
func encodeQuery(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? s }

/// `url` with the login placeholders (path segments or username/password query values) replaced; others unchanged.
public func withLogin(_ url: String, _ login: Login?) -> String {
    guard let login, url.contains("iptvu") || url.contains("iptvp"),
          var c = URLComponents(string: url) else { return url }
    let segs = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map { seg -> String in
        let raw = String(seg).removingPercentEncoding ?? String(seg)
        switch raw {
        case USER_TOKEN: return encodeSegment(login.username)
        case PASS_TOKEN: return encodeSegment(login.password)
        default: return String(seg)
        }
    }
    c.percentEncodedPath = segs.joined(separator: "/")
    if let items = c.percentEncodedQueryItems {
        c.percentEncodedQueryItems = items.map { item in
            let v = item.value?.removingPercentEncoding
            switch (item.name, v) {
            case ("username", USER_TOKEN): return URLQueryItem(name: item.name, value: encodeQuery(login.username))
            case ("password", PASS_TOKEN), ("X-Plex-Token", PASS_TOKEN), ("api_key", PASS_TOKEN):
                return URLQueryItem(name: item.name, value: encodeQuery(login.password))
            default: return item
            }
        }
    }
    return c.string ?? url
}

/// Per-stream HTTP headers carried on the link, Kodi style: `url|User-Agent=…&Referer=…` (values percent-encoded).
public func splitStreamHeaders(_ url: String) -> (url: String, headers: [String: String]) {
    guard let bar = url.firstIndex(of: "|") else { return (url, [:]) }
    var headers: [String: String] = [:]
    for kv in url[url.index(after: bar)...].split(separator: "&") {
        let parts = kv.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { continue }
        let k = parts[0].trimmingCharacters(in: .whitespaces)
        let name: String
        switch k.lowercased() {
        case "user-agent": name = "User-Agent"
        case "referer", "referrer": name = "Referer"
        default: name = k
        }
        let v = String(parts[1])
        headers[name] = v.removingPercentEncoding ?? v
    }
    return (String(url[..<bar]), headers)
}

public func withStreamHeaders(_ url: String, _ headers: [(String, String)]) -> String {
    if headers.isEmpty { return url }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return url + "|" + headers.map { k, v in k + "=" + (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v) }
        .joined(separator: "&")
}

/// What to request for a saved link: the login filled in, link headers (Kodi/EXTVLCOPT) over the playlist's user agent.
public struct StreamRequest: Equatable, Sendable {
    public var url: String
    public var headers: [String: String]
}

public func streamRequest(_ savedUrl: String, userAgent: String?, login: Login?) -> StreamRequest {
    var (address, headers) = splitStreamHeaders(savedUrl)
    if headers["User-Agent"] == nil, let userAgent { headers["User-Agent"] = userAgent }
    return StreamRequest(url: withLogin(address, login), headers: headers)
}
