package org.imdtv.iptvtv.ui

import android.graphics.BitmapFactory
import androidx.activity.ComponentActivity
import androidx.compose.foundation.text.BasicText
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import org.imdtv.iptvtv.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w960dp-h540dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class OpeningLogoTest {
    @get:Rule val rule = createAndroidComposeRule<ComponentActivity>()

    private val layers by lazy {
        listOf(R.drawable.opening_box, R.drawable.opening_stand, R.drawable.opening_tv, R.drawable.opening_imd).map {
            BitmapFactory.decodeResource(rule.activity.resources, it, BitmapFactory.Options().apply { inScaled = false }).asImageBitmap()
        }
    }

    private fun frame(ms: Float, change: (OpeningFrame) -> OpeningFrame = { it }): android.graphics.Bitmap {
        val image = ImageBitmap(960, 540)
        CanvasDrawScope().draw(Density(1f), LayoutDirection.Ltr, Canvas(image), Size(960f, 540f)) {
            drawRect(Color(0xFF1A39A6))
            drawOpening(layers, change(openingFrame(ms)))
        }
        return image.asAndroidBitmap()
    }

    @Test fun endsOnTheLogoAtRest() {
        val f = openingFrame(OPENING_MS.toFloat())
        assertEquals(OpeningFrame(1f, 1f, 0f, 1f, 0f, 0f, 192f, 0f), f)
        assertEquals(f, openingFrame(9_999f))
        assertEquals(0f, openingFrame(0f).let { it.box + it.stand + it.tv + it.sweep }, 0f)
    }

    /** IMD must be wholly behind the box's edge before it comes out. */
    @Test fun nothingShowsAtTheStart() {
        val b = frame(0f)
        for (x in 0 until 960 step 3) for (y in 0 until 540 step 3) assertEquals("$x,$y", 0xFF1A39A6.toInt(), b.getPixel(x, y))
    }

    @Test fun theStreakStaysInsideTheGlass() {
        // Same units as drawOpening: the box and the stand, with a pixel to spare for soft edges.
        val u = openingUnit(Size(960f, 540f)); val left = (960 - 160 * u) / 2; val top = (540 - 136 * u) / 2
        fun inside(px: Int, py: Int): Boolean {
            val x = (px - left) / u; val y = (py - top) / u; val e = 1.5f / u
            return x in 4 - e..156 + e && y in 11.5f - e..111.5f + e || x in 56 - e..104 + e && y in 116.5f - e..124.5f + e
        }
        var lit = 0; var litStand = 0
        for (ms in 1_700..2_500 step 100) {
            val with = frame(ms.toFloat()); val without = frame(ms.toFloat()) { it.copy(sweep = 0f) }
            for (x in 0 until 960 step 2) for (y in 0 until 540 step 2) if (with.getPixel(x, y) != without.getPixel(x, y)) {
                assertTrue("$ms ms: $x,$y", inside(x, y))
                lit++; if ((y - top) / u > 115) litStand++
            }
        }
        assertTrue("the streak is drawn ($lit) and crosses the stand ($litStand)", lit > 1_000 && litStand > 20)
    }

    @Test fun theScreensWaitForTheLogoAndASkipBringsThem() {
        val opening = Opening(play = true)
        rule.mainClock.autoAdvance = false
        rule.activity.setContentAfterLogo(opening) { BasicText("guide") }
        rule.mainClock.advanceTimeBy(500)
        rule.waitForIdle()
        rule.onNodeWithText("guide").assertDoesNotExist()
        rule.runOnUiThread { opening.end(); androidx.compose.runtime.snapshots.Snapshot.sendApplyNotifications() }
        repeat(60) { rule.mainClock.advanceTimeByFrame(); rule.waitForIdle() }
        rule.onNodeWithText("guide").assertExists()
        assertEquals(Opening.Phase.GONE, opening.phase)
    }

    /** Not upscaled on a 1080p box (blurry, user 2 Dec): the 800 px layers are drawn at most at their own size. */
    @Test fun drawnNoBiggerThanTheLayers() {
        assertTrue(160 * openingUnit(Size(1920f, 1080f)) <= layers[0].width)
        assertTrue(160 * openingUnit(Size(1920f, 1080f)) < 1920 * .35f)
    }

    @Test fun noLogoWhenNotCold() {
        rule.activity.setContentAfterLogo(Opening(play = false)) { BasicText("guide") }
        rule.onNodeWithText("guide").assertExists()
    }
}
