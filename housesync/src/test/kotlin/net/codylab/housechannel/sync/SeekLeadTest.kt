package net.codylab.housechannel.sync

import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class SeekLeadTest {
    @Test fun aimsAheadByLead() {
        assertEquals(1_400L, SeekLead(400.0).jumpMs(1_000.0))
        assertEquals(-600L, SeekLead(400.0).jumpMs(-1_000.0))
    }

    @Test fun convergesOnTheRealRebufferTime() {
        // Simulated TV: every seek costs 650 ms of rebuffer during which the house clock runs.
        val lead = SeekLead(400.0)
        var residual = 0.0
        repeat(6) {
            val err = 3_000.0
            val landed = err - lead.jumpMs(err) + 650.0   // error left after the seek + rebuffer
            residual = landed
            lead.observe(landed)
        }
        assertTrue(abs(residual) < 20, "residual $residual")
        assertTrue(abs(lead.leadMs - 650) < 20, "lead ${lead.leadMs}")
    }

    @Test fun clamps() {
        val lead = SeekLead(400.0, maxMs = 2_000.0)
        repeat(10) { lead.observe(5_000.0) }
        assertEquals(2_000.0, lead.leadMs)
        repeat(10) { lead.observe(-5_000.0) }
        assertEquals(0.0, lead.leadMs)
    }
}
