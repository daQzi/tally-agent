import Foundation

public enum SceneSkillDomain: String, Codable, Sendable {
    case watch
    case listen
}

public struct SceneSkillQuickChip: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let actionKind: String

    public init(id: String, label: String, actionKind: String) {
        self.id = id
        self.label = label
        self.actionKind = actionKind
    }
}

public struct SceneSkillDescriptor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let domain: SceneSkillDomain
    public let badge: String
    public let summary: String
    public let watchPresetRaw: String?
    public let listenModeId: String?
    public let quickChips: [SceneSkillQuickChip]

    public init(
        id: String,
        name: String,
        domain: SceneSkillDomain,
        badge: String,
        summary: String,
        watchPresetRaw: String? = nil,
        listenModeId: String? = nil,
        quickChips: [SceneSkillQuickChip] = []
    ) {
        self.id = id
        self.name = name
        self.domain = domain
        self.badge = badge
        self.summary = summary
        self.watchPresetRaw = watchPresetRaw
        self.listenModeId = listenModeId
        self.quickChips = quickChips
    }
}

public struct SceneSkillRouteResult: Codable, Sendable, Equatable {
    public let watchSkillId: String
    public let watchSkillName: String
    public let listenSkillId: String
    public let listenSkillName: String
    public let categoryBadge: String
    public let isAutoMatched: Bool

    public var watchPreset: AIVisionStrategyPreset {
        AIVisionStrategyPreset(rawValue: watchSkillId) ?? .agentSupervisor
    }

    public init(
        watchSkillId: String,
        watchSkillName: String,
        listenSkillId: String,
        listenSkillName: String,
        categoryBadge: String,
        isAutoMatched: Bool = true
    ) {
        self.watchSkillId = watchSkillId
        self.watchSkillName = watchSkillName
        self.listenSkillId = listenSkillId
        self.listenSkillName = listenSkillName
        self.categoryBadge = categoryBadge
        self.isAutoMatched = isAutoMatched
    }
}

/// Unified App-Aware Scene Skill Router & Catalog shared by macOS and Android Companion.
public enum SceneSkillRegistry {
    private static let aiAgentIDEBundles: Set<String> = [
        "com.google.antigravity",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf",
        "com.trae.app"
    ]

    private static let meetingBundles: Set<String> = [
        "com.tencent.meeting",
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.cisco.webexmeetingsapp"
    ]

    private static let meetingTitleHints: [String] = [
        "腾讯会议", "tencent meeting", "zoom meeting", "feishu meeting",
        "飞书会议", "lark meeting", "google meet", "webex", "teams 会议"
    ]

    private static let aiAgentTitleHints: [String] = [
        "antigravity", "cursor", "claude code", "codex", "windsurf", "trae"
    ]

    private static let studyTitleHints: [String] = [
        "youtube", "bilibili", "coursera", "udemy", "panopto", "网课", "公开课", "lecture"
    ]

    public static func route(
        bundleID: String,
        appName: String,
        windowTitle: String,
        profile: AppContextProfile? = nil
    ) -> SceneSkillRouteResult {
        let resolvedProfile = profile ?? AppContextClassifier.classify(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle
        ).profile

        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hay = "\(lowerBundle) \(lowerApp) \(lowerTitle)"

        if meetingBundles.contains(lowerBundle)
            || meetingTitleHints.contains(where: { hay.contains($0) }) {
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.meetingScreen.rawValue,
                watchSkillName: AIVisionStrategyPreset.meetingScreen.displayName,
                listenSkillId: "meeting",
                listenSkillName: "会议纪要",
                categoryBadge: "音视频会议",
                isAutoMatched: true
            )
        }

        if aiAgentIDEBundles.contains(lowerBundle)
            || aiAgentTitleHints.contains(where: { hay.contains($0) }) {
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.agentSupervisor.rawValue,
                watchSkillName: AIVisionStrategyPreset.agentSupervisor.displayName,
                listenSkillId: "coding",
                listenSkillName: "编程排错",
                categoryBadge: "AI 编程 Agent IDE",
                isAutoMatched: true
            )
        }

        switch resolvedProfile {
        case .terminal:
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.agentSupervisor.rawValue,
                watchSkillName: AIVisionStrategyPreset.agentSupervisor.displayName,
                listenSkillId: "coding",
                listenSkillName: "编程排错",
                categoryBadge: "终端 / CLI Agent",
                isAutoMatched: true
            )
        case .ide:
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.buildMonitor.rawValue,
                watchSkillName: AIVisionStrategyPreset.buildMonitor.displayName,
                listenSkillId: "coding",
                listenSkillName: "编程排错",
                categoryBadge: "开发 IDE / 构建",
                isAutoMatched: true
            )
        case .chat:
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.messageTriage.rawValue,
                watchSkillName: AIVisionStrategyPreset.messageTriage.displayName,
                listenSkillId: "meeting",
                listenSkillName: "会议纪要",
                categoryBadge: "IM 聊天 / 审批",
                isAutoMatched: true
            )
        case .media:
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.custom.rawValue,
                watchSkillName: AIVisionStrategyPreset.custom.displayName,
                listenSkillId: "study",
                listenSkillName: "课程伴学",
                categoryBadge: "媒体 / 课程",
                isAutoMatched: true
            )
        case .browser:
            if studyTitleHints.contains(where: { lowerTitle.contains($0) }) {
                return SceneSkillRouteResult(
                    watchSkillId: AIVisionStrategyPreset.custom.rawValue,
                    watchSkillName: AIVisionStrategyPreset.custom.displayName,
                    listenSkillId: "study",
                    listenSkillName: "课程伴学",
                    categoryBadge: "网页课程",
                    isAutoMatched: true
                )
            }
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.custom.rawValue,
                watchSkillName: AIVisionStrategyPreset.custom.displayName,
                listenSkillId: "meeting",
                listenSkillName: "会议纪要",
                categoryBadge: "浏览器看板 / 网页",
                isAutoMatched: true
            )
        case .generic:
            return SceneSkillRouteResult(
                watchSkillId: AIVisionStrategyPreset.custom.rawValue,
                watchSkillName: AIVisionStrategyPreset.custom.displayName,
                listenSkillId: "meeting",
                listenSkillName: "会议纪要",
                categoryBadge: "通用窗口",
                isAutoMatched: true
            )
        }
    }

    public static func quickChipsForWatch(preset: AIVisionStrategyPreset) -> [SceneSkillQuickChip] {
        switch preset {
        case .agentSupervisor, .buildMonitor:
            return [
                SceneSkillQuickChip(id: "rule_confirm", label: "等待确认", actionKind: "rule_confirm"),
                SceneSkillQuickChip(id: "rule_error", label: "报错异常", actionKind: "rule_error"),
                SceneSkillQuickChip(id: "rule_idle", label: "静止完工", actionKind: "rule_idle"),
                SceneSkillQuickChip(id: "watch_diagnose", label: "AI 诊断一帧", actionKind: "watch_diagnose")
            ]
        case .messageTriage:
            return [
                SceneSkillQuickChip(id: "rule_confirm", label: "@我 / 待审批", actionKind: "rule_confirm"),
                SceneSkillQuickChip(id: "rule_error", label: "告警提及", actionKind: "rule_error"),
                SceneSkillQuickChip(id: "rule_idle", label: "安静摘要", actionKind: "rule_idle"),
                SceneSkillQuickChip(id: "watch_diagnose", label: "汇总未读一帧", actionKind: "watch_diagnose")
            ]
        case .meetingScreen:
            return [
                SceneSkillQuickChip(id: "rule_confirm", label: "画面关键词", actionKind: "rule_confirm"),
                SceneSkillQuickChip(id: "rule_idle", label: "翻页静置抓拍", actionKind: "rule_idle"),
                SceneSkillQuickChip(id: "watch_diagnose", label: "识屏总结当前页", actionKind: "watch_diagnose")
            ]
        case .custom:
            return [
                SceneSkillQuickChip(id: "rule_confirm", label: "等待确认", actionKind: "rule_confirm"),
                SceneSkillQuickChip(id: "rule_error", label: "报错异常", actionKind: "rule_error"),
                SceneSkillQuickChip(id: "rule_idle", label: "静止完工", actionKind: "rule_idle"),
                SceneSkillQuickChip(id: "watch_diagnose", label: "AI 诊断一帧", actionKind: "watch_diagnose")
            ]
        }
    }

    public static func quickChipsForListen(modeId: String) -> [SceneSkillQuickChip] {
        switch modeId {
        case "coding":
            return [
                SceneSkillQuickChip(id: "listen_explain", label: "看图解报错", actionKind: "listen_explain"),
                SceneSkillQuickChip(id: "listen_answer", label: "怎么排查", actionKind: "listen_answer"),
                SceneSkillQuickChip(id: "listen_catchup", label: "刚才漏了啥", actionKind: "listen_catchup"),
                SceneSkillQuickChip(id: "listen_followup", label: "建议反问", actionKind: "listen_followup"),
                SceneSkillQuickChip(id: "listen_summarize", label: "总结讨论", actionKind: "listen_summarize")
            ]
        case "study":
            return [
                SceneSkillQuickChip(id: "listen_explain", label: "解释屏幕概念", actionKind: "listen_explain"),
                SceneSkillQuickChip(id: "listen_catchup", label: "刚才讲了啥", actionKind: "listen_catchup"),
                SceneSkillQuickChip(id: "listen_summarize", label: "整理课堂笔记", actionKind: "listen_summarize")
            ]
        default:
            return [
                SceneSkillQuickChip(id: "listen_answer", label: "怎么回答", actionKind: "listen_answer"),
                SceneSkillQuickChip(id: "listen_explain", label: "帮我解释", actionKind: "listen_explain"),
                SceneSkillQuickChip(id: "listen_catchup", label: "刚才漏了啥", actionKind: "listen_catchup"),
                SceneSkillQuickChip(id: "listen_followup", label: "反问一句", actionKind: "listen_followup"),
                SceneSkillQuickChip(id: "listen_summarize", label: "总结会议", actionKind: "listen_summarize")
            ]
        }
    }

    public static func watchSkills() -> [SceneSkillDescriptor] {
        AIVisionStrategyPreset.allCases.map { preset in
            let badge: String
            switch preset {
            case .agentSupervisor: badge = "AI IDE / 终端"
            case .buildMonitor: badge = "Xcode / CI"
            case .messageTriage: badge = "企微 / 飞书 / 微信"
            case .meetingScreen: badge = "会议共享屏"
            case .custom: badge = "自然语言自定义"
            }
            return SceneSkillDescriptor(
                id: preset.rawValue,
                name: preset.displayName,
                domain: .watch,
                badge: badge,
                summary: preset.subtitle,
                watchPresetRaw: preset.rawValue,
                quickChips: quickChipsForWatch(preset: preset)
            )
        }
    }

    public static func listenSkills(
        customModes: [ListenModePreset] = [],
        localSkills: [LocalSkillItem] = []
    ) -> [SceneSkillDescriptor] {
        let baseModes = (ListenModePreset.builtInPresets + customModes).map { mode in
            let badge: String
            switch mode.id {
            case "coding": badge = "IDE / 终端"
            case "meeting": badge = "通用会议"
            case "interview": badge = "技术面试"
            case "sales": badge = "客户沟通"
            case "study": badge = "课程伴学"
            default: badge = mode.isBuiltIn ? "内置技能" : "自定义模式"
            }
            let summary = String(mode.systemPrompt.prefix(72))
            return SceneSkillDescriptor(
                id: mode.id,
                name: mode.name,
                domain: .listen,
                badge: badge,
                summary: summary,
                listenModeId: mode.id,
                quickChips: quickChipsForListen(modeId: mode.id)
            )
        }
        return baseModes
    }
}
