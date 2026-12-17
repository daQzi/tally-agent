package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MouseWheelScrollAccumulatorTest {

    @Test
    fun discreteVerticalNotchesUseExpectedSignAndLines() {
        val acc = MouseWheelScrollAccumulator(linesPerNotch = 3f, minFlushIntervalMs = 12L)

        // Compose scrollDelta.y > 0 means scroll down -> host line delta < 0
        acc.add(0f, 1f, nowMs = 100L)
        val down = acc.drainReady(nowMs = 100L)
        assertNotNull(down)
        assertEquals(0f, down!!.deltaX, 0.001f)
        assertEquals(-3f, down.deltaY, 0.001f)

        // Compose scrollDelta.y < 0 means scroll up -> host line delta > 0
        acc.add(0f, -1f, nowMs = 120L)
        val up = acc.drainReady(nowMs = 120L)
        assertNotNull(up)
        assertEquals(0f, up!!.deltaX, 0.001f)
        assertEquals(3f, up.deltaY, 0.001f)
    }

    @Test
    fun horizontalWheelNegatesAxisToMatchProtocol() {
        val acc = MouseWheelScrollAccumulator(linesPerNotch = 3f, minFlushIntervalMs = 12L)

        // Compose scrollDelta.x > 0 (AXIS_HSCROLL right) -> host deltaX < 0
        acc.add(1f, 0f, nowMs = 100L)
        val right = acc.drainReady(nowMs = 100L)
        assertNotNull(right)
        assertEquals(-3f, right!!.deltaX, 0.001f)
        assertEquals(0f, right.deltaY, 0.001f)

        // Compose scrollDelta.x < 0 (AXIS_HSCROLL left) -> host deltaX > 0
        acc.add(-1f, 0f, nowMs = 120L)
        val left = acc.drainReady(nowMs = 120L)
        assertNotNull(left)
        assertEquals(3f, left!!.deltaX, 0.001f)
        assertEquals(0f, left.deltaY, 0.001f)
    }

    @Test
    fun highResolutionFractionalDeltasAccumulateToWholeLines() {
        val acc = MouseWheelScrollAccumulator(linesPerNotch = 3f, minFlushIntervalMs = 12L)

        // 0.2 * 3 = 0.6 lines (< 1 line) -> nothing ready yet
        acc.add(0f, 0.2f, nowMs = 100L)
        assertFalse(acc.hasWholeLinePending())
        assertNull(acc.drainReady(nowMs = 100L))

        // Another 0.2 * 3 = 0.6 -> total -1.2 lines -> emits -1 line, leaves -0.2 remainder
        acc.add(0f, 0.2f, nowMs = 105L)
        assertTrue(acc.hasWholeLinePending())
        val first = acc.drainReady(nowMs = 105L)
        assertNotNull(first)
        assertEquals(-1f, first!!.deltaY, 0.001f)

        // 0.3 * 3 = 0.9 -> -0.2 + -0.9 = -1.1 lines -> emits -1 line after interval
        acc.add(0f, 0.3f, nowMs = 120L)
        val second = acc.drainReady(nowMs = 120L)
        assertNotNull(second)
        assertEquals(-1f, second!!.deltaY, 0.001f)
    }

    @Test
    fun rapidEventsCoalesceWithinFlushIntervalAndClamp() {
        val acc = MouseWheelScrollAccumulator(
            linesPerNotch = 3f,
            minFlushIntervalMs = 12L,
            maxLinesPerFlush = 10
        )

        acc.add(0f, 1f, nowMs = 100L)
        assertEquals(-3f, acc.drainReady(nowMs = 100L)!!.deltaY, 0.001f)

        // Within 12ms window, bursts coalesce
        acc.add(0f, 2f, nowMs = 104L)
        acc.add(0f, 3f, nowMs = 108L)
        assertNull(acc.drainReady(nowMs = 108L, force = false))
        assertEquals(4L, acc.remainingFlushDelayMs(nowMs = 108L))

        // Forced or delayed flush emits clamped value (-15 -> -10)
        val flushed = acc.drainReady(nowMs = 112L, force = false)
        assertNotNull(flushed)
        assertEquals(-10f, flushed!!.deltaY, 0.001f)
    }

    @Test
    fun directionReversalAndStaleTimeoutResetFractionalRemainder() {
        val acc = MouseWheelScrollAccumulator(
            linesPerNotch = 3f,
            minFlushIntervalMs = 0L,
            staleResetMs = 300L
        )

        // Build -0.6 remainder
        acc.add(0f, 0.2f, nowMs = 100L)
        assertNull(acc.drainReady(nowMs = 100L))

        // Reverse direction with +0.4 * 3 = +1.2 -> should NOT subtract old -0.6; emits +1 immediately
        acc.add(0f, -0.4f, nowMs = 110L)
        val reversed = acc.drainReady(nowMs = 110L)
        assertNotNull(reversed)
        assertEquals(1f, reversed!!.deltaY, 0.001f)

        // Remaining +0.2 should be cleared after staleResetMs
        acc.add(0f, -0.3f, nowMs = 500L)
        assertNull(acc.drainReady(nowMs = 500L))
    }
}
