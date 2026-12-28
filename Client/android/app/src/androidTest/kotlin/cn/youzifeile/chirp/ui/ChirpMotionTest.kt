package cn.youzifeile.chirp.ui

import androidx.activity.ComponentActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class ChirpMotionTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test fun tabsStayCoveredDuringFastSwitches() = checkCoverage(tabs = true)

    @Test fun detailStaysCoveredOnPushAndPop() = checkCoverage(tabs = false)

    @Test fun roomStaysCoveredDuringVerticalTransitions() = checkCoverage(tabs = false, vertical = true)

    private fun checkCoverage(tabs: Boolean, vertical: Boolean = false) {
        var page by mutableIntStateOf(0)
        val colors = listOf(Color.Red, Color.Green, Color.Yellow)
        compose.setContent {
            val area = Modifier.size(97.dp, 73.dp).clipToBounds().background(Color.Blue).testTag("pages")
            if (tabs) TabContent(page, area, "Tabs") { Box(Modifier.fillMaxSize().background(colors[it])) }
            else DetailContent(page, "Detail", depth = { it }, modifier = area, vertical = { vertical }) {
                Box(Modifier.fillMaxSize().background(colors[it]))
            }
        }
        val pages = compose.onNodeWithTag("pages")
        compose.waitForIdle()
        compose.mainClock.autoAdvance = false
        fun switchTo(target: Int, frames: Int) {
            compose.runOnIdle { page = target }
            repeat(frames) { frame ->
                compose.mainClock.advanceTimeByFrame()
                // Only the background has blue. A semantics node can still exist at zero opacity.
                val pixels = pages.captureToImage().toPixelMap()
                val length = if (vertical) pixels.height else pixels.width
                for (i in 0 until length) {
                    val pixel = if (vertical) pixels[pixels.width / 2, i] else pixels[i, pixels.height / 2]
                    assertTrue("page $target, frame $frame, pixel $i", pixel.blue < .02f)
                }
            }
        }
        try {
            switchTo(1, 20)
            assertEquals(colors[1], pages.captureToImage().toPixelMap()[0, 0])
            switchTo(0, 20)
            assertEquals(colors[0], pages.captureToImage().toPixelMap()[0, 0])
            switchTo(1, 6)
            switchTo(2, 5)
            switchTo(0, 20)
        } finally {
            compose.mainClock.autoAdvance = true
        }
        assertEquals(colors[0], pages.captureToImage().toPixelMap()[0, 0])
    }
}
