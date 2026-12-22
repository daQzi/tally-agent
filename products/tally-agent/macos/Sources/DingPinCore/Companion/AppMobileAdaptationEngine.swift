import CoreGraphics
import Foundation

// MARK: - 4-Layer Single-App Auto Mobile Adaptation Engine

public struct AppMobileAdaptationRecommendation: Sendable, Equatable {
    public let recommendedGesturePreset: CompanionGesturePreset
    public let splitPaneRatio: Double?
    public let preferredOrientation: String
    public let shouldAutoStage: Bool
    public let quickPresets: [CompanionQuickPreset]

    public init(
        recommendedGesturePreset: CompanionGesturePreset,
        splitPaneRatio: Double?,
        preferredOrientation: String,
        shouldAutoStage: Bool,
        quickPresets: [CompanionQuickPreset]
    ) {
        self.recommendedGesturePreset = recommendedGesturePreset
        self.splitPaneRatio = splitPaneRatio
        self.preferredOrientation = preferredOrientation
        self.shouldAutoStage = shouldAutoStage
        self.quickPresets = quickPresets
    }
}

public enum AppMobileAdaptationEngine {
    private static let landscapeWorkbenchHints = [
        "figma", "sketch", "jianying", "capcut", "finalcut",
        "davinci", "freeform", "miro", "photoshop", "blender"
    ]

    private static let wechatHints = ["wechat", "xinwechat", "微信"]
    private static let wecomHints = ["wework", "企业微信"]
    private static let feishuHints = ["feishu", "lark", "飞书"]
    private static let otherDualPaneHints = ["tencent.qq", "qq", "dingtalk", "钉钉", "slack", "telegram", "discord"]

    public static func recommend(
        bundleID: String,
        appName: String,
        windowTitle: String = "",
        sourceKind: PinSourceKind = .window,
        profileOverride: AppContextProfile? = nil
    ) -> AppMobileAdaptationRecommendation {
        if sourceKind == .display || sourceKind == .pinnedDesktop {
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .trackpad,
                splitPaneRatio: nil,
                preferredOrientation: "landscape",
                shouldAutoStage: false,
                quickPresets: []
            )
        }

        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchesHint: ([String]) -> Bool = { hints in
            hints.contains { lowerBundle.contains($0) || lowerApp.contains($0) }
        }

        if matchesHint(landscapeWorkbenchHints) {
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .content,
                splitPaneRatio: nil,
                preferredOrientation: "landscape",
                shouldAutoStage: false,
                quickPresets: []
            )
        }

        if matchesHint(wechatHints) || matchesHint(wecomHints) {
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .content,
                splitPaneRatio: 0.34,
                preferredOrientation: "portrait",
                shouldAutoStage: false,
                quickPresets: []
            )
        }

        if matchesHint(feishuHints) {
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .content,
                splitPaneRatio: 0.36,
                preferredOrientation: "portrait",
                shouldAutoStage: false,
                quickPresets: []
            )
        }

        if matchesHint(otherDualPaneHints) {
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .content,
                splitPaneRatio: 0.35,
                preferredOrientation: "portrait",
                shouldAutoStage: false,
                quickPresets: []
            )
        }

        let profile = profileOverride ?? AppContextClassifier.classify(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle
        ).profile

        switch profile {
        case .ide:
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .trackpad,
                splitPaneRatio: nil,
                preferredOrientation: "landscape",
                shouldAutoStage: false,
                quickPresets: []
            )
        case .media:
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .content,
                splitPaneRatio: nil,
                preferredOrientation: "landscape",
                shouldAutoStage: false,
                quickPresets: []
            )
        case .terminal, .browser, .chat, .generic:
            return AppMobileAdaptationRecommendation(
                recommendedGesturePreset: .content,
                splitPaneRatio: nil,
                preferredOrientation: "portrait",
                shouldAutoStage: true,
                quickPresets: []
            )
        }
    }

    public static func recommendedLogicalStageSize(
        orientation: String,
        viewportWidth: Double?,
        viewportHeight: Double?
    ) -> CGSize {
        if orientation.lowercased() == "landscape" {
            let vw = viewportWidth ?? 844
            let vh = viewportHeight ?? 390
            let rawRatio = vw >= vh ? (vw / max(1, vh)) : (vh / max(1, vw))
            let ratio = min(max(rawRatio, 1.35), 2.15)
            let w: Double = 1180
            let h = min(max((w / ratio).rounded(), 540), 900)
            return CGSize(width: w, height: h)
        }

        let vw = viewportWidth ?? 390
        let vh = viewportHeight ?? 844
        let aspect = min(max(vh / max(1, vw), 1.45), 2.25)
        let w = min(max(vw.rounded(), 390), 460)
        let h = min(max((w * aspect).rounded(), 680), 980)
        return CGSize(width: w, height: h)
    }
}

public enum RemoteRunningAppFilter {
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.windowmanager",
        "com.apple.wallpaper",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.spotlight",
        "com.apple.loginwindow",
        "com.apple.screencaptureui",
        "com.apple.textinputmenuagent",
        "com.apple.windowserver"
    ]

    private static let excludedBundlePrefixes: [String] = [
        "com.apple.wallpaper.",
        "com.apple.dock."
    ]

    private static let excludedNameKeywords: [String] = [
        "墙纸",
        "wallpaper",
        "程序坞",
        "dock",
        "windowmanager",
        "window manager",
        "dingpin",
        "tally"
    ]

    /// WeChat registers its windowless helper as a regular app with the same display name.
    public static func isAppHelper(_ bundleID: String) -> Bool {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id == "com.tencent.xinwechat.wechathelper" || id.hasPrefix("com.tencent.xinwechat.wechathelper.")
    }

    public static func isExcludedSystemApp(
        bundleID: String,
        appName: String,
        windowTitle: String = ""
    ) -> Bool {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if isAppHelper(lowerBundle) || excludedBundleIDs.contains(lowerBundle) {
            return true
        }
        if excludedBundlePrefixes.contains(where: { lowerBundle.hasPrefix($0) }) {
            return true
        }
        if lowerBundle == "com.apple.finder" && lowerTitle == "desktop" {
            return true
        }
        if excludedNameKeywords.contains(where: { lowerName == $0 || lowerName.contains($0) }) {
            return true
        }
        return false
    }
}

// MARK: - Mac Pure-Black Privacy Curtain Policy

public enum MacPrivacyDisableReason: Sendable, Equatable {
    case explicitToggleOff
    case disconnectTimeout
    case companionStopped
    case emergencyEscape
    case appShutdown
}

public enum MacPrivacyCurtainPolicy {
    public static let dingPinVirtualDisplayVendorID: UInt32 = 0x4450
    public static let openUUVirtualDisplayVendorID: UInt32 = 0xC4A3
    public static let syntheticEventTag: Int64 = 0x464C4E53

    public static func shouldCoverDisplay(
        displayID: UInt32,
        vendorID: UInt32,
        excludedVirtualDisplayID: UInt32?
    ) -> Bool {
        guard displayID != 0 else { return false }
        if let excludedVirtualDisplayID, displayID == excludedVirtualDisplayID {
            return false
        }
        if vendorID == dingPinVirtualDisplayVendorID || vendorID == openUUVirtualDisplayVendorID {
            return false
        }
        return true
    }

    public static func isEmergencyEscapeChord(
        keyCode: Int64,
        hasControl: Bool,
        hasOption: Bool,
        hasCommand: Bool
    ) -> Bool {
        _ = hasCommand
        return keyCode == 53 && hasControl && hasOption
    }

    public static func isSyntheticEvent(userData: Int64) -> Bool {
        userData == syntheticEventTag
    }

    public static func shouldLockMacOnCurtainDisable(
        wasActive: Bool,
        lockOnDisconnect: Bool,
        reason: MacPrivacyDisableReason
    ) -> Bool {
        wasActive && lockOnDisconnect && reason == .disconnectTimeout
    }
}

public struct PrivacyCurtainTripleEscTracker: Sendable, Equatable {
    private var timestamps: [TimeInterval] = []
    public let windowSeconds: TimeInterval
    public let requiredPresses: Int

    public init(windowSeconds: TimeInterval = 2.0, requiredPresses: Int = 3) {
        self.windowSeconds = max(0.3, windowSeconds)
        self.requiredPresses = max(2, requiredPresses)
    }

    public mutating func recordEscapePress(at timestamp: TimeInterval) -> (triggered: Bool, countInWindow: Int) {
        timestamps = timestamps.filter { (timestamp - $0) <= windowSeconds && timestamp >= $0 }
        timestamps.append(timestamp)
        let count = timestamps.count
        if count >= requiredPresses {
            timestamps.removeAll()
            return (true, requiredPresses)
        }
        return (false, count)
    }

    public mutating func reset() {
        timestamps.removeAll()
    }
}

// MARK: - Floating Popover Detection Heuristic (Clean-Room MIT reference: OpenUU)

public enum FloatingPopoverHeuristic {
    public static func isBlockingPopoverWindow(
        layer: Int,
        alpha: Double,
        width: Double,
        height: Double
    ) -> Bool {
        guard layer > 0 && layer <= 1000, alpha > 0.01 else {
            return false
        }
        if layer >= 100 {
            return width >= 42 && height >= 22 && (width >= 50 || height >= 36)
        }
        // Exclude tiny idle placeholder overlays kept permanently on-screen at low floating layers (e.g. WeChat ~50x24pt at layer 3).
        return width >= 84 && height >= 48
    }
}
