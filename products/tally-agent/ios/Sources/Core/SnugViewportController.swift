import Foundation
import Observation

@MainActor
@Observable
public final class SnugViewportController {
    private static let densityKey = "dingpin.snug.density"
    private static let followRotationKey = "dingpin.snug.follow_rotation"
    private static let orphanedKeys = [
        "dingpin.snug.density_pct",
        "dingpin.snug.excluded_bundles",
        "dingpin.snug.preserve_width",
        "dingpin.snug.defer_restore",
        "dingpin.snug.grace_secs",
        "dingpin.snug.font_steps"
    ]

    public var spec: SnugViewportSpec

    public init() {
        let d = UserDefaults.standard
        for key in Self.orphanedKeys {
            d.removeObject(forKey: key)
        }
        let densityRaw = d.string(forKey: Self.densityKey) ?? "standard"
        let densityPreset = SnugDensityPreset(rawValue: densityRaw) ?? .standard
        let followRotation = d.object(forKey: Self.followRotationKey) as? Bool ?? true
        self.spec = SnugViewportSpec(
            enabled: false,
            densityPreset: densityPreset,
            followRotation: followRotation,
            fontZoomSteps: Self.fontSteps(for: densityPreset)
        )
    }

    private static func fontSteps(for preset: SnugDensityPreset) -> Int {
        switch preset {
        case .large: return 3
        case .standard: return 2
        case .compact: return 0
        }
    }

    public func toggleFollowRotation() {
        spec.followRotation.toggle()
        UserDefaults.standard.set(spec.followRotation, forKey: Self.followRotationKey)
    }

    public func setDensity(_ preset: SnugDensityPreset) -> Int {
        let targetSteps = Self.fontSteps(for: preset)
        let delta = targetSteps - spec.fontZoomSteps
        spec.densityPreset = preset
        spec.fontZoomSteps = targetSteps
        UserDefaults.standard.set(preset.rawValue, forKey: Self.densityKey)
        return delta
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
