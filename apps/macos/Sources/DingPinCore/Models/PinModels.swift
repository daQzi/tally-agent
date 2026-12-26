import CoreGraphics
import Foundation

public enum PinSourceKind: String, Codable, Sendable, CaseIterable {
    case window
    case windowRegion
    case spaceRegion
    case display
    case pinnedDesktop
}

public enum WindowPickerMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case systemPicker
    case quickSearch
    case visualGrid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemPicker:
            return "系统可视化选择器"
        case .quickSearch:
            return "Tally 键盘拼音快搜"
        case .visualGrid:
            return "应用预览网格（推荐）"
        }
    }
}

public enum NewPinTarget: String, Codable, Sendable, CaseIterable, Identifiable {
    case floating
    case clothesline

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .floating: return "桌面预览"
        case .clothesline: return "侧边栏"
        }
    }
}

public extension Array where Element == WindowIdentity {
    var applicationRepresentatives: [WindowIdentity] {
        var seen = Set<String>()
        return filter { seen.insert($0.applicationKey).inserted }
    }
}

public struct WindowIdentity: Identifiable, Hashable, Codable, Sendable {
    public var applicationKey: String { bundleID.isEmpty ? "pid:\(processID)" : bundleID.lowercased() }
    public var id: UInt32 { windowID }
    public let windowID: UInt32
    public let processID: Int32
    public let bundleID: String
    public let appName: String
    public let title: String
    /// Window bounds in CoreGraphics top-left global coordinates.
    public let frame: CGRect
    public let isOnScreen: Bool

    public init(
        windowID: UInt32,
        processID: Int32,
        bundleID: String,
        appName: String,
        title: String,
        frame: CGRect,
        isOnScreen: Bool
    ) {
        self.windowID = windowID
        self.processID = processID
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
    }

    public var aliasLookupKey: String {
        Self.aliasKey(bundleID: bundleID, title: title)
    }

    public static func aliasKey(bundleID: String, title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? bundleID : "\(bundleID)::\(trimmed)"
    }
}

public struct PinSourceSpec: Codable, Sendable, Equatable {
    public var kind: PinSourceKind
    public var windowID: UInt32?
    public var displayID: UInt32?
    public var bundleID: String
    public var appName: String
    public var windowTitle: String
    public var normalizedCrop: NormalizedRect
    /// Reference points size at pin creation time (for restoring aspect ratio).
    public var sourceSizePoints: CGSize
    /// Window IDs captured in the target Space when `kind == .pinnedDesktop`.
    public var pinnedWindowIDs: [UInt32]

    public init(
        kind: PinSourceKind,
        windowID: UInt32? = nil,
        displayID: UInt32? = nil,
        bundleID: String,
        appName: String,
        windowTitle: String,
        normalizedCrop: NormalizedRect = .full,
        sourceSizePoints: CGSize = CGSize(width: 640, height: 400),
        pinnedWindowIDs: [UInt32] = []
    ) {
        self.kind = kind
        self.windowID = windowID
        self.displayID = displayID
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.normalizedCrop = normalizedCrop.clamped()
        self.sourceSizePoints = sourceSizePoints
        self.pinnedWindowIDs = pinnedWindowIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(PinSourceKind.self, forKey: .kind)
        windowID = try c.decodeIfPresent(UInt32.self, forKey: .windowID)
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        appName = try c.decode(String.self, forKey: .appName)
        windowTitle = try c.decode(String.self, forKey: .windowTitle)
        normalizedCrop = (try c.decodeIfPresent(NormalizedRect.self, forKey: .normalizedCrop) ?? .full).clamped()
        sourceSizePoints = try c.decodeIfPresent(CGSize.self, forKey: .sourceSizePoints) ?? CGSize(width: 640, height: 400)
        pinnedWindowIDs = try c.decodeIfPresent([UInt32].self, forKey: .pinnedWindowIDs) ?? []
    }

    public var effectiveAspectRatio: CGFloat {
        let croppedPoints = normalizedCrop.toPointsRect(inSize: sourceSizePoints)
        guard croppedPoints.height > 1 else { return 16.0 / 9.0 }
        return max(0.2, min(6.0, croppedPoints.width / croppedPoints.height))
    }
}

public struct PrivacyMaskStrip: Codable, Sendable, Equatable {
    public var normalizedRect: NormalizedRect
    public var isEnabled: Bool

    public init(
        normalizedRect: NormalizedRect = NormalizedRect(x: 0.08, y: 0.68, width: 0.84, height: 0.20),
        isEnabled: Bool = false
    ) {
        self.normalizedRect = normalizedRect.clamped()
        self.isEnabled = isEnabled
    }
}

public enum PinFrameRateMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case smartDynamic
    case fps1
    case fps15
    case fps30
    case fps60

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartDynamic: return "智能动态"
        case .fps1: return "1 fps 极省电"
        case .fps15: return "15 fps"
        case .fps30: return "30 fps"
        case .fps60: return "60 fps 丝滑"
        }
    }

    public var shortLabel: String {
        switch self {
        case .smartDynamic: return "智能动态"
        case .fps1: return "1 fps"
        case .fps15: return "15 fps"
        case .fps30: return "30 fps"
        case .fps60: return "60 fps"
        }
    }

    public var targetFPS: Int? {
        switch self {
        case .smartDynamic: return nil
        case .fps1: return 1
        case .fps15: return 15
        case .fps30: return 30
        case .fps60: return 60
        }
    }
}

public enum PinSpawnCorner: String, Codable, Sendable, CaseIterable, Identifiable {
    case topRight
    case topLeft
    case bottomRight
    case bottomLeft
    case center
    case nearCursor

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .topRight: return "右上角"
        case .topLeft: return "左上角"
        case .bottomRight: return "右下角"
        case .bottomLeft: return "左下角"
        case .center: return "屏幕中央"
        case .nearCursor: return "跟随光标"
        }
    }
}

public struct PinRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var source: PinSourceSpec
    public var panelFrame: CGRect
    public var opacity: Double
    public var keepRendering: Bool
    public var cursorDodge: Bool
    public var privacyMask: PrivacyMaskStrip
    public var displayMode: PinDisplayMode
    public var backgroundAppWindow = false
    public var watchConfig: WatchRuleConfig
    public var updatedAt: Date
    public var isAlwaysOnTop: Bool
    public var showInAllSpaces: Bool
    public var frameRateMode: PinFrameRateMode
    public var scalePercent: Double
    public var clotheslinePositionT: Double?

    public init(
        id: UUID = UUID(),
        source: PinSourceSpec,
        panelFrame: CGRect,
        opacity: Double = 1.0,
        keepRendering: Bool = true,
        cursorDodge: Bool = false,
        privacyMask: PrivacyMaskStrip = PrivacyMaskStrip(),
        displayMode: PinDisplayMode = .canvas,
        watchConfig: WatchRuleConfig = WatchRuleConfig(),
        updatedAt: Date = Date(),
        isAlwaysOnTop: Bool = true,
        showInAllSpaces: Bool = true,
        frameRateMode: PinFrameRateMode = .smartDynamic,
        scalePercent: Double = 45.0,
        clotheslinePositionT: Double? = nil
    ) {
        self.id = id
        self.source = source
        self.panelFrame = panelFrame
        self.opacity = opacity
        self.keepRendering = keepRendering
        self.cursorDodge = cursorDodge
        self.privacyMask = privacyMask
        self.displayMode = displayMode
        self.watchConfig = watchConfig
        self.updatedAt = updatedAt
        self.isAlwaysOnTop = isAlwaysOnTop
        self.showInAllSpaces = showInAllSpaces
        self.frameRateMode = frameRateMode
        self.scalePercent = min(max(scalePercent, 20.0), 100.0)
        self.clotheslinePositionT = clotheslinePositionT.map { min(max($0, 0.06), 0.94) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        source = try c.decode(PinSourceSpec.self, forKey: .source)
        panelFrame = try c.decode(CGRect.self, forKey: .panelFrame)
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        keepRendering = try c.decodeIfPresent(Bool.self, forKey: .keepRendering) ?? true
        cursorDodge = try c.decodeIfPresent(Bool.self, forKey: .cursorDodge) ?? false
        privacyMask = try c.decodeIfPresent(PrivacyMaskStrip.self, forKey: .privacyMask) ?? PrivacyMaskStrip()
        displayMode = try c.decodeIfPresent(PinDisplayMode.self, forKey: .displayMode) ?? .canvas
        backgroundAppWindow = try c.decodeIfPresent(Bool.self, forKey: .backgroundAppWindow) ?? false
        watchConfig = try c.decodeIfPresent(WatchRuleConfig.self, forKey: .watchConfig) ?? WatchRuleConfig()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        isAlwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .isAlwaysOnTop) ?? true
        showInAllSpaces = try c.decodeIfPresent(Bool.self, forKey: .showInAllSpaces) ?? true
        frameRateMode = try c.decodeIfPresent(PinFrameRateMode.self, forKey: .frameRateMode) ?? .smartDynamic
        let rawScale = try c.decodeIfPresent(Double.self, forKey: .scalePercent) ?? 45.0
        scalePercent = min(max(rawScale, 20.0), 100.0)
        clotheslinePositionT = try c.decodeIfPresent(Double.self, forKey: .clotheslinePositionT)
            .map { min(max($0, 0.06), 0.94) }
    }
}

public enum StudioMinimalCapsuleStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case compactIsland
    case slimBar

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .compactIsland: return "紧凑微岛"
        case .slimBar: return "简洁单行"
        }
    }
}

public enum StudioCapsuleIdleEffect: String, Codable, Sendable, CaseIterable, Identifiable {
    case glint
    case blink
    case breathe
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .glint: return "边缘掠光"
        case .blink: return "轻轻眨眼"
        case .breathe: return "微光呼吸"
        case .none: return "关闭动效"
        }
    }
}

public enum StudioCapsulePersona: String, Codable, Sendable, CaseIterable, Identifiable {
    case sentryEyes
    case minimal
    case miniCamera
    case edgeCat
    case mochi
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sentryEyes: return "哨兵小眼"
        case .minimal: return "极简哨灯"
        case .miniCamera: return "迷你相机"
        case .edgeCat: return "贴边小猫"
        case .mochi: return "软萌团子"
        case .custom: return "自定义"
        }
    }

    public var summary: String {
        switch self {
        case .sentryEyes: return "眨眼 · 眼神微跟随 · 侧边探头"
        case .minimal: return "单点状态灯 · 零多余装饰"
        case .miniCamera: return "呼应 Tally 旁轴相机符号"
        case .edgeCat: return "露耳趴边 · 灵动守候"
        case .mochi: return "圆润软团 · 颜文字表情"
        case .custom: return "自选 Emoji、短字或图片 GIF"
        }
    }
}

public enum StudioCapsuleMaterial: String, Codable, Sendable, CaseIterable, Identifiable {
    case brushedStrip
    case frostedGlass
    case adaptivePlate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brushedStrip: return "哑光黑条"
        case .frostedGlass: return "液态毛玻璃"
        case .adaptivePlate: return "自适应面板"
        }
    }
}

public enum StudioCapsuleMotionLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case lively
    case subtle
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lively: return "灵动"
        case .subtle: return "轻柔"
        case .off: return "静止"
        }
    }
}

public struct StudioCapsuleCustomAvatar: Codable, Sendable, Equatable {
    public var emoji: String
    public var imageFilename: String?
    public var caption: String

    public init(
        emoji: String = "🐱",
        imageFilename: String? = nil,
        caption: String = ""
    ) {
        self.emoji = emoji
        self.imageFilename = imageFilename
        self.caption = caption
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? "🐱"
        imageFilename = try c.decodeIfPresent(String.self, forKey: .imageFilename)
        caption = try c.decodeIfPresent(String.self, forKey: .caption) ?? ""
    }
}

public struct PersistedAppState: Codable, Sendable, Equatable {
    public var customAliases: [String: String]
    public var hotkeyBindings: [String: HotkeyBinding]
    public var webhookConfig: WebhookConfig
    public var dockPresenceMode: DockPresenceMode
    public static let defaultPublicUpdateFeedURL = "https://github.com/daQzi/tally-agent/releases/latest/download/appcast.xml"

    public var firstLaunchDate: Date
    public var updateFeedURL: String
    public var updateChannel: String
    public var lastSilentUpdateCheckAt: Date?
    public var ignoredUpdateVersion: String?
    public var visualTheme: VisualThemePreset
    public var openHomeOnLaunch: Bool
    public var appearanceMode: AppAppearanceMode
    public var appLanguage: AppLanguage
    public var playLaunchIntroAnimation: Bool
    public var launchIntroStyle: LaunchIntroStyle
    public var watchSystemNotificationEnabled: Bool
    public var watchNotificationHideDetails: Bool
    public var watchAlertsPaused: Bool
    public var manualKeepAwakeEnabled: Bool
    public var autoStartRemoteHost: Bool
    public var stealthInScreenShare: Bool
    public var studioAutoShowCapsuleOnLaunch: Bool
    public var studioClickOutsideCollapse: Bool
    public var studioEscCollapseEnabled: Bool
    public var studioHoverPeekEnabled: Bool
    public var studioHoverPeekDelayMs: Int
    public var studioWakeOnAlertWhenHidden: Bool
    public var studioCapsuleDockAnchor: CapsuleDockAnchor
    public var studioCapsuleSizePreset: StudioCapsuleSizePreset
    public var studioCapsuleAutoTuck: Bool
    public var studioCapsuleAllowFreeFloat: Bool
    public var studioCapsuleVisible: Bool
    public var studioCapsuleAlertPeekSeconds: Int
    public var studioCapsuleAlertPeekEnabled: Bool
    public var autoDismissAlertsOnFocus: Bool
    public var alertsMutedUntil: Date?
    public var allowRemoteFiles: Bool
    public var allowRemoteTerminal: Bool
    public var allowUnlimitedDirectQuality: Bool
    public var hasCompletedInitialAgentSetup: Bool
    public var agentHookConfig: AgentHookConfig

    public init(
        customAliases: [String: String] = [:],
        hotkeyBindings: [String: HotkeyBinding] = HotkeySpec.defaultSerializedBindings(),
        webhookConfig: WebhookConfig = WebhookConfig(),
        dockPresenceMode: DockPresenceMode = .dockWhenWindowOpen,
        firstLaunchDate: Date = Date(),
        updateFeedURL: String = PersistedAppState.defaultPublicUpdateFeedURL,
        updateChannel: String = "stable",
        lastSilentUpdateCheckAt: Date? = nil,
        ignoredUpdateVersion: String? = nil,
        visualTheme: VisualThemePreset = .cloudAzure,
        openHomeOnLaunch: Bool = false,
        appearanceMode: AppAppearanceMode = .system,
        appLanguage: AppLanguage = .system,
        playLaunchIntroAnimation: Bool = false,
        launchIntroStyle: LaunchIntroStyle = .optical,
        watchSystemNotificationEnabled: Bool = true,
        watchNotificationHideDetails: Bool = false,
        watchAlertsPaused: Bool = false,
        manualKeepAwakeEnabled: Bool = false,
        autoStartRemoteHost: Bool = false,
        stealthInScreenShare: Bool = false,
        studioAutoShowCapsuleOnLaunch: Bool = true,
        studioClickOutsideCollapse: Bool = true,
        studioEscCollapseEnabled: Bool = true,
        studioHoverPeekEnabled: Bool = true,
        studioHoverPeekDelayMs: Int = 450,
        studioWakeOnAlertWhenHidden: Bool = false,
        studioCapsuleDockAnchor: CapsuleDockAnchor = .defaultTopCenter,
        studioCapsuleSizePreset: StudioCapsuleSizePreset = .mini,
        studioCapsuleAutoTuck: Bool = false,
        studioCapsuleAllowFreeFloat: Bool = true,
        studioCapsuleAlertPeekSeconds: Int = 3,
        studioCapsuleAlertPeekEnabled: Bool = true,
        autoDismissAlertsOnFocus: Bool = true,
        alertsMutedUntil: Date? = nil,
        allowRemoteFiles: Bool = true,
        allowRemoteTerminal: Bool = true,
        allowUnlimitedDirectQuality: Bool = false,
        studioCapsuleVisible: Bool = true,
        hasCompletedInitialAgentSetup: Bool = false,
        agentHookConfig: AgentHookConfig = AgentHookConfig()
    ) {
        self.customAliases = customAliases
        self.hotkeyBindings = hotkeyBindings
        self.webhookConfig = webhookConfig
        self.dockPresenceMode = dockPresenceMode
        // Normalize to whole seconds so ISO-8601 JSON persistence round-trips without sub-second drift.
        self.firstLaunchDate = Date(timeIntervalSince1970: floor(firstLaunchDate.timeIntervalSince1970))
        self.updateFeedURL = updateFeedURL
        self.updateChannel = (updateChannel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "beta") ? "beta" : "stable"
        self.lastSilentUpdateCheckAt = lastSilentUpdateCheckAt.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) }
        let cleanedIgnored = ignoredUpdateVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ignoredUpdateVersion = (cleanedIgnored?.isEmpty == false) ? cleanedIgnored : nil
        self.visualTheme = visualTheme
        self.openHomeOnLaunch = openHomeOnLaunch
        self.appearanceMode = appearanceMode
        self.appLanguage = appLanguage
        self.playLaunchIntroAnimation = playLaunchIntroAnimation
        self.launchIntroStyle = launchIntroStyle
        self.watchSystemNotificationEnabled = watchSystemNotificationEnabled
        self.watchNotificationHideDetails = watchNotificationHideDetails
        self.watchAlertsPaused = watchAlertsPaused
        self.manualKeepAwakeEnabled = manualKeepAwakeEnabled
        self.autoStartRemoteHost = autoStartRemoteHost
        self.stealthInScreenShare = stealthInScreenShare
        self.studioAutoShowCapsuleOnLaunch = studioAutoShowCapsuleOnLaunch
        self.studioClickOutsideCollapse = studioClickOutsideCollapse
        self.studioEscCollapseEnabled = studioEscCollapseEnabled
        self.studioHoverPeekEnabled = studioHoverPeekEnabled
        self.studioHoverPeekDelayMs = max(0, min(1500, studioHoverPeekDelayMs))
        self.studioWakeOnAlertWhenHidden = studioWakeOnAlertWhenHidden
        self.studioCapsuleDockAnchor = studioCapsuleDockAnchor
        self.studioCapsuleSizePreset = studioCapsuleSizePreset
        self.studioCapsuleAutoTuck = studioCapsuleAutoTuck
        self.studioCapsuleAllowFreeFloat = studioCapsuleAllowFreeFloat
        self.studioCapsuleVisible = studioCapsuleVisible
        self.studioCapsuleAlertPeekSeconds = max(0, min(15, studioCapsuleAlertPeekSeconds))
        self.studioCapsuleAlertPeekEnabled = studioCapsuleAlertPeekEnabled
        self.autoDismissAlertsOnFocus = autoDismissAlertsOnFocus
        self.alertsMutedUntil = alertsMutedUntil
        self.allowRemoteFiles = allowRemoteFiles
        self.allowRemoteTerminal = allowRemoteTerminal
        self.allowUnlimitedDirectQuality = allowUnlimitedDirectQuality
        self.hasCompletedInitialAgentSetup = hasCompletedInitialAgentSetup
        self.agentHookConfig = agentHookConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        customAliases = try c.decodeIfPresent([String: String].self, forKey: .customAliases) ?? [:]
        hotkeyBindings = try c.decodeIfPresent([String: HotkeyBinding].self, forKey: .hotkeyBindings) ?? HotkeySpec.defaultSerializedBindings()
        webhookConfig = try c.decodeIfPresent(WebhookConfig.self, forKey: .webhookConfig) ?? WebhookConfig()
        dockPresenceMode = try c.decodeIfPresent(DockPresenceMode.self, forKey: .dockPresenceMode) ?? .alwaysInDock
        let rawFirstLaunch = try c.decodeIfPresent(Date.self, forKey: .firstLaunchDate) ?? Date()
        firstLaunchDate = Date(timeIntervalSince1970: floor(rawFirstLaunch.timeIntervalSince1970))
        let rawFeedURL = try c.decodeIfPresent(String.self, forKey: .updateFeedURL)
            ?? PersistedAppState.defaultPublicUpdateFeedURL
        updateFeedURL = rawFeedURL.isEmpty
            ? PersistedAppState.defaultPublicUpdateFeedURL
            : rawFeedURL
        let rawChannel = (try c.decodeIfPresent(String.self, forKey: .updateChannel) ?? "stable")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        updateChannel = (rawChannel == "beta") ? "beta" : "stable"
        if let rawLastCheck = try c.decodeIfPresent(Date.self, forKey: .lastSilentUpdateCheckAt) {
            lastSilentUpdateCheckAt = Date(timeIntervalSince1970: floor(rawLastCheck.timeIntervalSince1970))
        } else {
            lastSilentUpdateCheckAt = nil
        }
        let rawIgnored = try c.decodeIfPresent(String.self, forKey: .ignoredUpdateVersion)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        ignoredUpdateVersion = (rawIgnored?.isEmpty == false) ? rawIgnored : nil
        visualTheme = try c.decodeIfPresent(VisualThemePreset.self, forKey: .visualTheme) ?? .cloudAzure
        openHomeOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .openHomeOnLaunch) ?? true
        appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system
        appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        playLaunchIntroAnimation = try c.decodeIfPresent(Bool.self, forKey: .playLaunchIntroAnimation) ?? true
        launchIntroStyle = try c.decodeIfPresent(LaunchIntroStyle.self, forKey: .launchIntroStyle) ?? .optical
        watchSystemNotificationEnabled = try c.decodeIfPresent(Bool.self, forKey: .watchSystemNotificationEnabled) ?? true
        watchNotificationHideDetails = try c.decodeIfPresent(Bool.self, forKey: .watchNotificationHideDetails) ?? false
        watchAlertsPaused = try c.decodeIfPresent(Bool.self, forKey: .watchAlertsPaused) ?? false
        manualKeepAwakeEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualKeepAwakeEnabled) ?? false
        autoStartRemoteHost = try c.decodeIfPresent(Bool.self, forKey: .autoStartRemoteHost) ?? false
        stealthInScreenShare = try c.decodeIfPresent(Bool.self, forKey: .stealthInScreenShare) ?? false
        studioAutoShowCapsuleOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .studioAutoShowCapsuleOnLaunch) ?? true
        studioClickOutsideCollapse = try c.decodeIfPresent(Bool.self, forKey: .studioClickOutsideCollapse) ?? true
        studioEscCollapseEnabled = try c.decodeIfPresent(Bool.self, forKey: .studioEscCollapseEnabled) ?? true
        studioHoverPeekEnabled = try c.decodeIfPresent(Bool.self, forKey: .studioHoverPeekEnabled) ?? true
        let rawHoverDelay = try c.decodeIfPresent(Int.self, forKey: .studioHoverPeekDelayMs) ?? 450
        studioHoverPeekDelayMs = max(0, min(1500, rawHoverDelay))
        studioWakeOnAlertWhenHidden = try c.decodeIfPresent(Bool.self, forKey: .studioWakeOnAlertWhenHidden) ?? false
        studioCapsuleDockAnchor = try c.decodeIfPresent(CapsuleDockAnchor.self, forKey: .studioCapsuleDockAnchor) ?? .defaultTopCenter
        studioCapsuleSizePreset = try c.decodeIfPresent(StudioCapsuleSizePreset.self, forKey: .studioCapsuleSizePreset) ?? .mini
        studioCapsuleAutoTuck = try c.decodeIfPresent(Bool.self, forKey: .studioCapsuleAutoTuck) ?? false
        studioCapsuleAllowFreeFloat = try c.decodeIfPresent(Bool.self, forKey: .studioCapsuleAllowFreeFloat) ?? true
        let rawAlertPeekSeconds = try c.decodeIfPresent(Int.self, forKey: .studioCapsuleAlertPeekSeconds) ?? 3
        studioCapsuleAlertPeekSeconds = max(0, min(15, rawAlertPeekSeconds))
        studioCapsuleAlertPeekEnabled = try c.decodeIfPresent(Bool.self, forKey: .studioCapsuleAlertPeekEnabled) ?? true
        autoDismissAlertsOnFocus = try c.decodeIfPresent(Bool.self, forKey: .autoDismissAlertsOnFocus) ?? true
        alertsMutedUntil = try c.decodeIfPresent(Date.self, forKey: .alertsMutedUntil)
        allowRemoteFiles = try c.decodeIfPresent(Bool.self, forKey: .allowRemoteFiles) ?? true
        allowRemoteTerminal = try c.decodeIfPresent(Bool.self, forKey: .allowRemoteTerminal) ?? true
        allowUnlimitedDirectQuality = try c.decodeIfPresent(Bool.self, forKey: .allowUnlimitedDirectQuality) ?? false
        studioCapsuleVisible = try c.decodeIfPresent(Bool.self, forKey: .studioCapsuleVisible) ?? true
        // Legacy state files predate the first-run card; keep returning users in silent-start mode.
        hasCompletedInitialAgentSetup = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedInitialAgentSetup) ?? true
        agentHookConfig = try c.decodeIfPresent(AgentHookConfig.self, forKey: .agentHookConfig) ?? AgentHookConfig()
    }
}

public struct AppCompatibilityAdvisory: Identifiable, Sendable {
    public let id: String
    public let symbolName: String
    public let localizedKey: String
    public let fallbackText: String

    public static let m1Advisories: [AppCompatibilityAdvisory] = [
        AppCompatibilityAdvisory(
            id: "terminals",
            symbolName: "terminal",
            localizedKey: "settings.compat.terminals",
            fallbackText: "Terminals & IDEs — Full native hardware capture at up to 60fps with instant wake reconnect."
        ),
        AppCompatibilityAdvisory(
            id: "browsers",
            symbolName: "globe",
            localizedKey: "settings.compat.browsers",
            fallbackText: "Browsers — Crisp Display P3 capture. DRM-protected video streams are masked by macOS."
        ),
        AppCompatibilityAdvisory(
            id: "electron",
            symbolName: "rectangle.stack",
            localizedKey: "settings.compat.electron",
            fallbackText: "Electron & Chromium Apps — Enable Keep Rendering if background throttling stalls updates."
        ),
        AppCompatibilityAdvisory(
            id: "minimized",
            symbolName: "macwindow.badge.plus",
            localizedKey: "settings.compat.minimized",
            fallbackText: "Minimized Windows — macOS suspends GPU backing for minimized windows; Tally prompts cleanly to reveal once."
        )
    ]
}
