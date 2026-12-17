package app.dingpin.remote.ui.theme

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import ren.onekb.openuu.L10n

enum class DingPinThemeMode(val labelKey: String) {
    AUTO("theme.system"),
    LIGHT("theme.light"),
    DARK("theme.dark");

    val label: String
        get() = L10n.t(labelKey)

    fun next(): DingPinThemeMode = when (this) {
        AUTO -> LIGHT
        LIGHT -> DARK
        DARK -> AUTO
    }

    companion object {
        fun fromPref(raw: String?): DingPinThemeMode = when (raw?.lowercase()) {
            "light" -> LIGHT
            "dark" -> DARK
            else -> AUTO
        }
    }
}

object StudioBezelColors {
    val Housing = BrushedReelTokens.dark.strip
    val Surface = BrushedReelTokens.dark.stripRaised
    val Pressed = BrushedReelTokens.dark.stripDim
    val Border = BrushedReelTokens.dark.engraveDark
    val Ink = BrushedReelTokens.dark.readout
    val Muted = BrushedReelTokens.dark.sleeve
}

@Immutable
data class DingPinColors(
    val isDark: Boolean,
    val canvas: Color,
    val canvasBottom: Color,
    val subtle: Color,
    val surface: Color,
    val elevated: Color,
    val recessed: Color,
    val capsuleBg: Color,
    val capsuleInk: Color,
    val capsuleMuted: Color,
    val capsuleBorder: Color,
    val border: Color,
    val borderStrong: Color,
    val ink: Color,
    val muted: Color,
    val azure: Color,
    val azureTop: Color,
    val azureSoft: Color,
    val indigo: Color,
    val indigoSoft: Color,
    val emerald: Color,
    val emeraldSoft: Color,
    val vermilion: Color,
    val vermilionSoft: Color,
    val amber: Color,
    val amberSoft: Color,
    val dockGlass: Color,
    val ctaStart: Color,
    val ctaEnd: Color,
    val ctaInk: Color
)

private fun cloudSlateLightColors(): DingPinColors = DingPinColors(
    isDark = false,
    canvas = Color(0xFFF4F6F9),
    canvasBottom = Color(0xFFEDF1F6),
    subtle = Color(0x0B0F172A),
    surface = Color(0xFFFFFFFF),
    elevated = Color(0xFFFFFFFF),
    recessed = Color(0xFFEDF1F7),
    capsuleBg = Color(0xFF111827),
    capsuleInk = Color(0xFFF8FAFC),
    capsuleMuted = Color(0xFF94A3B8),
    capsuleBorder = Color(0x24FFFFFF),
    border = Color(0xFFE2E8F0),
    borderStrong = Color(0xFFCBD5E1),
    ink = Color(0xFF0F172A),
    muted = Color(0xFF64748B),
    azure = Color(0xFF2563EB),
    azureTop = Color(0xFF3B82F6),
    azureSoft = Color(0x1A2563EB),
    indigo = Color(0xFF4F46E5),
    indigoSoft = Color(0x1A4F46E5),
    emerald = Color(0xFF16A34A),
    emeraldSoft = Color(0x1F16A34A),
    vermilion = Color(0xFFDC2626),
    vermilionSoft = Color(0x1ADC2626),
    amber = Color(0xFFD97706),
    amberSoft = Color(0x1FD97706),
    dockGlass = Color(0xFFFFFFFF),
    ctaStart = Color(0xFF2563EB),
    ctaEnd = Color(0xFF1D4ED8),
    ctaInk = Color(0xFFFFFFFF)
)

private fun cloudSlateDarkColors(): DingPinColors = DingPinColors(
    isDark = true,
    canvas = Color(0xFF0D1117),
    canvasBottom = Color(0xFF090C11),
    subtle = Color(0x12F8FAFC),
    surface = Color(0xFF161B26),
    elevated = Color(0xFF1F2636),
    recessed = Color(0xFF111620),
    capsuleBg = Color(0xFF0B0F17),
    capsuleInk = Color(0xFFF8FAFC),
    capsuleMuted = Color(0xFF8B97AD),
    capsuleBorder = Color(0x26FFFFFF),
    border = Color(0xFF263042),
    borderStrong = Color(0xFF364359),
    ink = Color(0xFFF1F5F9),
    muted = Color(0xFF94A3B8),
    azure = Color(0xFF60A5FA),
    azureTop = Color(0xFF93C5FD),
    azureSoft = Color(0x263B82F6),
    indigo = Color(0xFF818CF8),
    indigoSoft = Color(0x266366F1),
    emerald = Color(0xFF22C55E),
    emeraldSoft = Color(0x2422C55E),
    vermilion = Color(0xFFF87171),
    vermilionSoft = Color(0x26EF4444),
    amber = Color(0xFFF59E0B),
    amberSoft = Color(0x26F59E0B),
    dockGlass = Color(0xFF141923),
    ctaStart = Color(0xFF2563EB),
    ctaEnd = Color(0xFF1D4ED8),
    ctaInk = Color(0xFFFFFFFF)
)

val CloudAzureLightColors = cloudSlateLightColors()
val CloudAzureDarkColors = cloudSlateDarkColors()

val LocalDingPinColors = staticCompositionLocalOf { CloudAzureLightColors }

@Composable
fun PrismBrandMark(
    size: Dp = 34.dp,
    modifier: Modifier = Modifier
) {
    androidx.compose.foundation.Image(
        painter = androidx.compose.ui.res.painterResource(app.dingpin.remote.R.drawable.tally),
        contentDescription = "Tally", modifier = modifier.size(size)
    )
}

@Composable
fun DingPinTheme(
    mode: DingPinThemeMode,
    forceDark: Boolean = false,
    content: @Composable () -> Unit
) {
    val systemDark = isSystemInDarkTheme()
    val useDark = when {
        forceDark -> true
        mode == DingPinThemeMode.DARK -> true
        mode == DingPinThemeMode.LIGHT -> false
        else -> systemDark
    }
    val palette = if (useDark) CloudAzureDarkColors else CloudAzureLightColors
    val m3Scheme = if (useDark) {
        darkColorScheme(
            primary = palette.ctaStart,
            secondary = palette.indigo,
            background = palette.canvas,
            surface = palette.surface,
            surfaceVariant = palette.elevated,
            onPrimary = palette.ctaInk,
            error = palette.vermilion,
            onError = Color.White,
            errorContainer = palette.vermilionSoft,
            onErrorContainer = palette.vermilion,
            onBackground = palette.ink,
            onSurface = palette.ink,
            onSurfaceVariant = palette.muted,
            outline = palette.border
        )
    } else {
        lightColorScheme(
            primary = palette.ctaStart,
            secondary = palette.indigo,
            background = palette.canvas,
            surface = palette.surface,
            surfaceVariant = palette.elevated,
            onPrimary = palette.ctaInk,
            error = palette.vermilion,
            onError = Color.White,
            errorContainer = palette.vermilionSoft,
            onErrorContainer = palette.vermilion,
            onBackground = palette.ink,
            onSurface = palette.ink,
            onSurfaceVariant = palette.muted,
            outline = palette.border
        )
    }

    CompositionLocalProvider(LocalDingPinColors provides palette) {
        MaterialTheme(colorScheme = m3Scheme, content = content)
    }
}
