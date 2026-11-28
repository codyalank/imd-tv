package net.codylab.housechannel.sync

/** 1 → 2 → 4 → … → 30 s reconnect backoff (spec: "Can't reach the relay"). */
class Backoff(private val startMs: Long = 1_000, private val maxMs: Long = 30_000) {
    private var next = startMs

    fun nextDelayMs(): Long {
        val d = next
        next = (next * 2).coerceAtMost(maxMs)
        return d
    }

    fun reset() {
        next = startMs
    }
}

/**
 * Flags a player that should be playing but whose position hasn't moved for [limitMs]
 * (spec: "stalled > 10 s → rebuild the item"). Feed it every tick.
 */
class StallDetector(private val limitMs: Long = 10_000) {
    private var lastPos = Long.MIN_VALUE
    private var lastMoveAt = 0L

    /** @return true when the player has been stuck for longer than the limit. */
    fun update(nowMs: Long, positionMs: Long, shouldBePlaying: Boolean): Boolean {
        if (!shouldBePlaying || positionMs != lastPos) {
            lastPos = positionMs
            lastMoveAt = nowMs
            return false
        }
        return nowMs - lastMoveAt > limitMs
    }

    fun reset(nowMs: Long) {
        lastPos = Long.MIN_VALUE
        lastMoveAt = nowMs
    }
}
