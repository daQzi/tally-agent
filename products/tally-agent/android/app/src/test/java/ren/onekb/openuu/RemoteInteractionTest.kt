package ren.onekb.openuu

import app.dingpin.remote.core.gesture.InertialScrollEngine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteInteractionTest {
    @Test fun zoomedTrackpadSeparatesScrollFromPinch() {
        assertEquals(TwoFingerIntent.PENDING, twoFingerIntent(true, true, 3f, 2f, 8f))
        assertEquals(TwoFingerIntent.TRANSFORM, twoFingerIntent(true, true, 2f, 18f, 8f, canScroll = false))
        assertEquals(TwoFingerIntent.SCROLL, twoFingerIntent(true, true, 9f, 18f, 8f))
        assertEquals(TwoFingerIntent.TRANSFORM, twoFingerIntent(true, true, 22f, 12f, 8f))
        assertEquals(TwoFingerIntent.TRANSFORM, twoFingerIntent(false, true, 2f, 18f, 8f))
        // Zoom lock suppresses pinch TRANSFORM and keeps zoomed direct-touch 2-finger drag as SCROLL.
        assertEquals(TwoFingerIntent.SCROLL, twoFingerIntent(true, true, 22f, 18f, 8f, canScroll = true, zoomLocked = true))
        assertEquals(TwoFingerIntent.PENDING, twoFingerIntent(true, true, 22f, 4f, 8f, canScroll = true, zoomLocked = true))
        assertEquals(TwoFingerIntent.SCROLL, twoFingerIntent(false, true, 2f, 18f, 8f, canScroll = true, zoomLocked = true))
    }

    @Test fun failedKeyframeDoesNotUnlockDependentFrames() {
        val gate = DecoderInputGate()
        var attempts = 0
        var drains = 0
        assertFalse(gate.submit(true, { attempts++; false }, { drains++ }))
        assertEquals(2, attempts)
        assertEquals(1, drains)
        assertFalse(gate.submit(false, { error("missing IDR") }, {}))
        assertTrue(gate.submit(true, { ++attempts == 4 }, { drains++ }))
        assertTrue(gate.submit(false, { true }, {}))
        assertFalse(gate.submit(false, { false }, {}))
        assertFalse(gate.submit(false, { error("missing P-frame") }, {}))
        assertTrue(gate.submit(true, { true }, {}))
        gate.reset()
        assertFalse(gate.submit(false, { error("changed window") }, {}))
    }

    @Test fun scrollDeltaScalesOneToOneAcrossDpiAndZoom() {
        val (dx1, dy1) = scaleScrollDeltaToLogical(
            deltaX = 30f,
            deltaY = -90f,
            renderedWidth = 1080f,
            renderedHeight = 2160f,
            logicalWidth = 540f,
            logicalHeight = 1080f
        )
        assertEquals(15f, dx1, 0.01f)
        assertEquals(-45f, dy1, 0.01f)

        // At 2x zoom, rendered size doubles so the same finger travel moves half the logical points.
        val (dx2, dy2) = scaleScrollDeltaToLogical(
            deltaX = 30f,
            deltaY = -90f,
            renderedWidth = 2160f,
            renderedHeight = 4320f,
            logicalWidth = 540f,
            logicalHeight = 1080f
        )
        assertEquals(7.5f, dx2, 0.01f)
        assertEquals(-22.5f, dy2, 0.01f)
    }

    @Test fun inertialScrollWindowEstimatorSmoothsJitterAndStopsOnPause() {
        val steady = listOf(
            InertialScrollEngine.Companion.VelocitySample(0f, -16f, 10_000_000L),
            InertialScrollEngine.Companion.VelocitySample(0f, -16f, 26_000_000L),
            InertialScrollEngine.Companion.VelocitySample(0f, -16f, 42_000_000L),
            InertialScrollEngine.Companion.VelocitySample(0f, -40f, 58_000_000L) // final jitter spike
        )
        val (_, vySteady) = InertialScrollEngine.estimateVelocity(steady, 62_000_000L)
        // Windowed sum (-88) / 48ms ~= -1833 px/s, far calmer than a single-sample spike (-2500 px/s).
        assertTrue("Expected smoothed velocity around -1833, got $vySteady", vySteady in -1950f..-1700f)

        // Lifting after pausing >= 80ms yields zero velocity so the page stays stopped.
        val (_, vyPaused) = InertialScrollEngine.estimateVelocity(steady, 150_000_000L)
        assertEquals(0f, vyPaused, 0.001f)
    }
}
