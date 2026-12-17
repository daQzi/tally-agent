import Foundation

/// Preset strategy templates for opt-in AI Visual Watch Sentinel.
public enum AIVisionStrategyPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case agentSupervisor
    case buildMonitor
    case messageTriage
    case meetingScreen
    case custom

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AIVisionStrategyPreset(rawValue: raw) ?? .agentSupervisor
    }

    public var displayName: String {
        switch self {
        case .agentSupervisor:
            return "AI 编程 Agent 托管"
        case .buildMonitor:
            return "构建 / 测试监工"
        case .messageTriage:
            return "消息 / 审批值守"
        case .meetingScreen:
            return "会议共享屏追踪"
        case .custom:
            return "自定义策略"
        }
    }

    public var subtitle: String {
        switch self {
        case .agentSupervisor:
            return "监控 Antigravity / Claude Code / Codex / Cursor 等工具是否等待确认、报错或阶段完工"
        case .buildMonitor:
            return "监控编译、单测、部署日志成败，失败时自动定位原因并给出处理建议"
        case .messageTriage:
            return "监控飞书、企业微信、微信、工单审批页面是否出现 @我、待审批或重要回复"
        case .meetingScreen:
            return "追踪会议共享屏幕中的 PPT 翻页、架构图变化与关键结论"
        case .custom:
            return "完全按你输入的自然语言条件来判断何时提醒并给出依据"
        }
    }

    public var defaultPrompt: String {
        switch self {
        case .agentSupervisor:
            return "监控当前窗口中的 AI 编程 Agent（如 Antigravity、Claude Code、Codex、Cursor 或终端任务）。重点判断：1) 是否正在等待人工确认授权（例如 y/n、Allow、Approve）；2) 是否报错中断；3) 是否已经完成本轮输出。仅在确实需要用户关注或决策时告警，简要列出关键证据与建议操作步骤，引导用户回到原窗口或远程控制处理。"
        case .buildMonitor:
            return "监控当前窗口的编译、测试或流水线执行状态。仅当构建失败、用例报错或整个任务完成时告警；报错时简要总结根因、涉事文件/日志线索及建议排查步骤，引导用户回到原窗口或远程控制处理。"
        case .messageTriage:
            return "监控当前窗口中的聊天、工单或审批界面。仅在出现新的 @提及、需要本人审批/回复的请求或重要状态变更时提醒，提炼发送人、核心诉求与处理建议，引导用户回到原窗口或远程控制处理。"
        case .meetingScreen:
            return "监控当前会议或演示窗口的共享画面。仅在发生关键 PPT 翻页、新图表/架构图出现或结论/指标更新时提醒，用 1~3 句精炼概括当前页核心信息，无需打扰时保持沉默。"
        case .custom:
            return "分析当前窗口画面是否满足用户指定的盯屏关注条件；若无需打扰用户则保持沉默（shouldAlert = false），否则简洁总结关键证据与下一步建议。"
        }
    }
}

/// Frequency / gating policy preventing excessive token spend during AI visual watch.
public enum AIVisionTriggerPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case onChangeSettled
    case onRuleOrErrorOnly
    case intervalWhenChanged

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onChangeSettled:
            return "变化后静止触发（最省 Token）"
        case .onRuleOrErrorOnly:
            return "仅本地报错/告警触发（极省 Token）"
        case .intervalWhenChanged:
            return "低频定时巡检（有变化才调）"
        }
    }

    public var summary: String {
        switch self {
        case .onChangeSettled:
            return "仅在画面明显变化后停顿输出时才调用 1 次 AI 研判，滚动/持续输出期间绝不频繁请求"
        case .onRuleOrErrorOnly:
            return "平时 0 Token；仅在本地免费规则命中待确认/报错/关键词时，请 AI 深入解读并给出操作按钮"
        case .intervalWhenChanged:
            return "按设定的最小间隔定期检查，若画面与上次完全一致则直接跳过，绝不重复烧 Token"
        }
    }
}

/// Per-pin AI visual sentinel configuration (default OFF).
public struct AIVisionWatchConfig: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var strategyPreset: AIVisionStrategyPreset
    public var customPrompt: String
    public var triggerPolicy: AIVisionTriggerPolicy
    public var minIntervalSeconds: Int
    public var maxCallsPerHour: Int
    public var changeThresholdMAD: Double

    public init(
        isEnabled: Bool = false,
        strategyPreset: AIVisionStrategyPreset = .agentSupervisor,
        customPrompt: String = "",
        triggerPolicy: AIVisionTriggerPolicy = .onChangeSettled,
        minIntervalSeconds: Int = 30,
        maxCallsPerHour: Int = 30,
        changeThresholdMAD: Double = 0.015
    ) {
        self.isEnabled = isEnabled
        self.strategyPreset = strategyPreset
        self.customPrompt = customPrompt
        self.triggerPolicy = triggerPolicy
        self.minIntervalSeconds = min(max(minIntervalSeconds, 10), 300)
        self.maxCallsPerHour = min(max(maxCallsPerHour, 5), 240)
        self.changeThresholdMAD = min(max(changeThresholdMAD, 0.002), 0.25)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        strategyPreset = try c.decodeIfPresent(AIVisionStrategyPreset.self, forKey: .strategyPreset) ?? .agentSupervisor
        customPrompt = try c.decodeIfPresent(String.self, forKey: .customPrompt) ?? ""
        triggerPolicy = try c.decodeIfPresent(AIVisionTriggerPolicy.self, forKey: .triggerPolicy) ?? .onChangeSettled
        let rawInterval = try c.decodeIfPresent(Int.self, forKey: .minIntervalSeconds) ?? 30
        minIntervalSeconds = min(max(rawInterval, 10), 300)
        let rawCap = try c.decodeIfPresent(Int.self, forKey: .maxCallsPerHour) ?? 30
        maxCallsPerHour = min(max(rawCap, 5), 240)
        let rawMAD = try c.decodeIfPresent(Double.self, forKey: .changeThresholdMAD) ?? 0.015
        changeThresholdMAD = min(max(rawMAD, 0.002), 0.25)
    }

    public var effectiveInstruction: String {
        let trimmed = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return strategyPreset.defaultPrompt
        }
        if strategyPreset == .custom {
            return trimmed
        }
        return "\(strategyPreset.defaultPrompt)\n\n用户额外补充要求：\(trimmed)"
    }
}

public enum AIWatchActionKind: String, Codable, Sendable, Equatable {
    case sendText
    case interruptCtrlC
    case axClickButton
    case browserRefresh
    case locateSource
}

public enum AIWatchActionStyle: String, Codable, Sendable, Equatable {
    case primary
    case destructive
    case secondary
}

public struct AIWatchSuggestedAction: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var label: String
    public var kind: AIWatchActionKind
    public var payload: String
    public var pressReturn: Bool
    public var style: AIWatchActionStyle

    public init(
        id: UUID = UUID(),
        label: String,
        kind: AIWatchActionKind,
        payload: String = "",
        pressReturn: Bool = true,
        style: AIWatchActionStyle = .secondary
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.payload = payload
        self.pressReturn = pressReturn
        self.style = style
    }
}

public enum AIWatchAlertComplexity: String, Codable, Sendable, Equatable {
    case simple
    case complex
}

public struct AIVisionWatchDecision: Codable, Sendable, Equatable {
    public var shouldAlert: Bool
    public var severity: WatchAlertSeverity
    public var headline: String
    public var summary: String
    public var complexity: AIWatchAlertComplexity
    public var needsQuickInput: Bool
    public var taskCompleted: Bool
    public var suggestedActions: [AIWatchSuggestedAction]

    public init(
        shouldAlert: Bool,
        severity: WatchAlertSeverity = .info,
        headline: String,
        summary: String,
        complexity: AIWatchAlertComplexity = .simple,
        needsQuickInput: Bool = false,
        taskCompleted: Bool = false,
        suggestedActions: [AIWatchSuggestedAction] = []
    ) {
        self.shouldAlert = shouldAlert
        self.severity = severity
        self.headline = headline
        self.summary = summary
        self.complexity = complexity
        self.needsQuickInput = needsQuickInput
        self.taskCompleted = taskCompleted
        self.suggestedActions = Array(suggestedActions.prefix(4))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shouldAlert = try c.decodeIfPresent(Bool.self, forKey: .shouldAlert) ?? false
        severity = try c.decodeIfPresent(WatchAlertSeverity.self, forKey: .severity) ?? .info
        headline = try c.decodeIfPresent(String.self, forKey: .headline) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        complexity = try c.decodeIfPresent(AIWatchAlertComplexity.self, forKey: .complexity) ?? .simple
        needsQuickInput = try c.decodeIfPresent(Bool.self, forKey: .needsQuickInput) ?? false
        taskCompleted = try c.decodeIfPresent(Bool.self, forKey: .taskCompleted) ?? false
        suggestedActions = Array((try c.decodeIfPresent([AIWatchSuggestedAction].self, forKey: .suggestedActions) ?? []).prefix(4))
    }
}

public enum AIVisionTriggerSource: Sendable, Equatable {
    case changeSettled
    case localRuleAlert
    case periodicTick
    case manual
}

public enum AIVisionGateDecision: Sendable, Equatable {
    case allow
    case skippedDisabled
    case skippedPolicyMismatch
    case skippedCooldown(remainingSeconds: Int)
    case skippedHourlyBudgetReached(used: Int, cap: Int)
    case skippedUnchangedFrame(mad: Double)
}

/// Sliding-window anti-token-burn governor enforcing policy matching, minimum cooldown,
/// hourly invocation cap, and L1 `64x64` visual deduplication against the last analyzed frame.
public struct AIVisionBudgetGovernor: Sendable {
    public private(set) var callTimestamps: [Date] = []
    public private(set) var lastCallAt: Date?
    public private(set) var lastAnalyzedLuma: [UInt8]?

    public init() {}

    public mutating func pruneExpired(now: Date) {
        let cutoff = now.addingTimeInterval(-3600)
        callTimestamps.removeAll { $0 < cutoff }
    }

    public func callsInLastHour(at now: Date) -> Int {
        let cutoff = now.addingTimeInterval(-3600)
        return callTimestamps.count(where: { $0 >= cutoff })
    }

    public mutating func evaluateGate(
        config: AIVisionWatchConfig,
        triggerSource: AIVisionTriggerSource,
        currentLuma: [UInt8]?,
        now: Date
    ) -> AIVisionGateDecision {
        pruneExpired(now: now)

        if triggerSource == .manual {
            return .allow
        }

        guard config.isEnabled else {
            return .skippedDisabled
        }

        switch (config.triggerPolicy, triggerSource) {
        case (.onChangeSettled, .changeSettled),
             (.onRuleOrErrorOnly, .localRuleAlert),
             (.intervalWhenChanged, .periodicTick):
            break
        default:
            return .skippedPolicyMismatch
        }

        if let lastCallAt {
            let elapsed = now.timeIntervalSince(lastCallAt)
            let cooldown = TimeInterval(config.minIntervalSeconds)
            if elapsed < cooldown {
                let remaining = max(1, Int(ceil(cooldown - elapsed)))
                return .skippedCooldown(remainingSeconds: remaining)
            }
        }

        let used = callsInLastHour(at: now)
        if used >= config.maxCallsPerHour {
            return .skippedHourlyBudgetReached(used: used, cap: config.maxCallsPerHour)
        }

        if triggerSource != .localRuleAlert,
           let lastAnalyzedLuma,
           let currentLuma {
            let globalMAD = FramePixelMetrics.computeMAD(previous: lastAnalyzedLuma, current: currentLuma)
            let blockMAD = FramePixelMetrics.computeMaxBlockMAD(previous: lastAnalyzedLuma, current: currentLuma)
            let effectiveMAD = max(globalMAD, blockMAD * 0.22)
            if effectiveMAD < config.changeThresholdMAD {
                return .skippedUnchangedFrame(mad: effectiveMAD)
            }
        }

        return .allow
    }

    public mutating func recordCall(at now: Date, luma: [UInt8]?) {
        pruneExpired(now: now)
        callTimestamps.append(now)
        lastCallAt = now
        if let luma {
            lastAnalyzedLuma = luma
        }
    }
}

public enum AIVisionAnalysisParser {
    private struct RawAction: Decodable {
        var label: String?
        var kind: String?
        var payload: String?
        var pressReturn: Bool?
        var style: String?
    }

    private struct RawDecision: Decodable {
        var shouldAlert: Bool?
        var taskCompleted: Bool?
        var severity: String?
        var headline: String?
        var summary: String?
        var complexity: String?
        var needsQuickInput: Bool?
        var suggestedActions: [RawAction]?
    }

    public static func parse(rawResponse: String, defaultHeadline: String) -> AIVisionWatchDecision? {
        let stripped = stripMarkdownFences(rawResponse)
        guard let jsonString = extractOutermostJSONObject(in: stripped),
              let data = jsonString.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawDecision.self, from: data)
        else {
            return nil
        }

        let shouldAlert = raw.shouldAlert ?? false
        let severity = parseSeverity(raw.severity)
        let cleanHeadline = (raw.headline ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let headline = cleanHeadline.isEmpty ? defaultHeadline : String(cleanHeadline.prefix(80))
        let summary = (raw.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let actions: [AIWatchSuggestedAction] = (raw.suggestedActions ?? []).prefix(4).compactMap { item in
            let label = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return nil }
            let kind = parseActionKind(item.kind)
            let style = parseActionStyle(item.style)
            let payload = (item.payload ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return AIWatchSuggestedAction(
                label: String(label.prefix(24)),
                kind: kind,
                payload: payload,
                pressReturn: item.pressReturn ?? true,
                style: style
            )
        }

        let complexity: AIWatchAlertComplexity = {
            let rawComp = (raw.complexity ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if rawComp == "complex" {
                return .complex
            }
            if rawComp == "simple" {
                return .simple
            }
            if severity == .critical && (actions.isEmpty || actions.allSatisfy { $0.kind == .locateSource }) {
                return .complex
            }
            return .simple
        }()

        return AIVisionWatchDecision(
            shouldAlert: shouldAlert,
            severity: severity,
            headline: headline,
            summary: summary,
            complexity: complexity,
            needsQuickInput: raw.needsQuickInput ?? false,
            taskCompleted: raw.taskCompleted == true && raw.needsQuickInput != true && severity != .critical && severity != .warning,
            suggestedActions: actions
        )
    }

    private static func stripMarkdownFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let closing = text.range(of: "```", options: .backwards) {
                text = String(text[..<closing.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractOutermostJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start <= end
        else {
            return nil
        }
        return String(text[start...end])
    }

    private static func parseSeverity(_ raw: String?) -> WatchAlertSeverity {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "critical", "error", "danger": return .critical
        case "warning", "warn": return .warning
        case "success", "ok", "done": return .success
        default: return .info
        }
    }

    private static func parseActionKind(_ raw: String?) -> AIWatchActionKind {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sendtext", "send_text", "text", "command": return .sendText
        case "interruptctrlc", "interrupt_ctrl_c", "ctrlc", "ctrl_c": return .interruptCtrlC
        case "axclickbutton", "ax_click_button", "click", "button": return .axClickButton
        case "browserrefresh", "browser_refresh", "refresh", "reload": return .browserRefresh
        default: return .locateSource
        }
    }

    private static func parseActionStyle(_ raw: String?) -> AIWatchActionStyle {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "primary": return .primary
        case "destructive", "danger": return .destructive
        default: return .secondary
        }
    }
}
