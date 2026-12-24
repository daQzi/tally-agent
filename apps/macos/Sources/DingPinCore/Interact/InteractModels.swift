import Foundation

public enum AppContextProfile: String, Codable, Sendable, CaseIterable, Identifiable {
    case terminal
    case ide
    case chat
    case media
    case browser
    case generic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .terminal: return "终端 / Agent"
        case .ide: return "开发 IDE"
        case .chat: return "即时聊天 / 审批"
        case .media: return "音视频"
        case .browser: return "浏览器"
        case .generic: return "通用窗口"
        }
    }
}

public enum TerminalFlavor: String, Codable, Sendable, CaseIterable {
    case iterm2
    case appleTerminal
    case ghostty
    case wezterm
    case warp
    case kitty
    case alacritty
    case other
}

public enum ActionPlacementSlot: String, Codable, Sendable, CaseIterable, Identifiable {
    case bottomDock
    case topBar
    case moreMenu
    case hidden

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bottomDock: return "侧边专属条"
        case .topBar: return "顶部窗眉"
        case .moreMenu: return "⋯ 更多"
        case .hidden: return "隐藏"
        }
    }

    public var shortLabel: String {
        switch self {
        case .bottomDock: return "侧边"
        case .topBar: return "顶部"
        case .moreMenu: return "⋯"
        case .hidden: return "隐藏"
        }
    }
}

public enum SideRailDockMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case autoOpposite
    case fixedRight
    case fixedLeft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoOpposite: return "智能对侧（朝屏幕中心展开）"
        case .fixedRight: return "固定在画面右侧"
        case .fixedLeft: return "固定在画面左侧"
        }
    }

    public var shortLabel: String {
        switch self {
        case .autoOpposite: return "智能对侧"
        case .fixedRight: return "固定右侧"
        case .fixedLeft: return "固定左侧"
        }
    }
}

public enum SideRailAttachmentStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case outside
    case inside

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .outside: return "贴画面外侧（0 遮挡）"
        case .inside: return "浮画面内侧边缘"
        }
    }
}

public enum ResolvedEdgeSide: String, Codable, Sendable, Equatable {
    case left
    case right
}

public enum WindowSnapPreset: String, Sendable, CaseIterable, Identifiable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case compactSmall
    case standardMedium
    case largeZoom
    case restoreOriginal

    public var id: String { rawValue }
}

public enum SendSubmitHotkey: String, Codable, Sendable, CaseIterable, Identifiable {
    case returnKey
    case cmdReturn
    case shiftReturn
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .returnKey: return "Enter ↵"
        case .cmdReturn: return "⌘ + Enter"
        case .shiftReturn: return "⇧ + Enter"
        case .none: return "仅填入"
        }
    }

    public var shortLabel: String {
        switch self {
        case .returnKey: return "↵"
        case .cmdReturn: return "⌘↵"
        case .shiftReturn: return "⇧↵"
        case .none: return "仅填"
        }
    }
}

public enum PerAppExecutionPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case followGlobal
    case strictSilentOnly
    case calibratedPeek

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followGlobal: return "跟随全局"
        case .strictSilentOnly: return "严格不弹窗"
        case .calibratedPeek: return "智能静默（失败秒切回）"
        }
    }
}

public struct NormalizedPoint: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }
}

public enum QuickActCommand: Sendable, Hashable {
    case approveYes
    case rejectNo
    case interruptCtrlC
    case sendText(String, pressReturn: Bool)
    case axClickButton(String)
    case aiSilentAction(String)
    case openQuickInput
    case dockToEdge
    case toggleWindowZoom
    case aiDiagnose
    case openReplay
    case mediaPlayPause
    case mediaRewind5s
    case mediaMute
    case mediaSpeedUp
    case browserRefresh
    case toggleScrollPassthrough
    case ocrFullFrame
    case ocrEyedropper
    case locateSource
    case pullToCurrentSpace
}

public struct QuickActButtonSpec: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let symbol: String
    public let command: QuickActCommand
    public let isProminent: Bool
    public let tooltip: String
    public let placement: ActionPlacementSlot

    public init(
        id: String,
        label: String,
        symbol: String,
        command: QuickActCommand,
        isProminent: Bool = false,
        tooltip: String = "",
        placement: ActionPlacementSlot = .bottomDock
    ) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.command = command
        self.isProminent = isProminent
        self.tooltip = tooltip
        self.placement = placement
    }
}

public enum AppCustomActionKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case sendText
    case openQuickInput
    case axClickButton
    case aiSilentAction
    case approveYes
    case interruptCtrlC
    case dockToEdge
    case toggleWindowZoom
    case aiDiagnose
    case openReplay
    case ocrFullFrame
    case ocrEyedropper
    case locateSource
    case mediaPlayPause
    case browserRefresh

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sendText: return "发送文本 / 指令"
        case .openQuickInput: return "唤起快输框"
        case .axClickButton: return "后台静默点按钮"
        case .aiSilentAction: return "AI 静默后台操作"
        case .approveYes: return "终端放行 y"
        case .interruptCtrlC: return "发送 Ctrl+C 中断"
        case .dockToEdge: return "缩边停靠"
        case .toggleWindowZoom: return "1.8× 大窗"
        case .aiDiagnose: return "AI 诊断一帧"
        case .openReplay: return "60s 时光回放"
        case .ocrFullFrame: return "识别画面文字"
        case .ocrEyedropper: return "框选复制文字"
        case .locateSource: return "定位原窗"
        case .mediaPlayPause: return "播放 / 暂停"
        case .browserRefresh: return "刷新页面"
        }
    }

    public var needsPayload: Bool {
        self == .sendText || self == .axClickButton || self == .aiSilentAction
    }

    public var defaultSymbol: String {
        switch self {
        case .sendText: return "paperplane.fill"
        case .openQuickInput: return "keyboard"
        case .axClickButton: return "cursorarrow.click"
        case .aiSilentAction: return "wand.and.stars"
        case .approveYes: return "return"
        case .interruptCtrlC: return "stop.circle"
        case .dockToEdge: return "sidebar.right"
        case .toggleWindowZoom: return "arrow.up.left.and.arrow.down.right"
        case .aiDiagnose: return "sparkles"
        case .openReplay: return "clock.arrow.circlepath"
        case .ocrFullFrame: return "doc.text.viewfinder"
        case .ocrEyedropper: return "eyedropper"
        case .locateSource: return "arrow.up.forward.app"
        case .mediaPlayPause: return "playpause.fill"
        case .browserRefresh: return "arrow.clockwise"
        }
    }
}

public struct AppCustomActionSpec: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var label: String
    public var symbol: String
    public var kind: AppCustomActionKind
    public var payload: String
    public var pressReturn: Bool
    public var isProminent: Bool
    public var placement: ActionPlacementSlot
    public var submitHotkey: SendSubmitHotkey?

    public init(
        id: UUID = UUID(),
        label: String,
        symbol: String = "",
        kind: AppCustomActionKind,
        payload: String = "",
        pressReturn: Bool = true,
        isProminent: Bool = false,
        placement: ActionPlacementSlot = .bottomDock,
        submitHotkey: SendSubmitHotkey? = nil
    ) {
        self.id = id
        self.label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12))
        let trimmedSymbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        self.symbol = trimmedSymbol.isEmpty ? kind.defaultSymbol : trimmedSymbol
        self.kind = kind
        self.payload = payload
        self.pressReturn = pressReturn
        self.isProminent = isProminent
        self.placement = placement
        self.submitHotkey = submitHotkey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        kind = try c.decodeIfPresent(AppCustomActionKind.self, forKey: .kind) ?? .sendText
        let rawSymbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? ""
        symbol = rawSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.defaultSymbol : rawSymbol
        payload = try c.decodeIfPresent(String.self, forKey: .payload) ?? ""
        pressReturn = try c.decodeIfPresent(Bool.self, forKey: .pressReturn) ?? true
        isProminent = try c.decodeIfPresent(Bool.self, forKey: .isProminent) ?? false
        placement = try c.decodeIfPresent(ActionPlacementSlot.self, forKey: .placement) ?? .bottomDock
        submitHotkey = try c.decodeIfPresent(SendSubmitHotkey.self, forKey: .submitHotkey)
    }

    public func toQuickActButtonSpec() -> QuickActButtonSpec {
        let cmd: QuickActCommand
        let help: String
        switch kind {
        case .sendText:
            cmd = .sendText(payload, pressReturn: pressReturn)
            help = "向原窗口发送「\(payload)」\(pressReturn ? "并提交" : "")"
        case .openQuickInput:
            cmd = .openQuickInput
            help = "唤出快捷输入框，自定义文字直发原窗口"
        case .axClickButton:
            let target = payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? label : payload
            cmd = .axClickButton(target)
            help = "通过辅助功能在后台静默点击原窗控件「\(target)」"
        case .aiSilentAction:
            let goal = payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? label : payload
            cmd = .aiSilentAction(goal)
            help = "让 AI 读取后台控件树并静默执行：\(goal)"
        case .approveYes:
            cmd = .approveYes
            help = "向后台终端发送 y 并回车"
        case .interruptCtrlC:
            cmd = .interruptCtrlC
            help = "向后台窗口发送 Ctrl+C 中断任务"
        case .dockToEdge:
            cmd = .dockToEdge
            help = "将预览收起到屏幕边缘"
        case .toggleWindowZoom:
            cmd = .toggleWindowZoom
            help = "1.8× 大窗切换（Esc 或双击还原）"
        case .aiDiagnose:
            cmd = .aiDiagnose
            help = "将当前画面发给视觉 AI 研判并生成建议操作"
        case .openReplay:
            cmd = .openReplay
            help = "打开 60 秒时光回放轴"
        case .ocrFullFrame:
            cmd = .ocrFullFrame
            help = "识别并复制当前画面中的文字"
        case .ocrEyedropper:
            cmd = .ocrEyedropper
            help = "框选画面局部文字识别并复制"
        case .locateSource:
            cmd = .locateSource
            help = "跳转并置顶原应用窗口"
        case .mediaPlayPause:
            cmd = .mediaPlayPause
            help = "切换后台媒体播放或暂停"
        case .browserRefresh:
            cmd = .browserRefresh
            help = "后台静默刷新当前网页（不弹窗）"
        }

        return QuickActButtonSpec(
            id: "custom.\(id.uuidString)",
            label: label.isEmpty ? kind.displayName : label,
            symbol: symbol,
            command: cmd,
            isProminent: isProminent,
            tooltip: help,
            placement: placement
        )
    }
}

/// Persistent per-App override holding custom dock buttons, category override, automation adapter, and default watch rules.
public struct PerAppProfileConfig: Identifiable, Codable, Sendable, Equatable {
    public var id: String { bundleID.lowercased() }
    public var bundleID: String
    public var appName: String
    public var overrideProfile: AppContextProfile?
    public var useCustomButtons: Bool
    public var customButtons: [AppCustomActionSpec]
    public var defaultWatchConfig: WatchRuleConfig?
    public var silentPolicy: PerAppExecutionPolicy
    public var defaultSubmitHotkey: SendSubmitHotkey
    public var browserSilentRefreshEnabled: Bool
    public var normalizedInputAnchor: NormalizedPoint?
    public var quickPhrases: [String]
    public var recentComposeHistory: [String]
    public var sideRailDockMode: SideRailDockMode
    public var sideRailStyle: SideRailAttachmentStyle
    public var sideRailPinned: Bool
    public var sideRailTwoColumn: Bool
    public var updatedAt: Date

    public init(
        bundleID: String,
        appName: String,
        overrideProfile: AppContextProfile? = nil,
        useCustomButtons: Bool = false,
        customButtons: [AppCustomActionSpec] = [],
        defaultWatchConfig: WatchRuleConfig? = nil,
        silentPolicy: PerAppExecutionPolicy = .followGlobal,
        defaultSubmitHotkey: SendSubmitHotkey = .returnKey,
        browserSilentRefreshEnabled: Bool = true,
        normalizedInputAnchor: NormalizedPoint? = nil,
        quickPhrases: [String] = [],
        recentComposeHistory: [String] = [],
        sideRailDockMode: SideRailDockMode = .autoOpposite,
        sideRailStyle: SideRailAttachmentStyle = .outside,
        sideRailPinned: Bool = false,
        sideRailTwoColumn: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.overrideProfile = overrideProfile
        self.useCustomButtons = useCustomButtons
        self.customButtons = customButtons
        self.defaultWatchConfig = defaultWatchConfig
        self.silentPolicy = silentPolicy
        self.defaultSubmitHotkey = defaultSubmitHotkey
        self.browserSilentRefreshEnabled = browserSilentRefreshEnabled
        self.normalizedInputAnchor = normalizedInputAnchor
        self.quickPhrases = quickPhrases
        self.recentComposeHistory = recentComposeHistory
        self.sideRailDockMode = sideRailDockMode
        self.sideRailStyle = sideRailStyle
        self.sideRailPinned = sideRailPinned
        self.sideRailTwoColumn = sideRailTwoColumn
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? ""
        overrideProfile = try c.decodeIfPresent(AppContextProfile.self, forKey: .overrideProfile)
        useCustomButtons = try c.decodeIfPresent(Bool.self, forKey: .useCustomButtons) ?? false
        customButtons = try c.decodeIfPresent([AppCustomActionSpec].self, forKey: .customButtons) ?? []
        defaultWatchConfig = try c.decodeIfPresent(WatchRuleConfig.self, forKey: .defaultWatchConfig)
        silentPolicy = try c.decodeIfPresent(PerAppExecutionPolicy.self, forKey: .silentPolicy) ?? .followGlobal
        defaultSubmitHotkey = try c.decodeIfPresent(SendSubmitHotkey.self, forKey: .defaultSubmitHotkey) ?? .returnKey
        browserSilentRefreshEnabled = try c.decodeIfPresent(Bool.self, forKey: .browserSilentRefreshEnabled) ?? true
        normalizedInputAnchor = try c.decodeIfPresent(NormalizedPoint.self, forKey: .normalizedInputAnchor)
        quickPhrases = try c.decodeIfPresent([String].self, forKey: .quickPhrases) ?? []
        recentComposeHistory = try c.decodeIfPresent([String].self, forKey: .recentComposeHistory) ?? []
        sideRailDockMode = try c.decodeIfPresent(SideRailDockMode.self, forKey: .sideRailDockMode) ?? .autoOpposite
        sideRailStyle = try c.decodeIfPresent(SideRailAttachmentStyle.self, forKey: .sideRailStyle) ?? .outside
        sideRailPinned = try c.decodeIfPresent(Bool.self, forKey: .sideRailPinned) ?? false
        sideRailTwoColumn = try c.decodeIfPresent(Bool.self, forKey: .sideRailTwoColumn) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public mutating func recordComposePhrase(_ text: String, maxHistory: Int = 8) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentComposeHistory.removeAll { $0 == trimmed }
        recentComposeHistory.insert(trimmed, at: 0)
        if recentComposeHistory.count > max(1, maxHistory) {
            recentComposeHistory = Array(recentComposeHistory.prefix(max(1, maxHistory)))
        }
        updatedAt = Date()
    }
}

public enum DeliveryTier: String, Sendable, Equatable {
    case tier1AppleScript
    case tier1CLI
    case tier1SilentAX
    case tier1BackgroundEvent
    case tier2PeekAndReturn
    case tier2WindowRaise
    case localOCR
}

public enum RiskLevel: String, Sendable, Equatable {
    case safe
    case highRisk
}

public struct SafetyCheckResult: Sendable, Equatable {
    public let level: RiskLevel
    public let matchedRules: [String]
    public let reasonSummary: String

    public init(level: RiskLevel, matchedRules: [String], reasonSummary: String) {
        self.level = level
        self.matchedRules = matchedRules
        self.reasonSummary = reasonSummary
    }

    public static let safe = SafetyCheckResult(level: .safe, matchedRules: [], reasonSummary: "")
}

public enum QuickActDeliveryResult: Sendable, Equatable {
    case delivered(tier: DeliveryTier, message: String)
    case blockedHighRisk(SafetyCheckResult, pendingCommand: QuickActCommand)
    case needsAccessibilityPermission(actionSummary: String)
    case failed(String)
}

public enum RemoteSpecialKey: String, Codable, Sendable, CaseIterable {
    case escape
    case tab
    case up
    case down
    case left
    case right
    case returnKey
    case backspace
    case space
    case ctrlC
    case ctrlL
    case cmdA
    case cmdC
    case cmdV
    case cmdZ
    case browserBack
}

public enum RemotePointerOutcome: Sendable, Equatable {
    case delivered(String)
    case needsAccessibility
    case sourceOnOtherSpace
    case sourceMinimized
    case sourceUnavailable
    case outOfWindowFence
    case blockedByCoveringWindow
}
