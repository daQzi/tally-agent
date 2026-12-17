import Foundation

/// Programming agents aligned with Orca's supported agent ecosystem plus Antigravity and universal CLI support.
public enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case claudeCode = "claude"
    case codex = "codex"
    case workBuddy = "workbuddy"
    case deepSeekHarness = "dsh"
    case antigravity = "antigravity"
    case geminiCLI = "gemini"
    case cursor = "cursor"
    case cline = "cline"
    case openCode = "opencode"
    case copilotCLI = "copilot"
    case kimiCode = "kimi"
    case qoder = "qoder"
    case qwenCode = "qwen"
    case iFlow = "iflow"
    case augment = "augment"
    case windsurf = "windsurf"
    case trae = "trae"
    case factoryDroid = "droid"
    case kiro = "kiro"
    case custom = "custom"

    public var id: String { rawValue }

    /// Tier 1 agents surfaced directly in primary settings.
    public var isCoreTier: Bool {
        switch self {
        case .claudeCode, .codex, .workBuddy, .deepSeekHarness, .antigravity, .geminiCLI, .cursor, .cline, .openCode:
            return true
        case .copilotCLI, .kimiCode, .qoder, .qwenCode, .iFlow, .augment, .windsurf, .trae, .factoryDroid, .kiro, .custom:
            return false
        }
    }

    /// Installable agents exposed in Agent Integration toggles.
    public static var installableCases: [AgentKind] {
        [
            .claudeCode, .codex, .workBuddy, .deepSeekHarness, .antigravity, .geminiCLI, .cursor, .cline, .openCode,
            .copilotCLI, .kimiCode, .qoder, .qwenCode, .iFlow, .augment, .windsurf, .trae, .factoryDroid, .kiro
        ]
    }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .workBuddy: return "WorkBuddy"
        case .deepSeekHarness: return "DeepSeek Harness"
        case .antigravity: return "Antigravity (反重力)"
        case .geminiCLI: return "Gemini CLI"
        case .cursor: return "Cursor"
        case .cline: return "Cline"
        case .openCode: return "OpenCode"
        case .copilotCLI: return "GitHub Copilot CLI"
        case .kimiCode: return "Kimi Code"
        case .qoder: return "Qoder"
        case .qwenCode: return "Qwen Code"
        case .iFlow: return "iFlow CLI"
        case .augment: return "Augment Code"
        case .windsurf: return "Windsurf"
        case .trae: return "Trae"
        case .factoryDroid: return "Factory Droid"
        case .kiro: return "Kiro"
        case .custom: return "自定义 CLI / 脚本"
        }
    }

    public var configSummary: String {
        switch self {
        case .claudeCode: return "~/.claude/settings.json"
        case .codex: return "~/.codex/hooks.json & config.toml"
        case .workBuddy: return "~/.workbuddy/settings.json"
        case .deepSeekHarness: return "~/.dsh/cordis.patch.yml & tally-hooks.json"
        case .antigravity: return "~/.gemini/config/hooks.json"
        case .geminiCLI: return "~/.gemini/settings.json"
        case .cursor: return "~/.cursor/hooks.json"
        case .cline: return "~/Documents/Cline/Hooks/"
        case .openCode: return "~/.config/opencode/plugins/tally-hook.js"
        case .copilotCLI: return "~/.copilot/hooks/tally-hook.json"
        case .kimiCode: return "~/.kimi-code/config.toml"
        case .qoder: return "~/.qoder/hooks.json"
        case .qwenCode: return "~/.qwen/settings.json"
        case .iFlow: return "~/.iflow/settings.json"
        case .augment: return "~/.augment/settings.json"
        case .windsurf: return "~/.codeium/windsurf/hooks.json"
        case .trae: return "~/.trae/hooks.json"
        case .factoryDroid: return "~/.factory/settings.json"
        case .kiro: return "~/.kiro/hooks/tally-hook.json"
        case .custom: return "tally-hook emit"
        }
    }

    public var expectsStdoutJSON: Bool {
        self == .geminiCLI || self == .cursor
    }

    public var trustNote: String? {
        switch self {
        case .codex:
            return "Codex 首次加载新 Hook 时会提示信任确认，在终端确认一次即可生效。"
        default:
            return nil
        }
    }

    public static func fromCLIIdentifier(_ raw: String) -> AgentKind {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "claude", "claude-code", "claudecode": return .claudeCode
        case "codex", "codex-cli": return .codex
        case "workbuddy", "work-buddy", "codebuddy", "code-buddy": return .workBuddy
        case "dsh", "deepseek", "deepseek-harness": return .deepSeekHarness
        case "antigravity", "agy": return .antigravity
        case "gemini", "gemini-cli": return .geminiCLI
        case "cursor", "cursor-cli": return .cursor
        case "cline", "cline-bot": return .cline
        case "opencode", "open-code": return .openCode
        case "copilot", "copilot-cli", "github-copilot": return .copilotCLI
        case "kimi", "kimi-code", "kimicode": return .kimiCode
        case "qoder": return .qoder
        case "qwen", "qwen-code", "qwencode": return .qwenCode
        case "iflow", "iflow-cli": return .iFlow
        case "augment", "auggie", "augment-code": return .augment
        case "windsurf", "cascade": return .windsurf
        case "trae": return .trae
        case "droid", "factory", "factory-droid": return .factoryDroid
        case "kiro": return .kiro
        default: return .custom
        }
    }
}

/// Unified Tally Light lifecycle phase shared across all Hook sources and desktop HUDs.
public enum AgentHookPhase: String, Codable, Sendable {
    case working
    case needsAttention = "needs_attention"
    case completed
    case failed
    case idle

    /// Determines whether an event in this phase should alert when the watched window is active.
    public func shouldNotify(notifyOnCompletion: Bool) -> Bool {
        switch self {
        case .needsAttention, .failed:
            return true
        case .completed:
            return notifyOnCompletion
        case .working, .idle:
            return false
        }
    }

    public var badgeText: String {
        switch self {
        case .working: return "运行中"
        case .needsAttention: return "等待确认"
        case .completed: return "已完成"
        case .failed: return "执行异常"
        case .idle: return "空闲"
        }
    }
}

/// Wire payload written as single-line NDJSON from `tally-hook` to the desktop host IPC server.
public struct AgentHookRawPayload: Codable, Sendable, Equatable {
    public var agent: String
    public var event: String
    public var rawJSON: String?
    public var title: String?
    public var message: String?
    public var phase: String?
    public var cwd: String?
    public var pid: Int32
    public var ancestorPIDs: [Int32]
    public var timestampMs: UInt64

    public init(
        agent: String,
        event: String,
        rawJSON: String? = nil,
        title: String? = nil,
        message: String? = nil,
        phase: String? = nil,
        cwd: String? = nil,
        pid: Int32 = 0,
        ancestorPIDs: [Int32] = [],
        timestampMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.agent = agent
        self.event = event
        self.rawJSON = rawJSON
        self.title = title
        self.message = message
        self.phase = phase
        self.cwd = cwd
        self.pid = pid
        self.ancestorPIDs = ancestorPIDs
        self.timestampMs = timestampMs
    }
}

/// Normalized host-side event derived from a raw Hook payload.
public struct AgentHookEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let agent: AgentKind
    public let phase: AgentHookPhase
    public let rawEvent: String
    public let sessionID: String
    public let cwd: String
    public let projectName: String
    public let headline: String
    public let detail: String
    public let markdownBody: String
    public let command: String?
    public let pid: Int32
    public let ancestorPIDs: [Int32]
    public let timestampMs: UInt64

    public init(
        id: UUID = UUID(),
        agent: AgentKind,
        phase: AgentHookPhase,
        rawEvent: String,
        sessionID: String,
        cwd: String,
        projectName: String,
        headline: String,
        detail: String,
        markdownBody: String = "",
        command: String? = nil,
        pid: Int32,
        ancestorPIDs: [Int32],
        timestampMs: UInt64
    ) {
        self.id = id
        self.agent = agent
        self.phase = phase
        self.rawEvent = rawEvent
        self.sessionID = sessionID
        self.cwd = cwd
        self.projectName = projectName
        self.headline = headline
        self.detail = detail
        self.markdownBody = markdownBody
        self.command = command
        self.pid = pid
        self.ancestorPIDs = ancestorPIDs
        self.timestampMs = timestampMs
    }

    public var displayTitle: String {
        "[\(agent.displayName)] \(headline)"
    }

    public var markdownText: String {
        let trimmed = markdownBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return detail.isEmpty ? headline : detail
    }

    public var summaryText: String {
        if detail.isEmpty || headline.localizedCaseInsensitiveContains(detail) {
            return "[\(agent.displayName)] \(headline)"
        }
        return "[\(agent.displayName)] \(headline) · \(detail)"
    }
}

/// Tracks the latest lifecycle state for one active CLI/IDE agent session.
public struct AgentSessionSnapshot: Identifiable, Sendable, Equatable {
    public let id: String
    public let agent: AgentKind
    public let sessionID: String
    public let cwd: String
    public let projectName: String
    public var phase: AgentHookPhase
    public var headline: String
    public var detail: String
    public var matchedPinID: UUID?
    public var matchedWindowID: UInt32?
    public var matchedPID: Int32?
    public var updatedAt: Date
    public var lastAlertAt: Date?

    public init(
        id: String,
        agent: AgentKind,
        sessionID: String,
        cwd: String,
        projectName: String,
        phase: AgentHookPhase,
        headline: String,
        detail: String,
        matchedPinID: UUID? = nil,
        matchedWindowID: UInt32? = nil,
        matchedPID: Int32? = nil,
        updatedAt: Date = Date(),
        lastAlertAt: Date? = nil
    ) {
        self.id = id
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.projectName = projectName
        self.phase = phase
        self.headline = headline
        self.detail = detail
        self.matchedPinID = matchedPinID
        self.matchedWindowID = matchedWindowID
        self.matchedPID = matchedPID
        self.updatedAt = updatedAt
        self.lastAlertAt = lastAlertAt
    }
}

/// Deep-link URL style attached to external push notifications (Bark / Feishu / WeCom / Telegram / ntfy).
public enum ExternalPushLinkMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case webRemote
    case appScheme
    case disabled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .webRemote: return "网页远控直链（推荐通用）"
        case .appScheme: return "Tally App 链接（推荐 Bark）"
        case .disabled: return "不附带"
        }
    }
}

/// User settings governing Agent Native Hooks, presence-aware routing, and external push channels.
public struct AgentHookConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Default false: only active/unpaused watches notify and dispatch external pushes.
    public var autoWatchUnpinnedSessions: Bool
    /// Default true: trigger alerts when an agent turn completes (Stop / AfterAgent / session.idle).
    public var notifyOnCompletion: Bool
    public var mutedDirectories: [String]
    public var presenceAwaySeconds: Int
    public var alwaysDispatchExternalPush: Bool
    public var botExternalPushEnabled: Bool
    public var externalPushLinkMode: ExternalPushLinkMode
    /// Default true: automatically configure detected Agent CLIs/IDEs on startup (Orca-aligned).
    public var autoInstallDetectedAgents: Bool
    /// Raw CLI identifiers manually uninstalled by the user so startup auto-setup does not re-add them.
    public var disabledAgents: [String]

    private enum CodingKeys: String, CodingKey {
        case enabled
        case autoWatchUnpinnedSessions
        case notifyOnCompletion
        case mutedDirectories
        case presenceAwaySeconds
        case alwaysDispatchExternalPush
        case botExternalPushEnabled
        case externalPushLinkMode
        case autoInstallDetectedAgents
        case disabledAgents
    }

    public init(
        enabled: Bool = true,
        autoWatchUnpinnedSessions: Bool = false,
        notifyOnCompletion: Bool = true,
        mutedDirectories: [String] = [],
        presenceAwaySeconds: Int = 45,
        alwaysDispatchExternalPush: Bool = false,
        botExternalPushEnabled: Bool = false,
        externalPushLinkMode: ExternalPushLinkMode = .webRemote,
        autoInstallDetectedAgents: Bool = true,
        disabledAgents: [String] = []
    ) {
        self.enabled = enabled
        self.autoWatchUnpinnedSessions = autoWatchUnpinnedSessions
        self.notifyOnCompletion = notifyOnCompletion
        self.mutedDirectories = mutedDirectories
        self.presenceAwaySeconds = max(10, min(600, presenceAwaySeconds))
        self.alwaysDispatchExternalPush = alwaysDispatchExternalPush
        self.botExternalPushEnabled = botExternalPushEnabled
        self.externalPushLinkMode = externalPushLinkMode
        self.autoInstallDetectedAgents = autoInstallDetectedAgents
        self.disabledAgents = disabledAgents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        autoWatchUnpinnedSessions = try c.decodeIfPresent(Bool.self, forKey: .autoWatchUnpinnedSessions) ?? false
        notifyOnCompletion = try c.decodeIfPresent(Bool.self, forKey: .notifyOnCompletion) ?? true
        mutedDirectories = try c.decodeIfPresent([String].self, forKey: .mutedDirectories) ?? []
        let rawAway = try c.decodeIfPresent(Int.self, forKey: .presenceAwaySeconds) ?? 45
        presenceAwaySeconds = max(10, min(600, rawAway))
        alwaysDispatchExternalPush = try c.decodeIfPresent(Bool.self, forKey: .alwaysDispatchExternalPush) ?? false
        botExternalPushEnabled = try c.decodeIfPresent(Bool.self, forKey: .botExternalPushEnabled) ?? false
        externalPushLinkMode = try c.decodeIfPresent(ExternalPushLinkMode.self, forKey: .externalPushLinkMode) ?? .webRemote
        autoInstallDetectedAgents = try c.decodeIfPresent(Bool.self, forKey: .autoInstallDetectedAgents) ?? true
        disabledAgents = try c.decodeIfPresent([String].self, forKey: .disabledAgents) ?? []
    }
}
