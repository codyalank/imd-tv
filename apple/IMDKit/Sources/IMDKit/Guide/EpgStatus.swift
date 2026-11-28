import Foundation

/// Source status after a good import (spec §2.2), e.g. `OK · 12:04 · 229k programmes`.
/// Keep the leading "OK" in any translation: the settings screen tells errors apart by it.
public func epgOkStatus(at: Int64, programmes: Int, zone: TimeZone) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = "HH:mm"
    let time = f.string(from: Date(timeIntervalSince1970: TimeInterval(at) / 1000))
    let n = programmes < 1000 ? "\(programmes)" : "\(programmes / 1000)k"
    return "OK · \(time) · \(n) programmes"
}

/// An import error as a source status: its message (or type name), at most 120 characters.
public func epgErrorStatus(_ e: Error) -> String {
    let message: String
    if let l = e as? LocalizedError, let d = l.errorDescription, !d.isEmpty { message = d }
    else if case let d = String(describing: e), !d.isEmpty, !d.hasSuffix("()") { message = d }
    else { message = String(describing: type(of: e)) }
    return String(message.prefix(120))
}

/// `+1:30`, `-0:15`, `0:00`.
public func formatOffset(_ minutes: Int) -> String {
    let sign = minutes > 0 ? "+" : minutes < 0 ? "-" : ""
    let m = abs(minutes)
    return "\(sign)\(m / 60):" + String(format: "%02d", m % 60)
}

/// −12:00 to +12:00 in 15-minute steps (spec §5).
public let epgOffsetSteps: [Int] = Array(stride(from: -720, through: 720, by: 15))
