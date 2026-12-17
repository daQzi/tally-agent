package ren.onekb.openuu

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
}
