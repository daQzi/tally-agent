import AppKit
import DingPinCore
import SwiftUI

/// Restrained optical & industrial color palette driving Home Window surfaces,
/// dark floating frosted glass HUDs, borders, and active highlights across DingPin.
public struct PrismPalette: Sendable {
    public let accentStart: Color
    public let accentMid: Color
    public let accentEnd: Color
    public let accentInk: Color
    public let glow: Color
    public let softFill: Color
    public let nsAccent: NSColor

    // Adaptive Home Window surface tokens
    public let homeBackground: Color
    public let homeSidebar: Color
    public let homeTopbar: Color
    public let homeSurface: Color
    public let homeBorder: Color
    public let homeInk: Color
    public let homeMuted: Color
    public let homeAccent: Color
    public let homeAccentInk: Color
    public let homeSwitchAccent: Color
    public let homeSoftSelection: Color
    public let homeCTAGradientStart: Color
    public let homeCTAGradientEnd: Color
    public let homeSoftPillTint: Color

    // Floating dark smoked-glass HUD surface tokens
    public let floatingGlassFill: Color
    public let floatingCardFill: Color
    public let floatingBorder: Color
    public let floatingChipOnFill: Color
    public let floatingChipOnBorder: Color
    public let alertVermilion: Color
    public let darkSurfaceHighlight: Color

    // Fluid Morphing Command Capsule & semantic signal tokens
    public let capsuleBackground: Color
    public let capsuleInk: Color
    public let capsuleMuted: Color
    public let capsuleBorder: Color
    public let recessedBackground: Color
    public let liveVermilion: Color
    public let liveEmerald: Color
    public let updateAmber: Color
    public let updateAmberSoft: Color

    // Optical Slate & Adaptive Liquid Glass tokens
    public let isDark: Bool
    public let prismBlue: Color
    public let prismBlueSoft: Color
    public let homeCapsuleTint: Color
    public let homeCapsuleFallback: Color
    public let homeCapsuleInk: Color
    public let homeCapsuleMuted: Color
    public let homeCapsuleBorder: Color
    public let homeCapsuleActiveFill: Color
    public let homeCapsuleActiveBorder: Color
    public let homeCapsuleControlFill: Color
    public let homeCapsuleDivider: Color

    public var capsuleRimGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.78, green: 0.88, blue: 1.0).opacity(0.28),
                Color.white.opacity(0.08),
                Color.clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var homeCapsuleRimGradient: LinearGradient {
        LinearGradient(
            colors: isDark
                ? [prismBlue.opacity(0.32), Color.white.opacity(0.14), Color.clear]
                : [Color.white.opacity(0.92), Color(red: 0.08, green: 0.12, blue: 0.22).opacity(0.08), Color(red: 0.08, green: 0.12, blue: 0.22).opacity(0.12)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var homeCTAGradient: LinearGradient {
        LinearGradient(
            colors: [homeCTAGradientStart, homeCTAGradientEnd],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var accentGradient: LinearGradient {
        LinearGradient(
            colors: [accentStart, accentMid, accentEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public var horizontalAccentGradient: LinearGradient {
        LinearGradient(
            colors: [accentStart, accentMid, accentEnd],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    public var ambientHeaderGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.06),
                accentMid.opacity(0.05),
                Color.clear
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public var specularRimGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.22),
                Color.white.opacity(0.09),
                Color.white.opacity(0.04)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var selectedRowGradient: LinearGradient {
        LinearGradient(
            colors: [
                softFill,
                accentMid.opacity(0.12)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func brushedReel(isDark: Bool) -> PrismPalette {
        cloudSlate(isDark: isDark)
    }

    static func cloudSlate(isDark: Bool) -> PrismPalette {
        let bg = isDark ? Color(red: 0.051, green: 0.067, blue: 0.090) : Color(red: 0.957, green: 0.965, blue: 0.976) // #0D1117 / #F4F6F9
        let sidebar = isDark ? Color(red: 0.071, green: 0.090, blue: 0.133) : Color(red: 0.929, green: 0.945, blue: 0.969) // #121722 / #EDF1F7
        let topbar = isDark ? Color(red: 0.078, green: 0.098, blue: 0.141) : Color.white // #141924 / #FFFFFF
        let surface = isDark ? Color(red: 0.086, green: 0.106, blue: 0.149) : Color.white // #161B26 / #FFFFFF
        let recessed = isDark ? Color(red: 0.067, green: 0.086, blue: 0.125) : Color(red: 0.929, green: 0.945, blue: 0.969) // #111620 / #EDF1F7
        let border = isDark ? Color(red: 0.149, green: 0.188, blue: 0.259) : Color(red: 0.886, green: 0.910, blue: 0.941) // #263042 / #E2E8F0
        let ink = isDark ? Color(red: 0.945, green: 0.961, blue: 0.976) : Color(red: 0.059, green: 0.090, blue: 0.165) // #F1F5F9 / #0F172A
        let muted = isDark ? Color(red: 0.580, green: 0.639, blue: 0.722) : Color(red: 0.392, green: 0.455, blue: 0.545) // #94A3B8 / #64748B
        let brandBlue = isDark ? Color(red: 0.376, green: 0.647, blue: 0.980) : Color(red: 0.145, green: 0.388, blue: 0.922) // #60A5FA / #2563EB
        let ctaStart = Color(red: 0.145, green: 0.388, blue: 0.922) // #2563EB
        let ctaEnd = Color(red: 0.114, green: 0.306, blue: 0.847) // #1D4ED8
        let selection = isDark ? Color(red: 0.231, green: 0.510, blue: 0.965).opacity(0.18) : Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.10)
        let pale = isDark ? Color(red: 0.231, green: 0.510, blue: 0.965).opacity(0.12) : Color(red: 0.145, green: 0.388, blue: 0.922).opacity(0.08)
        let emerald = isDark ? Color(red: 0.133, green: 0.773, blue: 0.369) : Color(red: 0.086, green: 0.639, blue: 0.290) // #22C55E / #16A34A
        let red = isDark ? Color(red: 0.973, green: 0.443, blue: 0.443) : Color(red: 0.863, green: 0.149, blue: 0.149) // #F87171 / #DC2626
        let amber = isDark ? Color(red: 0.961, green: 0.620, blue: 0.043) : Color(red: 0.851, green: 0.467, blue: 0.024) // #F59E0B / #D97706
        return PrismPalette(
            accentStart: ctaStart,
            accentMid: brandBlue,
            accentEnd: ctaEnd,
            accentInk: .white,
            glow: ctaStart.opacity(0.24),
            softFill: selection,
            nsAccent: NSColor(calibratedRed: 0.145, green: 0.388, blue: 0.922, alpha: 1.0),
            homeBackground: bg,
            homeSidebar: sidebar,
            homeTopbar: topbar,
            homeSurface: surface,
            homeBorder: border,
            homeInk: ink,
            homeMuted: muted,
            homeAccent: isDark ? Color(red: 0.231, green: 0.510, blue: 0.965) : ctaStart,
            homeAccentInk: .white,
            homeSwitchAccent: isDark ? Color(red: 0.231, green: 0.510, blue: 0.965) : ctaStart,
            homeSoftSelection: selection,
            homeCTAGradientStart: ctaStart,
            homeCTAGradientEnd: ctaEnd,
            homeSoftPillTint: pale,
            floatingGlassFill: Color(red: 0.055, green: 0.071, blue: 0.106).opacity(0.90),
            floatingCardFill: Color(red: 0.086, green: 0.106, blue: 0.149).opacity(0.84),
            floatingBorder: Color.white.opacity(0.14),
            floatingChipOnFill: Color.white.opacity(0.15),
            floatingChipOnBorder: Color.white.opacity(0.28),
            alertVermilion: red,
            darkSurfaceHighlight: brandBlue,
            capsuleBackground: Color(red: 0.067, green: 0.094, blue: 0.153),
            capsuleInk: Color(red: 0.973, green: 0.980, blue: 0.988),
            capsuleMuted: Color(red: 0.580, green: 0.639, blue: 0.722),
            capsuleBorder: Color.white.opacity(0.14),
            recessedBackground: recessed,
            liveVermilion: red,
            liveEmerald: emerald,
            updateAmber: amber,
            updateAmberSoft: amber.opacity(0.16),
            isDark: isDark,
            prismBlue: brandBlue,
            prismBlueSoft: selection,
            homeCapsuleTint: isDark ? Color(red: 0.086, green: 0.106, blue: 0.149).opacity(0.78) : Color.white.opacity(0.88),
            homeCapsuleFallback: surface,
            homeCapsuleInk: ink,
            homeCapsuleMuted: muted,
            homeCapsuleBorder: border,
            homeCapsuleActiveFill: selection,
            homeCapsuleActiveBorder: brandBlue.opacity(0.32),
            homeCapsuleControlFill: pale,
            homeCapsuleDivider: border
        )
    }

    public static func forPreset(_ preset: VisualThemePreset, isDark: Bool = false) -> PrismPalette {
        switch preset {
        case .cloudAzure:
            return .cloudSlate(isDark: isDark)

        case .graphiteIvory:
            // Graphite & Ivory: Leica / Apple Pro titanium industrial craft, zero neon glow
            return PrismPalette(
                accentStart: Color(red: 0.25, green: 0.25, blue: 0.28),
                accentMid: Color(red: 0.16, green: 0.16, blue: 0.18),
                accentEnd: Color(red: 0.094, green: 0.094, blue: 0.106),
                accentInk: .white,
                glow: Color.black.opacity(0.32),
                softFill: Color.white.opacity(0.12),
                nsAccent: NSColor(calibratedRed: 0.22, green: 0.22, blue: 0.25, alpha: 1.0),
                homeBackground: isDark
                    ? Color(red: 0.082, green: 0.082, blue: 0.090)
                    : Color(red: 0.980, green: 0.980, blue: 0.976),
                homeSidebar: isDark
                    ? Color(red: 0.106, green: 0.106, blue: 0.118)
                    : Color(red: 0.949, green: 0.949, blue: 0.941),
                homeTopbar: isDark
                    ? Color(red: 0.094, green: 0.094, blue: 0.102)
                    : Color(red: 0.992, green: 0.992, blue: 0.988),
                homeSurface: isDark
                    ? Color(red: 0.133, green: 0.133, blue: 0.145)
                    : Color.white,
                homeBorder: isDark
                    ? Color.white.opacity(0.11)
                    : Color(red: 0.898, green: 0.894, blue: 0.875),
                homeInk: isDark
                    ? Color(red: 0.961, green: 0.961, blue: 0.953)
                    : Color(red: 0.078, green: 0.078, blue: 0.075),
                homeMuted: isDark
                    ? Color(red: 0.620, green: 0.620, blue: 0.650)
                    : Color(red: 0.443, green: 0.443, blue: 0.478),
                homeAccent: isDark
                    ? Color(red: 0.910, green: 0.910, blue: 0.925)
                    : Color(red: 0.094, green: 0.094, blue: 0.106),
                homeAccentInk: isDark ? Color(red: 0.094, green: 0.094, blue: 0.106) : .white,
                homeSwitchAccent: isDark
                    ? Color(red: 0.82, green: 0.82, blue: 0.86)
                    : Color(red: 0.16, green: 0.16, blue: 0.18),
                homeSoftSelection: isDark
                    ? Color.white.opacity(0.12)
                    : Color(red: 0.902, green: 0.898, blue: 0.878),
                homeCTAGradientStart: isDark
                    ? Color(red: 0.30, green: 0.30, blue: 0.34)
                    : Color(red: 0.220, green: 0.220, blue: 0.245),
                homeCTAGradientEnd: isDark
                    ? Color(red: 0.20, green: 0.20, blue: 0.23)
                    : Color(red: 0.094, green: 0.094, blue: 0.106),
                homeSoftPillTint: isDark
                    ? Color.white.opacity(0.11)
                    : Color(red: 0.925, green: 0.925, blue: 0.918),
                floatingGlassFill: Color(red: 0.086, green: 0.086, blue: 0.094).opacity(0.88),
                floatingCardFill: Color(red: 0.133, green: 0.133, blue: 0.149).opacity(0.76),
                floatingBorder: Color.white.opacity(0.14),
                floatingChipOnFill: Color.white.opacity(0.16),
                floatingChipOnBorder: Color.white.opacity(0.36),
                alertVermilion: Color(red: 0.898, green: 0.282, blue: 0.302),
                darkSurfaceHighlight: Color(red: 0.894, green: 0.894, blue: 0.906),
                capsuleBackground: Color(red: 0.094, green: 0.098, blue: 0.110),
                capsuleInk: Color(red: 0.961, green: 0.965, blue: 0.973),
                capsuleMuted: Color(red: 0.620, green: 0.630, blue: 0.670),
                capsuleBorder: Color.white.opacity(0.14),
                recessedBackground: isDark
                    ? Color(red: 0.110, green: 0.110, blue: 0.122)
                    : Color(red: 0.945, green: 0.945, blue: 0.937),
                liveVermilion: Color(red: 0.898, green: 0.282, blue: 0.302),
                liveEmerald: isDark ? Color(red: 0.188, green: 0.820, blue: 0.345) : Color(red: 0.082, green: 0.502, blue: 0.239),
                updateAmber: Color(red: 0.961, green: 0.651, blue: 0.137),
                updateAmberSoft: Color(red: 0.961, green: 0.651, blue: 0.137).opacity(0.16),
                isDark: isDark,
                prismBlue: isDark ? Color(red: 0.408, green: 0.643, blue: 1.0) : Color(red: 0.145, green: 0.388, blue: 0.922),
                prismBlueSoft: Color(red: 0.231, green: 0.510, blue: 0.965).opacity(isDark ? 0.18 : 0.12),
                homeCapsuleTint: isDark ? Color(red: 0.125, green: 0.125, blue: 0.145).opacity(0.72) : Color.white.opacity(0.84),
                homeCapsuleFallback: isDark ? Color(red: 0.118, green: 0.118, blue: 0.133) : Color.white.opacity(0.96),
                homeCapsuleInk: isDark ? Color(red: 0.961, green: 0.961, blue: 0.953) : Color(red: 0.078, green: 0.078, blue: 0.075),
                homeCapsuleMuted: isDark ? Color(red: 0.620, green: 0.620, blue: 0.650) : Color(red: 0.443, green: 0.443, blue: 0.478),
                homeCapsuleBorder: isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                homeCapsuleActiveFill: isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                homeCapsuleActiveBorder: isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.16),
                homeCapsuleControlFill: isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                homeCapsuleDivider: isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.11)
            )

        case .warmPaper:
            // Warm Paper & Terracotta: calm editorial ivory + espresso smoked glass
            return PrismPalette(
                accentStart: Color(red: 0.878, green: 0.478, blue: 0.337),
                accentMid: Color(red: 0.761, green: 0.349, blue: 0.204),
                accentEnd: Color(red: 0.604, green: 0.255, blue: 0.137),
                accentInk: .white,
                glow: Color(red: 0.761, green: 0.349, blue: 0.204).opacity(0.30),
                softFill: Color(red: 0.878, green: 0.478, blue: 0.337).opacity(0.18),
                nsAccent: NSColor(calibratedRed: 0.761, green: 0.349, blue: 0.204, alpha: 1.0),
                homeBackground: isDark
                    ? Color(red: 0.110, green: 0.098, blue: 0.090)
                    : Color(red: 0.984, green: 0.976, blue: 0.961),
                homeSidebar: isDark
                    ? Color(red: 0.137, green: 0.122, blue: 0.110)
                    : Color(red: 0.953, green: 0.937, blue: 0.910),
                homeTopbar: isDark
                    ? Color(red: 0.125, green: 0.110, blue: 0.098)
                    : Color(red: 0.992, green: 0.984, blue: 0.973),
                homeSurface: isDark
                    ? Color(red: 0.165, green: 0.145, blue: 0.133)
                    : Color.white,
                homeBorder: isDark
                    ? Color(red: 0.969, green: 0.957, blue: 0.937).opacity(0.12)
                    : Color(red: 0.902, green: 0.875, blue: 0.827),
                homeInk: isDark
                    ? Color(red: 0.965, green: 0.945, blue: 0.918)
                    : Color(red: 0.122, green: 0.114, blue: 0.102),
                homeMuted: isDark
                    ? Color(red: 0.690, green: 0.643, blue: 0.592)
                    : Color(red: 0.361, green: 0.329, blue: 0.294),
                homeAccent: isDark
                    ? Color(red: 0.878, green: 0.478, blue: 0.337)
                    : Color(red: 0.761, green: 0.349, blue: 0.204),
                homeAccentInk: .white,
                homeSwitchAccent: isDark
                    ? Color(red: 0.878, green: 0.478, blue: 0.337)
                    : Color(red: 0.761, green: 0.349, blue: 0.204),
                homeSoftSelection: isDark
                    ? Color(red: 0.761, green: 0.349, blue: 0.204).opacity(0.24)
                    : Color(red: 0.918, green: 0.890, blue: 0.839),
                homeCTAGradientStart: Color(red: 0.878, green: 0.478, blue: 0.337),
                homeCTAGradientEnd: Color(red: 0.761, green: 0.349, blue: 0.204),
                homeSoftPillTint: isDark
                    ? Color(red: 0.761, green: 0.349, blue: 0.204).opacity(0.22)
                    : Color(red: 0.969, green: 0.914, blue: 0.875),
                floatingGlassFill: Color(red: 0.110, green: 0.094, blue: 0.082).opacity(0.90),
                floatingCardFill: Color(red: 0.165, green: 0.141, blue: 0.122).opacity(0.76),
                floatingBorder: Color(red: 0.969, green: 0.957, blue: 0.937).opacity(0.14),
                floatingChipOnFill: Color(red: 0.878, green: 0.478, blue: 0.337).opacity(0.24),
                floatingChipOnBorder: Color(red: 0.878, green: 0.478, blue: 0.337).opacity(0.56),
                alertVermilion: Color(red: 0.898, green: 0.282, blue: 0.302),
                darkSurfaceHighlight: Color(red: 0.878, green: 0.478, blue: 0.337),
                capsuleBackground: Color(red: 0.122, green: 0.106, blue: 0.098),
                capsuleInk: Color(red: 0.973, green: 0.961, blue: 0.945),
                capsuleMuted: Color(red: 0.690, green: 0.643, blue: 0.592),
                capsuleBorder: Color.white.opacity(0.14),
                recessedBackground: isDark
                    ? Color(red: 0.145, green: 0.129, blue: 0.118)
                    : Color(red: 0.945, green: 0.925, blue: 0.894),
                liveVermilion: Color(red: 0.898, green: 0.282, blue: 0.302),
                liveEmerald: isDark ? Color(red: 0.188, green: 0.820, blue: 0.345) : Color(red: 0.082, green: 0.502, blue: 0.239),
                updateAmber: Color(red: 0.961, green: 0.651, blue: 0.137),
                updateAmberSoft: Color(red: 0.961, green: 0.651, blue: 0.137).opacity(0.16),
                isDark: isDark,
                prismBlue: Color(red: 0.878, green: 0.478, blue: 0.337),
                prismBlueSoft: Color(red: 0.878, green: 0.478, blue: 0.337).opacity(0.18),
                homeCapsuleTint: isDark ? Color(red: 0.137, green: 0.122, blue: 0.110).opacity(0.74) : Color(red: 0.992, green: 0.984, blue: 0.973).opacity(0.84),
                homeCapsuleFallback: isDark ? Color(red: 0.125, green: 0.110, blue: 0.098) : Color(red: 0.992, green: 0.984, blue: 0.973),
                homeCapsuleInk: isDark ? Color(red: 0.965, green: 0.945, blue: 0.918) : Color(red: 0.122, green: 0.114, blue: 0.102),
                homeCapsuleMuted: isDark ? Color(red: 0.690, green: 0.643, blue: 0.592) : Color(red: 0.361, green: 0.329, blue: 0.294),
                homeCapsuleBorder: isDark ? Color(red: 0.969, green: 0.957, blue: 0.937).opacity(0.14) : Color(red: 0.761, green: 0.349, blue: 0.204).opacity(0.18),
                homeCapsuleActiveFill: Color(red: 0.878, green: 0.478, blue: 0.337).opacity(isDark ? 0.24 : 0.14),
                homeCapsuleActiveBorder: Color(red: 0.878, green: 0.478, blue: 0.337).opacity(isDark ? 0.44 : 0.28),
                homeCapsuleControlFill: isDark ? Color.white.opacity(0.08) : Color(red: 0.122, green: 0.114, blue: 0.102).opacity(0.06),
                homeCapsuleDivider: isDark ? Color.white.opacity(0.12) : Color(red: 0.122, green: 0.114, blue: 0.102).opacity(0.12)
            )

        case .emeraldSlate:
            // Emerald Slate: cool mineral off-white + deep pine teal precision instrument
            return PrismPalette(
                accentStart: Color(red: 0.078, green: 0.722, blue: 0.651),
                accentMid: Color(red: 0.059, green: 0.463, blue: 0.431),
                accentEnd: Color(red: 0.067, green: 0.369, blue: 0.349),
                accentInk: .white,
                glow: Color(red: 0.078, green: 0.722, blue: 0.651).opacity(0.28),
                softFill: Color(red: 0.078, green: 0.722, blue: 0.651).opacity(0.16),
                nsAccent: NSColor(calibratedRed: 0.059, green: 0.463, blue: 0.431, alpha: 1.0),
                homeBackground: isDark
                    ? Color(red: 0.067, green: 0.094, blue: 0.090)
                    : Color(red: 0.965, green: 0.973, blue: 0.969),
                homeSidebar: isDark
                    ? Color(red: 0.090, green: 0.122, blue: 0.114)
                    : Color(red: 0.929, green: 0.945, blue: 0.937),
                homeTopbar: isDark
                    ? Color(red: 0.078, green: 0.110, blue: 0.102)
                    : Color(red: 0.976, green: 0.984, blue: 0.980),
                homeSurface: isDark
                    ? Color(red: 0.114, green: 0.153, blue: 0.145)
                    : Color.white,
                homeBorder: isDark
                    ? Color.white.opacity(0.10)
                    : Color(red: 0.867, green: 0.894, blue: 0.878),
                homeInk: isDark
                    ? Color(red: 0.933, green: 0.961, blue: 0.953)
                    : Color(red: 0.063, green: 0.098, blue: 0.090),
                homeMuted: isDark
                    ? Color(red: 0.569, green: 0.651, blue: 0.627)
                    : Color(red: 0.290, green: 0.341, blue: 0.325),
                homeAccent: isDark
                    ? Color(red: 0.176, green: 0.831, blue: 0.749)
                    : Color(red: 0.059, green: 0.463, blue: 0.431),
                homeAccentInk: isDark ? Color(red: 0.04, green: 0.12, blue: 0.10) : .white,
                homeSwitchAccent: isDark
                    ? Color(red: 0.176, green: 0.831, blue: 0.749)
                    : Color(red: 0.059, green: 0.463, blue: 0.431),
                homeSoftSelection: isDark
                    ? Color(red: 0.078, green: 0.722, blue: 0.651).opacity(0.22)
                    : Color(red: 0.875, green: 0.918, blue: 0.902),
                homeCTAGradientStart: Color(red: 0.078, green: 0.722, blue: 0.651),
                homeCTAGradientEnd: Color(red: 0.059, green: 0.463, blue: 0.431),
                homeSoftPillTint: isDark
                    ? Color(red: 0.078, green: 0.722, blue: 0.651).opacity(0.20)
                    : Color(red: 0.867, green: 0.949, blue: 0.922),
                floatingGlassFill: Color(red: 0.067, green: 0.090, blue: 0.086).opacity(0.90),
                floatingCardFill: Color(red: 0.110, green: 0.145, blue: 0.137).opacity(0.76),
                floatingBorder: Color.white.opacity(0.14),
                floatingChipOnFill: Color(red: 0.176, green: 0.831, blue: 0.749).opacity(0.20),
                floatingChipOnBorder: Color(red: 0.176, green: 0.831, blue: 0.749).opacity(0.50),
                alertVermilion: Color(red: 0.898, green: 0.282, blue: 0.302),
                darkSurfaceHighlight: Color(red: 0.176, green: 0.831, blue: 0.749),
                capsuleBackground: Color(red: 0.075, green: 0.106, blue: 0.102),
                capsuleInk: Color(red: 0.941, green: 0.969, blue: 0.961),
                capsuleMuted: Color(red: 0.569, green: 0.651, blue: 0.627),
                capsuleBorder: Color.white.opacity(0.14),
                recessedBackground: isDark
                    ? Color(red: 0.090, green: 0.125, blue: 0.118)
                    : Color(red: 0.922, green: 0.941, blue: 0.933),
                liveVermilion: Color(red: 0.898, green: 0.282, blue: 0.302),
                liveEmerald: isDark ? Color(red: 0.188, green: 0.820, blue: 0.345) : Color(red: 0.082, green: 0.502, blue: 0.239),
                updateAmber: Color(red: 0.961, green: 0.651, blue: 0.137),
                updateAmberSoft: Color(red: 0.961, green: 0.651, blue: 0.137).opacity(0.16),
                isDark: isDark,
                prismBlue: isDark ? Color(red: 0.176, green: 0.831, blue: 0.749) : Color(red: 0.059, green: 0.463, blue: 0.431),
                prismBlueSoft: Color(red: 0.078, green: 0.722, blue: 0.651).opacity(isDark ? 0.20 : 0.14),
                homeCapsuleTint: isDark ? Color(red: 0.090, green: 0.125, blue: 0.118).opacity(0.74) : Color(red: 0.976, green: 0.984, blue: 0.980).opacity(0.84),
                homeCapsuleFallback: isDark ? Color(red: 0.078, green: 0.110, blue: 0.102) : Color(red: 0.976, green: 0.984, blue: 0.980),
                homeCapsuleInk: isDark ? Color(red: 0.933, green: 0.961, blue: 0.953) : Color(red: 0.063, green: 0.098, blue: 0.090),
                homeCapsuleMuted: isDark ? Color(red: 0.569, green: 0.651, blue: 0.627) : Color(red: 0.290, green: 0.341, blue: 0.325),
                homeCapsuleBorder: isDark ? Color.white.opacity(0.14) : Color(red: 0.059, green: 0.463, blue: 0.431).opacity(0.18),
                homeCapsuleActiveFill: Color(red: 0.078, green: 0.722, blue: 0.651).opacity(isDark ? 0.22 : 0.14),
                homeCapsuleActiveBorder: Color(red: 0.078, green: 0.722, blue: 0.651).opacity(isDark ? 0.44 : 0.28),
                homeCapsuleControlFill: isDark ? Color.white.opacity(0.08) : Color(red: 0.063, green: 0.098, blue: 0.090).opacity(0.06),
                homeCapsuleDivider: isDark ? Color.white.opacity(0.12) : Color(red: 0.063, green: 0.098, blue: 0.090).opacity(0.12)
            )
        }
    }
}

@Observable
@MainActor
public final class ThemeManager {
    public static let shared = ThemeManager()

    public var preset: VisualThemePreset = .cloudAzure
    public var appearanceMode: AppAppearanceMode = .system

    public func effectiveIsDark(systemScheme: ColorScheme) -> Bool {
        switch appearanceMode {
        case .system: return systemScheme == .dark
        case .light: return false
        case .dark: return true
        }
    }

    public func resolvedPalette(for systemScheme: ColorScheme) -> PrismPalette {
        PrismPalette.forPreset(preset, isDark: effectiveIsDark(systemScheme: systemScheme))
    }

    public var effectiveAppKitIsDark: Bool {
        switch appearanceMode {
        case .light: return false
        case .dark: return true
        case .system:
            let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }
    }

    public var palette: PrismPalette {
        PrismPalette.forPreset(preset, isDark: effectiveAppKitIsDark)
    }

    public var preferredSwiftUIColorScheme: ColorScheme? {
        switch appearanceMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public var preferredNSAppearance: NSAppearance? {
        switch appearanceMode {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    public static var shouldReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public static var snappySpring: Animation {
        .spring(response: 0.36, dampingFraction: 0.78)
    }

    public static var gentleSpring: Animation {
        .spring(response: 0.42, dampingFraction: 0.84)
    }

    private init() {}
}

/// Native AppKit `NSVisualEffectView` wrapper supporting sidebar, popover, and HUD Liquid Glass materials.
public struct NativeVisualEffectView: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var cornerRadius: CGFloat
    public var forcedDark: Bool

    public init(
        material: NSVisualEffectView.Material,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        cornerRadius: CGFloat = 0,
        forcedDark: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.cornerRadius = cornerRadius
        self.forcedDark = forcedDark
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        if forcedDark {
            view.appearance = NSAppearance(named: .darkAqua)
        }
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = cornerRadius > 0
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
        if nsView.blendingMode != blendingMode {
            nsView.blendingMode = blendingMode
        }
        nsView.appearance = forcedDark ? NSAppearance(named: .darkAqua) : nil
        nsView.layer?.cornerRadius = cornerRadius
        nsView.layer?.masksToBounds = cornerRadius > 0
    }
}

/// Adaptive functional-layer background that renders real macOS vibrancy/glass normally
/// and falls back cleanly to a high-contrast opaque surface when Reduce Transparency is enabled.
public struct AdaptiveGlassBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var cornerRadius: CGFloat
    public var fallbackColor: Color
    public var tintOverlay: Color
    public var forcedDark: Bool

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        cornerRadius: CGFloat = 0,
        fallbackColor: Color,
        tintOverlay: Color = .clear,
        forcedDark: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.cornerRadius = cornerRadius
        self.fallbackColor = fallbackColor
        self.tintOverlay = tintOverlay
        self.forcedDark = forcedDark
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            shape.fill(fallbackColor)
        } else {
            ZStack {
                NativeVisualEffectView(
                    material: material,
                    blendingMode: blendingMode,
                    cornerRadius: cornerRadius,
                    forcedDark: forcedDark
                )
                if tintOverlay != .clear {
                    shape.fill(tintOverlay)
                }
            }
        }
    }
}

/// Tally camera mark from the packaged application artwork.
public struct PrismBrandMark: View {
    public var size: CGFloat = 22
    public var palette: PrismPalette

    public init(size: CGFloat = 22, palette: PrismPalette) {
        self.size = size
        self.palette = palette
    }

    public var body: some View {
        TallyLogo().frame(width: size, height: size).accessibilityLabel("Tally")
    }
}

/// Tactile macOS keycap badge for shortcuts like `⌃⌥P`, `⇧↩`, `Esc`.
public struct KeycapBadge: View {
    public let text: String
    public var darkSurface: Bool = true

    public init(_ text: String, darkSurface: Bool = true) {
        self.text = text
        self.darkSurface = darkSurface
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(darkSurface ? Color.white.opacity(0.88) : Color.primary.opacity(0.80))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(darkSurface ? Color.white.opacity(0.11) : Color.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                (darkSurface ? Color.white : Color.primary).opacity(0.28),
                                (darkSurface ? Color.white : Color.primary).opacity(0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
    }
}

/// Spring micro-press button style honoring macOS Reduce Motion.
public struct TactilePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public var pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.95) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.72),
                value: configuration.isPressed
            )
    }
}

/// Status indicator dot that pulses ONLY while `isPulsing == true` and `!reduceMotion`
/// so idle panels consume zero CPU/GPU wakeups.
public struct BreathingDotView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let color: Color
    public var size: CGFloat = 7
    public var isPulsing: Bool

    @State private var pulseExpanded = false

    public init(color: Color, size: CGFloat = 7, isPulsing: Bool) {
        self.color = color
        self.size = size
        self.isPulsing = isPulsing
    }

    public var body: some View {
        ZStack {
            if isPulsing && !reduceMotion {
                Circle()
                    .fill(color.opacity(pulseExpanded ? 0.0 : 0.45))
                    .frame(width: size, height: size)
                    .scaleEffect(pulseExpanded ? 2.2 : 1.0)
                    .onAppear {
                        pulseExpanded = false
                        withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) {
                            pulseExpanded = true
                        }
                    }
                    .onDisappear {
                        pulseExpanded = false
                    }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .shadow(color: isPulsing ? color.opacity(0.75) : .clear, radius: 3)
        }
        .frame(width: size + 4, height: size + 4)
        .onChange(of: isPulsing) { _, active in
            if !active {
                pulseExpanded = false
            }
        }
    }
}

/// Lightweight main-actor cache resolving native macOS app icons for pinned windows & lists.
@MainActor
public final class AppIconCache {
    public static let shared = AppIconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.countLimit = 64 }

    public func icon(pid: Int32?, bundleID: String) -> NSImage? {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let cached = cache.object(forKey: trimmed as NSString) {
            return cached
        }

        if let pid,
           let running = NSRunningApplication(processIdentifier: pid),
           let icon = running.icon {
            if !trimmed.isEmpty {
                cache.setObject(icon, forKey: trimmed as NSString)
            }
            return icon
        }

        if !trimmed.isEmpty {
            if let runningByBundle = NSRunningApplication.runningApplications(withBundleIdentifier: trimmed).first,
               let icon = runningByBundle.icon {
                cache.setObject(icon, forKey: trimmed as NSString)
                return icon
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) {
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                cache.setObject(icon, forKey: trimmed as NSString)
                return icon
            }
        }
        return nil
    }
}

public enum DingPinButtonRole: Sendable {
    case primary
    case secondary
    case subtle
    case destructive
}

public enum DingPinButtonSize: Sendable {
    case regular
    case compact

    var minHeight: CGFloat {
        switch self {
        case .regular: return 30
        case .compact: return 28
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: return 13
        case .compact: return 11
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .regular: return 5
        case .compact: return 4
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular: return 12.5
        case .compact: return 12
        }
    }

    var cornerRadius: CGFloat {
        9.0
    }
}

public struct DingPinButtonStyle: ButtonStyle {
    public let role: DingPinButtonRole
    public let size: DingPinButtonSize
    public let fullWidth: Bool
    public let palette: PrismPalette

    public init(
        _ role: DingPinButtonRole = .secondary,
        size: DingPinButtonSize = .regular,
        fullWidth: Bool = false,
        palette: PrismPalette
    ) {
        self.role = role
        self.size = size
        self.fullWidth = fullWidth
        self.palette = palette
    }

    public func makeBody(configuration: Configuration) -> some View {
        DingPinStyledButtonBody(
            configuration: configuration,
            role: role,
            size: size,
            fullWidth: fullWidth,
            palette: palette
        )
    }
}

private struct DingPinStyledButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let configuration: ButtonStyle.Configuration
    let role: DingPinButtonRole
    let size: DingPinButtonSize
    let fullWidth: Bool
    let palette: PrismPalette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
        let activeHover = isHovered && isEnabled
        let activePress = configuration.isPressed && isEnabled

        configuration.label
            .font(.system(size: size.fontSize, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(foregroundColor(hovered: activeHover))
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: size.minHeight)
            .background {
                backgroundFill(shape: shape, hovered: activeHover)
            }
            .overlay {
                shape
                    .strokeBorder(borderColor(hovered: activeHover), lineWidth: 0.5)
            }
            .clipShape(shape)
            .contentShape(shape)
            .shadow(
                color: shadowColor(hovered: activeHover),
                radius: role == .primary ? (activeHover ? 3 : 2) : 1.5,
                x: 0,
                y: role == .primary ? 1 : 0.5
            )
            .scaleEffect(activePress && !reduceMotion && !ThemeManager.shouldReduceMotion ? 0.98 : 1.0)
            .opacity(isEnabled ? (activePress ? 0.90 : 1.0) : 0.45)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(reduceMotion || ThemeManager.shouldReduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
            .animation(reduceMotion || ThemeManager.shouldReduceMotion ? nil : ThemeManager.snappySpring, value: configuration.isPressed)
    }

    private func foregroundColor(hovered: Bool) -> Color {
        switch role {
        case .primary:
            return .white
        case .secondary:
            return palette.homeInk
        case .subtle:
            return hovered ? palette.homeInk : palette.homeMuted
        case .destructive:
            return palette.alertVermilion
        }
    }

    @ViewBuilder
    private func backgroundFill(shape: RoundedRectangle, hovered: Bool) -> some View {
        switch role {
        case .primary:
            shape
                .fill(palette.homeCTAGradient)
                .overlay(
                    shape.fill(Color.white.opacity(hovered ? 0.10 : 0))
                )
        case .secondary:
            shape.fill(hovered ? palette.homeSoftSelection : palette.homeSurface)
        case .subtle:
            shape.fill(hovered ? palette.homeSoftSelection : palette.homeBackground.opacity(0.65))
        case .destructive:
            shape.fill(palette.alertVermilion.opacity(hovered ? 0.15 : 0.08))
        }
    }

    private func borderColor(hovered: Bool) -> Color {
        switch role {
        case .primary:
            return Color.white.opacity(hovered ? 0.24 : 0.14)
        case .secondary:
            return hovered ? palette.homeAccent.opacity(0.38) : palette.homeBorder
        case .subtle:
            return hovered ? palette.homeBorder : palette.homeBorder.opacity(0.75)
        case .destructive:
            return palette.alertVermilion.opacity(hovered ? 0.42 : 0.24)
        }
    }

    private func shadowColor(hovered: Bool) -> Color {
        switch role {
        case .primary:
            return Color.black.opacity(hovered ? 0.14 : 0.08)
        case .secondary:
            return Color.black.opacity(0.03)
        case .subtle, .destructive:
            return Color.clear
        }
    }
}

public struct FluidSpringButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public var pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.95) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion && !ThemeManager.shouldReduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(
                reduceMotion || ThemeManager.shouldReduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.72),
                value: configuration.isPressed
            )
    }
}

public struct FluidWaveformView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public var isActive: Bool
    public var barColor: Color
    public var height: CGFloat

    public init(isActive: Bool, barColor: Color, height: CGFloat = 14) {
        self.isActive = isActive
        self.barColor = barColor
        self.height = height
    }

    public var body: some View {
        if isActive && !reduceMotion && !ThemeManager.shouldReduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate * 4.8
                HStack(spacing: 2) {
                    ForEach(0..<4, id: \.self) { idx in
                        let wave = abs(sin(t + Double(idx) * 1.15))
                        Capsule()
                            .fill(barColor)
                            .frame(width: 2.2, height: max(3.5, height * (0.28 + 0.72 * wave)))
                    }
                }
                .frame(height: height)
            }
        } else {
            HStack(spacing: 2) {
                ForEach([0.45, 0.78, 0.55, 0.88], id: \.self) { ratio in
                    Capsule()
                        .fill(barColor.opacity(isActive ? 0.92 : 0.45))
                        .frame(width: 2.2, height: max(3.5, height * ratio))
                }
            }
            .frame(height: height)
        }
    }
}

public struct VermilionPulseRingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public var color: Color
    public var isActive: Bool
    public var size: CGFloat

    @State private var expanded = false

    public init(color: Color, isActive: Bool, size: CGFloat = 8) {
        self.color = color
        self.isActive = isActive
        self.size = size
    }

    public var body: some View {
        ZStack {
            if isActive && !reduceMotion && !ThemeManager.shouldReduceMotion {
                Circle()
                    .stroke(color.opacity(expanded ? 0.0 : 0.65), lineWidth: 1.4)
                    .frame(width: size, height: size)
                    .scaleEffect(expanded ? 2.4 : 1.0)
                    .onAppear {
                        expanded = false
                        withAnimation(.easeOut(duration: 1.35).repeatForever(autoreverses: false)) {
                            expanded = true
                        }
                    }
                    .onDisappear { expanded = false }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size + 6, height: size + 6)
    }
}
