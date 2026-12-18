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

enum class SnugDisconnectGrace(val seconds: Int, val labelKey: String) {
    IMMEDIATE(0, "snug.grace_0"),
    SEC_15(15, "snug.grace_15"),
    SEC_60(60, "snug.grace_60");

    companion object {
        fun fromSeconds(secs: Int): SnugDisconnectGrace = when (secs) {
            15 -> SEC_15
            60 -> SEC_60
            else -> IMMEDIATE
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
    val densityPercent: Int? = null,
    val followRotation: Boolean = true,
    val excludedBundleIds: Set<String> = emptySet(),
    val preserveWidthOnOverflow: Boolean = false,
    val deferRestoreUntilDisconnect: Boolean = false,
    val disconnectGrace: SnugDisconnectGrace = SnugDisconnectGrace.IMMEDIATE,
    val targetWindowId: Int = 0,
    val fontZoomSteps: Int = 2,
    val pendingFontZoomDelta: Int = 0,
    val forceRestoreAll: Boolean = false
) {
    val deviceKind: String
        get() = if (isTablet) "tablet" else "phone"

    val effectiveDensityPercent: Int
        get() = (densityPercent ?: densityPreset.percent).coerceIn(75, 150)

    val preferredBaseWidth: Int
        get() {
            val pct = densityPercent?.coerceIn(75, 150)
            if (isTablet) {
                val base = (canvasWidthDp / 1.24f).coerceAtLeast(520f)
                val scaled = if (pct != null) (base * 100f / pct).roundToInt() else base.roundToInt()
                return scaled.coerceIn(520, 1440)
            }
            val isLandscape = canvasWidthDp > canvasHeightDp && canvasHeightDp > 0f
            if (pct == null && !isLandscape) return densityPreset.preferredBaseWidth
            val ratio = if (isLandscape) (canvasHeightDp / canvasWidthDp.coerceAtLeast(1f)).coerceAtLeast(0.36f) else 1f
            val base = if (isLandscape) maxOf(760f, 430f / ratio) else 430f
            return (base * 100f / effectiveDensityPercent).roundToInt().coerceIn(300, 1440)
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
