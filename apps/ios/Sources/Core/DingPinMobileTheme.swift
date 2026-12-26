import SwiftUI

public enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public var labelKey: String {
        switch self {
        case .system: return "theme.system"
        case .light: return "theme.light"
        case .dark: return "theme.dark"
        }
    }
}

/// Flight Deck mobile theme mapped onto shared BrushedReelTokens (DESIGN.md).
public struct DingPinMobilePalette: Sendable {
    public let isDark: Bool
    public let canvas: Color
    public let canvasBottom: Color
    public let surface: Color
    public let elevated: Color
    public let recessed: Color
    public let subtle: Color
    public let border: Color
    public let borderStrong: Color
    public let ink: Color
    public let muted: Color
    public let tertiary: Color
    public let azure: Color
    public let azureSoft: Color
    public let ctaStart: Color
    public let ctaEnd: Color
    public let ctaInk: Color
    public let capsuleBg: Color
    public let capsuleInk: Color
    public let capsuleMuted: Color
    public let capsuleBorder: Color
    public let emerald: Color
    public let emeraldSoft: Color
    public let indigo: Color
    public let indigoSoft: Color
    public let vermilion: Color
    public let vermilionSoft: Color
    public let amber: Color
    public let amberSoft: Color
    public let dockGlass: Color
    // Flight Deck cockpit & state roles
    public let stageBg: Color
    public let stageShadow: Color
    public let stagePanel: Color
    public let stageHairline: Color
    public let stageInk: Color
    public let stageSecondary: Color
    public let stageTertiary: Color
    public let tabWell: Color
    public let stateOk: Color
    public let stateCaution: Color
    public let stateAlert: Color
    public let stateInfo: Color
    public let selectedViolet: Color
    // Compatibility semantic aliases
    public let cobalt: Color
    public let tomato: Color
    public let yellow: Color
    public let pink: Color
    public let green: Color
    public let steel: Color
    public let onInk: Color
    public let shadowInk: Color

    public static let bezelHousing = BrushedReelTokens.dark.stageBg
    public static let bezelSurface = BrushedReelTokens.dark.stagePanel
    public static let bezelPressed = BrushedReelTokens.dark.stageHairline
    public static let bezelBorder = BrushedReelTokens.dark.stageHairline
    public static let bezelInk = BrushedReelTokens.dark.readout
    public static let bezelMuted = BrushedReelTokens.dark.readoutDim

    public static func palette(for scheme: ColorScheme) -> DingPinMobilePalette {
        scheme == .dark ? .dark : .light
    }

    public static let light = flightDeckLight()
    public static let dark = flightDeckDark()

    private static func flightDeckLight() -> DingPinMobilePalette {
        let p = BrushedReelTokens.light
        return DingPinMobilePalette(
            isDark: false,
            canvas: p.plateTop,                   // #F5F5F7
            canvasBottom: p.plateBottom,
            surface: p.surface,                   // #FFFFFF
            elevated: p.surface,
            recessed: p.well,                     // #ECECF0
            subtle: p.well,
            border: p.engraveDark,                // #E6E6EA hairline
            borderStrong: Color(hex: 0xD0D0D8),
            ink: p.ink,                           // #111114
            muted: p.secondary,                   // #6B6B73
            tertiary: p.tertiary,                 // #A3A3AB
            azure: p.stateInfo,                   // #2F7BF6
            azureSoft: Color(hex: 0x2F7BF6, alpha: 0.12),
            ctaStart: p.ink,                      // #111114
            ctaEnd: p.ink,
            ctaInk: .white,
            capsuleBg: p.stageBg,                 // #1C1C1E
            capsuleInk: .white,
            capsuleMuted: Color(hex: 0xB5B4C2),
            capsuleBorder: p.stageHairline,
            emerald: p.stateOk,                   // #1DB954
            emeraldSoft: Color(hex: 0x1DB954, alpha: 0.12),
            indigo: p.selectedViolet,             // #8E7CF8
            indigoSoft: Color(hex: 0x8E7CF8, alpha: 0.12),
            vermilion: p.stateAlert,              // #E5383B
            vermilionSoft: Color(hex: 0xE5383B, alpha: 0.10),
            amber: p.stateCaution,                // #F5A623
            amberSoft: Color(hex: 0xF5A623, alpha: 0.15),
            dockGlass: p.surface,
            stageBg: p.stageBg,
            stageShadow: p.stageShadow,
            stagePanel: p.stagePanel,
            stageHairline: p.stageHairline,
            stageInk: .white,
            stageSecondary: Color(hex: 0xB5B4C2),
            stageTertiary: Color(hex: 0x77768A),
            tabWell: p.well,
            stateOk: p.stateOk,
            stateCaution: p.stateCaution,
            stateAlert: p.stateAlert,
            stateInfo: p.stateInfo,
            selectedViolet: p.selectedViolet,
            cobalt: p.stateInfo,
            tomato: p.stateAlert,
            yellow: p.stateCaution,
            pink: p.selectedViolet,
            green: p.stateOk,
            steel: p.well,
            onInk: .white,
            shadowInk: Color(hex: 0x000000)
        )
    }

    private static func flightDeckDark() -> DingPinMobilePalette {
        let p = BrushedReelTokens.dark
        return DingPinMobilePalette(
            isDark: true,
            canvas: p.stageBg,                    // #1C1C1E
            canvasBottom: p.stageBg,
            surface: p.stagePanel,                // #2A2A2E
            elevated: Color(hex: 0x323238),
            recessed: p.well,                     // #3A3A3F
            subtle: p.stageShadow,
            border: p.stageHairline,              // #3A3A3F
            borderStrong: Color(hex: 0x4C4C54),
            ink: .white,
            muted: Color(hex: 0xB5B4C2),
            tertiary: Color(hex: 0x77768A),
            azure: p.stateInfo,
            azureSoft: Color(hex: 0x2F7BF6, alpha: 0.16),
            ctaStart: .white,
            ctaEnd: .white,
            ctaInk: Color(hex: 0x111114),
            capsuleBg: p.stageBg,
            capsuleInk: .white,
            capsuleMuted: Color(hex: 0xB5B4C2),
            capsuleBorder: p.stageHairline,
            emerald: p.stateOk,
            emeraldSoft: Color(hex: 0x1DB954, alpha: 0.16),
            indigo: p.selectedViolet,
            indigoSoft: Color(hex: 0x8E7CF8, alpha: 0.18),
            vermilion: p.stateAlert,
            vermilionSoft: Color(hex: 0xE5383B, alpha: 0.18),
            amber: p.stateCaution,
            amberSoft: Color(hex: 0xF5A623, alpha: 0.18),
            dockGlass: p.stagePanel,
            stageBg: p.stageBg,
            stageShadow: p.stageShadow,
            stagePanel: p.stagePanel,
            stageHairline: p.stageHairline,
            stageInk: .white,
            stageSecondary: Color(hex: 0xB5B4C2),
            stageTertiary: Color(hex: 0x77768A),
            tabWell: p.well,
            stateOk: p.stateOk,
            stateCaution: p.stateCaution,
            stateAlert: p.stateAlert,
            stateInfo: p.stateInfo,
            selectedViolet: p.selectedViolet,
            cobalt: p.stateInfo,
            tomato: p.stateAlert,
            yellow: p.stateCaution,
            pink: p.selectedViolet,
            green: p.stateOk,
            steel: p.well,
            onInk: Color(hex: 0x111114),
            shadowInk: Color(hex: 0x000000)
        )
    }
}

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

/// Tally camera mark from the packaged application artwork.
public struct PrismBrandMark: View {
    public var size: CGFloat = 34
    public var vermilionGlow: Double = 1.0

    public init(size: CGFloat = 34, vermilionGlow: Double = 1.0) {
        self.size = size
        self.vermilionGlow = vermilionGlow
    }

    public var body: some View {
        TallyLogo().frame(width: size, height: size).accessibilityLabel("Tally")
    }
}
