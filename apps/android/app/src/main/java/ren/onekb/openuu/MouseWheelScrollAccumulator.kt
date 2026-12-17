package ren.onekb.openuu

import kotlin.math.truncate

internal data class WheelScrollDelta(
    val deltaX: Float,
    val deltaY: Float
)

/**
 * Converts Compose [androidx.compose.ui.input.pointer.PointerEventType.Scroll] deltas
 * into discrete line-unit deltas (`isContinuous = false`) matching OpenUU/DingPin's protocol:
 *
 * - Compose `scrollDelta.y` is `-MotionEvent.AXIS_VSCROLL` (positive = scroll down).
 * - Compose `scrollDelta.x` is `+MotionEvent.AXIS_HSCROLL` (positive = scroll right).
 * - macOS `CGEvent` / Windows Host expect positive `deltaY` = scroll up and
 *   positive `deltaX` = scroll left, so both axes are negated.
 *
 * Fractional wheel ticks (e.g. high-resolution mice) are accumulated until whole lines
 * are ready, and rapid bursts are coalesced within [minFlushIntervalMs].
 */
internal class MouseWheelScrollAccumulator(
    private val linesPerNotch: Float = DEFAULT_LINES_PER_NOTCH,
    private val minFlushIntervalMs: Long = DEFAULT_MIN_FLUSH_INTERVAL_MS,
    private val staleResetMs: Long = DEFAULT_STALE_RESET_MS,
    private val maxLinesPerFlush: Int = DEFAULT_MAX_LINES_PER_FLUSH
) {
    private var pendingX: Float = 0f
    private var pendingY: Float = 0f
    private var lastEventMs: Long = Long.MIN_VALUE
    private var lastFlushMs: Long = Long.MIN_VALUE

    fun add(composeScrollDeltaX: Float, composeScrollDeltaY: Float, nowMs: Long) {
        if (!composeScrollDeltaX.isFinite() || !composeScrollDeltaY.isFinite()) return

        if (lastEventMs != Long.MIN_VALUE && (nowMs - lastEventMs) >= staleResetMs) {
            pendingX = 0f
            pendingY = 0f
        }
        lastEventMs = nowMs

        val addX = -composeScrollDeltaX * linesPerNotch
        val addY = -composeScrollDeltaY * linesPerNotch

        if (addX != 0f) {
            if ((pendingX > 0f && addX < 0f) || (pendingX < 0f && addX > 0f)) {
                pendingX = 0f
            }
            pendingX += addX
        }
        if (addY != 0f) {
            if ((pendingY > 0f && addY < 0f) || (pendingY < 0f && addY > 0f)) {
                pendingY = 0f
            }
            pendingY += addY
        }
    }

    fun hasWholeLinePending(): Boolean {
        return truncate(pendingX) != 0f || truncate(pendingY) != 0f
    }

    fun remainingFlushDelayMs(nowMs: Long): Long {
        if (lastFlushMs == Long.MIN_VALUE) return 0L
        val elapsed = nowMs - lastFlushMs
        return (minFlushIntervalMs - elapsed).coerceAtLeast(0L)
    }

    fun drainReady(nowMs: Long, force: Boolean = false): WheelScrollDelta? {
        if (!force && remainingFlushDelayMs(nowMs) > 0L) {
            return null
        }
        val wholeX = truncate(pendingX).toInt()
        val wholeY = truncate(pendingY).toInt()
        if (wholeX == 0 && wholeY == 0) {
            return null
        }

        val clampedX = wholeX.coerceIn(-maxLinesPerFlush, maxLinesPerFlush)
        val clampedY = wholeY.coerceIn(-maxLinesPerFlush, maxLinesPerFlush)
        pendingX -= wholeX.toFloat()
        pendingY -= wholeY.toFloat()
        lastFlushMs = nowMs
        return WheelScrollDelta(clampedX.toFloat(), clampedY.toFloat())
    }

    fun reset() {
        pendingX = 0f
        pendingY = 0f
        lastEventMs = Long.MIN_VALUE
        lastFlushMs = Long.MIN_VALUE
    }

    companion object {
        const val DEFAULT_LINES_PER_NOTCH = 3f
        const val DEFAULT_MIN_FLUSH_INTERVAL_MS = 12L
        const val DEFAULT_STALE_RESET_MS = 300L
        const val DEFAULT_MAX_LINES_PER_FLUSH = 24
    }
}
