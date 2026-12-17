package app.dingpin.remote.core.viewport

import kotlin.math.max
import kotlin.math.min

enum class SplitPane {
    RIGHT_DETAIL,
    LEFT_LIST
}

data class ViewportState(
    val videoWidth: Int = 0,
    val videoHeight: Int = 0,
    val surfaceWidth: Int = 0,
    val surfaceHeight: Int = 0,
    val localZoom: Float = 1.0f,
    val panX: Float = 0f,
    val panY: Float = 0f,
    val splitModeEnabled: Boolean = false,
    val splitPaneRatio: Float = 0.36f,
    val activeSplitPane: SplitPane = SplitPane.RIGHT_DETAIL
)

data class DisplayRect(
    val left: Float,
    val top: Float,
    val width: Float,
    val height: Float
) {
    val right: Float get() = left + width
    val bottom: Float get() = top + height
}

/**
 * Pure geometry mapper projecting desktop/stage H.264 frames onto mobile screens cleanly,
 * including optional split-pane focus (e.g., WeChat/Feishu left list vs right chat detail)
 * and pinch-to-zoom pan math with exact inverse normalized `(nx, ny)` coordinates.
 */
object ViewportMapper {
    fun computeDisplayedVideoRect(state: ViewportState): DisplayRect {
        val sw = max(1f, state.surfaceWidth.toFloat())
        val sh = max(1f, state.surfaceHeight.toFloat())
        val vw = max(1f, state.videoWidth.toFloat())
        val vh = max(1f, state.videoHeight.toFloat())

        if (!state.splitModeEnabled || state.videoWidth <= 0 || state.videoHeight <= 0) {
            val baseScale = min(sw / vw, sh / vh)
            val zoom = state.localZoom.coerceIn(1.0f, 4.0f)
            val dispW = vw * baseScale * zoom
            val dispH = vh * baseScale * zoom

            val maxPanX = max(0f, (dispW - sw) * 0.5f)
            val maxPanY = max(0f, (dispH - sh) * 0.5f)
            val clampedPanX = state.panX.coerceIn(-maxPanX, maxPanX)
            val clampedPanY = state.panY.coerceIn(-maxPanY, maxPanY)

            val left = (sw - dispW) * 0.5f + clampedPanX
            val top = (sh - dispH) * 0.5f + clampedPanY
            return DisplayRect(left = left, top = top, width = dispW, height = dispH)
        }

        // Split-Pane Focus mode: zoom horizontally to make the active pane fill the mobile width nicely
        val splitRatio = state.splitPaneRatio.coerceIn(0.20f, 0.55f)
        val paneNormStart: Float
        val paneNormWidth: Float
        when (state.activeSplitPane) {
            SplitPane.RIGHT_DETAIL -> {
                paneNormStart = splitRatio
                paneNormWidth = max(0.35f, 1.0f - splitRatio)
            }
            SplitPane.LEFT_LIST -> {
                paneNormStart = 0.0f
                paneNormWidth = (splitRatio + 0.06f).coerceAtMost(0.85f)
            }
        }

        val paneSrcW = vw * paneNormWidth
        val scaleByHeight = sh / vh
        val scaleByPaneWidth = sw / paneSrcW
        val baseScale = min(scaleByPaneWidth, scaleByHeight * 1.18f)
        val zoom = state.localZoom.coerceIn(1.0f, 3.5f)

        val dispW = vw * baseScale * zoom
        val dispH = vh * baseScale * zoom
        val centeredPaneLeft = (sw - paneSrcW * baseScale * zoom) * 0.5f - (paneNormStart * dispW)
        val minLeft = sw - dispW
        val maxLeft = 0f
        val left = (centeredPaneLeft + state.panX).coerceIn(min(minLeft, maxLeft), max(minLeft, maxLeft))
        val top = ((sh - dispH) * 0.5f + state.panY).coerceIn(min(0f, sh - dispH), max(0f, (sh - dispH) * 0.5f))
        return DisplayRect(left = left, top = top, width = dispW, height = dispH)
    }

    fun screenToVideoNormalized(
        screenX: Float,
        screenY: Float,
        state: ViewportState
    ): Pair<Double, Double>? {
        if (state.surfaceWidth <= 0 || state.surfaceHeight <= 0) return null
        val rect = computeDisplayedVideoRect(state)
        if (rect.width <= 1f || rect.height <= 1f) return null
        val nx = ((screenX - rect.left) / rect.width).toDouble().coerceIn(0.0, 1.0)
        val ny = ((screenY - rect.top) / rect.height).toDouble().coerceIn(0.0, 1.0)
        return nx to ny
    }

    /** Inverts the centered scale and translation applied by the live rendering layer. */
    fun touchInRenderedVideo(
        screenX: Float,
        screenY: Float,
        baseRect: DisplayRect,
        scale: Float,
        offsetX: Float,
        offsetY: Float,
        allowOutside: Boolean,
    ): Pair<Float, Float> {
        val width = baseRect.width * scale
        val height = baseRect.height * scale
        val centerX = baseRect.left + baseRect.width * 0.5f + offsetX
        val centerY = baseRect.top + baseRect.height * 0.5f + offsetY
        val nx = 0.5f + (screenX - centerX) / width.coerceAtLeast(0.01f)
        val ny = 0.5f + (screenY - centerY) / height.coerceAtLeast(0.01f)
        return if (allowOutside) nx to ny else nx.coerceIn(0f, 1f) to ny.coerceIn(0f, 1f)
    }

    fun clampPan(state: ViewportState, proposedPanX: Float, proposedPanY: Float): Pair<Float, Float> {
        val sw = max(1f, state.surfaceWidth.toFloat())
        val sh = max(1f, state.surfaceHeight.toFloat())
        val vw = max(1f, state.videoWidth.toFloat())
        val vh = max(1f, state.videoHeight.toFloat())
        if (!state.splitModeEnabled) {
            val baseScale = min(sw / vw, sh / vh)
            val zoom = state.localZoom.coerceIn(1.0f, 4.0f)
            val dispW = vw * baseScale * zoom
            val dispH = vh * baseScale * zoom
            val maxPanX = max(0f, (dispW - sw) * 0.5f)
            val maxPanY = max(0f, (dispH - sh) * 0.5f)
            return proposedPanX.coerceIn(-maxPanX, maxPanX) to proposedPanY.coerceIn(-maxPanY, maxPanY)
        }
        return proposedPanX.coerceIn(-sw * 0.6f, sw * 0.6f) to proposedPanY.coerceIn(-sh * 0.4f, sh * 0.4f)
    }

    /** Recommends a legible initial zoom when showing a widescreen full desktop on a portrait phone. */
    fun computeFullDesktopInitialZoom(
        containerW: Float,
        containerH: Float,
        videoW: Float,
        videoH: Float
    ): Float {
        if (containerW <= 0f || containerH <= 0f || videoW <= 0f || videoH <= 0f) return 1f
        if (containerW >= containerH) return 1f
        val fitScale = min(containerW / videoW, containerH / videoH)
        if (fitScale <= 0f) return 1f
        val fillScale = max(containerW / videoW, containerH / videoH)
        val ratio = fillScale / fitScale
        if (ratio <= 1.25f) return 1f
        return min(ratio, max(1.75f, ratio * 0.6f)).coerceIn(1.6f, 2.4f)
    }
}
