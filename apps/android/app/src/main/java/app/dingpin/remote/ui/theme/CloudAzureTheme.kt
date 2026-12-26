package app.dingpin.remote.ui.theme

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
import androidx.compose.ui.graphics.Color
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
    val Housing = BrushedReelTokens.dark.stageBg
    val Surface = BrushedReelTokens.dark.stagePanel
    val Pressed = BrushedReelTokens.dark.stageHairline
    val Border = BrushedReelTokens.dark.stageHairline
    val Ink = BrushedReelTokens.dark.readout
    val Muted = BrushedReelTokens.dark.readoutDim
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
    val tertiary: Color,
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
    val ctaInk: Color,
    // Flight Deck cockpit & state roles (DESIGN.md)
    val stageBg: Color,
    val stageShadow: Color,
    val stagePanel: Color,
    val stageHairline: Color,
    val stageInk: Color,
    val stageSecondary: Color,
    val stageTertiary: Color,
    val tabWell: Color,
    val stateOk: Color,
    val stateCaution: Color,
    val stateAlert: Color,
    val stateInfo: Color,
    val selectedViolet: Color,
    // Semantic compatibility aliases mapped cleanly onto Flight Deck
    val cobalt: Color,
    val tomato: Color,
    val yellow: Color,
    val pink: Color,
    val green: Color,
    val steel: Color,
    val onInk: Color,
    val shadowInk: Color
)

private fun flightDeckLightColors(): DingPinColors {
    val p = BrushedReelTokens.light
    return DingPinColors(
        isDark = false,
        canvas = p.plateTop,                 // #F5F5F7 light reading canvas
        canvasBottom = p.plateBottom,
        subtle = p.well,                     // #ECECF0 tab-well / subtle tint
        surface = p.surface,                 // #FFFFFF reading sheet
        elevated = p.surface,
        recessed = p.well,                   // #ECECF0
        capsuleBg = p.stageBg,               // #1C1C1E cockpit stage
        capsuleInk = p.readout,              // #FFFFFF
        capsuleMuted = p.readoutDim,         // #B5B4C2
        capsuleBorder = p.stageHairline,     // #3A3A3F
        border = p.engraveDark,              // #E6E6EA 0.5dp hairline
        borderStrong = Color(0xFFD0D0D8),
        ink = p.ink,                         // #111114
        muted = p.secondary,                 // #6B6B73
        tertiary = p.tertiary,               // #A3A3AB
        azure = p.stateInfo,                 // #2F7BF6 info state
        azureTop = p.stateInfo,
        azureSoft = Color(0x1F2F7BF6),
        indigo = p.selectedViolet,           // #8E7CF8 selected tab violet
        indigoSoft = Color(0x1F8E7CF8),
        emerald = p.stateOk,                 // #1DB954 OK live state
        emeraldSoft = Color(0x1F1DB954),
        vermilion = p.stateAlert,            // #E5383B alert state
        vermilionSoft = Color(0x1AE5383B),
        amber = p.stateCaution,              // #F5A623 caution state
        amberSoft = Color(0x26F5A623),
        dockGlass = p.surface,               // #FFFFFF floating tab capsule
        ctaStart = p.ink,                    // #111114 primary CTA
        ctaEnd = p.ink,
        ctaInk = Color.White,
        stageBg = p.stageBg,                 // #1C1C1E
        stageShadow = p.stageShadow,         // #262436 violet-leaning top glow
        stagePanel = p.stagePanel,           // #2A2A2E
        stageHairline = p.stageHairline,     // #3A3A3F
        stageInk = Color.White,
        stageSecondary = Color(0xFFB5B4C2),
        stageTertiary = Color(0xFF77768A),
        tabWell = p.well,                    // #ECECF0
        stateOk = p.stateOk,                 // #1DB954
        stateCaution = p.stateCaution,       // #F5A623
        stateAlert = p.stateAlert,           // #E5383B
        stateInfo = p.stateInfo,             // #2F7BF6
        selectedViolet = p.selectedViolet,   // #8E7CF8
        cobalt = p.stateInfo,
        tomato = p.stateAlert,
        yellow = p.stateCaution,
        pink = p.selectedViolet,
        green = p.stateOk,
        steel = p.well,
        onInk = Color.White,
        shadowInk = Color(0xFF000000)
    )
}

private fun flightDeckDarkColors(): DingPinColors {
    val p = BrushedReelTokens.dark
    return DingPinColors(
        isDark = true,
        canvas = p.stageBg,                  // #1C1C1E near-black stage
        canvasBottom = p.stageBg,
        subtle = p.stageShadow,              // #262436
        surface = p.stagePanel,              // #2A2A2E dark panel
        elevated = Color(0xFF323238),
        recessed = p.well,                   // #3A3A3F
        capsuleBg = p.stageBg,
        capsuleInk = Color.White,
        capsuleMuted = p.secondary,          // #B5B4C2
        capsuleBorder = p.stageHairline,     // #3A3A3F
        border = p.stageHairline,            // #3A3A3F 0.5dp hairline
        borderStrong = Color(0xFF4C4C54),
        ink = Color.White,                   // #FFFFFF
        muted = p.secondary,                 // #B5B4C2
        tertiary = p.tertiary,               // #77768A
        azure = p.stateInfo,                 // #2F7BF6
        azureTop = p.stateInfo,
        azureSoft = Color(0x282F7BF6),
        indigo = p.selectedViolet,           // #8E7CF8
        indigoSoft = Color(0x288E7CF8),
        emerald = p.stateOk,                 // #1DB954
        emeraldSoft = Color(0x281DB954),
        vermilion = p.stateAlert,            // #E5383B
        vermilionSoft = Color(0x2AE5383B),
        amber = p.stateCaution,              // #F5A623
        amberSoft = Color(0x2AF5A623),
        dockGlass = p.stagePanel,            // #2A2A2E floating tab capsule
        ctaStart = Color.White,              // #FFFFFF crisp primary CTA on dark
        ctaEnd = Color.White,
        ctaInk = Color(0xFF111114),
        stageBg = p.stageBg,
        stageShadow = p.stageShadow,
        stagePanel = p.stagePanel,
        stageHairline = p.stageHairline,
        stageInk = Color.White,
        stageSecondary = Color(0xFFB5B4C2),
        stageTertiary = Color(0xFF77768A),
        tabWell = p.well,                    // #3A3A3F
        stateOk = p.stateOk,
        stateCaution = p.stateCaution,
        stateAlert = p.stateAlert,
        stateInfo = p.stateInfo,
        selectedViolet = p.selectedViolet,
        cobalt = p.stateInfo,
        tomato = p.stateAlert,
        yellow = p.stateCaution,
        pink = p.selectedViolet,
        green = p.stateOk,
        steel = p.well,
        onInk = Color(0xFF111114),
        shadowInk = Color(0xFF000000)
    )
}

val CloudAzureLightColors = flightDeckLightColors()
val CloudAzureDarkColors = flightDeckDarkColors()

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
            secondary = palette.selectedViolet,
            background = palette.canvas,
            surface = palette.surface,
            surfaceVariant = palette.elevated,
            onPrimary = palette.ctaInk,
            error = palette.stateAlert,
            onError = Color.White,
            errorContainer = palette.vermilionSoft,
            onErrorContainer = palette.stateAlert,
            onBackground = palette.ink,
            onSurface = palette.ink,
            onSurfaceVariant = palette.muted,
            outline = palette.border
        )
    } else {
        lightColorScheme(
            primary = palette.ctaStart,
            secondary = palette.selectedViolet,
            background = palette.canvas,
            surface = palette.surface,
            surfaceVariant = palette.elevated,
            onPrimary = palette.ctaInk,
            error = palette.stateAlert,
            onError = Color.White,
            errorContainer = palette.vermilionSoft,
            onErrorContainer = palette.stateAlert,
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
