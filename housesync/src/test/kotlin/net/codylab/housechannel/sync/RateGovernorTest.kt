package net.codylab.housechannel.sync

import kotlin.math.abs
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RateGovernorTest {
    private fun feed(g: RateGovernor, errs: List<Double>, t0: Long = 0, step: Long = 500): List<Correction?> =
        errs.mapIndexed { i, e -> g.update(e, true, t0 + i * step) }

    @Test fun waitsForThreeReadingsAndUsesTheMedian() {
        val g = RateGovernor()
        val out = feed(g, listOf(200.0, 5_000.0, 190.0))
        assertNull(out[0]); assertNull(out[1])
        val r = out[2] as Correction.Rate                   // median 200 → ~1.01, not a seek
        assertTrue(abs(r.rate - 1.01f) < 0.002f, "rate ${r.rate}")
    }

    @Test fun oneGlitchCannotSeek() {
        val g = RateGovernor()
        feed(g, listOf(0.0, 0.0, 0.0))
        assertNull(g.update(2_500.0, true, 2_000))         // median still 0
        assertEquals(Correction.Seek(2_500), g.update(2_500.0, true, 2_500))
    }

    @Test fun frozenReadingsAreIgnored() {
        val g = RateGovernor()
        feed(g, listOf(10.0, 10.0, 10.0))
        repeat(5) { assertNull(g.update(10.0 + 500 * (it + 1), false, 2_000L + it * 500)) }
        assertEquals(1.0f, g.rate)
    }

    @Test fun deadBandLeavesSpeedAlone() {
        val g = RateGovernor()
        feed(g, List(20) { if (it % 2 == 0) 15.0 else -15.0 }).forEach { assertNull(it) }
        assertEquals(1.0f, g.rate)
    }

    @Test fun proportionalAndClamped() {
        val g = RateGovernor()
        assertTrue(abs((feed(g, listOf(-200.0, -200.0, -200.0)).last() as Correction.Rate).rate - 0.99f) < 0.002f)
        val h = RateGovernor()
        assertEquals(Correction.Rate(1.048f), feed(h, listOf(950.0, 950.0, 950.0)).last())  // 1 + 950*kp
        feed(h, List(40) { 990.0 }, t0 = 1_500)             // integral grows too: rate clamps at 1.05
        assertEquals(1.05f, h.rate)
    }

    @Test fun holdAndMinStep() {
        val g = RateGovernor()
        feed(g, listOf(200.0, 200.0, 200.0))                // change at t=1000
        assertNull(g.update(400.0, true, 1_500))            // wants more, but held for 1 s
        assertNull(g.update(201.0, true, 2_600))            // median ~200: under min step
    }

    @Test fun resetKeepsLearnedDriftUnlessTimelineChanged() {
        val g = RateGovernor()
        feed(g, List(60) { -300.0 })
        val learned = g.baseRate
        assertTrue(learned < 1.0)
        g.reset()
        assertEquals(learned, g.baseRate)
        assertEquals(1.0f, g.rate)
        g.reset(keepDrift = false)
        assertEquals(1.0, g.baseRate)
    }

    /**
     * Plant simulation matching the live measurement 2026-11-01 (CBS): the channel's PDT runs
     * 1.9% slow, so the relay's house target creeps in 50 ms steps. The old banded controller
     * drifted 450-750 ms ahead and lurched; this one must hold within ±100 ms after settling.
     */
    @Test fun holdsAgainstHouseDelayCreep() {
        for (slope in listOf(0.0, 0.01, 0.019, 0.03)) {
            val rnd = Random(7)
            val g = RateGovernor()
            var target = 0.0; var need = 0.0; var latency = 300.0; var rate = 1.0
            var worst = 0.0
            var t = 0L
            while (t < 600_000) {
                need += slope * 500
                if (need - target >= 50) target += 50
                latency += (1 - rate) * 500
                val err = latency - target + rnd.nextDouble(-10.0, 10.0)
                when (val c = g.update(err, true, t)) {
                    is Correction.Rate -> rate = c.rate.toDouble()
                    is Correction.Seek -> { latency -= c.byMs; g.reset() }
                    null -> {}
                }
                if (t > 120_000) worst = maxOf(worst, abs(latency - target))
                t += 500
            }
            assertTrue(worst < 100, "slope $slope: worst error $worst ms")
            assertTrue(abs(g.baseRate - (1 - slope)) < 0.004, "slope $slope: learned ${g.baseRate}")
        }
    }
}
