package app.dingpin.remote

import app.dingpin.remote.core.viewport.DisplayRect
import app.dingpin.remote.core.viewport.SplitPane
import app.dingpin.remote.core.viewport.ViewportMapper
import app.dingpin.remote.core.viewport.ViewportState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SmartSplitViewportTest {
    @Test
    fun fitCenterInverseProjectionMapsCenterToPointFive() {
        val vp = ViewportState(
            videoWidth = 1920,
            videoHeight = 1080,
            surfaceWidth = 1080,
            surfaceHeight = 2400,
            splitModeEnabled = false
        )
        val rect = ViewportMapper.computeDisplayedVideoRect(vp)
        assertEquals(1080f, rect.width, 0.5f)
        assertEquals(607.5f, rect.height, 0.5f)

        val center = ViewportMapper.screenToVideoNormalized(540f, 1200f, vp)
        assertNotNull(center)
        assertEquals(0.5, center!!.first, 0.005)
        assertEquals(0.5, center.second, 0.005)
    }

    @Test
    fun splitPaneFocusTargetsRightDetailOrLeftListCorrectly() {
        val rightState = ViewportState(
            videoWidth = 1600,
            videoHeight = 1200,
            surfaceWidth = 1080,
            surfaceHeight = 2400,
            splitModeEnabled = true,
            splitPaneRatio = 0.36f,
            activeSplitPane = SplitPane.RIGHT_DETAIL
        )
        val rightMid = ViewportMapper.screenToVideoNormalized(540f, 1200f, rightState)!!
        assertTrue("Center tap in RIGHT_DETAIL should target x > 0.36 (was ${rightMid.first})", rightMid.first > 0.55)

        val leftState = rightState.copy(activeSplitPane = SplitPane.LEFT_LIST)
        val leftMid = ViewportMapper.screenToVideoNormalized(540f, 1200f, leftState)!!
        assertTrue("Center tap in LEFT_LIST should target left list x < 0.40 (was ${leftMid.first})", leftMid.first < 0.35)
    }

    @Test
    fun touchInvertsRenderedZoomPanAndKeyboardLift() {
        val rect = DisplayRect(left = 20f, top = 70f, width = 600f, height = 300f)
        val target = ViewportMapper.touchInRenderedVideo(
            screenX = 488f, screenY = 146f, baseRect = rect,
            scale = 1.5f, offsetX = -12f, offsetY = -119f, allowOutside = false
        )
        assertEquals(0.7f, target.first, 0.0001f)
        assertEquals(0.6f, target.second, 0.0001f)
    }

    @Test
    fun boundsClampOnlyWhenThereIsNoPopover() {
        val rect = DisplayRect(left = 10f, top = 120f, width = 380f, height = 500f)
        val clamped = ViewportMapper.touchInRenderedVideo(200f, 95f, rect, 1f, 0f, 0f, false)
        val popover = ViewportMapper.touchInRenderedVideo(200f, 95f, rect, 1f, 0f, 0f, true)
        assertEquals(0f, clamped.second, 0.0001f)
        assertEquals(-0.05f, popover.second, 0.0001f)
    }
}
