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

    public static let light = cloudSlateLight()
    public static let dark = cloudSlateDark()

    private static func cloudSlateLight() -> DingPinMobilePalette {
        DingPinMobilePalette(
            isDark: false,
            canvas: Color(hex: 0xF4F6F9),
            canvasBottom: Color(hex: 0xEDF1F6),
            surface: Color(hex: 0xFFFFFF),
            elevated: Color(hex: 0xFFFFFF),
            recessed: Color(hex: 0xEDF1F7),
            subtle: Color(hex: 0x0F172A, alpha: 0.045),
            border: Color(hex: 0xE2E8F0),
            borderStrong: Color(hex: 0xCBD5E1),
            ink: Color(hex: 0x0F172A),
            muted: Color(hex: 0x64748B),
            azure: Color(hex: 0x2563EB),
            azureSoft: Color(hex: 0x2563EB, alpha: 0.10),
            ctaStart: Color(hex: 0x2563EB),
            ctaEnd: Color(hex: 0x1D4ED8),
            ctaInk: Color(hex: 0xFFFFFF),
            capsuleBg: Color(hex: 0x111827),
            capsuleInk: Color(hex: 0xF8FAFC),
            capsuleMuted: Color(hex: 0x94A3B8),
            capsuleBorder: Color.white.opacity(0.14),
            emerald: Color(hex: 0x16A34A),
            emeraldSoft: Color(hex: 0x16A34A, alpha: 0.12),
            indigo: Color(hex: 0x4F46E5),
            indigoSoft: Color(hex: 0x4F46E5, alpha: 0.10),
            vermilion: Color(hex: 0xDC2626),
            vermilionSoft: Color(hex: 0xDC2626, alpha: 0.10),
            amber: Color(hex: 0xD97706),
            amberSoft: Color(hex: 0xD97706, alpha: 0.12),
            dockGlass: Color(hex: 0xFFFFFF)
        )
    }

    private static func cloudSlateDark() -> DingPinMobilePalette {
        DingPinMobilePalette(
            isDark: true,
            canvas: Color(hex: 0x0D1117),
            canvasBottom: Color(hex: 0x090C11),
            surface: Color(hex: 0x161B26),
            elevated: Color(hex: 0x1F2636),
            recessed: Color(hex: 0x111620),
            subtle: Color(hex: 0xF8FAFC, alpha: 0.07),
            border: Color(hex: 0x263042),
            borderStrong: Color(hex: 0x364359),
            ink: Color(hex: 0xF1F5F9),
            muted: Color(hex: 0x94A3B8),
            azure: Color(hex: 0x60A5FA),
            azureSoft: Color(hex: 0x3B82F6, alpha: 0.16),
            ctaStart: Color(hex: 0x2563EB),
            ctaEnd: Color(hex: 0x1D4ED8),
            ctaInk: Color(hex: 0xFFFFFF),
            capsuleBg: Color(hex: 0x0B0F17),
            capsuleInk: Color(hex: 0xF8FAFC),
            capsuleMuted: Color(hex: 0x8B97AD),
            capsuleBorder: Color.white.opacity(0.15),
            emerald: Color(hex: 0x22C55E),
            emeraldSoft: Color(hex: 0x22C55E, alpha: 0.14),
            indigo: Color(hex: 0x818CF8),
            indigoSoft: Color(hex: 0x6366F1, alpha: 0.16),
            vermilion: Color(hex: 0xF87171),
            vermilionSoft: Color(hex: 0xEF4444, alpha: 0.16),
            amber: Color(hex: 0xF59E0B),
            amberSoft: Color(hex: 0xF59E0B, alpha: 0.16),
            dockGlass: Color(hex: 0x141923)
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
