package net.codylab.housechannel.sync

import kotlin.test.Test
import kotlin.test.assertEquals

class SyncControllerTest {
    private fun rate(err: Double) = (SyncController.decide(err) as Correction.Rate).rate

    @Test fun deadBandHoldsNormalSpeed() {
        assertEquals(1.0f, rate(0.0))
        assertEquals(1.0f, rate(40.0))     // boundary is inclusive of the band
        assertEquals(1.0f, rate(-40.0))
    }

    @Test fun behindSpeedsUp() {
        assertEquals(1.01f, rate(40.1))
        assertEquals(1.01f, rate(500.0))
        assertEquals(1.05f, rate(500.1))
        assertEquals(1.05f, rate(1000.0))
    }

    @Test fun aheadSlowsDown() {
        assertEquals(0.99f, rate(-40.1))
        assertEquals(0.99f, rate(-500.0))
        assertEquals(0.95f, rate(-500.1))
        assertEquals(0.95f, rate(-1000.0))
    }

    @Test fun farOffSeeksByTheError() {
        assertEquals(Correction.Seek(1001), SyncController.decide(1000.6))
        assertEquals(Correction.Seek(-2500), SyncController.decide(-2500.0))
    }

    @Test fun errMathMatchesWebPlayer() {
        val latency = SyncController.latencyMs(serverNowMs = 10_000.0, playedWallClockMs = 4_000.0)
        assertEquals(6_000.0, latency)
        // house 5000 + room -84 → target 4916; 6000 - 4916 = +1084 (behind)
        assertEquals(1_084.0, SyncController.errMs(latency, 5_000.0, -84.0))
    }
}

class ClockMathTest {
    @Test fun sampleOffsetIsMidpoint() {
        val s = ClockMath.sample(t0LocalMs = 100.0, serverMs = 1_060.0, t2LocalMs = 120.0)
        assertEquals(20.0, s.rttMs)
        assertEquals(950.0, s.offsetMs)
    }

    @Test fun bestPicksMinRtt() {
        val samples = listOf(ClockSample(9.0, 1.0), ClockSample(0.4, 2.0), ClockSample(3.0, 3.0))
        assertEquals(ClockSample(0.4, 2.0), ClockMath.best(samples))
        assertEquals(null, ClockMath.best(emptyList()))
        assertEquals(null, ClockMath.best(listOf(ClockSample(-1.0, 5.0))))
    }
}

class BackoffTest {
    @Test fun doublesToCapAndResets() {
        val b = Backoff()
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L),
            List(7) { b.nextDelayMs() })
        b.reset()
        assertEquals(1_000L, b.nextDelayMs())
    }
}

class StallDetectorTest {
    @Test fun flagsOnlyAfterLimitWhilePlaying() {
        val d = StallDetector(limitMs = 10_000)
        assertEquals(false, d.update(0, 500, true))
        assertEquals(false, d.update(10_000, 500, true))
        assertEquals(true, d.update(10_001, 500, true))
        assertEquals(false, d.update(10_500, 700, true))          // moved again
        assertEquals(false, d.update(30_000, 700, false))         // paused/loading on purpose
        assertEquals(false, d.update(39_000, 700, true))
    }
}
