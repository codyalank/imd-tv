package net.codylab.housechannel.sync

import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Playback-rate controller for the house sync loop (PI, with real-TV filtering).
 *
 * Why PI: a channel's PDT clock can run slower or faster than wall time (measured 1-2% on
 * some Dispatcharr channels), so the house delay creeps and every room must play at e.g.
 * 0.981x indefinitely. Fixed 1%/5% bands can't hold that: rooms drifted until they lurched or
 * seeked, each at its own moment. The integral term learns the channel's drift as a base rate;
 * the proportional term closes whatever error is left.
 *
 *  - **frozen readings are dropped**: some TVs (Hisense/MediaTek) report a stuck position
 *    after a speed change; that isn't information.
 *  - **median of the last [window] good readings** drives every decision; one glitch can't seek.
 *  - inside [deadMs] only the learned base rate applies (no proportional push).
 *  - rate changes need at least [minStep] difference and [holdMs] since the last change.
 */
class RateGovernor(
    val deadMs: Double = 20.0,
    val kp: Double = 0.00005,          // rate per ms of error: 500 ms behind → +2.5%
    val ki: Double = 0.000002,         // rate per ms·s: learns a steady drift in ~30-60 s
    val baseMin: Double = 0.97,
    val baseMax: Double = 1.03,
    val rateMin: Double = 0.95,
    val rateMax: Double = 1.05,
    val minStep: Double = 0.002,
    val holdMs: Long = 1_000,
    val seekMs: Double = SyncController.SEEK_MS,
    val window: Int = 3,
) {
    private val errs = ArrayDeque<Double>()
    private var lastTickAt: Long? = null
    private var lastChangeAt = Long.MIN_VALUE / 2

    /** The rate last handed to the player. */
    var rate: Float = 1.0f
        private set

    /** Learned drift of the current channel (1.0 = PDT runs at wall-clock speed). */
    var baseRate: Double = 1.0
        private set

    /** The filtered error, or null until enough good readings have arrived. */
    val medianErrMs: Double?
        get() = if (errs.size < window) null else errs.sorted()[errs.size / 2]

    /**
     * Forget readings after a seek or reload; the player is back at 1.0x.
     * Keep the learned drift unless the timeline changed (new channel/ingest).
     */
    fun reset(keepDrift: Boolean = true) {
        errs.clear()
        lastTickAt = null
        rate = 1.0f
        if (!keepDrift) baseRate = 1.0
    }

    /**
     * Feed one tick. [advanced] = playback position moved since the last tick.
     * @return the correction to apply, or null to leave the player alone this tick.
     */
    fun update(errMs: Double, advanced: Boolean, nowMs: Long): Correction? {
        if (!advanced) return null                       // frozen reading: no information
        errs.addLast(errMs)
        while (errs.size > window) errs.removeFirst()
        val m = medianErrMs ?: return null
        if (abs(m) > seekMs) return Correction.Seek(Math.round(m))

        val dtS = lastTickAt?.let { ((nowMs - it) / 1000.0).coerceIn(0.0, 2.0) } ?: 0.0
        lastTickAt = nowMs
        baseRate = (baseRate + ki * m * dtS).coerceIn(baseMin, baseMax)
        val push = if (abs(m) <= deadMs) 0.0 else kp * m
        val wanted = ((baseRate + push).coerceIn(rateMin, rateMax) * 1000).roundToInt() / 1000.0
        if (abs(wanted - rate) < minStep) return null
        if (nowMs - lastChangeAt < holdMs) return null
        rate = wanted.toFloat()
        lastChangeAt = nowMs
        return Correction.Rate(rate)
    }
}
