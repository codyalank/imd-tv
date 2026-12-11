import Foundation

// Channel name as guide (port of data/repo/GuideRepository.kt's nameGuideTitle / eventTitle, upstream d944150, e5c4e28):
// event channels (ESPN+, Big Ten+, …) carry the event in their name and have no guide.

/// The event part of a name: what follows the first ':' or '|' (within the first 24 characters), else the whole name.
public func nameGuideTitle(_ name: String) -> String {
    let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let i = name.firstIndex(where: { $0 == ":" || $0 == "|" }) else { return t }
    let at = name.distance(from: name.startIndex, to: i)
    guard (1...24).contains(at) else { return t }
    let rest = name[name.index(after: i)...].trimmingCharacters(in: .whitespacesAndNewlines)
    return rest.isEmpty ? t : rest
}

// A time, a date, "vs"/"v"/"@", or the words PPV or Event, anywhere in the name.
private let eventHint = try! NSRegularExpression(
    pattern: #"\b\d{1,2}[:.]\d{2}\b|\b\d{1,2}\s?(am|pm)\b|\b\d{1,2}/\d{1,2}\b| (vs?\.?|@) |\b(ppv|event)\b"#, options: [.caseInsensitive])

/// The programme title for a channel without a guide whose name looks like an event ("ESPN+ 07: Duke vs UNC",
/// "DAZN PPV 1"), or nil.
public func eventTitle(_ name: String) -> String? {
    eventHint.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) == nil ? nil : nameGuideTitle(name)
}

/// Settings key of a channel that uses its name as guide: playlist and the provider's id survive refreshes.
public func nameGuideKey(provider: String, remoteId: String) -> String { "\(provider):\(remoteId)" }

/// The name-as-guide title for a channel: by hand (`nameGuideChannels`) any name, with Event channels on only an
/// event-looking one; nil = none.
public func nameGuide(_ s: AppSettings, provider: String, remoteId: String, name: String) -> String? {
    if s.nameGuideChannels.contains(nameGuideKey(provider: provider, remoteId: remoteId)) { return nameGuideTitle(name) }
    return s.nameGuideAuto ? eventTitle(name) : nil
}

/// A name-as-guide channel's programmes over [from, to): one per local day, so the header has a title.
public func nameGuideDays(_ title: String, from: Int64, to: Int64, calendar: Calendar = .current) -> [(start: Int64, stop: Int64)] {
    var day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(from) / 1000))
    var out: [(start: Int64, stop: Int64)] = []
    while Int64(day.timeIntervalSince1970 * 1000) < to {
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
        out.append((Int64(day.timeIntervalSince1970 * 1000), Int64(next.timeIntervalSince1970 * 1000)))
        day = next
    }
    return out
}
