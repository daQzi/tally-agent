import Foundation
import Observation

@MainActor
@Observable
public final class SnugViewportController {
    private static let enabledKey = "dingpin.snug.enabled"
    private static let densityKey = "dingpin.snug.density"
    private static let densityPctKey = "dingpin.snug.density_pct"
    private static let followRotationKey = "dingpin.snug.follow_rotation"
    private static let excludedBundlesKey = "dingpin.snug.excluded_bundles"
    private static let preserveWidthKey = "dingpin.snug.preserve_width"
    private static let deferRestoreKey = "dingpin.snug.defer_restore"
    private static let graceSecsKey = "dingpin.snug.grace_secs"
    private static let fontStepsKey = "dingpin.snug.font_steps"

    public var spec: SnugViewportSpec

    public init() {
        let d = UserDefaults.standard
        let enabled = d.object(forKey: Self.enabledKey) as? Bool ?? true
        let densityRaw = d.string(forKey: Self.densityKey) ?? "standard"
        let densityPreset = SnugDensityPreset(rawValue: densityRaw) ?? .standard
        let storedPct = d.object(forKey: Self.densityPctKey) as? Int
        let densityPercent = storedPct.map { max(75, min(150, $0)) }
        let followRotation = d.object(forKey: Self.followRotationKey) as? Bool ?? true
        let excludedList = d.stringArray(forKey: Self.excludedBundlesKey) ?? []
        let preserveWidth = d.bool(forKey: Self.preserveWidthKey)
        let deferRestore = d.bool(forKey: Self.deferRestoreKey)
        let graceSecs = d.object(forKey: Self.graceSecsKey) as? Int ?? 0
        let grace = SnugDisconnectGrace(rawValue: graceSecs) ?? .immediate
        let fontSteps = d.object(forKey: Self.fontStepsKey) as? Int ?? 2
        self.spec = SnugViewportSpec(
            enabled: enabled,
            densityPreset: densityPreset,
            densityPercent: densityPercent,
            followRotation: followRotation,
            excludedBundleIDs: Set(excludedList.map { $0.lowercased() }),
            preserveWidthOnOverflow: preserveWidth,
            deferRestoreUntilDisconnect: deferRestore,
            disconnectGrace: grace,
            fontZoomSteps: fontSteps
        )
    }

    public func isBundleExcluded(_ bundleID: String) -> Bool {
        let low = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !low.isEmpty && spec.excludedBundleIDs.contains(low)
    }

    public func toggleExcludedBundle(_ bundleID: String) {
        let low = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return }
        if spec.excludedBundleIDs.contains(low) {
            spec.excludedBundleIDs.remove(low)
        } else {
            spec.excludedBundleIDs.insert(low)
        }
        UserDefaults.standard.set(Array(spec.excludedBundleIDs).sorted(), forKey: Self.excludedBundlesKey)
    }

    public func toggleFollowRotation() {
        spec.followRotation.toggle()
        UserDefaults.standard.set(spec.followRotation, forKey: Self.followRotationKey)
    }

    public func setDensityPercent(_ percent: Int) {
        let clamped = max(75, min(150, percent))
        spec.densityPercent = clamped
        switch clamped {
        case 85: spec.densityPreset = .compact
        case 100: spec.densityPreset = .standard
        case 125: spec.densityPreset = .large
        default: break
        }
        UserDefaults.standard.set(clamped, forKey: Self.densityPctKey)
    }

    public func stepDensityPercent(_ delta: Int) {
        setDensityPercent(spec.effectiveDensityPercent + delta)
    }

    public func isZoomableApp(_ bundleID: String) -> Bool {
        let low = bundleID.lowercased()
        guard !low.isEmpty else { return false }
        let markers = [
            "terminal", "iterm", "warp", "ghostty", "wezterm", "alacritty",
            "kitty", "vscode", "cursor", "windsurf", "trae", "antigravity",
            "xcode", "jetbrains", "zed", "obsidian",
            "chrome", "safari", "edgemac", "firefox", "brave", "browser",
            "notion", "feishu", "lark", "slack", "discord", "dingtalk", "xinwechat", "figma"
        ]
        return markers.contains { low.contains($0) }
    }

    private var hostID = ""
    private var hostKey: String { hostID.isEmpty ? Self.enabledKey : Self.enabledKey + "." + hostID }

    func selectHost(_ id: String) {
        hostID = id
        let defaults = UserDefaults.standard
        spec.enabled = defaults.object(forKey: hostKey) as? Bool ?? defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    public func toggleEnabled() {
        spec.enabled.toggle()
        UserDefaults.standard.set(spec.enabled, forKey: hostKey)
    }

    public func setDensity(_ preset: SnugDensityPreset) -> Int {
        let targetSteps: Int
        switch preset {
        case .large: targetSteps = 3
        case .standard: targetSteps = 2
        case .compact: targetSteps = 0
        }
        let delta = targetSteps - spec.fontZoomSteps
        spec.densityPreset = preset
        spec.densityPercent = preset.percent
        spec.fontZoomSteps = targetSteps
        UserDefaults.standard.set(preset.rawValue, forKey: Self.densityKey)
        UserDefaults.standard.set(preset.percent, forKey: Self.densityPctKey)
        UserDefaults.standard.set(targetSteps, forKey: Self.fontStepsKey)
        return delta
    }

    public func setDisconnectGrace(_ grace: SnugDisconnectGrace) {
        spec.disconnectGrace = grace
        UserDefaults.standard.set(grace.rawValue, forKey: Self.graceSecsKey)
    }

    public func togglePreserveWidth() {
        spec.preserveWidthOnOverflow.toggle()
        UserDefaults.standard.set(spec.preserveWidthOnOverflow, forKey: Self.preserveWidthKey)
    }

    public func stepFontZoom(_ delta: Int) -> Int? {
        guard delta != 0 else { return nil }
        let clamped = max(-4, min(8, spec.fontZoomSteps + delta))
        spec.fontZoomSteps = clamped
        UserDefaults.standard.set(clamped, forKey: Self.fontStepsKey)
        return delta
    }

    public func disableForRestore() {
        spec.enabled = false
        UserDefaults.standard.set(false, forKey: hostKey)
    }
}

/// Filters transient viewport jitter (keyboard transitions, small layout nudges) from triggering host resize.
public final class MobileViewportSyncGate: @unchecked Sendable {
    private let minDimensionDeltaPt: Float
    private var lastWindowID: UInt32?
    private var lastWidthPt: Float?
    private var lastHeightPt: Float?
    private var lastIsLandscape: Bool?
    private var lastSpecSignature: String?

    public init(minDimensionDeltaPt: Float = 24) {
        self.minDimensionDeltaPt = minDimensionDeltaPt
    }

    public func shouldSync(
        windowID: UInt32,
        widthPt: Float,
        heightPt: Float,
        isFullDesktop: Bool,
        isKeyboardVisible: Bool,
        isZoomed: Bool,
        specSignature: String
    ) -> Bool {
        guard windowID > 0, widthPt >= 180, heightPt >= 180 else { return false }
        guard !isFullDesktop, !isKeyboardVisible, !isZoomed else { return false }
        let isLandscape = widthPt > heightPt
        let windowChanged = lastWindowID != windowID
        let orientationChanged = lastIsLandscape != isLandscape
        let specChanged = lastSpecSignature != specSignature
        if !windowChanged && !orientationChanged && !specChanged,
           let prevW = lastWidthPt, let prevH = lastHeightPt,
           abs(widthPt - prevW) < minDimensionDeltaPt,
           abs(heightPt - prevH) < minDimensionDeltaPt {
            return false
        }
        return true
    }

    public func markSynced(windowID: UInt32, widthPt: Float, heightPt: Float, specSignature: String) {
        lastWindowID = windowID
        lastWidthPt = widthPt
        lastHeightPt = heightPt
        lastIsLandscape = widthPt > heightPt
        lastSpecSignature = specSignature
    }

    public func reset() {
        lastWindowID = nil
        lastWidthPt = nil
        lastHeightPt = nil
        lastIsLandscape = nil
        lastSpecSignature = nil
    }
}
