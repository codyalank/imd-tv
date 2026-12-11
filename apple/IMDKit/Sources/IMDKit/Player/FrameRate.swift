import Foundation

/// Match frame rate (#100), port of Badges.kt: frames per second from presentation timestamps (µs): the mean of the gaps
/// near the median, so a skipped or doubled frame doesn't count. Mean, not median: some streams round stamps to whole ms
/// (17, 17, 16 ms at 59.94 fps), where the median alone said 58.8 fps and nothing was matched (79dab52).
public func frameRateFrom(_ pts: [Int64]) -> Double? {
    guard let near = nearGaps(pts) else { return nil }
    return 1_000_000.0 / (Double(near.reduce(0, +)) / Double(near.count))
}

/// Gaps differ by a ms or more (stamps rounded to whole ms): more frames are needed to tell 59.94 from 60.
public func roughStamps(_ pts: [Int64]) -> Bool {
    guard let near = nearGaps(pts), let lo = near.first, let hi = near.last else { return false }
    return hi - lo >= 900
}

private func nearGaps(_ pts: [Int64]) -> [Int64]? {
    let s = pts.sorted()
    guard s.count > 1 else { return nil }
    let gaps = zip(s, s.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.sorted()
    guard gaps.indices.contains(gaps.count / 2) else { return nil }
    let mid = gaps[gaps.count / 2]
    return gaps.filter { $0 >= mid / 2 && $0 <= mid * 3 / 2 }
}

/// Times the first frames of a stream that doesn't state its rate (PlayerManager.kt's fpsMeter, 2a28249): 48 frames
/// usually; ms-rounded stamps wait for 120 (2 s at 60 fps), so the TV's rate isn't switched twice.
public struct FrameRateMeter: Sendable {
    public static let quick = 48, full = 120
    public private(set) var stamps: [Int64] = []
    public private(set) var fps: Double?
    public init() {}

    /// A frame's stamp (µs); the rate when this frame settles it, else nil.
    public mutating func add(_ us: Int64) -> Double? {
        guard stamps.count < Self.full else { return nil }
        stamps.append(us)
        let n = stamps.count
        guard n == Self.quick && !roughStamps(stamps) || n == Self.full && fps == nil else { return nil }
        fps = frameRateFrom(stamps)
        return fps
    }

    public mutating func reset() { stamps = []; fps = nil }
}
