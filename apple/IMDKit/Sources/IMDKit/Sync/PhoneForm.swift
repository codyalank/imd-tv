import Foundation
import Network

// Port of data/support/PhoneForm.kt: add / edit a playlist from a phone. The TV serves a form at http://<ip>:8080/<path>
// on the local network and hands the first submitted form to `onSubmit` (then stops). No secret is ever in the page,
// and a sent form only fills the TV's fields (Save is still pressed on the TV).

/// One phone form field: `key` is sent back; `secret` fields are never filled in (blank = keep what the TV has);
/// `types` non-empty = shown only for those playlist types (the Android ProviderType names).
public struct PhoneField: Equatable, Sendable {
    public var key: String, label: String, value: String
    public var secret: Bool
    public var types: [String]
    public init(key: String, label: String, value: String = "", secret: Bool = false, types: [String] = []) {
        self.key = key; self.label = label; self.value = value; self.secret = secret; self.types = types
    }
}

public final class PhoneFormServer: @unchecked Sendable {
    public static let PORT: UInt16 = 8080
    static let MAX_BODY = 16 * 1024

    public let path: String, title: String, types: [String], type: String, fields: [PhoneField], sendLabel: String, doneText: String
    private let host: String
    private let onSubmit: @Sendable ([String: String]) -> Void
    private var server: LocalHTTPServer?
    private let lock = NSLock()
    private var sent = false
    public private(set) var port: UInt16 = 0

    /// `host`: the TV's LAN address (`localLANAddress()`). `types` non-empty = a type picker, `type` the one picked.
    public init(host: String, path: String, title: String, types: [String], type: String, fields: [PhoneField],
                sendLabel: String = "Send to TV", doneText: String = "Sent. On the TV, check the details and press Save.",
                onSubmit: @escaping @Sendable ([String: String]) -> Void) {
        self.host = host; self.path = path; self.title = title; self.types = types; self.type = type; self.fields = fields
        self.sendLabel = sendLabel; self.doneText = doneText; self.onSubmit = onSubmit
    }

    /// What to type: no scheme, so it's short.
    public var address: String { "\(host):\(port)/\(path)" }
    public var url: String { "http://\(address)" }

    /// A fixed 8080 keeps the address short; any free port if it's taken.
    public func start(ports: [UInt16] = [PhoneFormServer.PORT, 0]) async throws {
        let s = LocalHTTPServer(host: host, maxBody: Self.MAX_BODY, timeout: 10) { [weak self] r in
            await self?.handle(r) ?? localHTTPResponse("404 Not Found", [])
        }
        port = try await s.start(ports: ports)
        lock.lock(); server = s; lock.unlock()
    }

    public func stop() {
        lock.lock(); let s = server; server = nil; lock.unlock()
        s?.stop()
    }

    private func reply(_ status: String, _ html: String) -> Data {
        let body = Data(html.utf8)
        return localHTTPResponse(status, ["Content-Type: text/html; charset=utf-8", "Content-Length: \(body.count)",
                                          "Cache-Control: no-store", "Connection: close"], body)
    }

    func handle(_ r: LocalHTTPRequest) -> Data {
        switch phoneRequest(r.requestLine, path) {
        case "GET": return reply("200 OK", page())
        case "POST":
            guard let body = r.body, !r.bodyTooLarge else { return reply("413 Payload Too Large", "") }
            lock.lock(); let first = !sent; sent = true; lock.unlock()
            if first { onSubmit(parseForm(String(decoding: body, as: UTF8.self))) }
            let out = reply("200 OK", shell("<p>\(phoneEsc(doneText))</p>"))
            // One form per QR code: stop once this answer is out.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.stop() }
            return out
        default: return reply("404 Not Found", "")
        }
    }

    func page() -> String {
        let picker = types.isEmpty ? "<input type=hidden name=type value=\"\(phoneEsc(type))\">"
            : "<select name=type id=t>" + types.map { "<option\($0 == type ? " selected" : "")>\(phoneEsc($0))</option>" }.joined() + "</select>"
        // Secrets are never filled in; passwords are masked, a (blank) address isn't: typed blind, a long URL goes wrong.
        let rows = fields.map { f in
            "<label data-t=\"\(f.types.joined(separator: " "))\">\(phoneEsc(f.label))<input name=\"\(phoneEsc(f.key))\" value=\"\(phoneEsc(f.secret ? "" : f.value))\""
                + "\(f.secret && !f.key.hasSuffix("url") ? " type=password" : "") autocapitalize=off autocorrect=off spellcheck=false></label>"
        }.joined()
        // Shows only the fields of the picked type.
        let js = "<script>var t=document.getElementById('t');function s(){var v=t?t.value:'\(phoneEsc(type))';"
            + "document.querySelectorAll('label').forEach(function(l){var d=l.dataset.t;l.style.display=!d||d.split(' ').indexOf(v)>=0?'':'none'})}"
            + "if(t)t.onchange=s;s()</script>"
        return shell("<form method=post>\(picker)\(rows)<button>\(phoneEsc(sendLabel))</button></form>\(js)")
    }

    // Celestial Glass's own colours on the phone (1.1.0). The system font, not Inter: the phone may have no internet.
    func shell(_ content: String) -> String {
        "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width,initial-scale=1\">"
            + "<title>\(phoneEsc(title))</title><style>*{box-sizing:border-box}html{min-height:100%;background:linear-gradient(160deg,#0A1753,#1A39A6 60%,#3459CA) fixed}"
            + "body{font:16px/1.4 system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;margin:0;padding:24px 16px;color:#fff}"
            + "main{max-width:480px;margin:auto;padding:20px;border-radius:24px;background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.18);"
            + "box-shadow:0 12px 40px rgba(3,9,40,.45);-webkit-backdrop-filter:blur(18px);backdrop-filter:blur(18px)}"
            + "h1{font-size:22px;font-weight:600;margin:0 0 4px}label{display:block;margin:14px 0;font-size:14px;color:rgba(255,255,255,.62)}"
            + "input,select{display:block;width:100%;margin-top:6px;padding:12px 14px;font:inherit;color:#fff;border-radius:12px;"
            + "border:2px solid transparent;background:rgba(255,255,255,.08);outline:0;-webkit-appearance:none;appearance:none}"
            + "input:focus,select:focus{border-color:#EEF3FF}select option{color:#0A1753}"
            // appearance:none drops the picker's arrow: drawn back so it still looks like a choice.
            + "select{padding-right:40px;background:rgba(255,255,255,.08) url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='8'%3E%3Cpath d='M1 1l5 5 5-5' fill='none' stroke='white' stroke-width='2'/%3E%3C/svg%3E\") no-repeat right 16px center}"
            + "button{width:100%;margin-top:20px;padding:13px;font:inherit;font-size:17px;font-weight:600;border:0;border-radius:16px;background:#EEF3FF;color:#0A1753}"
            + "button:active{background:#fff}p{color:rgba(255,255,255,.8)}</style><main><h1>\(phoneEsc(title))</h1>\(content)</main>"
    }
}

/// "GET" or "POST" for exactly `/<path>` (a trailing slash is fine; no query string), else nil.
public func phoneRequest(_ requestLine: String, _ path: String) -> String? {
    var line = requestLine
    while let l = line.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(l) { line.unicodeScalars.removeLast() }
    let p = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    guard p.count == 3, p[2].hasPrefix("HTTP/1."), p[0] == "GET" || p[0] == "POST" else { return nil }
    var target = Substring(p[1])
    while target.hasSuffix("/") { target = target.dropLast() }
    return target.lowercased() == "/\(path)".lowercased() ? p[0] : nil
}

/// An application/x-www-form-urlencoded body; later duplicates win.
public func parseForm(_ body: String) -> [String: String] {
    var out: [String: String] = [:]
    for part in body.split(separator: "&", omittingEmptySubsequences: false) where part.contains("=") {
        let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        out[javaURLDecode(kv[0]) ?? kv[0]] = javaURLDecode(kv[1]) ?? kv[1]
    }
    return out
}

func phoneEsc(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}

/// The Add playlist form's fields, as ProviderFormScreen.kt builds them (English labels; pass the app's own to localise).
/// `editing`: secrets start blank and their labels say blank keeps them; there's no EPG field.
public func addPlaylistPhoneFields(type: String = "XTREAM", url: String = "", username: String = "", model: String = "",
                                   userAgent: String = "", name: String = "", epg: String = "", editing: Bool = false) -> [PhoneField] {
    func f(_ key: String, _ label: String, _ value: String, _ secret: Bool, _ t: String...) -> PhoneField {
        PhoneField(key: key, label: secret && editing ? "\(label) (leave blank to keep it)" : label, value: value, secret: secret, types: t)
    }
    let x = "XTREAM", m = "M3U", st = "STALKER"
    var out = [
        f("xurl", "Server URL", type == x ? url : "", false, x),
        f("murl", "Playlist URL", type == m ? url : "", editing, m), // an M3U address often holds the login
        f("surl", "Portal URL", type == st ? url : "", false, st),
        f("user", "Username", type == x ? username : "", false, x),
        f("pass", "Password", "", true, x),
        f("mac", "MAC address\ne.g. 00:1A:79:12:34:56", "", true, st),
        f("serial", "Serial (optional)", "", true, st),
        f("deviceId", "Device ID (optional)", "", true, st),
        f("deviceId2", "Device ID 2 (optional)\nBlank = same as Device ID", "", true, st),
        f("model", "STB model (optional)\nBlank = MAG250", model, false, st),
    ]
    if !editing { out.append(f("epg", "EPG URLs (optional, one per line)", epg, false, m)) }
    out += [f("agent", "User agent (optional)", userAgent, false), f("name", "Name (optional)", name, false)]
    return out
}

/// The playlist types the Add playlist form offers.
public let PHONE_FORM_TYPES = ["XTREAM", "M3U", "STALKER"]

/// A submitted Add playlist form, read as ProviderFormScreen.kt does (trimmed; a blank secret keeps `old` when editing).
public struct PhonePlaylistForm: Equatable, Sendable {
    public var type: String
    public var url = "", username = "", password = ""
    public var deviceId = "", deviceId2 = "", model = ""
    public var epg = "", userAgent = "", name = ""

    public init(_ form: [String: String], currentType: String = "XTREAM", editing: Bool = false, old: PhonePlaylistForm? = nil) {
        func get(_ k: String) -> String { (form[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func secret(_ k: String, _ o: String?) -> String { let v = get(k); return v.isEmpty && editing ? (o ?? "") : v }
        type = editing ? currentType : (PHONE_FORM_TYPES.first { $0 == form["type"] } ?? currentType)
        switch type {
        case "XTREAM": url = get("xurl"); username = get("user"); password = secret("pass", old?.password)
        case "M3U": url = secret("murl", old?.url); epg = get("epg")
        case "STALKER":
            url = get("surl"); username = secret("mac", old?.username); password = secret("serial", old?.password)
            deviceId = secret("deviceId", old?.deviceId); deviceId2 = secret("deviceId2", old?.deviceId2); model = get("model")
        default: break
        }
        userAgent = get("agent"); name = get("name")
    }
}
