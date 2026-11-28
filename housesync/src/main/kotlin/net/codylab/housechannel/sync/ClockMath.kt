package net.codylab.housechannel.sync

/** One /ws/time round trip. Times in ms; t0/t2 on the local monotonic clock. */
data class ClockSample(val rttMs: Double, val offsetMs: Double)

/** Min-RTT clock offset estimation, the same rule as the web player. */
object ClockMath {
    const val STARTUP_SAMPLES = 30
    const val RESYNC_SAMPLES = 8
    const val RESYNC_INTERVAL_MS = 60_000L

    /** serverNow ≈ local + offset, assuming a symmetric path. */
    fun sample(t0LocalMs: Double, serverMs: Double, t2LocalMs: Double): ClockSample =
        ClockSample(rttMs = t2LocalMs - t0LocalMs, offsetMs = serverMs - (t0LocalMs + t2LocalMs) / 2)

    /** The lowest-RTT sample has the least queueing asymmetry; null if there are none. */
    fun best(samples: List<ClockSample>): ClockSample? =
        samples.filter { it.rttMs >= 0 }.minByOrNull { it.rttMs }
}
