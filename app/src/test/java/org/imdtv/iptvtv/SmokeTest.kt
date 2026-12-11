package org.imdtv.iptvtv

import org.junit.Assert.assertEquals
import org.junit.Test

class SmokeTest {
    @Test
    fun applicationIdIsCorrect() {
        assertEquals("net.codylab.housetv", BuildConfig.APPLICATION_ID) // House TV id
    }
}
