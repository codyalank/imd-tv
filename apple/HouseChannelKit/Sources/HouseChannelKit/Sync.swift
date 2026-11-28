import Foundation

/// What the player should do this tick.
public enum Correction: Equatable {
    /// Play at this rate (1.0 = in sync).
    case rate(Double)
    /// Jump this many ms forward (positive) or back (negative) in the stream.
    case seek(byMs: Int64)
}

/// Kotlin's Math.round: half rounds toward +infinity.
@inline(__always) func roundHalfUp(_ v: Double) -> Int64 { Int64((v + 0.5).rounded(.down)) }

/// The house sync rule shared with the web, Android and LG players
/// (spec 2026-09-16 "Sync", thresholds 40 / 500 / 1000 ms).
///
///     latency = serverNow − played wall clock (PDT-based)
///     target  = house delay + room offset
///     err     = latency − target   (+ = behind, − = ahead)
public enum SyncController {
    public static let deadBandMs = 40.0
    public static let fastBandMs = 500.0
    public static let seekMs = 1000.0
    /// After a (re)load or rebuffer, seek straight to target if further off than this.
    public static let snapMs = 100.0
    public static let tickMs: UInt64 = 500

    public static func latencyMs(serverNowMs: Double, playedWallClockMs: Double) -> Double {
        serverNowMs - playedWallClockMs
    }

    public static func errMs(latencyMs: Double, houseDelayMs: Double, offsetMs: Double) -> Double {
        latencyMs - (houseDelayMs + offsetMs)
    }

    public static func decide(_ errMs: Double) -> Correction {
        if abs(errMs) > seekMs { return .seek(byMs: roundHalfUp(errMs)) }
        if errMs > fastBandMs { return .rate(1.05) }
        if errMs > deadBandMs { return .rate(1.01) }
        if errMs < -fastBandMs { return .rate(0.95) }
        if errMs < -deadBandMs { return .rate(0.99) }
        return .rate(1.0)
    }
}

/// Playback-rate controller for the house sync loop (PI, with real-TV filtering).
/// Port of android/sync RateGovernor.kt — keep the two identical.
///
/// A channel's PDT clock can run 1-2% off wall time, so the house delay creeps and every room
/// must play at e.g. 0.981x indefinitely. The integral term learns that drift as a base rate;
/// the proportional term closes what's left. Frozen readings are dropped, decisions use the
/// median of the last `window` readings, and rate changes are rate-limited.
public final class RateGovernor {
    public let deadMs: Double
    public let kp: Double
    public let ki: Double
    public let baseMin: Double, baseMax: Double
    public let rateMin: Double, rateMax: Double
    public let minStep: Double
    public let holdMs: Int64
    public let seekMs: Double
    public let window: Int

    private var errs: [Double] = []
    private var lastTickAt: Int64?
    private var lastChangeAt: Int64 = Int64.min / 2

    /// The rate last handed to the player.
    public private(set) var rate: Double = 1.0
    /// Learned drift of the current channel (1.0 = PDT runs at wall-clock speed).
    public private(set) var baseRate: Double = 1.0

    public init(deadMs: Double = 20, kp: Double = 0.00005, ki: Double = 0.000002,
                baseMin: Double = 0.97, baseMax: Double = 1.03,
                rateMin: Double = 0.95, rateMax: Double = 1.05,
                minStep: Double = 0.002, holdMs: Int64 = 1_000,
                seekMs: Double = SyncController.seekMs, window: Int = 3) {
        self.deadMs = deadMs; self.kp = kp; self.ki = ki
        self.baseMin = baseMin; self.baseMax = baseMax
        self.rateMin = rateMin; self.rateMax = rateMax
        self.minStep = minStep; self.holdMs = holdMs; self.seekMs = seekMs; self.window = window
    }

    /// The filtered error, or nil until enough good readings have arrived.
    public var medianErrMs: Double? {
        guard errs.count >= window else { return nil }
        return errs.sorted()[errs.count / 2]
    }

    /// Forget readings after a seek or reload; the player is back at 1.0x.
    /// Keep the learned drift unless the timeline changed (new channel/ingest).
    public func reset(keepDrift: Bool = true) {
        errs.removeAll()
        lastTickAt = nil
        rate = 1.0
        if !keepDrift { baseRate = 1.0 }
    }

    /// Feed one tick. `advanced` = playback position moved since the last tick.
    /// Returns the correction to apply, or nil to leave the player alone this tick.
    public func update(errMs: Double, advanced: Bool, nowMs: Int64) -> Correction? {
        guard advanced else { return nil }              // frozen reading: no information
        errs.append(errMs)
        while errs.count > window { errs.removeFirst() }
        guard let m = medianErrMs else { return nil }
        if abs(m) > seekMs { return .seek(byMs: roundHalfUp(m)) }

        let dtS = lastTickAt.map { min(max(Double(nowMs - $0) / 1000.0, 0), 2) } ?? 0
        lastTickAt = nowMs
        baseRate = min(max(baseRate + ki * m * dtS, baseMin), baseMax)
        let push = abs(m) <= deadMs ? 0 : kp * m
        let wanted = (min(max(baseRate + push, rateMin), rateMax) * 1000).rounded() / 1000
        if abs(wanted - rate) < minStep { return nil }
        if nowMs - lastChangeAt < holdMs { return nil }
        rate = wanted
        lastChangeAt = nowMs
        return .rate(rate)
    }
}

/// A seek rebuffers before it plays while the house clock keeps running, so a seek aimed
/// exactly at the target lands behind it by about the rebuffer time. SeekLead learns that
/// time from what each seek achieved and aims that far ahead next time.
public final class SeekLead {
    public private(set) var leadMs: Double
    private let maxMs: Double

    public init(initialMs: Double = 400, maxMs: Double = 2_000) {
        leadMs = initialMs
        self.maxMs = maxMs
    }

    /// Position jump for an error of `errMs` (+ = behind): the error plus the expected rebuffer.
    public func jumpMs(_ errMs: Double) -> Int64 { roundHalfUp(errMs + leadMs) }

    /// Feed the sync error measured once playback resumed after a seek.
    public func observe(_ residualErrMs: Double) {
        leadMs = min(max(leadMs + 0.8 * residualErrMs, 0), maxMs)
    }
}

/// Seek-only correction for players that don't honour fine playback rates (port of webos sync.js
/// `seekOnly`). Measured on the Apple TV 4K (tvOS 27, AVPlayer HLS): asking 1.035-1.05x delivered
/// 0.977-1.021x, wobbling, so the PI loop lurched (visible skipping). At exactly 1.0 it plays at
/// 1.0000x, so the error only moves when the house target moves, and an occasional seek holds it.
///
/// tvOS defaults: band 100 ms because `currentDate()` steps ±67 ms at segment boundaries on
/// drifting channels (the LG uses 50 ms).
public enum SeekOnly {
    public static let bandMs = 100.0
    public static let minGapMs: Int64 = 15_000
    public static let fastMs = 200.0
    public static let settleMs: Int64 = 4_000

    /// Returns the seek (ms, + = jump forward) to make now, or nil.
    public static func decide(medianErrMs: Double?, sinceSeekMs: Int64, bandMs: Double = bandMs,
                              minGapMs: Int64 = minGapMs, fastMs: Double = fastMs,
                              settleMs: Int64 = settleMs) -> Int64? {
        guard let m = medianErrMs, abs(m) > bandMs else { return nil }
        // small errors wait out minGapMs (each seek is a tiny glitch); audible ones only wait for
        // the previous seek to settle
        if abs(m) <= fastMs, sinceSeekMs < minGapMs { return nil }
        if sinceSeekMs < settleMs { return nil }
        return roundHalfUp(m)
    }
}

/// Small speed trim for players that only honour small rates. Measured 2026-11-26 on the
/// Apple TV 4K (tvOS 27) with no seeks in the window: asked 0.998 → 0.9980x (both .timeDomain and
/// .varispeed), 1.000 → 1.0000x. The big rates (1.035-1.05x) that looked broken were contaminated
/// by seeks and stall-avoidance waits. The IPTV sources run ~0.2% slow (the house target creeps up
/// ~8 s/hour), so a player at exactly 1.0 runs ahead and needed ~36 corrective seeks an hour.
/// Trim follows the creep and small glides; SeekOnly still handles anything past its band.
public final class RateTrim {
    // Measured exact with no seek in the window: 0.97 → 0.9700x, 0.998 → 0.9980x. Slowing down
    // never runs out of buffer, so no stall-avoidance waits; speeding up eats the cushion, so it
    // stays at the +1% verified. Sources whose PDT runs fast (Milwaukee FOX, ~3%) need ~0.97.
    public static let maxSlow = 0.04
    public static let maxFast = 0.01
    // Gains from a simulation of the real loop (seek-only band 100 ms / 15 s gap, 67 ms
    // currentDate steps): H 10 s, Ti 40 s, tau 10 s left zero seeks after 3 min for sources needing
    // 0.97, 0.998, 1.0 and 1.008x; H 20 / Ti 20 still seeked every ~10 s on a 3% source.
    public static let horizonMs = 10_000.0      // close the error over ~10 s
    public static let tauMs = 10_000.0          // smoothing: averages the 67 ms currentDate steps
    public static let quantum = 0.0005          // don't touch the rate for less than this
    public static let integralMs = 40_000.0     // base rate learns the source's speed

    public static let seekLearn = 0.7           // how far one seek's evidence moves the base
    public static let minIntervalMs = 6_000.0   // shorter intervals say too little about the rate

    public private(set) var smoothedErrMs: Double?
    /// Learned steady rate offset (the source's speed, e.g. -0.03 for a source 3% fast). Survives
    /// seeks; forget() on a new channel.
    public private(set) var base = 0.0
    private var lastAtMs: Int64?
    private var intervalStartMs: Int64?
    private var rateTimeMs = 0.0               // ∑ rate·dt since the last seek
    private var playedMs = 0.0                 // ∑ dt since the last seek
    private var lastPlayAtMs: Int64?

    public init() {}

    /// Rate to play at right after a seek: the learned source speed (not 1.0, which throws it away).
    public var restRate: Double { Self.rate(forErrMs: 0, base: base) }

    /// New channel: a different source, a different speed.
    public func forget() { base = 0; reset(); intervalStartMs = nil; rateTimeMs = 0; playedMs = 0; lastPlayAtMs = nil }

    /// Smoothing restarts; the learned base rate stays.
    public func reset() { smoothedErrMs = nil; lastAtMs = nil }

    /// Call every tick while playing (also while settling after a seek) with the applied rate.
    public func playing(rate: Double, nowMs: Int64) {
        if let t = lastPlayAtMs {
            let dt = Double(max(0, nowMs - t))
            rateTimeMs += rate * dt
            playedMs += dt
        }
        lastPlayAtMs = nowMs
        if intervalStartMs == nil { intervalStartMs = nowMs }
    }

    /// A corrective seek of `errMs` (+ = was behind) ends an interval: the rate that would have held
    /// is the average rate played plus err/interval. Learn from it, then start a new interval.
    public func seeked(errMs: Double, nowMs: Int64) {
        if playedMs >= Self.minIntervalMs, abs(errMs) < 1_000 {
            let est = rateTimeMs / playedMs + errMs / playedMs - 1
            base = max(-Self.maxSlow, min(Self.maxFast, base + Self.seekLearn * (est - base)))
        }
        reset()
        intervalStartMs = nowMs; rateTimeMs = 0; playedMs = 0; lastPlayAtMs = nowMs
    }

    /// Feed one sync error (+ = behind); returns the rate to play at.
    public func update(errMs: Double, nowMs: Int64) -> Double {
        var dt = 0.0
        if let s = smoothedErrMs, let t = lastAtMs {
            dt = Double(max(0, nowMs - t))
            let a = min(1, dt / Self.tauMs)
            smoothedErrMs = s + a * (errMs - s)
        } else {
            smoothedErrMs = errMs
        }
        lastAtMs = nowMs
        let e = smoothedErrMs ?? errMs
        base = max(-Self.maxSlow, min(Self.maxFast, base + e / Self.horizonMs * dt / Self.integralMs))
        return Self.rate(forErrMs: e, base: base)
    }

    /// 1 + base + err/horizon, clamped to -maxSlow…+maxFast, rounded to the quantum (+ err = behind = faster).
    public static func rate(forErrMs e: Double, base: Double = 0) -> Double {
        let r = 1 + max(-maxSlow, min(maxFast, base + e / horizonMs))
        return (r / quantum).rounded() * quantum
    }
}

/// 1 → 2 → 4 → … → 30 s reconnect backoff.
public final class Backoff {
    private let startMs: Int64, maxMs: Int64
    private var next: Int64

    public init(startMs: Int64 = 1_000, maxMs: Int64 = 30_000) {
        self.startMs = startMs; self.maxMs = maxMs; next = startMs
    }

    public func nextDelayMs() -> Int64 {
        let d = next
        next = min(next * 2, maxMs)
        return d
    }

    public func reset() { next = startMs }
}

/// Flags a player that should be playing but whose position hasn't moved for `limitMs`.
public final class StallDetector {
    private let limitMs: Int64
    private var lastPos = Int64.min
    private var lastMoveAt: Int64 = 0

    public init(limitMs: Int64 = 10_000) { self.limitMs = limitMs }

    /// True when the player has been stuck for longer than the limit.
    public func update(nowMs: Int64, positionMs: Int64, shouldBePlaying: Bool) -> Bool {
        if !shouldBePlaying || positionMs != lastPos {
            lastPos = positionMs
            lastMoveAt = nowMs
            return false
        }
        return nowMs - lastMoveAt > limitMs
    }

    public func reset(nowMs: Int64) {
        lastPos = Int64.min
        lastMoveAt = nowMs
    }
}

/// One /ws/time round trip. Times in ms; t0/t2 on the local monotonic clock.
public struct ClockSample: Equatable {
    public let rttMs: Double
    public let offsetMs: Double
    public init(rttMs: Double, offsetMs: Double) { self.rttMs = rttMs; self.offsetMs = offsetMs }
}

/// Min-RTT clock offset estimation, the same rule as the web player.
public enum ClockMath {
    public static let startupSamples = 30
    public static let resyncSamples = 8
    public static let resyncIntervalMs: UInt64 = 60_000

    /// serverNow ≈ local + offset, assuming a symmetric path.
    public static func sample(t0LocalMs: Double, serverMs: Double, t2LocalMs: Double) -> ClockSample {
        ClockSample(rttMs: t2LocalMs - t0LocalMs, offsetMs: serverMs - (t0LocalMs + t2LocalMs) / 2)
    }

    /// The lowest-RTT sample has the least queueing asymmetry; nil if there are none.
    public static func best(_ samples: [ClockSample]) -> ClockSample? {
        samples.filter { $0.rttMs >= 0 }.min { $0.rttMs < $1.rttMs }
    }
}
