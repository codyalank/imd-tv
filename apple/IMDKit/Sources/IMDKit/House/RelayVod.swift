import Foundation

/// A title the relay's AIOStreams search returned (stremio id, type, name, year). GET /api/vod/search.
public struct RelayTitle: Equatable, Sendable {
    public let id: String
    public let type: String
    public let name: String
    public let year: Int?
    public init(id: String, type: String, name: String, year: Int?) {
        self.id = id; self.type = type; self.name = name; self.year = year
    }
}

/// One of the relay's add-on streams for a title; `label` is already formatted for the picker. GET /api/vod/streams.
public struct RelayStream: Equatable, Sendable {
    public let sid: String
    public let label: String
    public let ready: Bool
    public init(sid: String, label: String, ready: Bool) {
        self.sid = sid; self.label = label; self.ready = ready
    }
}

/// "Ocean's Thirteen - 2007", "Ocean's Thirteen (2007) [4K]" → ("Ocean's Thirteen", 2007).
/// Drops trailing "(YYYY)"/"[tag]" bits and a "- YYYY" suffix; mirrors Android VodViewModel.cleanTitle.
public func cleanRelayTitle(name: String, year: Int?) -> (String, Int?) {
    let yearRe = try! NSRegularExpression(pattern: #"(19|20)\d{2}"#)
    let y: Int? = year ?? {
        let ns = name as NSString
        let matches = yearRe.matches(in: name, range: NSRange(location: 0, length: ns.length))
        return matches.last.flatMap { Int(ns.substring(with: $0.range)) }
    }()
    var n = name
    // "[…]" and "(…)" blocks (plus any leading whitespace)
    n = n.replacingOccurrences(of: #"\s*[\[(].*?[\])]"#, with: "", options: .regularExpression)
    // trailing "- 2007" / ": 2007" / "| 2007"
    n = n.replacingOccurrences(of: #"\s*[-|:]\s*(19|20)\d{2}\s*$"#, with: "", options: .regularExpression)
    // leading country/quality prefix "US | ", "UK: ", "EN - "
    n = n.replacingOccurrences(of: #"^[A-Z]{2,3}\s*[|:-]\s*"#, with: "", options: .regularExpression)
    return (n.trimmingCharacters(in: .whitespaces), y)
}

/// The picker label Android builds from /api/vod/streams entries: "<res|SD?> · <hdr> · <source> · <size GB> · <addon>",
/// dropping blanks. `ready` isn't part of this label (the caller appends "  ⚡").
public func relayStreamLabel(resolution: String?, hdr: [String], source: String?, sizeGb: Double?, addon: String?) -> String {
    let hdrJoined = hdr.joined(separator: " ")
    let size = sizeGb.map { String(format: "%.1f GB", $0) }
    let parts: [String?] = [resolution ?? "SD?", hdrJoined.isEmpty ? nil : hdrJoined, source, size, addon]
    return parts.compactMap { $0?.isEmpty == true ? nil : $0 }.joined(separator: " · ")
}
