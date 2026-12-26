import Foundation

public enum AgentInstallStatus: String, Sendable, Equatable {
    case notDetected
    case available
    case installed
    case needsUpdate
    case disabled

    public var label: String {
        switch self {
        case .notDetected: return "未检测到"
        case .available: return "可开启"
        case .installed: return "已配置"
        case .needsUpdate: return "需更新配置"
        case .disabled: return "Codex 已关闭 Hook"
        }
    }
}

/// Non-destructive global hook config manager for Orca-aligned CLI/IDE agents.
public struct AgentHookInstaller: Sendable {
    public static let marker = "tally-hook"
    private static let tomlBeginMarker = "# >>> tally-hook >>>"
    private static let tomlEndMarker = "# <<< tally-hook <<<"

    public let homeDirectory: URL
    public let hookBinaryPath: String
    private let fileExistsOverride: (@Sendable (String) -> Bool)?

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        hookBinaryPath: String = AgentHookInstaller.defaultHookBinaryURL().path,
        executableExists: (@Sendable (String) -> Bool)? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.hookBinaryPath = hookBinaryPath
        self.fileExistsOverride = executableExists
    }

    public static func defaultHookBinaryURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Tally", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("tally-hook", isDirectory: false)
    }

    public static func sampleEmitCommand(binaryPath: String = defaultHookBinaryURL().path) -> String {
        "\"\(binaryPath)\" emit --agent custom --phase needs_attention --title \"构建任务\" --message \"等待确认\" --cwd \"$PWD\""
    }

    public static func expectedEventNames(for kind: AgentKind) -> [String] {
        switch kind {
        case .claudeCode:
            return ["PermissionRequest", "Notification", "Stop", "StopFailure"]
        case .codex:
            return ["PermissionRequest", "Stop", "Interrupt"]
        case .workBuddy:
            return ["PermissionRequest", "Notification", "Stop", "StopFailure"]
        case .deepSeekHarness:
            return ["Notification", "Stop"]
        case .antigravity:
            return ["PreToolUse", "Stop"]
        case .geminiCLI:
            return ["Notification", "AfterAgent"]
        case .cursor:
            return ["stop"]
        case .cline:
            return ["TaskComplete", "TaskCancel"]
        case .openCode:
            return ["permission.asked", "question.asked", "session.idle", "session.error"]
        case .copilotCLI:
            return ["permissionRequest", "errorOccurred", "sessionEnd"]
        case .kimiCode:
            return ["Notification", "Stop", "StopFailure"]
        case .qoder:
            return ["Notification", "Stop"]
        case .qwenCode:
            return ["Notification", "Stop"]
        case .iFlow:
            return ["Notification", "Stop"]
        case .augment:
            return ["Notification", "Stop"]
        case .windsurf:
            return ["post_response"]
        case .trae:
            return ["Notification", "Stop"]
        case .factoryDroid:
            return ["Notification", "Stop"]
        case .kiro:
            return ["agentStop"]
        case .custom:
            return []
        }
    }

    private static let legacyClineEventNames = ["TaskStart", "UserPromptSubmit", "PreToolUse"]

    @discardableResult
    public func autoInstallDetected(disabledAgents: Set<String> = []) -> [AgentKind] {
        let disabled = Set(disabledAgents.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var installedNow: [AgentKind] = []
        for kind in AgentKind.installableCases {
            guard !disabled.contains(kind.rawValue) else { continue }
            let status = detectStatus(for: kind)
            guard status == .available || status == .needsUpdate else { continue }
            do {
                try install(kind)
                if detectStatus(for: kind) == .installed {
                    installedNow.append(kind)
                }
            } catch {
                continue
            }
        }
        return installedNow
    }

    public func detectStatus(for kind: AgentKind) -> AgentInstallStatus {
        guard kind != .custom else { return .available }
        let fm = FileManager.default
        if kind == .cline {
            return detectClineStatus(fileManager: fm)
        }
        let primary = primaryConfigURL(for: kind)
        let codexEnabled = kind == .codex ? try? codexFeatures().enabled : nil
        if codexEnabled == false { return .disabled }

        if let text = try? String(contentsOf: primary, encoding: .utf8),
           text.contains(Self.marker) {
            let expected = Set(Self.expectedEventNames(for: kind))
            if kind == .codex {
                guard codexEnabled == true,
                      let root = try? readJSONObject(at: primary),
                      let hooks = root["hooks"] as? [String: Any] else { return .needsUpdate }
                let complete = expected.allSatisfy { event in
                    let entries = hooks[event] as? [[String: Any]] ?? []
                    return entries.contains { entry in
                        let leaves = entry["hooks"] as? [[String: Any]] ?? []
                        return leaves.contains { leaf in
                            leaf["type"] as? String == "command" && leaf["command"] as? String == commandString(agent: kind, event: event)
                        }
                    }
                }
                let hasStale = hooks.contains { key, value in
                    !expected.contains(key) && containsTallyCommandInEntries(value)
                }
                return (complete && !hasStale) ? .installed : .needsUpdate
            } else if kind == .antigravity {
                guard let root = try? readJSONObject(at: primary),
                      let block = root[Self.marker] as? [String: Any] else { return .needsUpdate }
                let blockKeys = Set(block.keys)
                if blockKeys != expected { return .needsUpdate }
                if let preTool = block["PreToolUse"] as? [[String: Any]],
                   let matcher = preTool.first?["matcher"] as? String,
                   matcher == "*" {
                    return .needsUpdate
                }
            } else if kind == .deepSeekHarness {
                let dshProfiles = dshHookPluginProfilePatchURLs()
                if !dshProfiles.isEmpty {
                    let allProfilesConfigured = dshProfiles.allSatisfy { patchURL in
                        let patchText = (try? String(contentsOf: patchURL, encoding: .utf8)) ?? ""
                        return patchText.contains(Self.tomlBeginMarker)
                            && patchText.contains("@will2zhaoyc/dsh-hooks")
                            && patchText.contains(hookBinaryPath)
                            && patchText.contains("--event Notification")
                            && patchText.contains("--event Stop")
                    }
                    let globalPatchText = (try? String(contentsOf: dshCordisPatchURL, encoding: .utf8)) ?? ""
                    let hasLegacyGlobalBlock = globalPatchText.contains("tally-agent-hooks")
                    if !allProfilesConfigured || hasLegacyGlobalBlock {
                        return .needsUpdate
                    }
                } else {
                    let patchText = (try? String(contentsOf: dshCordisPatchURL, encoding: .utf8)) ?? ""
                    if !patchText.contains("tally-agent-hooks") || !patchText.contains(primary.path) || patchText.contains("# >>> tally-agent-hook >>>") {
                        return .needsUpdate
                    }
                }
            }
            guard text.contains(hookBinaryPath) else {
                return .needsUpdate
            }
            for evName in expected {
                let markerToken = kind == .openCode ? "\"\(evName)\"" : "--event \(evName)"
                if !text.contains(markerToken) {
                    return .needsUpdate
                }
            }
            if hasStaleTallyEvent(in: text, agent: kind, expected: expected) {
                return .needsUpdate
            }
            return .installed
        }

        let dirExists = fm.fileExists(atPath: configDirectoryURL(for: kind).path)
        let extraDetected = extraAgentDetected(for: kind, fileManager: fm)
        let cliDetected = hasCLIExecutable(for: kind)
        return (dirExists || extraDetected || cliDetected) ? .available : .notDetected
    }

    private func detectClineStatus(fileManager fm: FileManager) -> AgentInstallStatus {
        let hooksDir = configDirectoryURL(for: .cline)
        var tallyManagedCount = 0
        var missingCount = 0
        var needsUpdate = false

        for evName in Self.expectedEventNames(for: .cline) {
            let scriptURL = hooksDir.appendingPathComponent(evName, isDirectory: false)
            if let text = try? String(contentsOf: scriptURL, encoding: .utf8) {
                if text.contains(Self.marker) {
                    tallyManagedCount += 1
                    if !text.contains(hookBinaryPath) || !fm.isExecutableFile(atPath: scriptURL.path) {
                        needsUpdate = true
                    }
                }
            } else {
                missingCount += 1
            }
        }

        for legacyEv in Self.legacyClineEventNames {
            let legacyURL = hooksDir.appendingPathComponent(legacyEv, isDirectory: false)
            if let text = try? String(contentsOf: legacyURL, encoding: .utf8), text.contains(Self.marker) {
                tallyManagedCount += 1
                needsUpdate = true
            }
        }

        if tallyManagedCount > 0 {
            return (needsUpdate || missingCount > 0) ? .needsUpdate : .installed
        }
        let dirExists = fm.fileExists(atPath: hooksDir.path)
        let extra = extraAgentDetected(for: .cline, fileManager: fm)
        let cli = hasCLIExecutable(for: .cline)
        return (dirExists || extra || cli) ? .available : .notDetected
    }

    private func extraAgentDetected(for kind: AgentKind, fileManager fm: FileManager) -> Bool {
        switch kind {
        case .codex:
            var roots = [homeDirectory.appendingPathComponent("Applications")]
            if fileExistsOverride == nil { roots.append(URL(fileURLWithPath: "/Applications")) }
            return roots.contains { root in
                fm.fileExists(atPath: root.appendingPathComponent("Codex.app").path) ||
                fm.isExecutableFile(atPath: root.appendingPathComponent("ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path)
            }
        case .antigravity:
            if fm.fileExists(atPath: homeDirectory.appendingPathComponent(".gemini/antigravity", isDirectory: true).path) {
                return true
            }
            return fileExistsOverride == nil && fm.fileExists(atPath: "/Applications/Antigravity.app")
        case .workBuddy:
            return fileExistsOverride == nil && fm.fileExists(atPath: "/Applications/WorkBuddy.app")
        case .deepSeekHarness:
            return fileExistsOverride == nil && fm.fileExists(atPath: "/Applications/DeepSeek Harness.app")
        case .cline:
            if fm.fileExists(atPath: homeDirectory.appendingPathComponent("Documents/Cline", isDirectory: true).path) ||
                fm.fileExists(atPath: homeDirectory.appendingPathComponent(".cline", isDirectory: true).path) {
                return true
            }
            let vscodeCline = homeDirectory.appendingPathComponent("Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev", isDirectory: true)
            return fileExistsOverride == nil && fm.fileExists(atPath: vscodeCline.path)
        default:
            return false
        }
    }

    public func install(_ kind: AgentKind) throws {
        guard kind != .custom else { return }
        switch kind {
        case .claudeCode:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .claudeCode),
                agent: .claudeCode,
                events: [
                    ("PermissionRequest", ""),
                    ("Notification", ""),
                    ("Stop", ""),
                    ("StopFailure", "")
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .codex:
            let config = try codexFeatures()
            guard config.enabled != false else {
                throw NSError(domain: "app.tally.agenthooks", code: 2, userInfo: [NSLocalizedDescriptionKey: AgentInstallStatus.disabled.label])
            }
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .codex),
                agent: .codex,
                events: Self.expectedEventNames(for: .codex).map { ($0, nil) },
                includeTimeout: false,
                useEventNamePrefix: false
            )
            if config.enabled == nil { try installCodexFeatureFlag(at: codexConfigTomlURL) }
        case .workBuddy:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .workBuddy),
                agent: .workBuddy,
                events: [
                    ("PermissionRequest", nil),
                    ("Notification", nil),
                    ("Stop", nil),
                    ("StopFailure", nil)
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .deepSeekHarness:
            let hooksURL = primaryConfigURL(for: .deepSeekHarness)
            try installMatcherHooksJSON(
                at: hooksURL,
                agent: .deepSeekHarness,
                events: [
                    ("Notification", "permission_prompt|question|error"),
                    ("Stop", nil)
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
            let dshProfiles = dshHookPluginProfilePatchURLs()
            if !dshProfiles.isEmpty {
                for patchURL in dshProfiles {
                    try installDeepSeekDshHooksPatch(at: patchURL)
                }
                try removeManagedTOMLBlock(at: dshCordisPatchURL)
            } else {
                try installDeepSeekCordisPatch(at: dshCordisPatchURL, hooksFilePath: hooksURL.path)
            }
        case .geminiCLI:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .geminiCLI),
                agent: .geminiCLI,
                events: [
                    ("Notification", "*"),
                    ("AfterAgent", "*")
                ],
                includeTimeout: true,
                useEventNamePrefix: true
            )
        case .cursor:
            try installCursorHooksJSON(at: primaryConfigURL(for: .cursor))
        case .cline:
            try installClineHookScripts(in: configDirectoryURL(for: .cline))
        case .openCode:
            try writeOpenCodePlugin(at: primaryConfigURL(for: .openCode))
        case .copilotCLI:
            try writeCopilotHookFile(at: primaryConfigURL(for: .copilotCLI))
        case .kimiCode:
            try installTOMLHooks(
                at: primaryConfigURL(for: .kimiCode),
                agent: .kimiCode,
                events: Self.expectedEventNames(for: .kimiCode)
            )
        case .qoder:
            try installEventArrayHooksJSON(
                at: primaryConfigURL(for: .qoder),
                agent: .qoder,
                events: Self.expectedEventNames(for: .qoder)
            )
        case .qwenCode:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .qwenCode),
                agent: .qwenCode,
                events: [
                    ("Notification", nil),
                    ("Stop", nil)
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .iFlow:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .iFlow),
                agent: .iFlow,
                events: [
                    ("Notification", nil),
                    ("Stop", nil)
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .augment:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .augment),
                agent: .augment,
                events: [
                    ("Notification", nil),
                    ("Stop", nil)
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .windsurf:
            try installWindsurfHooksJSON(at: primaryConfigURL(for: .windsurf))
        case .antigravity:
            try installAntigravityHooksJSON(at: primaryConfigURL(for: .antigravity))
        case .trae:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .trae),
                agent: .trae,
                events: [
                    ("Notification", nil),
                    ("Stop", nil)
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .factoryDroid:
            try installMatcherHooksJSON(
                at: primaryConfigURL(for: .factoryDroid),
                agent: .factoryDroid,
                events: [
                    ("Notification", ""),
                    ("Stop", "")
                ],
                includeTimeout: false,
                useEventNamePrefix: false
            )
        case .kiro:
            try writeKiroHookFile(at: primaryConfigURL(for: .kiro))
        case .custom:
            break
        }
    }

    public func uninstall(_ kind: AgentKind) throws {
        guard kind != .custom else { return }
        switch kind {
        case .claudeCode, .workBuddy, .geminiCLI, .qwenCode, .iFlow, .augment, .trae, .factoryDroid:
            try removeTaggedMatcherEntriesJSON(at: primaryConfigURL(for: kind))
        case .codex:
            try removeTaggedMatcherEntriesJSON(at: primaryConfigURL(for: .codex))
            try removeManagedTOMLBlock(at: codexConfigTomlURL)
        case .deepSeekHarness:
            try removeManagedTOMLBlock(at: dshCordisPatchURL)
            for patchURL in allDshProfilePatchURLs() {
                try removeManagedTOMLBlock(at: patchURL)
            }
            let hooksURL = primaryConfigURL(for: .deepSeekHarness)
            if FileManager.default.fileExists(atPath: hooksURL.path) {
                try FileManager.default.removeItem(at: hooksURL)
            }
        case .cline:
            try removeClineHookScripts(in: configDirectoryURL(for: .cline))
        case .antigravity:
            try removeAntigravityHooksJSON(at: primaryConfigURL(for: .antigravity))
        case .cursor:
            try removeCursorEntriesJSON(at: primaryConfigURL(for: .cursor))
        case .openCode, .copilotCLI, .kiro:
            let url = primaryConfigURL(for: kind)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        case .kimiCode:
            try removeManagedTOMLBlock(at: primaryConfigURL(for: .kimiCode))
        case .qoder:
            try removeEventArrayEntriesJSON(at: primaryConfigURL(for: .qoder))
        case .windsurf:
            try removeWindsurfEntriesJSON(at: primaryConfigURL(for: .windsurf))
        case .custom:
            break
        }
    }

    // MARK: - Path Resolution

    private var codexConfigTomlURL: URL {
        homeDirectory.appendingPathComponent(".codex", isDirectory: true).appendingPathComponent("config.toml")
    }

    private var dshCordisPatchURL: URL {
        homeDirectory.appendingPathComponent(".dsh", isDirectory: true).appendingPathComponent("cordis.patch.yml")
    }

    private func allDshProfilePatchURLs() -> [URL] {
        let profilesDir = homeDirectory
            .appendingPathComponent(".dsh", isDirectory: true)
            .appendingPathComponent("profiles", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: profilesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { dir in
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { return nil }
            return dir.appendingPathComponent("cordis.patch.yml", isDirectory: false)
        }
    }

    private func dshHookPluginProfilePatchURLs() -> [URL] {
        let fm = FileManager.default
        return allDshProfilePatchURLs().filter { patchURL in
            let profileDir = patchURL.deletingLastPathComponent()
            let pluginDir = profileDir
                .appendingPathComponent("node_modules/@will2zhaoyc/dsh-hooks", isDirectory: true)
            if fm.fileExists(atPath: pluginDir.path) {
                return true
            }
            let pkgURL = profileDir.appendingPathComponent("package.json", isDirectory: false)
            if let pkgText = try? String(contentsOf: pkgURL, encoding: .utf8),
               pkgText.contains("@will2zhaoyc/dsh-hooks") {
                return true
            }
            return false
        }
    }

    public func configDirectoryURL(for kind: AgentKind) -> URL {
        switch kind {
        case .claudeCode: return homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        case .codex: return homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        case .workBuddy: return homeDirectory.appendingPathComponent(".workbuddy", isDirectory: true)
        case .deepSeekHarness: return homeDirectory.appendingPathComponent(".dsh", isDirectory: true)
        case .antigravity: return homeDirectory.appendingPathComponent(".gemini/config", isDirectory: true)
        case .geminiCLI: return homeDirectory.appendingPathComponent(".gemini", isDirectory: true)
        case .cursor: return homeDirectory.appendingPathComponent(".cursor", isDirectory: true)
        case .cline: return homeDirectory.appendingPathComponent("Documents/Cline/Hooks", isDirectory: true)
        case .openCode: return homeDirectory.appendingPathComponent(".config/opencode", isDirectory: true)
        case .copilotCLI: return homeDirectory.appendingPathComponent(".copilot", isDirectory: true)
        case .kimiCode: return homeDirectory.appendingPathComponent(".kimi-code", isDirectory: true)
        case .qoder: return homeDirectory.appendingPathComponent(".qoder", isDirectory: true)
        case .qwenCode: return homeDirectory.appendingPathComponent(".qwen", isDirectory: true)
        case .iFlow: return homeDirectory.appendingPathComponent(".iflow", isDirectory: true)
        case .augment: return homeDirectory.appendingPathComponent(".augment", isDirectory: true)
        case .windsurf: return homeDirectory.appendingPathComponent(".codeium/windsurf", isDirectory: true)
        case .trae: return homeDirectory.appendingPathComponent(".trae", isDirectory: true)
        case .factoryDroid: return homeDirectory.appendingPathComponent(".factory", isDirectory: true)
        case .kiro: return homeDirectory.appendingPathComponent(".kiro", isDirectory: true)
        case .custom: return homeDirectory
        }
    }

    public func primaryConfigURL(for kind: AgentKind) -> URL {
        let dir = configDirectoryURL(for: kind)
        switch kind {
        case .claudeCode, .workBuddy, .geminiCLI, .qwenCode, .iFlow, .augment, .factoryDroid:
            return dir.appendingPathComponent("settings.json")
        case .codex, .antigravity, .cursor, .qoder, .windsurf, .trae:
            return dir.appendingPathComponent("hooks.json")
        case .deepSeekHarness:
            return dir.appendingPathComponent("tally-hooks.json")
        case .cline:
            return dir.appendingPathComponent("TaskComplete")
        case .openCode: return dir.appendingPathComponent("plugins/tally-hook.js")
        case .copilotCLI: return dir.appendingPathComponent("hooks/tally-hook.json")
        case .kiro: return dir.appendingPathComponent("hooks/tally-hook.json")
        case .kimiCode: return dir.appendingPathComponent("config.toml")
        case .custom: return dir
        }
    }

    private func hasCLIExecutable(for kind: AgentKind) -> Bool {
        let binaryName: String
        switch kind {
        case .claudeCode: binaryName = "claude"
        case .codex: binaryName = "codex"
        case .workBuddy: binaryName = "workbuddy"
        case .deepSeekHarness: binaryName = "dsh"
        case .antigravity: binaryName = "agy"
        case .geminiCLI: binaryName = "gemini"
        case .cursor: binaryName = "cursor"
        case .cline: binaryName = "cline"
        case .openCode: binaryName = "opencode"
        case .copilotCLI: binaryName = "copilot"
        case .kimiCode: binaryName = "kimi"
        case .qoder: binaryName = "qoder"
        case .qwenCode: binaryName = "qwen"
        case .iFlow: binaryName = "iflow"
        case .augment: binaryName = "auggie"
        case .windsurf: binaryName = "windsurf"
        case .trae: binaryName = "trae"
        case .factoryDroid: binaryName = "droid"
        case .kiro: binaryName = "kiro"
        case .custom: return false
        }
        if let override = fileExistsOverride {
            return override(binaryName)
        }
        let fm = FileManager.default
        let searchDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".npm-global/bin").path,
            "/Applications/Cursor.app/Contents/Resources/app/bin",
            "/Applications/Windsurf.app/Contents/Resources/app/bin",
            "/Applications/Antigravity.app/Contents/Resources/app/bin"
        ] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
        return searchDirs.contains { fm.isExecutableFile(atPath: "\($0)/\(binaryName)") }
    }

    private func commandString(agent: AgentKind, event: String, forceStdoutJSON: Bool? = nil) -> String {
        let escapedPath = hookBinaryPath.replacingOccurrences(of: "\"", with: "\\\"")
        let useStdout = forceStdoutJSON ?? agent.expectsStdoutJSON
        let stdoutFlag = useStdout ? " --json-stdout" : ""
        return "\"\(escapedPath)\" --agent \(agent.rawValue) --event \(event)\(stdoutFlag)"
    }

    // Antigravity: root["tally-hook"] = { PreToolUse (ask_question only), Stop }
    private func installAntigravityHooksJSON(at url: URL) throws {
        var root = try readJSONObject(at: url)
        root[Self.marker] = [
            "PreToolUse": [
                [
                    "matcher": "ask_question|request_user_input",
                    "hooks": [
                        [
                            "type": "command",
                            "command": commandString(agent: .antigravity, event: "PreToolUse", forceStdoutJSON: false),
                            "timeout": 5
                        ]
                    ]
                ]
            ],
            "Stop": [
                [
                    "type": "command",
                    "command": commandString(agent: .antigravity, event: "Stop", forceStdoutJSON: true),
                    "timeout": 5
                ]
            ]
        ]
        try writeJSONObject(root, to: url)
    }

    private func removeAntigravityHooksJSON(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var root = try readJSONObject(at: url)
        guard root[Self.marker] != nil else { return }
        root.removeValue(forKey: Self.marker)
        try writeJSONObject(root, to: url)
    }

    // Kiro: { version: "v1", hooks: [ { name, enabled: true, when: { type }, then: { type: "command", command } } ] }
    private func writeKiroHookFile(at url: URL) throws {
        let payload: [String: Any] = [
            "version": "v1",
            "hooks": Self.expectedEventNames(for: .kiro).map { eventName in
                [
                    "name": "\(Self.marker)-\(eventName)",
                    "enabled": true,
                    "when": ["type": eventName],
                    "then": [
                        "type": "command",
                        "command": commandString(agent: .kiro, event: eventName, forceStdoutJSON: false)
                    ]
                ] as [String: Any]
            }
        ]
        try writeJSONObject(payload, to: url)
    }

    // MARK: - JSON Helpers

    private func readJSONObject(at url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(
                domain: "app.tally.agenthooks",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "配置文件不是有效的 JSON 对象：\(url.lastPathComponent)"]
            )
        }
        return obj
    }

    private func backupIfNeeded(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.fileExists(atPath: url.path) else { return }
        let backupURL = url.appendingPathExtension("tally.bak")
        if !fm.fileExists(atPath: backupURL.path) {
            try fm.copyItem(at: url, to: backupURL)
        }
    }

    private func writeJSONObject(_ obj: [String: Any], to url: URL) throws {
        try backupIfNeeded(url)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    private func containsMarker(_ item: Any) -> Bool {
        if let dict = item as? [String: Any] {
            for (_, v) in dict {
                if containsMarker(v) { return true }
            }
        } else if let arr = item as? [Any] {
            return arr.contains { containsMarker($0) }
        } else if let str = item as? String {
            return str.contains(Self.marker)
        }
        return false
    }

    // Claude / Codex / Gemini style: root["hooks"][EventName] = [ { matcher?, hooks: [ { type: "command", command: ... } ] } ]
    private func installMatcherHooksJSON(
        at url: URL,
        agent: AgentKind,
        events: [(name: String, matcher: String?)],
        includeTimeout: Bool,
        useEventNamePrefix: Bool
    ) throws {
        var root = try readJSONObject(at: url)
        guard var hooksMap = (root["hooks"] ?? [:]) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        let expectedSet = Set(events.map(\.name))
        var changed = false

        // Prune stale Tally-managed hooks from legacy events (e.g., PreToolUse / SessionStart) without touching user hooks.
        for key in Array(hooksMap.keys) where !expectedSet.contains(key) {
            guard var entries = hooksMap[key] as? [[String: Any]] else { continue }
            var keyModified = false
            for index in entries.indices.reversed() {
                if var leaves = entries[index]["hooks"] as? [[String: Any]] {
                    let before = leaves.count
                    leaves.removeAll(where: isTallyCommand)
                    if leaves.count != before {
                        keyModified = true
                        if leaves.isEmpty { entries.remove(at: index) }
                        else { entries[index]["hooks"] = leaves }
                    }
                } else if isTallyCommand(entries[index]) {
                    entries.remove(at: index)
                    keyModified = true
                }
            }
            if keyModified {
                changed = true
                if entries.isEmpty { hooksMap.removeValue(forKey: key) }
                else { hooksMap[key] = entries }
            }
        }

        for (eventName, matcher) in events {
            guard var entries = (hooksMap[eventName] ?? []) as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
            // Codex identifies a hook by event, wrapper index and leaf index. Keep all three stable.
            var found = false
            for i in entries.indices {
                guard var leaves = entries[i]["hooks"] as? [[String: Any]] else { continue }
                for j in leaves.indices where isTallyCommand(leaves[j]) {
                    found = true
                    let command = commandString(agent: agent, event: eventName)
                    if leaves[j]["command"] as? String != command {
                        leaves[j]["command"] = command
                        entries[i]["hooks"] = leaves
                        changed = true
                    }
                }
            }
            if found {
                hooksMap[eventName] = entries
                continue
            }
            changed = true

            var leaf: [String: Any] = [
                "type": "command",
                "command": commandString(agent: agent, event: eventName)
            ]
            if useEventNamePrefix {
                leaf["name"] = "\(Self.marker)-\(eventName)"
            }
            if includeTimeout {
                leaf["timeout"] = 5000
            }

            var wrapper: [String: Any] = ["hooks": [leaf]]
            if let matcher {
                wrapper["matcher"] = matcher
            }
            entries.append(wrapper)
            hooksMap[eventName] = entries
        }

        guard changed else { return }
        root["hooks"] = hooksMap
        try writeJSONObject(root, to: url)
    }

    private func isTallyCommand(_ leaf: [String: Any]) -> Bool {
        guard let command = leaf["command"] as? String else { return false }
        return command.range(of: #"^"/[^"\r\n]*/tally-hook" --agent [a-z0-9-]+ --event [A-Za-z0-9_.-]+( --json-stdout)?$"#, options: .regularExpression) != nil
    }

    private func containsTallyCommandInEntries(_ value: Any) -> Bool {
        guard let entries = value as? [[String: Any]] else { return false }
        return entries.contains { entry in
            if let leaves = entry["hooks"] as? [[String: Any]] {
                return leaves.contains(where: isTallyCommand)
            }
            return isTallyCommand(entry)
        }
    }

    private func hasStaleTallyEvent(in text: String, agent: AgentKind, expected: Set<String>) -> Bool {
        if agent == .openCode {
            return text.contains("\"session.status\"")
        }
        let pattern = #"--agent "# + NSRegularExpression.escapedPattern(for: agent.rawValue) + #" --event ([A-Za-z0-9_.-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, range: nsRange) {
            if let r = Range(match.range(at: 1), in: text) {
                let ev = String(text[r])
                if !expected.contains(ev) {
                    return true
                }
            }
        }
        return false
    }

    private func removeTaggedMatcherEntriesJSON(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var root = try readJSONObject(at: url)
        guard var hooksMap = root["hooks"] as? [String: Any] else { return }

        for key in Array(hooksMap.keys) {
            guard var entries = hooksMap[key] as? [[String: Any]] else { continue }
            for index in entries.indices.reversed() {
                if var leaves = entries[index]["hooks"] as? [[String: Any]] {
                    let count = leaves.count
                    leaves.removeAll(where: isTallyCommand)
                    guard leaves.count != count else { continue }
                    if leaves.isEmpty { entries.remove(at: index) }
                    else { entries[index]["hooks"] = leaves }
                } else if isTallyCommand(entries[index]) {
                    entries.remove(at: index)
                }
            }
            if entries.isEmpty {
                hooksMap.removeValue(forKey: key)
            } else {
                hooksMap[key] = entries
            }
        }

        if hooksMap.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooksMap
        }
        try writeJSONObject(root, to: url)
    }

    // Cursor: { version: 1, hooks: { stop } }
    private func installCursorHooksJSON(at url: URL) throws {
        var root = try readJSONObject(at: url)
        if root["version"] == nil { root["version"] = 1 }
        var hooksMap = (root["hooks"] as? [String: Any]) ?? [:]
        let expected = Set(Self.expectedEventNames(for: .cursor))
        for key in Array(hooksMap.keys) where !expected.contains(key) {
            guard var entries = hooksMap[key] as? [[String: Any]] else { continue }
            entries.removeAll { containsMarker($0) }
            if entries.isEmpty { hooksMap.removeValue(forKey: key) } else { hooksMap[key] = entries }
        }
        for eventName in Self.expectedEventNames(for: .cursor) {
            var entries = (hooksMap[eventName] as? [[String: Any]]) ?? []
            entries.removeAll { containsMarker($0) }
            entries.append(["command": commandString(agent: .cursor, event: eventName)])
            hooksMap[eventName] = entries
        }
        root["hooks"] = hooksMap
        try writeJSONObject(root, to: url)
    }

    private func removeCursorEntriesJSON(at url: URL) throws {
        try removeTaggedMatcherEntriesJSON(at: url)
    }

    // Windsurf: { hooks: { post_response: [{ name, command, enabled }] } }
    private func installWindsurfHooksJSON(at url: URL) throws {
        var root = try readJSONObject(at: url)
        var hooksMap = (root["hooks"] as? [String: Any]) ?? [:]
        let expected = Set(Self.expectedEventNames(for: .windsurf))
        for key in Array(hooksMap.keys) where !expected.contains(key) {
            guard var entries = hooksMap[key] as? [[String: Any]] else { continue }
            entries.removeAll { containsMarker($0) }
            if entries.isEmpty { hooksMap.removeValue(forKey: key) } else { hooksMap[key] = entries }
        }
        for eventName in Self.expectedEventNames(for: .windsurf) {
            var entries = (hooksMap[eventName] as? [[String: Any]]) ?? []
            entries.removeAll { containsMarker($0) }
            entries.append([
                "name": "\(Self.marker)-\(eventName)",
                "command": commandString(agent: .windsurf, event: eventName),
                "enabled": true
            ])
            hooksMap[eventName] = entries
        }
        root["hooks"] = hooksMap
        try writeJSONObject(root, to: url)
    }

    private func removeWindsurfEntriesJSON(at url: URL) throws {
        try removeTaggedMatcherEntriesJSON(at: url)
    }

    // Qoder: { hooks: [ { event, type: "command", command } ] }
    private func installEventArrayHooksJSON(at url: URL, agent: AgentKind, events: [String]) throws {
        var root = try readJSONObject(at: url)
        var hooksList = (root["hooks"] as? [[String: Any]]) ?? []
        hooksList.removeAll { containsMarker($0) }
        for eventName in events {
            hooksList.append([
                "event": eventName,
                "type": "command",
                "command": commandString(agent: agent, event: eventName)
            ])
        }
        root["hooks"] = hooksList
        try writeJSONObject(root, to: url)
    }

    private func removeEventArrayEntriesJSON(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var root = try readJSONObject(at: url)
        guard var hooksList = root["hooks"] as? [[String: Any]] else { return }
        hooksList.removeAll { containsMarker($0) }
        if hooksList.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooksList
        }
        try writeJSONObject(root, to: url)
    }

    // MARK: - Standalone Drop-in Plugins / Hooks

    private func writeOpenCodePlugin(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let escapedBinary = hookBinaryPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let js = """
        // Auto-managed by Tally (tally-hook). Safe to remove cleanly from Tally Settings.
        import { spawnSync } from "node:child_process";

        const HOOK_BIN = "\(escapedBinary)";
        const TRACKED = new Set(["permission.asked", "question.asked", "session.idle", "session.error"]);

        export const TallyHookPlugin = async () => {
          return {
            event: async ({ event }) => {
              if (!event || !TRACKED.has(event.type)) return;
              try {
                spawnSync(HOOK_BIN, ["--agent", "opencode", "--event", event.type, "--cwd", process.cwd()], {
                  input: JSON.stringify(event),
                  timeout: 450,
                  stdio: ["pipe", "ignore", "ignore"],
                  windowsHide: true,
                });
              } catch {}
            },
          };
        };
        """
        try js.write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeCopilotHookFile(at url: URL) throws {
        let payload: [String: Any] = [
            "version": "1",
            "hooks": Self.expectedEventNames(for: .copilotCLI).map { eventName in
                [
                    "event": eventName,
                    "command": commandString(agent: .copilotCLI, event: eventName)
                ]
            }
        ]
        try writeJSONObject(payload, to: url)
    }

    private func installClineHookScripts(in dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for legacyEv in Self.legacyClineEventNames {
            let legacyURL = dir.appendingPathComponent(legacyEv, isDirectory: false)
            if fm.fileExists(atPath: legacyURL.path),
               let text = try? String(contentsOf: legacyURL, encoding: .utf8),
               text.contains(Self.marker) {
                try fm.removeItem(at: legacyURL)
            }
        }
        for evName in Self.expectedEventNames(for: .cline) {
            let scriptURL = dir.appendingPathComponent(evName, isDirectory: false)
            if fm.fileExists(atPath: scriptURL.path) {
                let existing = (try? String(contentsOf: scriptURL, encoding: .utf8)) ?? ""
                if !existing.contains(Self.marker) {
                    continue
                }
            }
            let cmd = commandString(agent: .cline, event: evName, forceStdoutJSON: false)
            let script = """
            #!/bin/sh
            # Auto-managed by Tally (tally-hook). Safe to remove from Tally Settings.
            \(cmd) >/dev/null 2>&1 || true
            printf '{"cancel":false}\\n'
            """
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: scriptURL.path)
        }
    }

    private func removeClineHookScripts(in dir: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return }
        for evName in Self.expectedEventNames(for: .cline) + Self.legacyClineEventNames {
            let scriptURL = dir.appendingPathComponent(evName, isDirectory: false)
            guard fm.fileExists(atPath: scriptURL.path) else { continue }
            if let text = try? String(contentsOf: scriptURL, encoding: .utf8), text.contains(Self.marker) {
                try fm.removeItem(at: scriptURL)
            }
        }
    }

    private func installDeepSeekDshHooksPatch(at url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = fm.fileExists(atPath: url.path) ? (try String(contentsOf: url, encoding: .utf8)) : ""
        try backupIfNeeded(url)

        var cleaned = stripManagedBlock(existing)
        let notifCmd = commandString(agent: .deepSeekHarness, event: "Notification")
            .replacingOccurrences(of: "'", with: "''")
        let stopCmd = commandString(agent: .deepSeekHarness, event: "Stop")
            .replacingOccurrences(of: "'", with: "''")
        let block = """
        \(Self.tomlBeginMarker)
        - id: dsh-hooks
          name: '@will2zhaoyc/dsh-hooks'
          config:
            enabled: true
            hooks:
              Notification:
                - matcher: 'permission_prompt|question|error'
                  hooks:
                    - type: command
                      command: '\(notifCmd)'
                      timeout: 10
                      async: true
              Stop:
                - matcher: '*'
                  hooks:
                    - type: command
                      command: '\(stopCmd)'
                      timeout: 10
                      async: true
        \(Self.tomlEndMarker)
        """
        let suffix = (cleaned.isEmpty || cleaned.hasSuffix("\n")) ? "" : "\n"
        cleaned += "\(suffix)\(block)\n"
        try cleaned.write(to: url, atomically: true, encoding: .utf8)
    }

    private func installDeepSeekCordisPatch(at url: URL, hooksFilePath: String) throws {
        let fm = FileManager.default
        let existing = fm.fileExists(atPath: url.path) ? (try String(contentsOf: url, encoding: .utf8)) : ""
        try backupIfNeeded(url)

        var cleaned = stripManagedBlock(existing)
        let yamlPath = hooksFilePath.replacingOccurrences(of: "'", with: "''")
        let block = """
        \(Self.tomlBeginMarker)
        - insert:
            - id: tally-agent-hooks
              name: '@deepseek-ai/dsh-hooks-claude-code'
              config:
                configPath: '\(yamlPath)'
        \(Self.tomlEndMarker)
        """
        let suffix = (cleaned.isEmpty || cleaned.hasSuffix("\n")) ? "" : "\n"
        cleaned += "\(suffix)\(block)\n"
        try cleaned.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - TOML Helpers

    // Only read the global feature flag, never a comment, profile or hook trust record.
    private func codexFeatures() throws -> (enabled: Bool?, section: Int?, lines: [String], newline: String) {
        let url = codexConfigTomlURL
        let text = FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : ""
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let lines = text.components(separatedBy: newline)
        var section: Int?
        var table = ""
        var enabled: Bool?
        for (index, line) in lines.enumerated() {
            let token = line.prefix { $0 != "#" }.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
            if token.hasPrefix("[") {
                table = String(token)
                if table == "[features]" { section = index }
                continue
            }
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = table.isEmpty ? String(pair[0]) : (table == "[features]" ? "features.\(pair[0])" : "")
            if key == "features.hooks" || key == "features.codex_hooks" {
                if pair[1] != "true" { return (false, section, lines, newline) }
                enabled = true
            } else if key == "features" {
                // An inline table cannot be reopened as [features]. Respect its explicit opt-out.
                if pair[1].contains("hooks=false") { return (false, section, lines, newline) }
                enabled = true
            } else if table.isEmpty && key.hasPrefix("features.") {
                enabled = true
            }
        }
        return (enabled, section, lines, newline)
    }

    private func installCodexFeatureFlag(at url: URL) throws {
        let config = try codexFeatures()
        guard config.enabled == nil else { return }
        var lines = config.lines
        if config.section == nil { lines.append("[features]") }
        let index = config.section.map { $0 + 1 } ?? lines.endIndex
        lines.insert(contentsOf: [Self.tomlBeginMarker, "hooks = true", Self.tomlEndMarker], at: index)
        try backupIfNeeded(url)
        try lines.joined(separator: config.newline).write(to: url, atomically: true, encoding: .utf8)
    }

    private func installTOMLHooks(at url: URL, agent: AgentKind, events: [String]) throws {
        let fm = FileManager.default
        let existing = fm.fileExists(atPath: url.path) ? (try String(contentsOf: url, encoding: .utf8)) : ""
        try backupIfNeeded(url)

        var cleaned = stripManagedBlock(existing)
        let blocks = events.map { eventName -> String in
            let cmd = commandString(agent: agent, event: eventName).replacingOccurrences(of: "\"", with: "\\\"")
            return """
            [[hooks]]
            event = "\(eventName)"
            command = "\(cmd)"
            timeout = 3000
            """
        }.joined(separator: "\n\n")

        let suffix = (cleaned.isEmpty || cleaned.hasSuffix("\n")) ? "" : "\n"
        cleaned += "\(suffix)\n\(Self.tomlBeginMarker)\n\(blocks)\n\(Self.tomlEndMarker)\n"
        try cleaned.write(to: url, atomically: true, encoding: .utf8)
    }

    private func removeManagedTOMLBlock(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let existing = try String(contentsOf: url, encoding: .utf8)
        let stripped = stripManagedBlock(existing)
        if stripped != existing {
            try stripped.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static let legacyBeginMarkers: Set<String> = [
        tomlBeginMarker,
        "# >>> tally-agent-hook >>>"
    ]
    private static let legacyEndMarkers: Set<String> = [
        tomlEndMarker,
        "# <<< tally-agent-hook <<<"
    ]

    private func stripManagedBlock(_ content: String) -> String {
        let lines = content.components(separatedBy: .newlines)
        var kept: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if Self.legacyBeginMarkers.contains(trimmed) {
                skipping = true
                continue
            }
            if Self.legacyEndMarkers.contains(trimmed) {
                skipping = false
                continue
            }
            if !skipping {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }
}
