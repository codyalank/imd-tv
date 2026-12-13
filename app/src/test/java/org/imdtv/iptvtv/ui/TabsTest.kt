package org.imdtv.iptvtv.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class TabsTest {
    @Test fun recordingsHiddenWhenOff() = assertFalse(Tab.RECORDINGS in visibleTabs(false))
    @Test fun recordingsBeforeSettingsWhenOn() =
        assertEquals(listOf(Tab.SEARCH, Tab.LIVE, Tab.MOVIES, Tab.SERIES, Tab.RECORDINGS, Tab.SETTINGS), visibleTabs(true))
    // House TV: House Channel sits next to Live, and only where it's switched on (Xcube's blades never pass it).
    @Test fun houseHiddenUnlessOn() = assertFalse(Tab.HOUSE in visibleTabs(true, true))
    @Test fun houseAfterLive() =
        assertEquals(listOf(Tab.SEARCH, Tab.LIVE, Tab.HOUSE, Tab.MOVIES, Tab.SERIES, Tab.SETTINGS), visibleTabs(false, false, houseOn = true))
    // Follower-only (pure controller / no playlist): only House and Settings — Live, Movies, Series, Search hidden.
    @Test fun followerOnlyShowsHouseAndSettings() =
        assertEquals(listOf(Tab.HOUSE, Tab.SETTINGS), visibleTabs(true, true, houseOn = true, followerOnly = true))
    @Test fun followerOnlyWins() =
        assertEquals(listOf(Tab.HOUSE, Tab.SETTINGS), visibleTabs(recordingOn = true, sportsOn = true, houseOn = false, followerOnly = true))
}
