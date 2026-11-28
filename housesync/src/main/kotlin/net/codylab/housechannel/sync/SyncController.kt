package net.codylab.housechannel.sync

import kotlin.math.abs

/** What the player should do this tick. */
sealed interface Correction {
    /** Play at [rate] (1.0 = in sync). */
    data class Rate(val rate: Float) : Correction

    /** Jump [byMs] forward (positive) or back (negative) in the stream. */
    data class Seek(val byMs: Long) : Correction
}

/**
 * The house sync rule shared with the web and tvOS players
 * (spec 2026-09-16 "Sync", thresholds 40 / 500 / 1000 ms).
 *
 * latency = serverNow − played wall clock (PDT-based)
 * target  = house delay + room offset
 * err     = latency − target   (+ = behind, − = ahead)
 */
object SyncController {
    const val DEAD_BAND_MS = 40.0
    const val FAST_BAND_MS = 500.0
    const val SEEK_MS = 1000.0
    /** After a (re)load or rebuffer, seek straight to target if further off than this. */
    const val SNAP_MS = 100.0
    const val TICK_MS = 500L

    fun latencyMs(serverNowMs: Double, playedWallClockMs: Double): Double =
        serverNowMs - playedWallClockMs

    fun errMs(latencyMs: Double, houseDelayMs: Double, offsetMs: Double): Double =
        latencyMs - (houseDelayMs + offsetMs)

    fun decide(errMs: Double): Correction = when {
        abs(errMs) > SEEK_MS -> Correction.Seek(Math.round(errMs))
        errMs > FAST_BAND_MS -> Correction.Rate(1.05f)
        errMs > DEAD_BAND_MS -> Correction.Rate(1.01f)
        errMs < -FAST_BAND_MS -> Correction.Rate(0.95f)
        errMs < -DEAD_BAND_MS -> Correction.Rate(0.99f)
        else -> Correction.Rate(1.0f)
    }
}
