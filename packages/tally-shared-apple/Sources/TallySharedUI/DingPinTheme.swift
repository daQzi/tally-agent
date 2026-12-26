import AppKit
import SwiftUI
import TallySharedCore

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

    public static func brushedReel(isDark: Bool) -> PrismPalette {
        cloudSlate(isDark: isDark)
    }

    /// Unified Flight Deck palette driven from shared BrushedReelTokens (DESIGN.md).
    static func cloudSlate(isDark: Bool) -> PrismPalette {
        let p = isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let bg = p.plateTop                                   // #F5F5F7 / #1C1C1E
        let sidebar = isDark ? p.stageBg : Color(red: 0.945, green: 0.945, blue: 0.955)
        let topbar = p.plateTop
        let surface = p.surface                               // #FFFFFF / #2A2A2E
        let recessed = p.well                                 // #ECECF0 / #3A3A3F
        let border = p.engraveDark                            // #E6E6EA / #3A3A3F hairline
        let ink = p.ink                                       // #111114 / #FFFFFF
        let muted = p.secondary                               // #6B6B73 / #B5B4C2
        let primaryFill = isDark ? Color.white : p.ink        // #111114 (light) / #FFFFFF (dark)
        let primaryInk = isDark ? Color(red: 0.067, green: 0.067, blue: 0.078) : Color.white
        let selection = isDark ? p.selectedViolet.opacity(0.18) : p.selectedViolet.opacity(0.12)
        let pale = p.well
        let okGreen = p.stateOk                               // #1DB954
        let alertRed = p.stateAlert                           // #E5383B
        let selectedViolet = p.selectedViolet                 // #8E7CF8
        let accentSoft = selectedViolet.opacity(isDark ? 0.22 : 0.14)
        return PrismPalette(
            accentStart: selectedViolet,
            accentMid: selectedViolet,
            accentEnd: selectedViolet,
            accentInk: Color.white,
            glow: Color.black.opacity(isDark ? 0.32 : 0.10),
            softFill: accentSoft,
            nsAccent: NSColor(calibratedRed: 0.557, green: 0.486, blue: 0.973, alpha: 1.0),
            homeBackground: bg,
            homeSidebar: sidebar,
            homeTopbar: topbar,
            homeSurface: surface,
            homeBorder: border,
            homeInk: ink,
            homeMuted: muted,
            homeAccent: primaryFill,
            homeAccentInk: primaryInk,
            homeSwitchAccent: okGreen,
            homeSoftSelection: selection,
            homeCTAGradientStart: primaryFill,
            homeCTAGradientEnd: primaryFill,
            homeSoftPillTint: pale,
            floatingGlassFill: p.stageBg.opacity(0.96),
            floatingCardFill: p.stagePanel.opacity(0.96),
            floatingBorder: p.stageHairline,
            floatingChipOnFill: selectedViolet.opacity(0.20),
            floatingChipOnBorder: selectedViolet.opacity(0.60),
            alertVermilion: alertRed,
            darkSurfaceHighlight: Color.white,
            capsuleBackground: p.stageBg,
            capsuleInk: Color.white,
            capsuleMuted: Color(red: 0.710, green: 0.706, blue: 0.761),
            capsuleBorder: p.stageHairline,
            recessedBackground: recessed,
            liveVermilion: alertRed,
            liveEmerald: okGreen,
            updateAmber: p.chipButterInk,
            updateAmberSoft: p.chipButter,
            isDark: isDark,
            prismBlue: p.stateInfo,
            prismBlueSoft: p.stateInfo.opacity(isDark ? 0.20 : 0.12),
            homeCapsuleTint: surface,
            homeCapsuleFallback: surface,
            homeCapsuleInk: ink,
            homeCapsuleMuted: muted,
            homeCapsuleBorder: border,
            homeCapsuleActiveFill: p.well,
            homeCapsuleActiveBorder: selectedViolet.opacity(0.35),
            homeCapsuleControlFill: pale,
            homeCapsuleDivider: border
        )
    }

    public static func forPreset(_ preset: VisualThemePreset, isDark: Bool = false) -> PrismPalette {
        _ = preset
        return .cloudSlate(isDark: isDark)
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
            .font(.system(size: size.fontSize, weight: role == .primary ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(foregroundColor(hovered: activeHover))
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: max(size.minHeight, size == .regular ? 32 : 28))
            .background {
                backgroundFill(shape: shape, hovered: activeHover)
            }
            .overlay {
                if role != .primary {
                    shape.strokeBorder(borderColor(hovered: activeHover), lineWidth: 0.75)
                }
            }
            .scaleEffect(activePress ? 0.97 : 1.0)
            .contentShape(shape)
            .opacity(isEnabled ? 1.0 : 0.45)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(reduceMotion || ThemeManager.shouldReduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.68), value: configuration.isPressed)
            .animation(reduceMotion || ThemeManager.shouldReduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }

    private func foregroundColor(hovered: Bool) -> Color {
        switch role {
        case .primary:
            return palette.homeAccentInk
        case .secondary:
            return palette.homeInk
        case .subtle:
            return hovered ? palette.homeInk : palette.homeMuted
        case .destructive:
            return Color.white
        }
    }

    @ViewBuilder
    private func backgroundFill(shape: RoundedRectangle, hovered: Bool) -> some View {
        switch role {
        case .primary:
            shape.fill(hovered ? palette.homeAccent.opacity(0.90) : palette.homeAccent)
        case .secondary:
            shape.fill(hovered ? palette.recessedBackground : palette.homeSurface)
        case .subtle:
            shape.fill(hovered ? palette.recessedBackground.opacity(0.75) : Color.clear)
        case .destructive:
            shape.fill(hovered ? palette.alertVermilion.opacity(0.90) : palette.alertVermilion)
        }
    }

    private func borderColor(hovered: Bool) -> Color {
        switch role {
        case .primary:
            return Color.clear
        case .secondary:
            return hovered ? palette.homeBorder.opacity(1.0) : palette.homeBorder
        case .subtle:
            return hovered ? palette.homeBorder : Color.clear
        case .destructive:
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
