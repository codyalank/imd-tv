import Foundation

/// Guide imports and matching (minutes of parsing and regexes on a TV box) run here, below normal priority, so a playing
/// stream always gets the CPU first: at full priority on every core they made playback stutter on slower boxes.
/// Two at a time, so a rematch after a playlist edit isn't stuck behind a running import.
public enum GuideWork {
    static let queue = DispatchQueue(label: "guide-work", qos: .utility, attributes: .concurrent)
    static let slots = DispatchSemaphore(value: 2)

    /// Runs `body` on the guide-work queue and returns its result.
    public static func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            queue.async {
                slots.wait()
                defer { slots.signal() }
                c.resume(with: Result { try body() })
            }
        }
    }
}
