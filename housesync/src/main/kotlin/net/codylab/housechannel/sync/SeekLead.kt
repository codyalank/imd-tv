package net.codylab.housechannel.sync

/**
 * A seek rebuffers before it plays, and the house clock keeps running meanwhile, so a seek aimed
 * exactly at the target lands behind it by roughly the rebuffer time. SeekLead learns that time
 * from what each seek actually achieved and aims that far ahead next time.
 */
class SeekLead(initialMs: Double = 400.0, private val maxMs: Double = 2_000.0) {
    var leadMs: Double = initialMs
        private set

    /** Position jump for an error of [errMs] (+ = behind): the error plus the expected rebuffer. */
    fun jumpMs(errMs: Double): Long = Math.round(errMs + leadMs)

    /** Feed the sync error measured once playback resumed after a seek. */
    fun observe(residualErrMs: Double) {
        leadMs = (leadMs + 0.8 * residualErrMs).coerceIn(0.0, maxMs)
    }
}
