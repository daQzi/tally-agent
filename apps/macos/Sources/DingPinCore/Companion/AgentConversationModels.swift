import Foundation

/// AI 对话执行引擎通道：
/// - `fast`: 极速快答（零 MCP 工具注入、轻量快速模型，专攻面试/听会 1 秒起答）
/// - `agentMCP`: 智能体（结合盯屏与听会上下文，按场景加载 `SKILL.md` 并按需调用外部 MCP 工具）
public enum AgentExecutionLane: String, Codable, Sendable, CaseIterable, Identifiable {
    case fast
    case agentMCP = "agent_mcp"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fast: return "极速快答"
        case .agentMCP: return "智能体"
        }
    }

    public var badgeLabel: String {
        switch self {
        case .fast: return "⚡ 极速快答"
        case .agentMCP: return "✦ 智能体"
        }
    }

    public var shortDescription: String {
        switch self {
        case .fast:
            return "零工具注入，首选轻量快速模型与首行先出流式结构，适合面试/听会 1 秒起答"
        case .agentMCP:
            return "结合盯屏画面与听会上下文，按场景加载 SKILL.md 并按需调用 MCP 工具"
        }
    }
}

public enum AgentStreamEvent: Sendable, Equatable {
    case textDelta(String)
    case toolStart(name: String, argsPreview: String)
    case toolEnd(name: String, resultPreview: String, isError: Bool)
    case notice(String)
}

public enum AgentMessageRole: String, Codable, Sendable {
    case user
    case assistant
    case toolTrace = "tool_trace"
    case systemError = "system_error"
    case watchEvent = "watch_event"
}

public enum AgentRecoveryActionKind: String, Codable, Sendable {
    case openModelSettings
    case openScreenPermission
    case captureFreshFrame
    case retryFastLane
}

public struct AgentErrorRecovery: Codable, Sendable, Equatable {
    public var summary: String
    public var primaryActionLabel: String
    public var actionKind: AgentRecoveryActionKind
    public var secondaryActionLabel: String?
    public var secondaryActionKind: AgentRecoveryActionKind?

    public init(
        summary: String,
        primaryActionLabel: String,
        actionKind: AgentRecoveryActionKind,
        secondaryActionLabel: String? = nil,
        secondaryActionKind: AgentRecoveryActionKind? = nil
    ) {
        self.summary = summary
        self.primaryActionLabel = primaryActionLabel
        self.actionKind = actionKind
        self.secondaryActionLabel = secondaryActionLabel
        self.secondaryActionKind = secondaryActionKind
    }
}

public struct AgentToolTrace: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var serverName: String
    public var toolName: String
    public var argumentsPreview: String
    public var resultPreview: String
    public var durationMs: Int
    public var isError: Bool

    public init(
        id: UUID = UUID(),
        serverName: String,
        toolName: String,
        argumentsPreview: String,
        resultPreview: String,
        durationMs: Int,
        isError: Bool = false
    ) {
        self.id = id
        self.serverName = serverName
        self.toolName = toolName
        self.argumentsPreview = argumentsPreview
        self.resultPreview = resultPreview
        self.durationMs = durationMs
        self.isError = isError
    }
}

/// Agent 可在回答末尾提议的“写入盯屏规则”动作卡片
public struct AgentRuleProposal: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public var detail: String
    public var ocrKeyword: String
    public var severityRaw: String
    public var applied: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String,
        ocrKeyword: String,
        severityRaw: String = "warning",
        applied: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.ocrKeyword = ocrKeyword
        self.severityRaw = severityRaw
        self.applied = applied
    }
}

public struct AgentWindowCitation: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let title: String

    public init(id: UUID, title: String) {
        self.id = id
        self.title = title
    }
}

public struct AgentChatMessage: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var role: AgentMessageRole
    public var text: String
    public var timestamp: Date
    public var lane: AgentExecutionLane
    public var attachedImageJPEG: Data?
    public var ocrExcerpt: String?
    public var activeSkillID: String?
    public var activeSkillName: String?
    public var citedSources: [String]
    public var mermaidCode: String?
    public var toolTraces: [AgentToolTrace]
    public var ruleProposal: AgentRuleProposal?
    public var errorRecovery: AgentErrorRecovery?
    public var isStreaming: Bool
    public var firstTokenLatencyMs: Int?
    public var windowSources: [AgentWindowCitation]?

    public init(
        id: UUID = UUID(),
        role: AgentMessageRole,
        text: String,
        timestamp: Date = Date(),
        lane: AgentExecutionLane = .agentMCP,
        attachedImageJPEG: Data? = nil,
        ocrExcerpt: String? = nil,
        activeSkillID: String? = nil,
        activeSkillName: String? = nil,
        citedSources: [String] = [],
        mermaidCode: String? = nil,
        toolTraces: [AgentToolTrace] = [],
        ruleProposal: AgentRuleProposal? = nil,
        errorRecovery: AgentErrorRecovery? = nil,
        isStreaming: Bool = false,
        firstTokenLatencyMs: Int? = nil,
        windowSources: [AgentWindowCitation]? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.lane = lane
        self.attachedImageJPEG = attachedImageJPEG
        self.ocrExcerpt = ocrExcerpt
        self.activeSkillID = activeSkillID
        self.activeSkillName = activeSkillName
        self.citedSources = citedSources
        self.mermaidCode = mermaidCode
        self.toolTraces = toolTraces
        self.ruleProposal = ruleProposal
        self.errorRecovery = errorRecovery
        self.isStreaming = isStreaming
        self.firstTokenLatencyMs = firstTokenLatencyMs
        self.windowSources = windowSources
    }
}

/// 解析模型回复中可选的 `:::dingpin-rule ... :::` 建议卡片与 Mermaid 图块，绝不影响正常聊天输出
public enum AgentActionBlockParser {
    public struct ParsedResponse: Sendable, Equatable {
        public var cleanMarkdown: String
        public var mermaidCode: String?
        public var ruleProposal: AgentRuleProposal?

        public init(cleanMarkdown: String, mermaidCode: String?, ruleProposal: AgentRuleProposal?) {
            self.cleanMarkdown = cleanMarkdown
            self.mermaidCode = mermaidCode
            self.ruleProposal = ruleProposal
        }
    }

    public static func parse(rawMarkdown: String) -> ParsedResponse {
        var text = rawMarkdown
        var proposal: AgentRuleProposal?

        if let startRange = text.range(of: ":::dingpin-rule"),
           let endRange = text.range(of: "\n:::", range: startRange.upperBound..<text.endIndex) {
            let blockBody = String(text[startRange.upperBound..<endRange.lowerBound])
            text.removeSubrange(startRange.lowerBound..<endRange.upperBound)
            proposal = parseRuleBody(blockBody)
        }

        let mermaidParsed = ContextFusionBuilder.extractMermaidBlock(from: text)
        return ParsedResponse(
            cleanMarkdown: mermaidParsed.cleanMarkdown.trimmingCharacters(in: .whitespacesAndNewlines),
            mermaidCode: mermaidParsed.mermaidCode,
            ruleProposal: proposal
        )
    }

    private static func parseRuleBody(_ body: String) -> AgentRuleProposal? {
        var values: [String: String] = [:]
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                values[key] = val
            }
        }
        guard let title = values["title"], !title.isEmpty else { return nil }
        return AgentRuleProposal(
            title: title,
            detail: values["detail"] ?? values["description"] ?? "检测到匹配关键词或画面变化时触发提醒",
            ocrKeyword: values["keyword"] ?? values["ocr_keyword"] ?? title,
            severityRaw: values["severity"] ?? "warning"
        )
    }
}
