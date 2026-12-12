package org.imdtv.iptvtv.ui.settings

import org.junit.Assert.assertEquals
import org.junit.Test

class SupportRowTest {
    @Test fun websiteLabelIsTheWebsiteUrlWithoutSchemeOrSlash() {
        assertEquals("codylab.net", WEBSITE_LABEL)
        assertEquals("https://$WEBSITE_LABEL/", WEBSITE_URL)
    }

    @Test fun siteLabelIsTheGithubForkUrlWithoutScheme() {
        assertEquals("github.com/codyalank/imd-tv", SITE_LABEL)
        assertEquals("https://$SITE_LABEL", SITE_URL)
    }

    @Test fun upstreamAttributionPointsAtImdTv() {
        assertEquals("imd-tv.com", UPSTREAM_LABEL)
        assertEquals("https://$UPSTREAM_LABEL/", UPSTREAM_URL)
    }

    @Test fun contactEmailIsCodylab() {
        assertEquals("cody@codylab.net", CONTACT_EMAIL)
    }
}
