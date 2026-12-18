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

public enum AppAppearanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("theme.system", default: "跟随系统")
        case .light: return L10n.tr("theme.light", default: "浅色")
        case .dark: return L10n.tr("theme.dark", default: "深色")
        }
    }
}

public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en
    case zhHant = "zh-Hant"
    case ja
    case ko
    case de
    case es
    case fr
    case ptBR = "pt-BR"
    case ru

    public var id: String { rawValue }

    public var lprojCode: String? {
        switch self {
        case .system: return nil
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        case .zhHant: return "zh-Hant"
        case .ja: return "ja"
        case .ko: return "ko"
        case .de: return "de"
        case .es: return "es"
        case .fr: return "fr"
        case .ptBR: return "pt-BR"
        case .ru: return "ru"
        }
    }

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("lang.system", default: "跟随系统")
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .fr: return "Français"
        case .ptBR: return "Português (Brasil)"
        case .ru: return "Русский"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "system"
        self = AppLanguage(rawValue: raw) ?? .system
    }
}

public enum LaunchIntroStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case optical
    case matrix

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .optical: return "点亮 Tally"
        case .matrix: return "点亮 Tally · 点阵背景"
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

public enum DockPresenceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case alwaysInDock
    case dockWhenWindowOpen
    case menuBarOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .alwaysInDock:
            return L10n.tr("dock.mode.always", default: "常驻程序坞（Dock）+ 菜单栏托管")
        case .dockWhenWindowOpen:
            return L10n.tr("dock.mode.window_open", default: "打开窗口时显示程序坞，关闭后仅菜单栏托管")
        case .menuBarOnly:
            return L10n.tr("dock.mode.menubar_only", default: "仅顶部菜单栏常驻（隐藏程序坞图标）")
        }
    }

    public var summary: String {
        switch self {
        case .alwaysInDock:
            return "程序坞和顶部菜单栏同时常驻；关闭所有窗口后不退出，持续在顶部菜单栏托管运行。"
        case .dockWhenWindowOpen:
            return "打开设置或主控台窗口时显示在程序坞（支持 ⌘Tab），关闭全部窗口后自动退回顶部菜单栏托管。"
        case .menuBarOnly:
            return "纯顶部菜单栏托管模式，不在程序坞占位。"
        }
    }
}

public enum VisualThemePreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case cloudAzure
    case graphiteIvory
    case warmPaper
    case emeraldSlate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cloudAzure:
            return L10n.tr("theme.preset.cloud_azure", default: "Brushed Reel")
        case .graphiteIvory:
            return L10n.tr("theme.preset.graphite_ivory", default: "曜石钛金")
        case .warmPaper:
            return L10n.tr("theme.preset.warm_paper", default: "暖陶纸感")
        case .emeraldSlate:
            return L10n.tr("theme.preset.emerald_slate", default: "松石暗翠")
        }
    }

    public var subtitle: String {
        switch self {
        case .cloudAzure:
            return L10n.tr("theme.preset.cloud_azure.sub", default: "拉丝铝面板、黑色读数区和一盏红色哨灯")
        case .graphiteIvory:
            return L10n.tr("theme.preset.graphite_ivory.sub", default: "陶瓷白主页与曜石黑磨砂，克制精密")
        case .warmPaper:
            return L10n.tr("theme.preset.warm_paper.sub", default: "温润米纸与陶土赤褐，久看不累")
        case .emeraldSlate:
            return L10n.tr("theme.preset.emerald_slate.sub", default: "矿物冷灰与深松翠绿，专注秩序")
        }
    }

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        switch raw {
        case "cloudAzure", "cupertinoMist":
            self = .cloudAzure
        case "graphiteIvory", "appleGraphite", "nebulaPrism":
            self = .graphiteIvory
        case "warmPaper", "sunsetAmber", "sakuraMist":
            self = .warmPaper
        case "emeraldSlate", "auroraMint":
            self = .emeraldSlate
        default:
            self = .cloudAzure
        }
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
    public var defaultKeepRendering: Bool
    public var defaultCursorDodge: Bool
    public var useDisplayP3: Bool
    public var dynamicFPSEnabled: Bool
    public var showsCursorInCapture: Bool
    public var hasCompletedTour: Bool
    public var savedPins: [PinRecord]
    public var edgeDockSide: EdgeDockSide
    public var edgeDockVerticalRatio: Double
    public var autoPopEdgeDockOnAlert: Bool
    public var notchHUDEnabled: Bool
    public var ttsEnabled: Bool
    public var ttsVolume: Float
    public var webhookConfig: WebhookConfig
    public var listenConfig: ListenSettingsConfig
    public var replayBufferEnabled: Bool
    public var scenePresets: [ScenePreset]
    public var coOccurrenceState: SceneCoOccurrenceState
    public var silentPassthroughMode: SilentPassthroughMode
    public var dockPresenceMode: DockPresenceMode
    public static let defaultPublicUpdateFeedURL = "https://github.com/daQzi/tally/releases/latest/download/appcast.xml"

    public var firstLaunchDate: Date
    public var updateFeedURL: String
    public var updateChannel: String
    public var lastSilentUpdateCheckAt: Date?
    public var ignoredUpdateVersion: String?
    public var visualTheme: VisualThemePreset
    public var perAppProfiles: [String: PerAppProfileConfig]
    public var watchAlertPresentation: WatchAlertPresentationMode
    public var openHomeOnLaunch: Bool
    public var appearanceMode: AppAppearanceMode
    public var appLanguage: AppLanguage
    public var playLaunchIntroAnimation: Bool
    public var launchIntroStyle: LaunchIntroStyle
    public var pinCornerRadius: Double
    public var autoHidePinChrome: Bool
    public var defaultSpawnCorner: PinSpawnCorner
    public var defaultInitialScalePercent: Double
    public var defaultPinFPSMode: PinFrameRateMode
    public var defaultAlwaysOnTop: Bool
    public var defaultShowInAllSpaces: Bool
    public var defaultPinOpacity: Double
    public var windowPickerMode: WindowPickerMode
    public var calendarSyncEnabled: Bool
    public var selectedCalendarIdentifiers: [String]
    public var calendarPreAlertMinutes: Int
    public var autoDetectMeetingsEnabled: Bool
    public var autoStopMeetingAfterSilenceMinutes: Int
    public var localAICallCount: Int
    public var localTranscribedSeconds: Int
    public var localKnowledgeChunksCount: Int
    public var watchSystemNotificationEnabled: Bool
    public var watchNotificationHideDetails: Bool
    public var watchWindowBannerEnabled: Bool
    public var watchAlertsPaused: Bool
    public var manualKeepAwakeEnabled: Bool
    public var watchPacePreset: WatchPacePreset
    public var autoStartRemoteHost: Bool
    public var stealthInScreenShare: Bool
    public var studioCapsuleMinimalStyle: StudioMinimalCapsuleStyle
    public var studioCapsuleIdleEffect: StudioCapsuleIdleEffect
    public var studioAutoShowCapsuleOnLaunch: Bool
    public var studioClickOutsideCollapse: Bool
    public var studioEscCollapseEnabled: Bool
    public var studioHoverPeekEnabled: Bool
    public var studioHoverPeekDelayMs: Int
    public var studioSnapTopOnCollapse: Bool
    public var studioWakeOnAlertWhenHidden: Bool
    public var studioCapsuleDockAnchor: CapsuleDockAnchor
    public var studioCapsulePersona: StudioCapsulePersona
    public var studioCapsuleSizePreset: StudioCapsuleSizePreset
    public var studioCapsuleMaterial: StudioCapsuleMaterial
    public var studioCapsuleMotionLevel: StudioCapsuleMotionLevel
    public var studioCapsuleAutoTuck: Bool
    public var studioCapsuleIdleOpacity: Double
    public var studioCapsuleAllowFreeFloat: Bool
    public var studioCapsuleAlertPeekSeconds: Int
    public var studioCapsuleCustomAvatar: StudioCapsuleCustomAvatar
    public var studioCapsuleWormConfig: CapsuleWormConfig
    public var botSidebarGroupMode: BotConversationGroupMode
    public var defaultPinSpawnCompactRightAligned: Bool
    public var remoteCreatedPinsStartMinimized: Bool
    public var clotheslineAlwaysVisible: Bool
    public var clotheslineAutoHideDelaySeconds: Double
    public var defaultNewPinTarget: NewPinTarget
    public var clotheslineCompactCapsuleStyle: Bool
    public var migratedDefaultVisualPickerV095: Bool
    public var migratedDefaultClotheslineTargetV096: Bool
    public var agentHookConfig: AgentHookConfig

    public init(
        customAliases: [String: String] = [:],
        hotkeyBindings: [String: HotkeyBinding] = HotkeySpec.defaultSerializedBindings(),
        defaultKeepRendering: Bool = true,
        defaultCursorDodge: Bool = false,
        useDisplayP3: Bool = true,
        dynamicFPSEnabled: Bool = true,
        showsCursorInCapture: Bool = false,
        hasCompletedTour: Bool = false,
        savedPins: [PinRecord] = [],
        edgeDockSide: EdgeDockSide = .right,
        edgeDockVerticalRatio: Double = 0.5,
        autoPopEdgeDockOnAlert: Bool = true,
        notchHUDEnabled: Bool = false,
        ttsEnabled: Bool = true,
        ttsVolume: Float = 0.45,
        webhookConfig: WebhookConfig = WebhookConfig(),
        listenConfig: ListenSettingsConfig = ListenSettingsConfig(),
        replayBufferEnabled: Bool = true,
        scenePresets: [ScenePreset] = [],
        coOccurrenceState: SceneCoOccurrenceState = SceneCoOccurrenceState(),
        silentPassthroughMode: SilentPassthroughMode = .silentFirst,
        dockPresenceMode: DockPresenceMode = .alwaysInDock,
        firstLaunchDate: Date = Date(),
        updateFeedURL: String = PersistedAppState.defaultPublicUpdateFeedURL,
        updateChannel: String = "stable",
        lastSilentUpdateCheckAt: Date? = nil,
        ignoredUpdateVersion: String? = nil,
        visualTheme: VisualThemePreset = .cloudAzure,
        perAppProfiles: [String: PerAppProfileConfig] = [:],
        watchAlertPresentation: WatchAlertPresentationMode = .screenToastCard,
        openHomeOnLaunch: Bool = true,
        appearanceMode: AppAppearanceMode = .system,
        appLanguage: AppLanguage = .system,
        playLaunchIntroAnimation: Bool = true,
        launchIntroStyle: LaunchIntroStyle = .optical,
        pinCornerRadius: Double = 16.0,
        autoHidePinChrome: Bool = true,
        defaultSpawnCorner: PinSpawnCorner = .topRight,
        defaultInitialScalePercent: Double = 45.0,
        defaultPinFPSMode: PinFrameRateMode = .smartDynamic,
        defaultAlwaysOnTop: Bool = true,
        defaultShowInAllSpaces: Bool = true,
        defaultPinOpacity: Double = 1.0,
        windowPickerMode: WindowPickerMode = .visualGrid,
        calendarSyncEnabled: Bool = false,
        selectedCalendarIdentifiers: [String] = [],
        calendarPreAlertMinutes: Int = 2,
        autoDetectMeetingsEnabled: Bool = true,
        autoStopMeetingAfterSilenceMinutes: Int = 15,
        localAICallCount: Int = 0,
        localTranscribedSeconds: Int = 0,
        localKnowledgeChunksCount: Int = 0,
        watchSystemNotificationEnabled: Bool = true,
        watchNotificationHideDetails: Bool = false,
        watchWindowBannerEnabled: Bool = true,
        watchAlertsPaused: Bool = false,
        manualKeepAwakeEnabled: Bool = false,
        watchPacePreset: WatchPacePreset = .balanced,
        autoStartRemoteHost: Bool = false,
        stealthInScreenShare: Bool = false,
        studioCapsuleMinimalStyle: StudioMinimalCapsuleStyle = .compactIsland,
        studioCapsuleIdleEffect: StudioCapsuleIdleEffect = .none,
        studioAutoShowCapsuleOnLaunch: Bool = true,
        studioClickOutsideCollapse: Bool = true,
        studioEscCollapseEnabled: Bool = true,
        studioHoverPeekEnabled: Bool = true,
        studioHoverPeekDelayMs: Int = 380,
        studioSnapTopOnCollapse: Bool = true,
        studioWakeOnAlertWhenHidden: Bool = true,
        studioCapsuleDockAnchor: CapsuleDockAnchor = .defaultTopCenter,
        studioCapsulePersona: StudioCapsulePersona = .sentryEyes,
        studioCapsuleSizePreset: StudioCapsuleSizePreset = .compact,
        studioCapsuleMaterial: StudioCapsuleMaterial = .brushedStrip,
        studioCapsuleMotionLevel: StudioCapsuleMotionLevel = .lively,
        studioCapsuleAutoTuck: Bool = true,
        studioCapsuleIdleOpacity: Double = 0.85,
        studioCapsuleAllowFreeFloat: Bool = false,
        studioCapsuleAlertPeekSeconds: Int = 5,
        studioCapsuleCustomAvatar: StudioCapsuleCustomAvatar = StudioCapsuleCustomAvatar(),
        studioCapsuleWormConfig: CapsuleWormConfig = CapsuleWormConfig(),
        botSidebarGroupMode: BotConversationGroupMode = .byApp,
        defaultPinSpawnCompactRightAligned: Bool = true,
        remoteCreatedPinsStartMinimized: Bool = true,
        clotheslineAlwaysVisible: Bool = true,
        clotheslineAutoHideDelaySeconds: Double = 0.25,
        defaultNewPinTarget: NewPinTarget = .clothesline,
        clotheslineCompactCapsuleStyle: Bool = false,
        migratedDefaultVisualPickerV095: Bool = true,
        migratedDefaultClotheslineTargetV096: Bool = true,
        agentHookConfig: AgentHookConfig = AgentHookConfig()
    ) {
        self.customAliases = customAliases
        self.hotkeyBindings = hotkeyBindings
        self.defaultKeepRendering = defaultKeepRendering
        self.defaultCursorDodge = defaultCursorDodge
        self.useDisplayP3 = useDisplayP3
        self.dynamicFPSEnabled = dynamicFPSEnabled
        self.showsCursorInCapture = showsCursorInCapture
        self.hasCompletedTour = hasCompletedTour
        self.savedPins = savedPins
        self.edgeDockSide = edgeDockSide
        self.edgeDockVerticalRatio = min(max(edgeDockVerticalRatio, 0.05), 0.95)
        self.autoPopEdgeDockOnAlert = autoPopEdgeDockOnAlert
        self.notchHUDEnabled = notchHUDEnabled
        self.ttsEnabled = ttsEnabled
        self.ttsVolume = ttsVolume
        self.webhookConfig = webhookConfig
        self.listenConfig = listenConfig
        self.replayBufferEnabled = replayBufferEnabled
        self.scenePresets = scenePresets
        self.coOccurrenceState = coOccurrenceState
        self.silentPassthroughMode = silentPassthroughMode
        self.dockPresenceMode = dockPresenceMode
        // Normalize to whole seconds so ISO-8601 JSON persistence round-trips without sub-second drift.
        self.firstLaunchDate = Date(timeIntervalSince1970: floor(firstLaunchDate.timeIntervalSince1970))
        self.updateFeedURL = updateFeedURL
        self.updateChannel = (updateChannel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "beta") ? "beta" : "stable"
        self.lastSilentUpdateCheckAt = lastSilentUpdateCheckAt.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) }
        let cleanedIgnored = ignoredUpdateVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ignoredUpdateVersion = (cleanedIgnored?.isEmpty == false) ? cleanedIgnored : nil
        self.visualTheme = visualTheme
        self.perAppProfiles = perAppProfiles
        self.watchAlertPresentation = watchAlertPresentation
        self.openHomeOnLaunch = openHomeOnLaunch
        self.appearanceMode = appearanceMode
        self.appLanguage = appLanguage
        self.playLaunchIntroAnimation = playLaunchIntroAnimation
        self.launchIntroStyle = launchIntroStyle
        self.pinCornerRadius = min(max(pinCornerRadius, 0.0), 18.0)
        self.autoHidePinChrome = autoHidePinChrome
        self.defaultSpawnCorner = defaultSpawnCorner
        self.defaultInitialScalePercent = min(max(defaultInitialScalePercent, 20.0), 100.0)
        self.defaultPinFPSMode = defaultPinFPSMode
        self.defaultAlwaysOnTop = defaultAlwaysOnTop
        self.defaultShowInAllSpaces = defaultShowInAllSpaces
        self.defaultPinOpacity = min(max(defaultPinOpacity, 0.25), 1.0)
        self.windowPickerMode = windowPickerMode
        self.calendarSyncEnabled = calendarSyncEnabled
        self.selectedCalendarIdentifiers = selectedCalendarIdentifiers
        self.calendarPreAlertMinutes = min(max(calendarPreAlertMinutes, 1), 15)
        self.autoDetectMeetingsEnabled = autoDetectMeetingsEnabled
        self.autoStopMeetingAfterSilenceMinutes = max(0, min(60, autoStopMeetingAfterSilenceMinutes))
        self.localAICallCount = max(0, localAICallCount)
        self.localTranscribedSeconds = max(0, localTranscribedSeconds)
        self.localKnowledgeChunksCount = max(0, localKnowledgeChunksCount)
        self.watchSystemNotificationEnabled = watchSystemNotificationEnabled
        self.watchNotificationHideDetails = watchNotificationHideDetails
        self.watchWindowBannerEnabled = watchWindowBannerEnabled
        self.watchAlertsPaused = watchAlertsPaused
        self.manualKeepAwakeEnabled = manualKeepAwakeEnabled
        self.watchPacePreset = watchPacePreset
        self.autoStartRemoteHost = autoStartRemoteHost
        self.stealthInScreenShare = stealthInScreenShare
        self.studioCapsuleMinimalStyle = studioCapsuleMinimalStyle
        self.studioCapsuleIdleEffect = studioCapsuleIdleEffect
        self.studioAutoShowCapsuleOnLaunch = studioAutoShowCapsuleOnLaunch
        self.studioClickOutsideCollapse = studioClickOutsideCollapse
        self.studioEscCollapseEnabled = studioEscCollapseEnabled
        self.studioHoverPeekEnabled = studioHoverPeekEnabled
        self.studioHoverPeekDelayMs = max(0, min(1500, studioHoverPeekDelayMs))
        self.studioSnapTopOnCollapse = studioSnapTopOnCollapse
        self.studioWakeOnAlertWhenHidden = studioWakeOnAlertWhenHidden
        self.studioCapsuleDockAnchor = studioCapsuleDockAnchor
        self.studioCapsulePersona = studioCapsulePersona
        self.studioCapsuleSizePreset = studioCapsuleSizePreset
        self.studioCapsuleMaterial = studioCapsuleMaterial
        self.studioCapsuleMotionLevel = studioCapsuleMotionLevel
        self.studioCapsuleAutoTuck = studioCapsuleAutoTuck
        self.studioCapsuleIdleOpacity = min(max(studioCapsuleIdleOpacity, 0.45), 1.0)
        self.studioCapsuleAllowFreeFloat = studioCapsuleAllowFreeFloat
        self.studioCapsuleAlertPeekSeconds = max(0, min(15, studioCapsuleAlertPeekSeconds))
        self.studioCapsuleCustomAvatar = studioCapsuleCustomAvatar
        self.studioCapsuleWormConfig = studioCapsuleWormConfig
        self.botSidebarGroupMode = botSidebarGroupMode
        self.defaultPinSpawnCompactRightAligned = defaultPinSpawnCompactRightAligned
        self.remoteCreatedPinsStartMinimized = remoteCreatedPinsStartMinimized
        self.clotheslineAlwaysVisible = clotheslineAlwaysVisible
        self.clotheslineAutoHideDelaySeconds = min(max(clotheslineAutoHideDelaySeconds, 0.05), 1.5)
        self.defaultNewPinTarget = defaultNewPinTarget
        self.clotheslineCompactCapsuleStyle = clotheslineCompactCapsuleStyle
        self.migratedDefaultVisualPickerV095 = migratedDefaultVisualPickerV095
        self.migratedDefaultClotheslineTargetV096 = migratedDefaultClotheslineTargetV096
        self.agentHookConfig = agentHookConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        customAliases = try c.decodeIfPresent([String: String].self, forKey: .customAliases) ?? [:]
        hotkeyBindings = try c.decodeIfPresent([String: HotkeyBinding].self, forKey: .hotkeyBindings) ?? HotkeySpec.defaultSerializedBindings()
        defaultKeepRendering = try c.decodeIfPresent(Bool.self, forKey: .defaultKeepRendering) ?? true
        defaultCursorDodge = try c.decodeIfPresent(Bool.self, forKey: .defaultCursorDodge) ?? false
        useDisplayP3 = try c.decodeIfPresent(Bool.self, forKey: .useDisplayP3) ?? true
        dynamicFPSEnabled = try c.decodeIfPresent(Bool.self, forKey: .dynamicFPSEnabled) ?? true
        showsCursorInCapture = try c.decodeIfPresent(Bool.self, forKey: .showsCursorInCapture) ?? false
        hasCompletedTour = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedTour) ?? false
        savedPins = try c.decodeIfPresent([PinRecord].self, forKey: .savedPins) ?? []
        edgeDockSide = try c.decodeIfPresent(EdgeDockSide.self, forKey: .edgeDockSide) ?? .right
        let rawRatio = try c.decodeIfPresent(Double.self, forKey: .edgeDockVerticalRatio) ?? 0.5
        edgeDockVerticalRatio = min(max(rawRatio, 0.05), 0.95)
        autoPopEdgeDockOnAlert = try c.decodeIfPresent(Bool.self, forKey: .autoPopEdgeDockOnAlert) ?? true
        notchHUDEnabled = try c.decodeIfPresent(Bool.self, forKey: .notchHUDEnabled) ?? false
        ttsEnabled = try c.decodeIfPresent(Bool.self, forKey: .ttsEnabled) ?? true
        ttsVolume = try c.decodeIfPresent(Float.self, forKey: .ttsVolume) ?? 0.45
        webhookConfig = try c.decodeIfPresent(WebhookConfig.self, forKey: .webhookConfig) ?? WebhookConfig()
        listenConfig = try c.decodeIfPresent(ListenSettingsConfig.self, forKey: .listenConfig) ?? ListenSettingsConfig()
        replayBufferEnabled = try c.decodeIfPresent(Bool.self, forKey: .replayBufferEnabled) ?? true
        scenePresets = try c.decodeIfPresent([ScenePreset].self, forKey: .scenePresets) ?? []
        coOccurrenceState = try c.decodeIfPresent(SceneCoOccurrenceState.self, forKey: .coOccurrenceState) ?? SceneCoOccurrenceState()
        silentPassthroughMode = try c.decodeIfPresent(SilentPassthroughMode.self, forKey: .silentPassthroughMode) ?? .silentFirst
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
        perAppProfiles = try c.decodeIfPresent([String: PerAppProfileConfig].self, forKey: .perAppProfiles) ?? [:]
        watchAlertPresentation = try c.decodeIfPresent(WatchAlertPresentationMode.self, forKey: .watchAlertPresentation) ?? .screenToastCard
        openHomeOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .openHomeOnLaunch) ?? true
        appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system
        appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        playLaunchIntroAnimation = try c.decodeIfPresent(Bool.self, forKey: .playLaunchIntroAnimation) ?? true
        launchIntroStyle = try c.decodeIfPresent(LaunchIntroStyle.self, forKey: .launchIntroStyle) ?? .optical
        let rawRadius = try c.decodeIfPresent(Double.self, forKey: .pinCornerRadius) ?? 16.0
        pinCornerRadius = min(max(rawRadius, 0.0), 18.0)
        autoHidePinChrome = try c.decodeIfPresent(Bool.self, forKey: .autoHidePinChrome) ?? true
        defaultSpawnCorner = try c.decodeIfPresent(PinSpawnCorner.self, forKey: .defaultSpawnCorner) ?? .topRight
        let rawScale = try c.decodeIfPresent(Double.self, forKey: .defaultInitialScalePercent) ?? 45.0
        defaultInitialScalePercent = min(max(rawScale, 20.0), 100.0)
        defaultPinFPSMode = try c.decodeIfPresent(PinFrameRateMode.self, forKey: .defaultPinFPSMode) ?? .smartDynamic
        defaultAlwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .defaultAlwaysOnTop) ?? true
        defaultShowInAllSpaces = try c.decodeIfPresent(Bool.self, forKey: .defaultShowInAllSpaces) ?? true
        let rawOpacity = try c.decodeIfPresent(Double.self, forKey: .defaultPinOpacity) ?? 1.0
        defaultPinOpacity = min(max(rawOpacity, 0.25), 1.0)
        windowPickerMode = try c.decodeIfPresent(WindowPickerMode.self, forKey: .windowPickerMode) ?? .visualGrid
        calendarSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .calendarSyncEnabled) ?? false
        selectedCalendarIdentifiers = try c.decodeIfPresent([String].self, forKey: .selectedCalendarIdentifiers) ?? []
        let rawPre = try c.decodeIfPresent(Int.self, forKey: .calendarPreAlertMinutes) ?? 2
        calendarPreAlertMinutes = min(max(rawPre, 1), 15)
        autoDetectMeetingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDetectMeetingsEnabled) ?? true
        let rawStop = try c.decodeIfPresent(Int.self, forKey: .autoStopMeetingAfterSilenceMinutes) ?? 15
        autoStopMeetingAfterSilenceMinutes = max(0, min(60, rawStop))
        localAICallCount = max(0, try c.decodeIfPresent(Int.self, forKey: .localAICallCount) ?? 0)
        localTranscribedSeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .localTranscribedSeconds) ?? 0)
        localKnowledgeChunksCount = max(0, try c.decodeIfPresent(Int.self, forKey: .localKnowledgeChunksCount) ?? 0)
        watchSystemNotificationEnabled = try c.decodeIfPresent(Bool.self, forKey: .watchSystemNotificationEnabled) ?? true
        watchNotificationHideDetails = try c.decodeIfPresent(Bool.self, forKey: .watchNotificationHideDetails) ?? false
        watchWindowBannerEnabled = try c.decodeIfPresent(Bool.self, forKey: .watchWindowBannerEnabled) ?? true
        watchAlertsPaused = try c.decodeIfPresent(Bool.self, forKey: .watchAlertsPaused) ?? false
        manualKeepAwakeEnabled = try c.decodeIfPresent(Bool.self, forKey: .manualKeepAwakeEnabled) ?? false
        watchPacePreset = try c.decodeIfPresent(WatchPacePreset.self, forKey: .watchPacePreset) ?? .balanced
        autoStartRemoteHost = try c.decodeIfPresent(Bool.self, forKey: .autoStartRemoteHost) ?? false
        stealthInScreenShare = try c.decodeIfPresent(Bool.self, forKey: .stealthInScreenShare) ?? false
        studioCapsuleMinimalStyle = try c.decodeIfPresent(StudioMinimalCapsuleStyle.self, forKey: .studioCapsuleMinimalStyle) ?? .compactIsland
        studioCapsuleIdleEffect = try c.decodeIfPresent(StudioCapsuleIdleEffect.self, forKey: .studioCapsuleIdleEffect) ?? .none
        studioAutoShowCapsuleOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .studioAutoShowCapsuleOnLaunch) ?? true
        studioClickOutsideCollapse = try c.decodeIfPresent(Bool.self, forKey: .studioClickOutsideCollapse) ?? true
        studioEscCollapseEnabled = try c.decodeIfPresent(Bool.self, forKey: .studioEscCollapseEnabled) ?? true
        studioHoverPeekEnabled = try c.decodeIfPresent(Bool.self, forKey: .studioHoverPeekEnabled) ?? true
        let rawHoverDelay = try c.decodeIfPresent(Int.self, forKey: .studioHoverPeekDelayMs) ?? 380
        studioHoverPeekDelayMs = max(0, min(1500, rawHoverDelay))
        studioSnapTopOnCollapse = try c.decodeIfPresent(Bool.self, forKey: .studioSnapTopOnCollapse) ?? true
        studioWakeOnAlertWhenHidden = try c.decodeIfPresent(Bool.self, forKey: .studioWakeOnAlertWhenHidden) ?? true
        studioCapsuleDockAnchor = try c.decodeIfPresent(CapsuleDockAnchor.self, forKey: .studioCapsuleDockAnchor) ?? .defaultTopCenter
        studioCapsulePersona = try c.decodeIfPresent(StudioCapsulePersona.self, forKey: .studioCapsulePersona) ?? .sentryEyes
        studioCapsuleSizePreset = try c.decodeIfPresent(StudioCapsuleSizePreset.self, forKey: .studioCapsuleSizePreset) ?? .compact
        studioCapsuleMaterial = try c.decodeIfPresent(StudioCapsuleMaterial.self, forKey: .studioCapsuleMaterial) ?? .brushedStrip
        studioCapsuleMotionLevel = try c.decodeIfPresent(StudioCapsuleMotionLevel.self, forKey: .studioCapsuleMotionLevel) ?? .lively
        studioCapsuleAutoTuck = try c.decodeIfPresent(Bool.self, forKey: .studioCapsuleAutoTuck) ?? true
        let rawCapsuleOpacity = try c.decodeIfPresent(Double.self, forKey: .studioCapsuleIdleOpacity) ?? 0.85
        studioCapsuleIdleOpacity = min(max(rawCapsuleOpacity, 0.45), 1.0)
        studioCapsuleAllowFreeFloat = try c.decodeIfPresent(Bool.self, forKey: .studioCapsuleAllowFreeFloat) ?? false
        let rawAlertPeekSeconds = try c.decodeIfPresent(Int.self, forKey: .studioCapsuleAlertPeekSeconds) ?? 5
        studioCapsuleAlertPeekSeconds = max(0, min(15, rawAlertPeekSeconds))
        studioCapsuleCustomAvatar = try c.decodeIfPresent(StudioCapsuleCustomAvatar.self, forKey: .studioCapsuleCustomAvatar) ?? StudioCapsuleCustomAvatar()
        studioCapsuleWormConfig = try c.decodeIfPresent(CapsuleWormConfig.self, forKey: .studioCapsuleWormConfig) ?? CapsuleWormConfig()
        botSidebarGroupMode = try c.decodeIfPresent(BotConversationGroupMode.self, forKey: .botSidebarGroupMode) ?? .byApp
        defaultPinSpawnCompactRightAligned = try c.decodeIfPresent(Bool.self, forKey: .defaultPinSpawnCompactRightAligned) ?? true
        remoteCreatedPinsStartMinimized = try c.decodeIfPresent(Bool.self, forKey: .remoteCreatedPinsStartMinimized) ?? true
        clotheslineAlwaysVisible = try c.decodeIfPresent(Bool.self, forKey: .clotheslineAlwaysVisible) ?? true
        let rawAutoHideDelay = try c.decodeIfPresent(Double.self, forKey: .clotheslineAutoHideDelaySeconds) ?? 0.25
        clotheslineAutoHideDelaySeconds = min(max(rawAutoHideDelay, 0.05), 1.5)
        defaultNewPinTarget = try c.decodeIfPresent(NewPinTarget.self, forKey: .defaultNewPinTarget) ?? .floating
        clotheslineCompactCapsuleStyle = try c.decodeIfPresent(Bool.self, forKey: .clotheslineCompactCapsuleStyle) ?? false
        migratedDefaultVisualPickerV095 = try c.decodeIfPresent(Bool.self, forKey: .migratedDefaultVisualPickerV095) ?? false
        migratedDefaultClotheslineTargetV096 = try c.decodeIfPresent(Bool.self, forKey: .migratedDefaultClotheslineTargetV096) ?? false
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
