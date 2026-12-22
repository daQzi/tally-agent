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

/// Existing app roles mapped to the shared Brushed Reel faceplate.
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

    // The remote viewport uses the same black readout as the rest of the app.
    public static let bezelHousing = BrushedReelTokens.dark.strip
    public static let bezelSurface = BrushedReelTokens.dark.stripRaised
    public static let bezelPressed = BrushedReelTokens.dark.stripDim
    public static let bezelBorder = BrushedReelTokens.dark.engraveDark
    public static let bezelInk = BrushedReelTokens.dark.readout
    public static let bezelMuted = BrushedReelTokens.dark.sleeve

    public static func palette(for scheme: ColorScheme) -> DingPinMobilePalette {
        scheme == .dark ? .dark : .light
    }

    public static let light = porcelainDeckLight()
    public static let dark = porcelainDeckDark()

    private static func porcelainDeckLight() -> DingPinMobilePalette {
        let p = BrushedReelTokens.light
        return DingPinMobilePalette(
            isDark: false,
            canvas: p.plateTop,                   // #F7F5F0 warm porcelain
            canvasBottom: p.plateTop,
            surface: p.surface,                   // #FFFFFF
            elevated: p.surface,
            recessed: p.well,                     // #EFEDE8
            subtle: p.bubble,                     // #ECEAE5
            border: p.engraveDark,                // #DAD7D0
            borderStrong: p.sleeve,               // #CFCBC3
            ink: p.ink,                           // #111111
            muted: p.secondary,                   // #6E6C67
            azure: p.ink,                         // solid ink primary (no saturated Tailwind blue)
            azureSoft: p.well,                    // #EFEDE8 well fill for selection
            ctaStart: p.ink,                      // #111111 solid black pill
            ctaEnd: p.ink,
            ctaInk: Color(hex: 0xFFFFFF),
            capsuleBg: p.strip,                   // #161513 warm espresso
            capsuleInk: p.readout,                // #F4F2ED
            capsuleMuted: p.readoutDim,           // #9D9992
            capsuleBorder: Color.white.opacity(0.14),
            emerald: p.chipSageInk,               // #3F5A38 pastel sage ink
            emeraldSoft: p.chipSage,              // #DCE5D4 pastel sage fill
            indigo: p.chipMistInk,                // #454A6B pastel mist ink
            indigoSoft: p.chipMist,               // #E1E2EC pastel mist fill
            vermilion: p.signal,                  // #D9714E single terracotta accent
            vermilionSoft: p.signal.opacity(0.12),
            amber: p.chipButterInk,               // #7A5A12 pastel butter ink
            amberSoft: p.chipButter,              // #F6E1A8 pastel butter fill
            dockGlass: p.surface
        )
    }

    private static func porcelainDeckDark() -> DingPinMobilePalette {
        let p = BrushedReelTokens.dark
        return DingPinMobilePalette(
            isDark: true,
            canvas: p.plateTop,                   // #161513 deep espresso porcelain
            canvasBottom: p.plateTop,
            surface: p.surface,                   // #211F1C
            elevated: p.bubble,                   // #2B2926
            recessed: p.well,                     // #2E2C29
            subtle: p.bubble,                     // #2B2926
            border: p.engraveDark,                // #3A3733
            borderStrong: p.sleeve,               // #4A4640
            ink: p.ink,                           // #F4F2ED
            muted: p.secondary,                   // #9D9992
            azure: p.ink,                         // solid ivory primary in dark mode
            azureSoft: p.well,                    // #2E2C29 well fill
            ctaStart: p.ink,                      // #F4F2ED solid pill
            ctaEnd: p.ink,
            ctaInk: p.plateTop,                   // #161513 dark ink on ivory pill
            capsuleBg: p.strip,                   // #100F0E
            capsuleInk: p.readout,                // #F4F2ED
            capsuleMuted: p.readoutDim,           // #9D9992
            capsuleBorder: Color.white.opacity(0.14),
            emerald: p.chipSageInk,               // #BFD3B5
            emeraldSoft: p.chipSage,              // #2F3A2B
            indigo: p.chipMistInk,                // #C5C8E0
            indigoSoft: p.chipMist,               // #2E3040
            vermilion: p.signal,                  // #D9714E terracotta
            vermilionSoft: p.signal.opacity(0.18),
            amber: p.chipButterInk,               // #F1D58A
            amberSoft: p.chipButter,              // #4A3E1E
            dockGlass: p.surface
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

/// A steady lamp keeps the status legible without a repeating animation.
public struct OpticalHaloDot: View {
    public let color: Color
    public var isActive: Bool
    public var size: CGFloat = 7

    public init(color: Color, isActive: Bool, size: CGFloat = 7) {
        self.color = color
        self.isActive = isActive
        self.size = size
    }

    public var body: some View {
        Circle().fill(color).frame(width: size, height: size).padding(size * 0.5)
    }
}

/// Top-lit prismatic specular hairline rim for floating cards, header pills, and composers.
public struct OpticalRimBorder: View {
    public var cornerRadius: CGFloat
    public var palette: DingPinMobilePalette
    public var lineWidth: CGFloat = 0.9

    public init(cornerRadius: CGFloat, palette: DingPinMobilePalette, lineWidth: CGFloat = 0.9) {
        self.cornerRadius = cornerRadius
        self.palette = palette
        self.lineWidth = lineWidth
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: palette.isDark
                        ? [Color.white.opacity(0.22), palette.azure.opacity(0.24), Color.white.opacity(0.05)]
                        : [Color.white.opacity(0.95), palette.borderStrong, palette.border],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: lineWidth
            )
    }
}
