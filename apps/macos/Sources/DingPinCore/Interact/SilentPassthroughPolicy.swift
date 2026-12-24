import Foundation

/// Strategy governing how DingPin forwards scroll, mouse clicks, and Quick Act
/// keyboard commands to background pinned windows.
public enum SilentPassthroughMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case silentFirst
    case silentStrict
    case legacyPeekAndReturn

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .silentFirst:
            return "智能穿透（推荐，点击可打字）"
        case .silentStrict:
            return "严格静默（仅 AX，绝不抢焦点）"
        case .legacyPeekAndReturn:
            return "闪切秒回（点击后切回当前应用）"
        }
    }

    public var summary: String {
        switch self {
        case .silentFirst:
            return "滚轮不抢焦点（未遮挡零闪切，遮挡自动秒回）；点击/拖拽直达原窗并自动聚焦，紧接着即可直接打字与使用中文输入法"
        case .silentStrict:
            return "绝不前置后台窗口：未遮挡可直接滚轮，按钮点击仅走辅助功能 AX；按住 ⇧ 点击可临时聚焦"
        case .legacyPeekAndReturn:
            return "点击/拖拽/滚轮直达原窗后自动切回当前工作窗；按住 ⇧ 点击可保持原窗聚焦打字"
        }
    }
}

/// Exact channel used to deliver a passthrough action for telemetry and concise UI feedback.
public enum SilentDeliveryChannel: String, Sendable, Equatable {
    case axPress
    case axShowMenu
    case axScroll
    case axTextInsert
    case hidScrollZeroFocus
    case hidDrag
    case peekAndReturnClick
    case pidScrollEvent
    case pidMouseEvent
    case pidKeyboardEvent
    case tier1TerminalIPC
    case peekAndReturnFallback
    case foregroundFocus

    public var feedbackLabel: String {
        switch self {
        case .axPress:
            return "已静默点击（AX 无焦点）"
        case .axShowMenu:
            return "已静默展开菜单（AX 无焦点）"
        case .axScroll:
            return "已后台滚动（AX）"
        case .axTextInsert:
            return "已静默注入文字（不抢焦点）"
        case .hidScrollZeroFocus:
            return "已后台滚动（不抢焦点）"
        case .hidDrag:
            return "已穿透拖拽并聚焦原窗"
        case .peekAndReturnClick:
            return "已闪切点击并回到当前窗"
        case .pidScrollEvent:
            return "已后台滚动"
        case .pidMouseEvent:
            return "已后台点击（不抢焦点）"
        case .pidKeyboardEvent:
            return "已后台按键（不抢焦点）"
        case .tier1TerminalIPC:
            return "已终端通道直达"
        case .peekAndReturnFallback:
            return "已闪切秒回投递"
        case .foregroundFocus:
            return "已穿透点击并接管键盘输入（可直接打字）"
        }
    }
}

public struct AppSilentCapability: Sendable, Equatable {
    public let isChromiumOrElectron: Bool
    public let supportsSilentScroll: Bool
    public let prefersAXPressForClick: Bool
    public let supportsSilentPIDKeyboard: Bool
    public let needsAXEnhancedUIBootstrap: Bool

    public init(
        isChromiumOrElectron: Bool,
        supportsSilentScroll: Bool,
        prefersAXPressForClick: Bool,
        supportsSilentPIDKeyboard: Bool,
        needsAXEnhancedUIBootstrap: Bool
    ) {
        self.isChromiumOrElectron = isChromiumOrElectron
        self.supportsSilentScroll = supportsSilentScroll
        self.prefersAXPressForClick = prefersAXPressForClick
        self.supportsSilentPIDKeyboard = supportsSilentPIDKeyboard
        self.needsAXEnhancedUIBootstrap = needsAXEnhancedUIBootstrap
    }
}

public enum SilentScrollRoute: Sendable, Equatable {
    case directHIDWithoutRaise
    case axThenPeekAndReturnHID
    case foregroundRaiseThenHID
    case silentAXOnly
}

public enum SilentClickRoute: Sendable, Equatable {
    case foregroundFocusAndClick
    case peekAndReturnHIDClick
    case axPressOnly
    case axShowMenuOnly
    case axUnsupported
}

public enum SilentKeyboardRoute: Sendable, Equatable {
    case axTextOrPIDThenFallback
    case axTextOrPIDOnly
    case peekAndReturn
}

/// Pure routing, capability classification, AX role filtering, and safe UTF-16 chunking
/// for M3.5 zero-focus background passthrough.
public enum SilentPassthroughRouter {
    private static let chromiumElectronHints: [String] = [
        "chrome",
        "chromium",
        "company.thebrowser.browser",
        "company.thebrowser.dia",
        "brave",
        "edgemac",
        "vivaldi",
        "opera",
        "vscode",
        "com.microsoft.vscode",
        "todesktop",
        "cursor",
        "slack",
        "discord",
        "lark",
        "feishu",
        "notion",
        "linear",
        "figma",
        "wechat",
        "xinwechat",
        "electron",
        "antigravity",
        "jira",
        "workbench",
        "windsurf",
        "zed",
        "obsidian",
        "dingtalk",
        "telegram",
        "wework",
        "com.tencent.weworkmac",
        "qq"
    ]

    private static let chromiumElectronAppHints: [String] = [
        "chrome", "arc", "brave", "edge", "vivaldi", "opera", "visual studio code",
        "cursor", "slack", "discord", "feishu", "lark", "飞书", "notion", "linear",
        "figma", "wechat", "微信", "企业微信", "wecom", "electron",
        "antigravity", "jira", "windsurf", "obsidian", "钉钉", "telegram", "qq"
    ]

    private static let actionableAXRoles: Set<String> = [
        "AXButton",
        "AXLink",
        "AXCheckBox",
        "AXRadioButton",
        "AXMenuItem",
        "AXMenuBarItem",
        "AXMenuButton",
        "AXPopUpButton",
        "AXTabButton",
        "AXDisclosureTriangle",
        "AXSwitch",
        "AXIncrementor",
        "AXSegmentedControl",
        "AXCell",
        "AXRow",
        "AXImage"
    ]

    private static let nonPressContainerOrTextRoles: Set<String> = [
        "AXWindow",
        "AXScrollArea",
        "AXGroup",
        "AXSplitGroup",
        "AXWebArea",
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox",
        "AXStaticText"
    ]

    private static let editableTextAXRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXSearchField",
        "AXComboBox"
    ]

    public static func classifyCapability(bundleID: String, appName: String) -> AppSilentCapability {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let classification = AppContextClassifier.classify(bundleID: bundleID, appName: appName, windowTitle: "")
        let isChromiumOrElectron = chromiumElectronHints.contains(where: { lowerBundle.contains($0) })
            || chromiumElectronAppHints.contains(where: { lowerApp.contains($0) })

        let isTerminal = classification.profile == .terminal
        return AppSilentCapability(
            isChromiumOrElectron: isChromiumOrElectron,
            supportsSilentScroll: true,
            prefersAXPressForClick: !isTerminal,
            supportsSilentPIDKeyboard: !isChromiumOrElectron,
            needsAXEnhancedUIBootstrap: isChromiumOrElectron
        )
    }

    public static func decideScrollStrategy(
        mode: SilentPassthroughMode,
        capability: AppSilentCapability,
        isCovered: Bool
    ) -> SilentScrollRoute {
        if !isCovered {
            return .directHIDWithoutRaise
        }
        switch mode {
        case .silentFirst:
            return .axThenPeekAndReturnHID
        case .legacyPeekAndReturn:
            return .foregroundRaiseThenHID
        case .silentStrict:
            return .silentAXOnly
        }
    }

    public static func decideClickStrategy(
        mode: SilentPassthroughMode,
        capability: AppSilentCapability,
        forceForegroundFocus: Bool,
        clickCount: Int,
        isRightClick: Bool
    ) -> SilentClickRoute {
        if forceForegroundFocus {
            return .foregroundFocusAndClick
        }
        switch mode {
        case .silentFirst:
            return .foregroundFocusAndClick
        case .legacyPeekAndReturn:
            return .peekAndReturnHIDClick
        case .silentStrict:
            if isRightClick {
                return .axShowMenuOnly
            }
            if clickCount == 1 && capability.prefersAXPressForClick {
                return .axPressOnly
            }
            return .axUnsupported
        }
    }

    public static func decideKeyboardCommandStrategy(
        mode: SilentPassthroughMode,
        capability: AppSilentCapability,
        command: QuickActCommand
    ) -> SilentKeyboardRoute {
        switch mode {
        case .legacyPeekAndReturn:
            return .peekAndReturn
        case .silentStrict:
            return .axTextOrPIDOnly
        case .silentFirst:
            return capability.supportsSilentPIDKeyboard ? .axTextOrPIDThenFallback : .peekAndReturn
        }
    }

    /// Splits a string into UTF-16 chunks (`<= max(2, maxUnitsPerChunk)`) without ever
    /// separating a UTF-16 high/low surrogate pair across chunk boundaries.
    public static func chunkUTF16Units(for text: String, maxUnitsPerChunk: Int = 16) -> [[UInt16]] {
        let cap = max(2, maxUnitsPerChunk)
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }

        var chunks: [[UInt16]] = []
        var idx = 0
        while idx < units.count {
            var end = min(idx + cap, units.count)
            // If chunk would end on a leading/high surrogate (0xD800...0xDBFF) and
            // there is room after it in units, pull back by 1 unit to keep pair intact.
            if end < units.count,
               units[end - 1] >= 0xD800,
               units[end - 1] <= 0xDBFF,
               end - idx > 1 {
                end -= 1
            }
            chunks.append(Array(units[idx..<end]))
            idx = end
        }
        return chunks
    }

    public static func isActionableAXRole(_ role: String, actions: [String]) -> Bool {
        guard actions.contains("AXPress") else { return false }
        guard !nonPressContainerOrTextRoles.contains(role) else { return false }
        return actionableAXRoles.contains(role)
    }

    public static func isEditableTextAXRole(_ role: String) -> Bool {
        editableTextAXRoles.contains(role)
    }

    public static func browserScriptFamily(bundleID: String, appName: String) -> BrowserScriptFamily {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if lowerBundle.contains("com.apple.safari") || lowerApp.contains("safari") {
            return .safari
        }
        if lowerBundle == "com.google.chrome.canary" || lowerApp.contains("chrome canary") {
            return .chromium(appName: "Google Chrome Canary")
        }
        if lowerBundle == "com.google.chrome" || lowerApp == "google chrome" || lowerApp.contains("chrome") {
            return .chromium(appName: "Google Chrome")
        }
        if lowerBundle == "company.thebrowser.browser" || lowerApp == "arc" {
            return .chromium(appName: "Arc")
        }
        if lowerBundle == "com.microsoft.edgemac" || lowerApp.contains("microsoft edge") || lowerApp == "edge" {
            return .chromium(appName: "Microsoft Edge")
        }
        if lowerBundle.contains("brave") || lowerApp.contains("brave") {
            return .chromium(appName: "Brave Browser")
        }
        if lowerBundle.contains("vivaldi") || lowerApp.contains("vivaldi") {
            return .chromium(appName: "Vivaldi")
        }
        if lowerBundle == "company.thebrowser.dia" || lowerApp == "dia" {
            return .chromium(appName: "Dia")
        }
        if lowerBundle.contains("comet") || lowerApp.contains("comet") {
            return .chromium(appName: "Comet")
        }
        if lowerBundle.contains("firefox") || lowerApp.contains("firefox") {
            return .firefox
        }
        return .other
    }

    public static func decidePerAppSendRoute(
        globalMode: SilentPassthroughMode,
        perAppPolicy: PerAppExecutionPolicy,
        capability: AppSilentCapability
    ) -> EffectiveSendRoute {
        switch perAppPolicy {
        case .strictSilentOnly:
            return .strictSilentOnly
        case .calibratedPeek:
            return .axOrPIDThenCalibratedPeek
        case .followGlobal:
            switch globalMode {
            case .silentStrict:
                return .strictSilentOnly
            case .silentFirst:
                return .axOrPIDThenCalibratedPeek
            case .legacyPeekAndReturn:
                return .calibratedPeekOnly
            }
        }
    }
}

public enum BrowserScriptFamily: Sendable, Equatable {
    case safari
    case chromium(appName: String)
    case firefox
    case other
}

public enum EffectiveSendRoute: Sendable, Equatable {
    case strictSilentOnly
    case axOrPIDThenCalibratedPeek
    case calibratedPeekOnly
}

public struct PassthroughPermissionStatus: Sendable, Equatable {
    public let accessibilityTrusted: Bool
    public let postEventPreflight: Bool

    public init(accessibilityTrusted: Bool, postEventPreflight: Bool) {
        self.accessibilityTrusted = accessibilityTrusted
        self.postEventPreflight = postEventPreflight
    }

    public var canAttemptPassthrough: Bool {
        accessibilityTrusted || postEventPreflight
    }

    public var isFullyVerified: Bool {
        accessibilityTrusted && postEventPreflight
    }

    public var needsRelaunchForPostEventCache: Bool {
        accessibilityTrusted && !postEventPreflight
    }
}

public enum TCCPermissionService: String, Sendable, Equatable, CaseIterable {
    case screenCapture = "ScreenCapture"
    case accessibility = "Accessibility"
}

public struct TCCResetPlan: Sendable, Equatable {
    /// Builds fail-closed `tccutil` argument lists (`["reset", <Service>, <BundleID>]`).
    /// Returns empty when `bundleIdentifier` is empty or contains unexpected characters so we
    /// never invoke a wildcard `tccutil reset` against unrelated applications.
    public static func arguments(
        for services: [TCCPermissionService],
        bundleIdentifier: String
    ) -> [[String]] {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 255,
              trimmed.contains("."),
              trimmed.unicodeScalars.allSatisfy({
                  ($0.value >= 0x30 && $0.value <= 0x39)
                      || ($0.value >= 0x41 && $0.value <= 0x5A)
                      || ($0.value >= 0x61 && $0.value <= 0x7A)
                      || $0 == "." || $0 == "-" || $0 == "_"
              })
        else {
            return []
        }
        var seen: Set<TCCPermissionService> = []
        var out: [[String]] = []
        for service in services where seen.insert(service).inserted {
            out.append(["reset", service.rawValue, trimmed])
        }
        return out
    }
}
