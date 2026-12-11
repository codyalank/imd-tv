import Foundation

/// The zone Xtream catch-up start times are written in (port of data/source/ServerZone.kt, upstream 0ad0bc2). Panels often
/// name one zone and keep their clock in another (a UK provider said Europe/London, its archive ran an hour ahead):
/// `timeNow` (the panel's local clock, "2026-12-07 23:20:11") against `timestampNow` (Unix s) gives the real offset. The
/// named zone is kept when it agrees (it knows summer time for past days), else a fixed offset.
public func serverZone(name: String?, timeNow: String?, timestampNow: Int64?) -> TimeZone? {
    let named = name.flatMap { TimeZone.knownTimeZoneIdentifiers.contains($0) ? TimeZone(identifier: $0) : nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    guard let timeNow, let local = f.date(from: timeNow.trimmingCharacters(in: .whitespaces)), let timestampNow else { return named }
    let diff = local.timeIntervalSince1970 - Double(timestampNow)
    let offset = Int((diff / 900).rounded()) * 900 // to the quarter hour, in seconds
    if let named, named.secondsFromGMT(for: Date(timeIntervalSince1970: Double(timestampNow))) == offset { return named }
    return TimeZone(secondsFromGMT: offset) // fixed: no other zone's summer time
}
