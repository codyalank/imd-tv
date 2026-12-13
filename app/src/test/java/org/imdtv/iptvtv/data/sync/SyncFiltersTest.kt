package org.imdtv.iptvtv.data.sync

import org.imdtv.iptvtv.data.backup.BPlaylist
import org.imdtv.iptvtv.data.backup.BSettings
import org.imdtv.iptvtv.data.backup.Backup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncFiltersTest {
    private fun pl(url: String, name: String = url) = BPlaylist(
        name = name, type = "M3U", url = url, userAgent = null, streamFormat = "TS", nameStrip = "",
        epgSources = emptyList(), categories = emptyList(), groups = emptyList(), favourites = emptyList(),
    )

    @Test fun recognisesDispatcharrNameAndIp() {
        assertTrue(isDispatcharrUrl("https://dispatcharr.codylab.net/output/m3u"))
        assertTrue(isDispatcharrUrl("http://10.0.0.208:9191/output/m3u"))
        assertTrue(isDispatcharrUrl("http://Dispatcharr.Codylab.Net/x"))
        assertTrue(isDispatcharrUrl("http://user:pass@10.0.0.208:9191/x"))
    }

    @Test fun ignoresEveryOtherHost() {
        assertFalse(isDispatcharrUrl("https://aiostreams.codylab.net/manifest.json"))
        assertFalse(isDispatcharrUrl("http://usa4k.site/get.php"))
        assertFalse(isDispatcharrUrl("http://10.0.0.129:8000/api/switch"))
        assertFalse(isDispatcharrUrl(""))
        assertFalse(isDispatcharrUrl(null))
    }

    @Test fun stripDropsDispatcharrAndReindexesActive() {
        val a = pl("http://usa4k.site/get.php", "USA4K")
        val b = pl("http://10.0.0.208:9191/output/m3u", "Dispatcharr")
        val c = pl("https://aiostreams.codylab.net/u/1/manifest.json", "Stremio")
        val snap = SyncSnapshot(
            backup = Backup(playlists = listOf(a, b, c), settings = BSettings()),
            logins = listOf(SLogin("u1", "p1"), SLogin("u2", "p2"), SLogin("u3", "p3")),
            active = 2,
        )
        val out = stripForFollower(snap)
        assertEquals(listOf("USA4K", "Stremio"), out.backup.playlists.map { it.name })
        assertEquals(listOf<SLogin?>(SLogin("u1", "p1"), SLogin("u3", "p3")), out.logins) // non-Dispatcharr logins ride along
        assertEquals(1, out.active) // reindexed past the dropped Dispatcharr entry
    }

    @Test fun stripClearsActiveWhenActiveWasDispatcharr() {
        val a = pl("http://usa4k.site/get.php")
        val b = pl("http://10.0.0.208:9191/output/m3u")
        val snap = SyncSnapshot(
            backup = Backup(playlists = listOf(a, b), settings = BSettings()),
            logins = listOf(SLogin("u", "p"), SLogin("u", "p")),
            active = 1,
        )
        assertNull(stripForFollower(snap).active)
    }
}
