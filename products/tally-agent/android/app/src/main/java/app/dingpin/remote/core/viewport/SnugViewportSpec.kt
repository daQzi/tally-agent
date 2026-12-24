package app.dingpin.remote.core.viewport

import kotlin.math.roundToInt

enum class SnugDensityPreset(val preferredBaseWidth: Int, val percent: Int, val labelKey: String) {
    COMPACT(375, 85, "snug.density_compact"),
    STANDARD(430, 100, "snug.density_standard"),
    LARGE(500, 125, "snug.density_large");

    companion object {
        fun fromKey(raw: String?): SnugDensityPreset = when (raw?.lowercase()) {
            "compact" -> COMPACT
            "large" -> LARGE
            else -> STANDARD
        }
    }
}

data class SnugViewportSpec(
    val enabled: Boolean = false,
    val canvasWidthDp: Float = 0f,
    val canvasHeightDp: Float = 0f,
    val densityScale: Float = 2f,
    val isTablet: Boolean = false,
    val densityPreset: SnugDensityPreset = SnugDensityPreset.STANDARD,
    val followRotation: Boolean = true,
    val targetWindowId: Int = 0
) {
    val deviceKind: String
        get() = if (isTablet) "tablet" else "phone"

    val effectiveDensityPercent: Int
        get() = densityPreset.percent

    val fontZoomSteps: Int
        get() = when (densityPreset) {
            SnugDensityPreset.COMPACT -> 0
            SnugDensityPreset.STANDARD -> 2
            SnugDensityPreset.LARGE -> 3
        }

    val preferredBaseWidth: Int
        get() {
            if (isTablet) {
                val base = (canvasWidthDp / 1.24f).coerceAtLeast(520f)
                val scaled = (base * 100f / densityPreset.percent).roundToInt()
                return scaled.coerceIn(520, 1440)
            }
            val isLandscape = canvasWidthDp > canvasHeightDp && canvasHeightDp > 0f
            if (!isLandscape) return densityPreset.preferredBaseWidth
            val ratio = (canvasHeightDp / canvasWidthDp.coerceAtLeast(1f)).coerceAtLeast(0.36f)
            val base = maxOf(760f, 430f / ratio)
            return (base * 100f / densityPreset.percent).roundToInt().coerceIn(300, 1440)
        }

    val fontZoomPercent: Int
        get() = (100 + fontZoomSteps * 10).coerceIn(60, 180)
}

/** Filters transient viewport jitter (IME animation, small inset tweaks) from triggering host resize. */
class MobileViewportSyncGate(private val minDimensionDeltaDp: Float = 24f) {
    private var lastWindowId: Int? = null
    private var lastWidthDp: Float? = null
    private var lastHeightDp: Float? = null
    private var lastIsLandscape: Boolean? = null
    private var lastSpecSignature: String? = null

    fun shouldSync(
        windowId: Int,
        widthDp: Float,
        heightDp: Float,
        isFullDesktop: Boolean,
        isKeyboardVisible: Boolean,
        isZoomed: Boolean,
        specSignature: String
    ): Boolean {
        if (windowId == 0 || widthDp < 180f || heightDp < 180f) return false
        if (isFullDesktop || isKeyboardVisible || isZoomed) return false
        val isLandscape = widthDp > heightDp
        val windowChanged = lastWindowId != windowId
        val orientationChanged = lastIsLandscape != isLandscape
        val specChanged = lastSpecSignature != specSignature
        if (!windowChanged && !orientationChanged && !specChanged) {
            val prevW = lastWidthDp
            val prevH = lastHeightDp
            if (prevW != null && prevH != null &&
                kotlin.math.abs(widthDp - prevW) < minDimensionDeltaDp &&
                kotlin.math.abs(heightDp - prevH) < minDimensionDeltaDp
            ) {
                return false
            }
        }
        return true
    }

    fun markSynced(windowId: Int, widthDp: Float, heightDp: Float, specSignature: String) {
        lastWindowId = windowId
        lastWidthDp = widthDp
        lastHeightDp = heightDp
        lastIsLandscape = widthDp > heightDp
        lastSpecSignature = specSignature
    }

    fun reset() {
        lastWindowId = null
        lastWidthDp = null
        lastHeightDp = null
        lastIsLandscape = null
        lastSpecSignature = null
    }
}
