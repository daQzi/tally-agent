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

private fun cloudSlateLightColors(): DingPinColors {
    val p = BrushedReelTokens.light
    return DingPinColors(
        isDark = false,
        canvas = p.plateTop,                 // #F7F5F0 warm porcelain
        canvasBottom = p.plateTop,
        subtle = p.bubble,                   // #ECEAE5 assistant bubble
        surface = p.surface,                 // #FFFFFF card surface
        elevated = p.surface,
        recessed = p.well,                   // #EFEDE8 selection well
        capsuleBg = p.strip,                 // #161513 warm espresso
        capsuleInk = p.readout,              // #F4F2ED
        capsuleMuted = p.readoutDim,         // #9D9992
        capsuleBorder = Color(0x24FFFFFF),
        border = p.engraveDark,              // #DAD7D0 0.5pt hairline
        borderStrong = p.sleeve,             // #CFCBC3 pill outline
        ink = p.ink,                         // #111111
        muted = p.secondary,                 // #6E6C67
        azure = p.ink,                       // solid ink primary (no saturated Tailwind blue)
        azureTop = p.ink,
        azureSoft = p.well,                  // #EFEDE8 well fill
        indigo = p.chipMistInk,              // #454A6B pastel mist
        indigoSoft = p.chipMist,             // #E1E2EC
        emerald = p.chipSageInk,             // #3F5A38 pastel sage
        emeraldSoft = p.chipSage,            // #DCE5D4
        vermilion = p.signal,                // #D9714E single terracotta dot
        vermilionSoft = p.signal.copy(alpha = 0.12f),
        amber = p.chipButterInk,             // #7A5A12 pastel butter
        amberSoft = p.chipButter,            // #F6E1A8
        dockGlass = p.surface,
        ctaStart = p.ink,                    // #111111 solid black pill
        ctaEnd = p.ink,
        ctaInk = Color(0xFFFFFFFF)
    )
}

private fun cloudSlateDarkColors(): DingPinColors {
    val p = BrushedReelTokens.dark
    return DingPinColors(
        isDark = true,
        canvas = p.plateTop,                 // #161513 deep warm espresso
        canvasBottom = p.plateTop,
        subtle = p.bubble,                   // #2B2926
        surface = p.surface,                 // #211F1C
        elevated = p.bubble,                 // #2B2926
        recessed = p.well,                   // #2E2C29
        capsuleBg = p.strip,                 // #100F0E
        capsuleInk = p.readout,              // #F4F2ED
        capsuleMuted = p.readoutDim,         // #9D9992
        capsuleBorder = Color(0x24FFFFFF),
        border = p.engraveDark,              // #3A3733
        borderStrong = p.sleeve,             // #4A4640
        ink = p.ink,                         // #F4F2ED
        muted = p.secondary,                 // #9D9992
        azure = p.ink,                       // ivory primary in dark mode
        azureTop = p.ink,
        azureSoft = p.well,                  // #2E2C29 well fill
        indigo = p.chipMistInk,              // #C5C8E0
        indigoSoft = p.chipMist,             // #2E3040
        emerald = p.chipSageInk,             // #BFD3B5
        emeraldSoft = p.chipSage,            // #2F3A2B
        vermilion = p.signal,                // #D9714E terracotta
        vermilionSoft = p.signal.copy(alpha = 0.18f),
        amber = p.chipButterInk,             // #F1D58A
        amberSoft = p.chipButter,            // #4A3E1E
        dockGlass = p.surface,
        ctaStart = p.ink,                    // #F4F2ED solid ivory pill
        ctaEnd = p.ink,
        ctaInk = p.plateTop                  // #161513 dark ink on ivory pill
    )
}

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
