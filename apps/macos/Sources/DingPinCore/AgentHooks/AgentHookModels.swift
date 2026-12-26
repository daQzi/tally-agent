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
            return "已配置 Codex。若仍未收到事件，请在 Codex 的 Hook 设置中确认 Tally 并新开会话。"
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
    public var envContext: [String: String]?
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
        envContext: [String: String]? = nil,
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
        self.envContext = envContext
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
    public let sessionTitle: String
    public let headline: String
    public let detail: String
    public let markdownBody: String
    public let command: String?
    public let pid: Int32
    public let ancestorPIDs: [Int32]
    public let envContext: [String: String]?
    public let timestampMs: UInt64

    public init(
        id: UUID = UUID(),
        agent: AgentKind,
        phase: AgentHookPhase,
        rawEvent: String,
        sessionID: String,
        cwd: String,
        projectName: String,
        sessionTitle: String = "",
        headline: String,
        detail: String,
        markdownBody: String = "",
        command: String? = nil,
        pid: Int32,
        ancestorPIDs: [Int32],
        envContext: [String: String]? = nil,
        timestampMs: UInt64
    ) {
        self.id = id
        self.agent = agent
        self.phase = phase
        self.rawEvent = rawEvent
        self.sessionID = sessionID
        self.cwd = cwd
        self.projectName = projectName
        self.sessionTitle = sessionTitle
        self.headline = headline
        self.detail = detail
        self.markdownBody = markdownBody
        self.command = command
        self.pid = pid
        self.ancestorPIDs = ancestorPIDs
        self.envContext = envContext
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
    public var sessionTitle: String
    public var phase: AgentHookPhase
    public var headline: String
    public var detail: String
    public var markdownBody: String
    public var matchedPinID: UUID?
    public var matchedWindowID: UInt32?
    public var matchedPID: Int32?
    public var matchedBundleID: String?
    public var ancestorPIDs: [Int32]
    public var envContext: [String: String]?
    public var updatedAt: Date
    public var lastAlertAt: Date?

    public var effectiveMarkdown: String {
        let trimmed = markdownBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? detail : trimmed
    }

    public init(
        id: String,
        agent: AgentKind,
        sessionID: String,
        cwd: String,
        projectName: String,
        sessionTitle: String = "",
        phase: AgentHookPhase,
        headline: String,
        detail: String,
        markdownBody: String = "",
        matchedPinID: UUID? = nil,
        matchedWindowID: UInt32? = nil,
        matchedPID: Int32? = nil,
        matchedBundleID: String? = nil,
        ancestorPIDs: [Int32] = [],
        envContext: [String: String]? = nil,
        updatedAt: Date = Date(),
        lastAlertAt: Date? = nil
    ) {
        self.id = id
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.projectName = projectName
        self.sessionTitle = sessionTitle
        self.phase = phase
        self.headline = headline
        self.detail = detail
        self.markdownBody = markdownBody
        self.matchedPinID = matchedPinID
        self.matchedWindowID = matchedWindowID
        self.matchedPID = matchedPID
        self.matchedBundleID = matchedBundleID
        self.ancestorPIDs = ancestorPIDs
        self.envContext = envContext
        self.updatedAt = updatedAt
        self.lastAlertAt = lastAlertAt
    }

    /// Downgrades `.working` sessions with no heartbeat for `timeoutSeconds` to `.idle` without rewriting `updatedAt`.
    public static func markStaleWorkingSessions(
        _ sessions: [String: AgentSessionSnapshot],
        now: Date,
        timeoutSeconds: TimeInterval = 180
    ) -> (updated: [String: AgentSessionSnapshot], changed: Bool) {
        var copy = sessions
        var changed = false
        for (key, var session) in copy {
            guard session.phase == .working,
                  now.timeIntervalSince(session.updatedAt) >= timeoutSeconds else {
                continue
            }
            session.phase = .idle
            let subject: String = {
                if !session.sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return session.sessionTitle
                }
                if !session.projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return session.projectName
                }
                return session.agent.displayName
            }()
            if let range = session.headline.range(of: " · 正在") {
                session.headline = String(session.headline[..<range.lowerBound]) + " · 已暂停或等待中"
            } else if let range = session.headline.range(of: " 正在") {
                session.headline = String(session.headline[..<range.lowerBound]) + " · 已暂停或等待中"
            } else {
                session.headline = "\(subject) · 已暂停或等待中"
            }
            copy[key] = session
            changed = true
        }
        return (copy, changed)
    }
}

/// Pure, unit-testable target resolution for jumping back to the GUI app/window behind an Agent Hook.
public enum AgentWindowTargetResolver {
    public struct RunningAppCandidate: Sendable, Equatable {
        public let pid: Int32
        public let bundleID: String
        public let appName: String
        public let isRegularApp: Bool

        public init(pid: Int32, bundleID: String, appName: String, isRegularApp: Bool) {
            self.pid = pid
            self.bundleID = bundleID
            self.appName = appName
            self.isRegularApp = isRegularApp
        }
    }

    public struct WindowCandidate: Sendable, Equatable {
        public let pid: Int32
        public let windowID: UInt32
        public let title: String
        public let bundleID: String
        public let appName: String

        public init(pid: Int32, windowID: UInt32, title: String, bundleID: String, appName: String) {
            self.pid = pid
            self.windowID = windowID
            self.title = title
            self.bundleID = bundleID
            self.appName = appName
        }
    }

    public struct ResolvedTarget: Sendable, Equatable {
        public let pid: Int32
        public let windowID: UInt32?

        public init(pid: Int32, windowID: UInt32?) {
            self.pid = pid
            self.windowID = windowID
        }
    }

    public static func isDirectAgentApp(bundleID: String, appName: String, agent: AgentKind) -> Bool {
        let b = bundleID.lowercased()
        let n = appName.lowercased()
        let hay = "\(b) \(n)"
        switch agent {
        case .antigravity:
            if b.contains("manager") || n.contains("manager") {
                return false
            }
            return b == "com.google.antigravity" || hay.contains("antigravity")
        case .cursor:
            return hay.contains("cursor")
        case .windsurf:
            return hay.contains("windsurf") || hay.contains("codeium")
        case .trae:
            return hay.contains("trae")
        case .kiro:
            return hay.contains("kiro")
        case .codex:
            return hay.contains("codex") || hay.contains("aperitif")
        case .workBuddy:
            return hay.contains("workbuddy") || hay.contains("codebuddy")
        case .deepSeekHarness:
            return hay.contains("deepseek") || hay.contains("dsh")
        case .cline:
            return hay.contains("cline")
        case .qwenCode:
            return hay.contains("qwen")
        case .iFlow:
            return hay.contains("iflow")
        case .augment:
            return hay.contains("augment")
        case .claudeCode:
            return hay.contains("claude")
        default:
            return false
        }
    }

    public static func isLikelyAgentContainer(bundleID: String, appName: String, agent: AgentKind) -> Bool {
        if isDirectAgentApp(bundleID: bundleID, appName: appName, agent: agent) {
            return true
        }
        let hay = "\(bundleID) \(appName)".lowercased()
        let containers = [
            "terminal", "iterm", "ghostty", "wezterm", "alacritty", "kitty", "warp",
            "tabby", "hyper", "rio", "cmux", "vscode", "code", "zed", "fleet",
            "cursor", "windsurf", "trae", "kiro", "droid", "factory", "codex",
            "claude", "workbuddy", "codebuddy", "deepseek", "dsh", "cline", "qwen",
            "iflow", "augment", "antigravity", "chatgpt", "orca", "xcode", "idea"
        ]
        return containers.contains { hay.contains($0) }
    }

    /// Picks the nearest living GUI process in `candidatePIDs` (preferring `.regular` GUI apps over headless helpers/shells).
    public static func resolveGUIProcessID(
        candidatePIDs: [Int32],
        runningApps: [RunningAppCandidate],
        windowOwnerPIDs: Set<Int32> = []
    ) -> Int32? {
        let appsByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.pid, $0) })
        for pid in candidatePIDs where pid > 0 {
            if let app = appsByPID[pid], app.isRegularApp {
                return pid
            }
        }
        for pid in candidatePIDs where pid > 0 {
            if windowOwnerPIDs.contains(pid) {
                return pid
            }
        }
        return nil
    }

    /// Resolves the best `(pid, windowID?)` to activate for an agent session.
    public static func resolveTarget(
        agent: AgentKind,
        projectName: String,
        cwd: String,
        matchedPID: Int32?,
        ancestorPIDs: [Int32],
        matchedWindowID: UInt32?,
        runningApps: [RunningAppCandidate],
        windows: [WindowCandidate]
    ) -> ResolvedTarget? {
        let titleKeywords = buildTitleKeywords(projectName: projectName, cwd: cwd)
        let regularApps = runningApps.filter(\.isRegularApp)
        let windowOwners = Set(windows.map(\.pid))

        // 1. Exact previously-matched window ID if still alive.
        if let wid = matchedWindowID, wid != 0,
           let exact = windows.first(where: { $0.windowID == wid }) {
            return ResolvedTarget(pid: exact.pid, windowID: exact.windowID)
        }

        // 2. Nearest regular GUI app (or window owner) along matchedPID + ancestorPIDs.
        let orderedPIDs = ([matchedPID].compactMap { $0 } + ancestorPIDs).filter { $0 > 0 }
        if let guiPID = resolveGUIProcessID(
            candidatePIDs: orderedPIDs,
            runningApps: runningApps,
            windowOwnerPIDs: windowOwners
        ) {
            let pidWindows = windows.filter { $0.pid == guiPID }
            if let titleHit = bestTitleMatch(in: pidWindows, keywords: titleKeywords) {
                return ResolvedTarget(pid: guiPID, windowID: titleHit.windowID)
            }
            return ResolvedTarget(pid: guiPID, windowID: pidWindows.first?.windowID)
        }

        // 3. Direct running GUI app for this AgentKind (e.g. Antigravity.app, Cursor.app, ChatGPT/Codex).
        let directApps = regularApps.filter { isDirectAgentApp(bundleID: $0.bundleID, appName: $0.appName, agent: agent) }
        if !directApps.isEmpty {
            let directPIDs = Set(directApps.map(\.pid))
            let directWindows = windows.filter { directPIDs.contains($0.pid) }
            if let titleHit = bestTitleMatch(in: directWindows, keywords: titleKeywords) {
                return ResolvedTarget(pid: titleHit.pid, windowID: titleHit.windowID)
            }
            if let firstWin = directWindows.first {
                return ResolvedTarget(pid: firstWin.pid, windowID: firstWin.windowID)
            }
            return ResolvedTarget(pid: directApps[0].pid, windowID: nil)
        }

        // 4. Container terminal / IDE window whose title matches the project or cwd basename.
        if !titleKeywords.isEmpty {
            let containerWindows = windows.filter {
                isLikelyAgentContainer(bundleID: $0.bundleID, appName: $0.appName, agent: agent)
            }
            if let titleHit = bestTitleMatch(in: containerWindows, keywords: titleKeywords) {
                return ResolvedTarget(pid: titleHit.pid, windowID: titleHit.windowID)
            }
            // 5. Any window matching the project name.
            if let anyHit = bestTitleMatch(in: windows, keywords: titleKeywords) {
                return ResolvedTarget(pid: anyHit.pid, windowID: anyHit.windowID)
            }
        }

        return nil
    }

    private static func buildTitleKeywords(projectName: String, cwd: String) -> [String] {
        var keywords: [String] = []
        let trimmedProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedProject.count >= 2 {
            keywords.append(trimmedProject)
        }
        let trimmedCwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCwd.isEmpty {
            let base = URL(fileURLWithPath: trimmedCwd).lastPathComponent
            if base.count >= 2 && !keywords.contains(where: { $0.caseInsensitiveCompare(base) == .orderedSame }) {
                keywords.append(base)
            }
        }
        return keywords
    }

    private static func bestTitleMatch(in windows: [WindowCandidate], keywords: [String]) -> WindowCandidate? {
        guard !keywords.isEmpty else { return nil }
        for kw in keywords {
            if let match = windows.first(where: { $0.title.localizedCaseInsensitiveContains(kw) }) {
                return match
            }
        }
        return nil
    }
}

/// Deep-link URL style attached to external push notifications (Bark / Feishu / WeCom / Telegram / ntfy).
public enum ExternalPushLinkMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case appScheme
    case disabled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appScheme: return "Tally App 链接（推荐 Bark）"
        case .disabled: return "不附带"
        }
    }
}

/// User settings governing Agent Native Hooks, presence-aware routing, and external push channels.
public struct AgentHookConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Default true: all detected coding agents notify automatically without pinning/watching windows.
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
        autoWatchUnpinnedSessions: Bool = true,
        notifyOnCompletion: Bool = true,
        mutedDirectories: [String] = [],
        presenceAwaySeconds: Int = 45,
        alwaysDispatchExternalPush: Bool = false,
        botExternalPushEnabled: Bool = false,
        externalPushLinkMode: ExternalPushLinkMode = .appScheme,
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
        autoWatchUnpinnedSessions = try c.decodeIfPresent(Bool.self, forKey: .autoWatchUnpinnedSessions) ?? true
        notifyOnCompletion = try c.decodeIfPresent(Bool.self, forKey: .notifyOnCompletion) ?? true
        mutedDirectories = try c.decodeIfPresent([String].self, forKey: .mutedDirectories) ?? []
        let rawAway = try c.decodeIfPresent(Int.self, forKey: .presenceAwaySeconds) ?? 45
        presenceAwaySeconds = max(10, min(600, rawAway))
        alwaysDispatchExternalPush = try c.decodeIfPresent(Bool.self, forKey: .alwaysDispatchExternalPush) ?? false
        botExternalPushEnabled = try c.decodeIfPresent(Bool.self, forKey: .botExternalPushEnabled) ?? false
        externalPushLinkMode = try c.decodeIfPresent(String.self, forKey: .externalPushLinkMode)
            .flatMap(ExternalPushLinkMode.init(rawValue:)) ?? .appScheme
        autoInstallDetectedAgents = try c.decodeIfPresent(Bool.self, forKey: .autoInstallDetectedAgents) ?? true
        disabledAgents = try c.decodeIfPresent([String].self, forKey: .disabledAgents) ?? []
    }
}

/// Pure focus-matching logic used to auto-dismiss unread agent alerts when the user switches back
/// to the originating application, window, or project session.
public enum AgentFocusMatcher {
    public static func matchesFocusedWindow(
        frontPID: Int32,
        frontBundleID: String,
        frontAppName: String,
        focusedWindowID: UInt32?,
        focusedWindowTitle: String?,
        frontAppWindowCount: Int,
        alertAgent: AgentKind,
        alertPID: Int32?,
        alertAncestorPIDs: [Int32],
        alertWindowID: UInt32?,
        alertProjectName: String,
        alertCwd: String,
        unreadCountForSamePID: Int
    ) -> Bool {
        guard frontPID > 0 else { return false }

        // 1. Exact window ID match is always authoritative.
        if let alertWindowID, alertWindowID != 0,
           let focusedWindowID, focusedWindowID != 0 {
            if alertWindowID == focusedWindowID {
                return true
            }
            // Same PID with multiple windows: don't blindly clear a different window unless title matches.
            if let pid = alertPID, pid == frontPID {
                return titleMatchesProject(focusedWindowTitle, projectName: alertProjectName, cwd: alertCwd)
            }
        }

        let pidMatched = (alertPID == frontPID) || alertAncestorPIDs.contains(frontPID)
        let directAgentApp = AgentWindowTargetResolver.isDirectAgentApp(
            bundleID: frontBundleID,
            appName: frontAppName,
            agent: alertAgent
        )

        guard pidMatched || directAgentApp else {
            return false
        }

        // 2. Title match distinguishes multi-window IDEs & terminals.
        if titleMatchesProject(focusedWindowTitle, projectName: alertProjectName, cwd: alertCwd) {
            return true
        }

        // 3. Single window app (or only one unread alert for this app when AX title unavailable) clears cleanly.
        if frontAppWindowCount <= 1 || (focusedWindowTitle?.isEmpty != false && unreadCountForSamePID <= 1) {
            return true
        }

        return false
    }

    public static func titleMatchesProject(_ title: String?, projectName: String, cwd: String) -> Bool {
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        let p = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.count >= 2 && trimmedTitle.localizedCaseInsensitiveContains(p) {
            return true
        }
        let c = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty {
            let base = URL(fileURLWithPath: c).lastPathComponent
            if base.count >= 2 && trimmedTitle.localizedCaseInsensitiveContains(base) {
                return true
            }
        }
        return false
    }
}

// MARK: - Capsule Observation Event & Native Hook Coverage

public struct ObservationEvent: Codable, Sendable, Identifiable {
    public let id: UUID, at: Date, source: String, text: String, image: String?
    public var pinID: UUID?
    public var sessionID: String?
    public var matchedPID: Int32?
    public var matchedWindowID: UInt32?
    public var projectName: String?
    public var cwd: String?
    public var isWindowText: Bool?
    public var title: String?
    public var markdown: String?
    public var severity: String?
    public var handled: Bool?
    public var isPending: Bool { handled == false }

    public init(
        id: UUID = UUID(),
        source: String,
        text: String,
        image: String? = nil,
        at: Date = Date(),
        pinID: UUID? = nil,
        sessionID: String? = nil,
        matchedPID: Int32? = nil,
        matchedWindowID: UInt32? = nil,
        projectName: String? = nil,
        cwd: String? = nil,
        handled: Bool? = nil,
        isWindowText: Bool? = nil,
        title: String? = nil,
        markdown: String? = nil,
        severity: String? = nil
    ) {
        self.pinID = pinID
        self.sessionID = sessionID
        self.matchedPID = matchedPID
        self.matchedWindowID = matchedWindowID
        self.projectName = projectName
        self.cwd = cwd
        self.handled = handled
        self.isWindowText = isWindowText
        self.title = title
        self.markdown = markdown
        self.severity = severity
        self.id = id
        self.source = source
        self.text = text
        self.image = image
        self.at = at
    }

    public var displayText: String {
        guard pinID != nil, image == nil else { return text }
        if isWindowText == true { return "窗口文字：「\(text)」" }
        return text
    }

    public var bodyMarkdown: String {
        if let markdown {
            let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return displayText
    }

    public var previewText: String {
        AgentHookNormalizer.stripMarkdownForPreview(displayText, maxLength: 220)
    }

    public var line: String {
        "\(at.formatted(date: .omitted, time: .standard)) · \(source)　\(previewText)"
    }
}

public enum BotNativeHookCoverage: Equatable, Sendable {
    case none
    case installedUnverified
    case activeRecently
}
