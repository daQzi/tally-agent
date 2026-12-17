import Foundation

public enum PinDisplayMode: String, Codable, Sendable, CaseIterable {
    case canvas
    case edgeDocked
    case kpiChip
    case clothesline
}

public enum EdgeDockSide: String, Codable, Sendable, CaseIterable {
    case right
    case left
}

public enum WatchAlertNotificationPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case redDotOnly
    case autoExpandOnCritical
    case autoExpandAll

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .redDotOnly: return "仅小红点 + 边框微光（推荐）"
        case .autoExpandOnCritical: return "严重报错自动展开盯屏窗"
        case .autoExpandAll: return "所有建议自动展开盯屏窗"
        }
    }

    public var subtitle: String {
        switch self {
        case .redDotOnly: return "原画面 0 遮挡，底栏、胶囊与贴边亮红点提示，绝不抢焦点"
        case .autoExpandOnCritical: return "普通建议亮红点，遇到 Error / 阻塞确认自动弹出盯屏窗"
        case .autoExpandAll: return "触发规则或 AI 建议时直接展开盯屏总控窗处理"
        }
    }
}

public enum WatchHubScope: Equatable, Hashable, Sendable {
    case all
    case pin(UUID)
}

public enum WatchHubCoordinatorLogic {
    public static func nextVisibilityAndScopeOnPinDockTap(
        isDrawerVisible: Bool,
        isDrawerMinimized: Bool,
        currentScope: WatchHubScope,
        tappedPinID: UUID
    ) -> (visible: Bool, minimized: Bool, scope: WatchHubScope) {
        let target = WatchHubScope.pin(tappedPinID)
        if isDrawerVisible && !isDrawerMinimized && currentScope == target {
            return (false, false, target)
        }
        return (true, false, target)
    }

    public static func shouldAutoExpandDrawer(
        policy: WatchAlertNotificationPolicy,
        severity: WatchAlertSeverity
    ) -> Bool {
        switch policy {
        case .redDotOnly: return false
        case .autoExpandOnCritical: return severity == .critical
        case .autoExpandAll: return true
        }
    }

    public static func resolveExclusiveMicOwner(
        sessions: [UUID],
        requestedOwner: UUID
    ) -> [UUID: Bool] {
        var result: [UUID: Bool] = [:]
        for id in sessions {
            result[id] = (id == requestedOwner)
        }
        return result
    }
}

public enum WatchAlertPresentationMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case screenToastCard
    case popPinWindow
    case silentBadgeOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .screenToastCard: return "红点微光提醒（默认推荐）"
        case .popPinWindow: return "自动弹出预览（已贴边时恢复显示）"
        case .silentBadgeOnly: return "仅静默红点徽章"
        }
    }
}

public enum WatchRuleKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case awaitingConfirmation
    case errorAnomaly
    case numericOrKeyword
    case idleCompletion
    case aiVision

    public var id: String { rawValue }
}

public enum NumericComparator: String, Codable, Sendable, CaseIterable {
    case greaterThan = ">"
    case lessThan = "<"
    case greaterOrEqual = ">="
    case lessOrEqual = "<="
}

/// 直观的 AI 盯屏巡检频率档位，取代冷却秒数、每小时上限与静止时长等工程步进器
public enum WatchPacePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case eco
    case balanced
    case realtime

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .eco: return L10n.tr("watch.pace.power_saver", default: "省流")
        case .balanced: return L10n.tr("watch.pace.balanced", default: "标准推荐")
        case .realtime: return L10n.tr("watch.pace.realtime", default: "高频实时")
        }
    }

    public var summary: String {
        switch self {
        case .eco: return "约 45 秒冷却 · 上限 30 次/小时 · 静止 20 秒判定"
        case .balanced: return "约 20 秒冷却 · 上限 60 次/小时 · 静止 12 秒判定"
        case .realtime: return "约 10 秒冷却 · 上限 120 次/小时 · 静止 8 秒判定"
        }
    }

    public var minIntervalSeconds: Int {
        switch self {
        case .eco: return 45
        case .balanced: return 20
        case .realtime: return 10
        }
    }

    public var maxCallsPerHour: Int {
        switch self {
        case .eco: return 30
        case .balanced: return 60
        case .realtime: return 120
        }
    }

    public var idleCompletionSeconds: TimeInterval {
        switch self {
        case .eco: return 20
        case .balanced: return 12
        case .realtime: return 10
        }
    }

    public static func matching(minIntervalSeconds: Int, maxCallsPerHour: Int) -> WatchPacePreset {
        if minIntervalSeconds >= 35 || maxCallsPerHour <= 35 { return .eco }
        if minIntervalSeconds <= 12 || maxCallsPerHour >= 90 { return .realtime }
        return .balanced
    }
}

public struct WatchRuleConfig: Codable, Sendable, Equatable {
    public var awaitingConfirmationEnabled: Bool
    public var errorAnomalyEnabled: Bool
    public var redPixelThreshold: Double
    public var numericOrKeywordEnabled: Bool
    public var keyword: String
    public var numericThreshold: Double?
    public var numericComparator: NumericComparator
    public var idleCompletionEnabled: Bool
    public var idleCompletionSeconds: TimeInterval
    public var cooldownSeconds: TimeInterval
    public var ttsEnabled: Bool
    public var webhookEnabled: Bool
    public var kpiLabel: String
    public var aiVision: AIVisionWatchConfig
    public var notificationPolicy: WatchAlertNotificationPolicy
    public var soundAlertEnabled: Bool
    public var keepDockBadgeVisibleWhenUnread: Bool

    public init(
        awaitingConfirmationEnabled: Bool = false,
        errorAnomalyEnabled: Bool = false,
        redPixelThreshold: Double = 0.08,
        numericOrKeywordEnabled: Bool = false,
        keyword: String = "",
        numericThreshold: Double? = nil,
        numericComparator: NumericComparator = .greaterThan,
        idleCompletionEnabled: Bool = false,
        idleCompletionSeconds: TimeInterval = 15.0,
        cooldownSeconds: TimeInterval = 20.0,
        ttsEnabled: Bool = true,
        webhookEnabled: Bool = false,
        kpiLabel: String = "",
        aiVision: AIVisionWatchConfig = AIVisionWatchConfig(),
        notificationPolicy: WatchAlertNotificationPolicy = .redDotOnly,
        soundAlertEnabled: Bool = true,
        keepDockBadgeVisibleWhenUnread: Bool = true
    ) {
        self.awaitingConfirmationEnabled = awaitingConfirmationEnabled
        self.errorAnomalyEnabled = errorAnomalyEnabled
        self.redPixelThreshold = redPixelThreshold
        self.numericOrKeywordEnabled = numericOrKeywordEnabled
        self.keyword = keyword
        self.numericThreshold = numericThreshold
        self.numericComparator = numericComparator
        self.idleCompletionEnabled = idleCompletionEnabled
        self.idleCompletionSeconds = idleCompletionSeconds
        self.cooldownSeconds = cooldownSeconds
        self.ttsEnabled = ttsEnabled
        self.webhookEnabled = webhookEnabled
        self.kpiLabel = kpiLabel
        self.aiVision = aiVision
        self.notificationPolicy = notificationPolicy
        self.soundAlertEnabled = soundAlertEnabled
        self.keepDockBadgeVisibleWhenUnread = keepDockBadgeVisibleWhenUnread
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        awaitingConfirmationEnabled = try c.decodeIfPresent(Bool.self, forKey: .awaitingConfirmationEnabled) ?? false
        errorAnomalyEnabled = try c.decodeIfPresent(Bool.self, forKey: .errorAnomalyEnabled) ?? false
        redPixelThreshold = try c.decodeIfPresent(Double.self, forKey: .redPixelThreshold) ?? 0.08
        numericOrKeywordEnabled = try c.decodeIfPresent(Bool.self, forKey: .numericOrKeywordEnabled) ?? false
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword) ?? ""
        numericThreshold = try c.decodeIfPresent(Double.self, forKey: .numericThreshold)
        numericComparator = try c.decodeIfPresent(NumericComparator.self, forKey: .numericComparator) ?? .greaterThan
        idleCompletionEnabled = try c.decodeIfPresent(Bool.self, forKey: .idleCompletionEnabled) ?? false
        idleCompletionSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .idleCompletionSeconds) ?? 15.0
        cooldownSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .cooldownSeconds) ?? 20.0
        ttsEnabled = try c.decodeIfPresent(Bool.self, forKey: .ttsEnabled) ?? true
        webhookEnabled = try c.decodeIfPresent(Bool.self, forKey: .webhookEnabled) ?? false
        kpiLabel = try c.decodeIfPresent(String.self, forKey: .kpiLabel) ?? ""
        aiVision = try c.decodeIfPresent(AIVisionWatchConfig.self, forKey: .aiVision) ?? AIVisionWatchConfig()
        notificationPolicy = try c.decodeIfPresent(WatchAlertNotificationPolicy.self, forKey: .notificationPolicy) ?? .redDotOnly
        soundAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundAlertEnabled) ?? true
        keepDockBadgeVisibleWhenUnread = try c.decodeIfPresent(Bool.self, forKey: .keepDockBadgeVisibleWhenUnread) ?? true
    }

    public var hasAnyActiveRule: Bool {
        awaitingConfirmationEnabled || errorAnomalyEnabled || numericOrKeywordEnabled || idleCompletionEnabled || aiVision.isEnabled
    }

    public mutating func enableLocalDefaults() {
        aiVision.isEnabled = false
        guard !hasAnyActiveRule else { return }
        numericOrKeywordEnabled = !keyword.isEmpty || numericThreshold != nil
        awaitingConfirmationEnabled = !numericOrKeywordEnabled
        errorAnomalyEnabled = !numericOrKeywordEnabled
    }
}

public enum WatchAlertSeverity: String, Codable, Sendable {
    case info
    case warning
    case critical
    case success
}

public struct WatchAlertEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let pinID: UUID
    public let pinTitle: String
    public let ruleKind: WatchRuleKind
    public let severity: WatchAlertSeverity
    public let headline: String
    public let ocrExcerpt: String
    public let detectedValue: Double?
    public let triggeredAt: Date
    public var snapshotID: UUID?
    public var aiSummary: String?
    public var markdownBody: String?
    public var complexity: AIWatchAlertComplexity
    public var needsQuickInput: Bool
    public var taskCompleted: Bool
    public var aiSuggestedActions: [AIWatchSuggestedAction]

    public var dedupFingerprint: String {
        let normalizedHeadline = headline.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawDetail = (aiSummary?.isEmpty == false ? aiSummary! : ocrExcerpt)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return "\(ruleKind.rawValue)|\(normalizedHeadline)|\(String(rawDetail.prefix(60)))"
    }

    public init(
        id: UUID = UUID(),
        pinID: UUID,
        pinTitle: String,
        ruleKind: WatchRuleKind,
        severity: WatchAlertSeverity,
        headline: String,
        ocrExcerpt: String,
        detectedValue: Double? = nil,
        triggeredAt: Date = Date(),
        snapshotID: UUID? = nil,
        aiSummary: String? = nil,
        markdownBody: String? = nil,
        complexity: AIWatchAlertComplexity = .simple,
        needsQuickInput: Bool = false,
        taskCompleted: Bool = false,
        aiSuggestedActions: [AIWatchSuggestedAction] = []
    ) {
        self.id = id
        self.pinID = pinID
        self.pinTitle = pinTitle
        self.ruleKind = ruleKind
        self.severity = severity
        self.headline = headline
        self.ocrExcerpt = ocrExcerpt
        self.detectedValue = detectedValue
        self.triggeredAt = triggeredAt
        self.snapshotID = snapshotID
        self.aiSummary = aiSummary
        self.markdownBody = markdownBody
        self.complexity = complexity
        self.needsQuickInput = needsQuickInput
        self.taskCompleted = taskCompleted
        self.aiSuggestedActions = aiSuggestedActions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        pinID = try c.decode(UUID.self, forKey: .pinID)
        pinTitle = try c.decode(String.self, forKey: .pinTitle)
        ruleKind = try c.decode(WatchRuleKind.self, forKey: .ruleKind)
        severity = try c.decode(WatchAlertSeverity.self, forKey: .severity)
        headline = try c.decode(String.self, forKey: .headline)
        ocrExcerpt = try c.decode(String.self, forKey: .ocrExcerpt)
        detectedValue = try c.decodeIfPresent(Double.self, forKey: .detectedValue)
        triggeredAt = try c.decode(Date.self, forKey: .triggeredAt)
        snapshotID = try c.decodeIfPresent(UUID.self, forKey: .snapshotID)
        aiSummary = try c.decodeIfPresent(String.self, forKey: .aiSummary)
        markdownBody = try c.decodeIfPresent(String.self, forKey: .markdownBody)
        complexity = try c.decodeIfPresent(AIWatchAlertComplexity.self, forKey: .complexity) ?? .simple
        needsQuickInput = try c.decodeIfPresent(Bool.self, forKey: .needsQuickInput) ?? false
        taskCompleted = try c.decodeIfPresent(Bool.self, forKey: .taskCompleted) ?? false
        aiSuggestedActions = try c.decodeIfPresent([AIWatchSuggestedAction].self, forKey: .aiSuggestedActions) ?? []
    }
}

public struct AutoSnapEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let pinID: UUID
    public let ruleKind: WatchRuleKind
    public let severity: WatchAlertSeverity
    public let headline: String
    public let ocrExcerpt: String
    public let imageFilename: String
    public let capturedAt: Date

    public init(
        id: UUID = UUID(),
        pinID: UUID,
        ruleKind: WatchRuleKind,
        severity: WatchAlertSeverity,
        headline: String,
        ocrExcerpt: String,
        imageFilename: String,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.pinID = pinID
        self.ruleKind = ruleKind
        self.severity = severity
        self.headline = headline
        self.ocrExcerpt = ocrExcerpt
        self.imageFilename = imageFilename
        self.capturedAt = capturedAt
    }
}

public enum KPIState: String, Codable, Sendable {
    case neutral
    case positive
    case alert
}

public struct KPIChipReading: Codable, Sendable, Equatable {
    public var displayText: String
    public var numericValue: Double?
    public var state: KPIState
    public var updatedAt: Date

    public init(
        displayText: String,
        numericValue: Double? = nil,
        state: KPIState = .neutral,
        updatedAt: Date = Date()
    ) {
        self.displayText = displayText
        self.numericValue = numericValue
        self.state = state
        self.updatedAt = updatedAt
    }

    /// Compares semantic KPI content while ignoring timestamp churn.
    public func isSemanticallyEqual(to other: KPIChipReading?) -> Bool {
        guard let other else { return false }
        return displayText == other.displayText &&
            numericValue == other.numericValue &&
            state == other.state
    }
}

public enum WebhookProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case disabled
    case feishu
    case wecom
    case bark
    case telegram
    case ntfy
    case genericJSON

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: return "不启用"
        case .feishu: return "飞书机器人"
        case .wecom: return "企业微信机器人"
        case .bark: return "Bark (iOS)"
        case .telegram: return "Telegram 机器人"
        case .ntfy: return "ntfy 推送"
        case .genericJSON: return "通用 JSON Webhook"
        }
    }
}

public struct WebhookConfig: Codable, Sendable, Equatable {
    public var provider: WebhookProviderKind
    public var endpointURL: String
    public var telegramChatID: String
    public var shortcutsName: String
    public var companionDeepLinkMode: CompanionDeepLinkMode

    private enum CodingKeys: String, CodingKey {
        case provider
        case endpointURL
        case telegramChatID
        case shortcutsName
        case companionDeepLinkMode
    }

    public init(
        provider: WebhookProviderKind = .disabled,
        endpointURL: String = "",
        telegramChatID: String = "",
        shortcutsName: String = "",
        companionDeepLinkMode: CompanionDeepLinkMode = .pinOnly
    ) {
        self.provider = provider
        self.endpointURL = endpointURL
        self.telegramChatID = telegramChatID
        self.shortcutsName = shortcutsName
        self.companionDeepLinkMode = companionDeepLinkMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(WebhookProviderKind.self, forKey: .provider) ?? .disabled
        endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL) ?? ""
        telegramChatID = try c.decodeIfPresent(String.self, forKey: .telegramChatID) ?? ""
        shortcutsName = try c.decodeIfPresent(String.self, forKey: .shortcutsName) ?? ""
        companionDeepLinkMode = try c.decodeIfPresent(String.self, forKey: .companionDeepLinkMode)
            .flatMap(CompanionDeepLinkMode.init(rawValue:)) ?? .pinOnly
    }
}
