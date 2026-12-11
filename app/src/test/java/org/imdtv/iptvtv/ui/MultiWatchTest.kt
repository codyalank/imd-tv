package org.imdtv.iptvtv.ui

import org.imdtv.iptvtv.data.db.ChannelEntity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** #65 Multi-Watch: four channels at most, each once; leaving for a tile's channel drops a stale live player. */
class MultiWatchTest {
    private fun ch(id: Long) = ChannelEntity(id = id, providerId = 1, categoryId = null, remoteId = "$id", name = "c$id", logo = null, number = null, tvgId = null, streamUrl = "u$id")

    @Test fun addsOnceAndAFifthReplacesTheLast() {
        var l = emptyList<ChannelEntity>()
        for (i in 1L..4) l = withMulti(l, ch(i))
        assertEquals(listOf(1L, 2, 3, 4), l.map { it.id })
        assertEquals(l, withMulti(l, ch(2)))
        assertEquals(listOf(1L, 2, 3, 5), withMulti(l, ch(5)).map { it.id })
    }

    /** #81: every tile on screen, none over another in the grid; small ones stack in the corner over the main picture. */
    @Test fun tilesFitTheScreen() {
        for (pip in listOf(false, true)) for (n in 1..4) {
            val r = (0 until n).map { multiRect(it, n, pip, 960f, 540f) }
            assertTrue(r.all { it.x >= 0 && it.y >= 0 && it.x + it.w <= 960.1f && it.y + it.h <= 540.1f })
            val apart = if (pip) r.drop(1) else r
            for (a in apart.indices) for (b in apart.indices) if (a < b)
                assertTrue(apart[a].x + apart[a].w <= apart[b].x || apart[b].x + apart[b].w <= apart[a].x || apart[a].y + apart[a].h <= apart[b].y || apart[b].y + apart[b].h <= apart[a].y)
        }
        assertEquals(960f, multiRect(0, 3, true, 960f, 540f).w)
    }

    @Test fun leavingFromFullScreenGoesBackToTheGuide() {
        assertEquals(listOf(Screen.Live), leftMulti(listOf(Screen.Live, Screen.Player("A", live = true), Screen.MultiWatch)))
        assertEquals(listOf(Screen.Live), leftMulti(listOf(Screen.Live, Screen.MultiWatch)))
        assertEquals(listOf(Screen.Player("A", live = true)), leftMulti(listOf(Screen.Player("A", live = true), Screen.MultiWatch))) // never empty
    }
}
