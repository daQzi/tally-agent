import Darwin
import DingPinCore
import Foundation
import Testing

@Suite("Agent Native Hooks, Installer, Presence Router & Webhook Privacy")
struct AgentHookTests {
    @Test("Read a complete Codex event even if the helper exits first or writes in chunks")
    func hookSocketDelivery() throws {
        for chunked in [false, true] {
            var pair = [Int32](repeating: -1, count: 2)
            try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
            let reader = pair[0], writer = pair[1]
            defer { Darwin.close(reader) }
            let message = AgentHookRawPayload(agent: "codex", event: "Stop", rawJSON: chunked ? String(repeating: "\"", count: 40_000) : "{}")
            let line = try JSONEncoder().encode(message) + Data([0x0a])
            let file = FileHandle(fileDescriptor: writer, closeOnDealloc: true)
            if chunked {
                // A busy runner may not schedule a global queue before the socket timeout.
                // Synchronize on the first write, just as a connected helper would do.
                var noSigPipe: Int32 = 1
                try #require(setsockopt(writer, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) == 0)
                let started = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    defer { try? file.close() }
                    do {
                        try file.write(contentsOf: line.prefix(1024))
                        started.signal()
                        try file.write(contentsOf: line.dropFirst(1024))
                    } catch {
                        Issue.record(error)
                        started.signal()
                    }
                }
                try #require(started.wait(timeout: .now() + 10) == .success)
            } else {
                try file.write(contentsOf: line)
                try file.close()
            }
            // Exercise buffered data with no wait and fragmented data without a scheduler benchmark.
            let received = AgentHookSocketReader.readLine(from: reader, timeout: chunked ? .seconds(10) : .milliseconds(0))
            #expect(try JSONDecoder().decode(AgentHookRawPayload.self, from: received) == message)
        }
    }

    @Test("AgentKind maps all 19 mainstream identifiers including DeepSeek Harness, Cline, Qwen, iFlow, Augment plus custom and tier flags")
    func agentKindMappingAndTiers() {
        #expect(AgentKind.installableCases.count == 19)
        #expect(AgentKind.installableCases.filter(\.isCoreTier) == [
            .claudeCode, .codex, .workBuddy, .deepSeekHarness, .antigravity, .geminiCLI, .cursor, .cline, .openCode
        ])
        #expect(AgentKind.fromCLIIdentifier("claude-code") == .claudeCode)
        #expect(AgentKind.fromCLIIdentifier("codex-cli") == .codex)
        #expect(AgentKind.fromCLIIdentifier("workbuddy") == .workBuddy)
        #expect(AgentKind.fromCLIIdentifier("codebuddy") == .workBuddy)
        #expect(AgentKind.fromCLIIdentifier("dsh") == .deepSeekHarness)
        #expect(AgentKind.fromCLIIdentifier("deepseek-harness") == .deepSeekHarness)
        #expect(AgentKind.fromCLIIdentifier("antigravity") == .antigravity)
        #expect(AgentKind.fromCLIIdentifier("agy") == .antigravity)
        #expect(AgentKind.fromCLIIdentifier("gemini-cli") == .geminiCLI)
        #expect(AgentKind.fromCLIIdentifier("cursor-cli") == .cursor)
        #expect(AgentKind.fromCLIIdentifier("cline") == .cline)
        #expect(AgentKind.fromCLIIdentifier("open-code") == .openCode)
        #expect(AgentKind.fromCLIIdentifier("github-copilot") == .copilotCLI)
        #expect(AgentKind.fromCLIIdentifier("kimi-code") == .kimiCode)
        #expect(AgentKind.fromCLIIdentifier("qoder") == .qoder)
        #expect(AgentKind.fromCLIIdentifier("qwen-code") == .qwenCode)
        #expect(AgentKind.fromCLIIdentifier("iflow") == .iFlow)
        #expect(AgentKind.fromCLIIdentifier("auggie") == .augment)
        #expect(AgentKind.fromCLIIdentifier("cascade") == .windsurf)
        #expect(AgentKind.fromCLIIdentifier("trae") == .trae)
        #expect(AgentKind.fromCLIIdentifier("factory-droid") == .factoryDroid)
        #expect(AgentKind.fromCLIIdentifier("kiro") == .kiro)
        #expect(AgentKind.fromCLIIdentifier("my-custom-script") == .custom)

        #expect(AgentKind.geminiCLI.expectsStdoutJSON == true)
        #expect(AgentKind.cursor.expectsStdoutJSON == true)
        #expect(AgentKind.claudeCode.expectsStdoutJSON == false)
    }

    @Test("AgentHookNormalizer handles all Orca agents, loop guards, and completion phases")
    func normalizerCoversAllAgentsAndLoopGuard() {
        // Claude Code recursive Stop guard returns nil
        let claudeLoop = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "claude",
            event: "Stop",
            rawJSON: #"{"hook_event_name":"Stop","stop_hook_active":true,"cwd":"/tmp/demo"}"#,
            pid: 100
        ))
        #expect(claudeLoop == nil)

        // Claude Code Stop normally completes
        let claudeStop = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "claude-code",
            event: "Stop",
            rawJSON: #"{"hook_event_name":"Stop","stop_hook_active":false,"session_id":"c-1","cwd":"/work/app","last_assistant_message":"All checks passed"}"#,
            pid: 101
        ))
        #expect(claudeStop?.agent == .claudeCode)
        #expect(claudeStop?.phase == .completed)
        #expect(claudeStop?.sessionID == "c-1")
        #expect(claudeStop?.projectName == "app")

        // WorkBuddy / CodeBuddy contracts: stop_hook_active guard, last_assistant_message, StopFailure, PermissionRequest, auth_success idle
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "workbuddy",
            event: "Stop",
            rawJSON: #"{"hook_event_name":"Stop","stop_hook_active":true,"cwd":"/work/wb"}"#,
            pid: 120
        )) == nil)
        let wbDone = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "codebuddy",
            event: "Stop",
            rawJSON: #"{"session_id":"wb-1","cwd":"/work/wb","last_assistant_message":"WorkBuddy finished **task**"}"#,
            pid: 120
        ))
        #expect(wbDone?.agent == .workBuddy)
        #expect(wbDone?.phase == .completed)
        #expect(wbDone?.detail == "WorkBuddy finished task")
        #expect(wbDone?.markdownBody == "WorkBuddy finished **task**")
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "workbuddy",
            event: "StopFailure",
            cwd: "/work/wb",
            pid: 120
        ))?.phase == .failed)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "workbuddy",
            event: "PermissionRequest",
            rawJSON: #"{"tool_name":"Bash","tool_input":{"command":"npm publish"}}"#,
            cwd: "/work/wb",
            pid: 120
        ))?.phase == .needsAttention)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "workbuddy",
            event: "Notification",
            rawJSON: #"{"notification_type":"auth_success","message":"auth_success: dev"}"#,
            cwd: "/work/wb",
            pid: 120
        ))?.phase == .idle)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "workbuddy",
            event: "Notification",
            rawJSON: #"{"notification_type":"permission_prompt","message":"Need approval"}"#,
            cwd: "/work/wb",
            pid: 120
        ))?.phase == .needsAttention)

        // Claude Code PreToolUse -> working with command
        let claudePre = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "claude",
            event: "PreToolUse",
            rawJSON: #"{"tool_name":"Bash","tool_input":{"command":"swift test"}}"#,
            cwd: "/work/repo",
            pid: 102
        ))
        #expect(claudePre?.phase == .working)
        #expect(claudePre?.command == "swift test")

        // Codex PermissionRequest -> needsAttention & agent-turn-complete -> completed
        let codexPerm = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "codex",
            event: "PermissionRequest",
            rawJSON: #"{"thread_id":"tx-9","command":"git push origin main"}"#,
            cwd: "/work/repo",
            pid: 103
        ))
        #expect(codexPerm?.agent == .codex)
        #expect(codexPerm?.phase == .needsAttention)
        #expect(codexPerm?.headline.contains("git push origin main") == true)

        let codexDone = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "codex",
            event: "agent-turn-complete",
            rawJSON: #"{"last-assistant-message":"Finished refactor"}"#,
            cwd: "/work/repo",
            pid: 104
        ))
        #expect(codexDone?.phase == .completed)
        #expect(codexDone?.detail == "Finished refactor")

        // Gemini CLI AfterAgent -> completed, BeforeTool -> working
        let geminiDone = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "gemini",
            event: "AfterAgent",
            rawJSON: #"{"prompt_response":"Done"}"#,
            cwd: "/work/g",
            pid: 105
        ))
        #expect(geminiDone?.agent == .geminiCLI)
        #expect(geminiDone?.phase == .completed)

        let geminiTool = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "gemini",
            event: "BeforeTool",
            cwd: "/work/g",
            pid: 105
        ))
        #expect(geminiTool?.phase == .working)

        // Cursor beforeShellExecution -> working, stop -> completed
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "cursor",
            event: "beforeShellExecution",
            cwd: "/work/cur",
            pid: 106
        ))?.phase == .working)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "cursor",
            event: "stop",
            cwd: "/work/cur",
            pid: 106
        ))?.phase == .completed)

        // OpenCode permission.asked / question.asked / session.status / session.error
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "opencode",
            event: "permission.asked",
            rawJSON: #"{"properties":{"sessionID":"oc-1"}}"#,
            cwd: "/work/oc",
            pid: 107
        ))?.phase == .needsAttention)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "opencode",
            event: "question.asked",
            cwd: "/work/oc",
            pid: 107
        ))?.phase == .needsAttention)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "opencode",
            event: "session.status",
            rawJSON: #"{"properties":{"status":{"type":"idle"}}}"#,
            cwd: "/work/oc",
            pid: 107
        ))?.phase == .completed)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "opencode",
            event: "session.error",
            cwd: "/work/oc",
            pid: 107
        ))?.phase == .failed)

        // Supplemented failure, interrupt, and pre-execution events
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "claude",
            event: "StopFailure",
            cwd: "/work/app",
            pid: 108
        ))?.phase == .failed)
        let codexInterrupt = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "codex",
            event: "Interrupt",
            cwd: "/work/app",
            pid: 109
        ))
        #expect(codexInterrupt?.phase == .failed)
        #expect(codexInterrupt?.headline.contains("任务已中断") == true)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "codex",
            event: "SessionStart",
            cwd: "/work/app",
            pid: 109
        ))?.phase == .working)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "gemini",
            event: "BeforeAgent",
            cwd: "/work/g",
            pid: 110
        ))?.phase == .working)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "cursor",
            event: "beforeMCPExecution",
            cwd: "/work/cur",
            pid: 111
        ))?.phase == .working)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "copilot",
            event: "errorOccurred",
            cwd: "/work/cop",
            pid: 112
        ))?.phase == .failed)

        // Antigravity (反重力) contracts: ask_question, NO_TOOL_CALL, ERROR, USER_CANCELED, workspacePaths
        let agyAsk = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "agy",
            event: "PreToolUse",
            rawJSON: #"{"conversationId":"conv-1","workspacePaths":["/work/agy-proj"],"toolCall":{"name":"ask_question"}}"#,
            pid: 113
        ))
        #expect(agyAsk?.agent == .antigravity)
        #expect(agyAsk?.phase == .needsAttention)
        #expect(agyAsk?.projectName == "agy-proj")
        #expect(agyAsk?.headline.contains("等待你回答问题") == true)

        let agyDone = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "antigravity",
            event: "Stop",
            rawJSON: #"{"conversationId":"conv-1","workspacePaths":["/work/agy-proj"],"terminationReason":"NO_TOOL_CALL","lastUserInput":"Ship hooks"}"#,
            pid: 113
        ))
        #expect(agyDone?.phase == .completed)
        #expect(agyDone?.detail.contains("Ship hooks") == true)

        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "antigravity",
            event: "Stop",
            rawJSON: #"{"terminationReason":"ERROR","error":"build failed"}"#,
            cwd: "/work/agy-proj",
            pid: 113
        ))?.phase == .failed)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "antigravity",
            event: "Stop",
            rawJSON: #"{"terminationReason":"USER_CANCELED"}"#,
            cwd: "/work/agy-proj",
            pid: 113
        ))?.phase == .idle)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "antigravity",
            event: "PreInvocation",
            cwd: "/work/agy-proj",
            pid: 113
        ))?.phase == .working)

        // DeepSeek Harness & Cline contracts
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "dsh",
            event: "SubagentStop",
            cwd: "/work/dsh",
            pid: 121
        ))?.phase == .working)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "dsh",
            event: "Stop",
            rawJSON: #"{"stop_hook_active":true}"#,
            cwd: "/work/dsh",
            pid: 121
        )) == nil)
        let clineAsk = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "cline",
            event: "PreToolUse",
            rawJSON: #"{"preToolUse":{"toolName":"ask_followup_question","parameters":{"question":"Deploy now?"}}}"#,
            cwd: "/work/cline",
            pid: 122
        ))
        #expect(clineAsk?.agent == .cline)
        #expect(clineAsk?.phase == .needsAttention)
        #expect(clineAsk?.detail == "Deploy now?")
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(agent: "cline", event: "TaskComplete", cwd: "/work/cline", pid: 122))?.phase == .completed)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(agent: "cline", event: "TaskCancel", cwd: "/work/cline", pid: 122))?.phase == .idle)
        #expect(AgentHookNormalizer.normalize(AgentHookRawPayload(agent: "cline", event: "TaskStart", cwd: "/work/cline", pid: 122))?.phase == .working)

        // Tier 2 + custom emit
        for (cli, expected) in [
            ("copilot", AgentKind.copilotCLI),
            ("kimi", .kimiCode),
            ("qoder", .qoder),
            ("qwen", .qwenCode),
            ("iflow", .iFlow),
            ("auggie", .augment),
            ("windsurf", .windsurf),
            ("trae", .trae),
            ("factory-droid", .factoryDroid),
            ("kiro", .kiro),
            ("custom", .custom)
        ] {
            let ev = AgentHookNormalizer.normalize(AgentHookRawPayload(
                agent: cli,
                event: "Notification",
                message: "Approve change",
                phase: cli == "custom" ? "needs_attention" : nil,
                cwd: "/work/\(cli)",
                pid: 200
            ))
            #expect(ev?.agent == expected)
            #expect(ev?.phase == .needsAttention)
        }
    }

    @Test("AgentHookNormalizer scrubs API keys, Bearer tokens, and secret assignments")
    func normalizerScrubsSecrets() {
        let ev = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "custom",
            event: "emit",
            message: "Failed with sk-1234567890abcdef and ghp_abcdefghijklmnop1234 Bearer eyJ0eXAiOiJKV1QiLCJhbGc token=super_secret_pw",
            phase: "failed",
            cwd: "/tmp/proj",
            pid: 300
        ))
        #expect(ev != nil)
        let detail = ev?.detail ?? ""
        #expect(!detail.contains("sk-1234567890abcdef"))
        #expect(!detail.contains("ghp_abcdefghijklmnop1234"))
        #expect(!detail.contains("eyJ0eXAiOiJKV1QiLCJhbGc"))
        #expect(!detail.contains("super_secret_pw"))
        #expect(detail.contains("[REDACTED]"))
    }

    @Test("Zero-watch auto-notify, completion+attention+failure defaults & auto-install are enforced")
    func strictGatingAndCompletionDefaults() throws {
        let cfg = AgentHookConfig()
        #expect(cfg.enabled == true)
        #expect(cfg.autoWatchUnpinnedSessions == true)
        #expect(cfg.notifyOnCompletion == true)
        #expect(cfg.autoInstallDetectedAgents == true)
        #expect(cfg.disabledAgents.isEmpty)
        #expect(cfg.presenceAwaySeconds == 45)
        #expect(cfg.alwaysDispatchExternalPush == false)
        #expect(cfg.externalPushLinkMode == .appScheme)
        let legacy = try JSONDecoder().decode(AgentHookConfig.self, from: Data(#"{"externalPushLinkMode":"webRemote"}"#.utf8))
        #expect(legacy.externalPushLinkMode == .appScheme)

        let decodedState = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(decodedState.watchAlertsPaused == false)
        #expect(decodedState.agentHookConfig.autoWatchUnpinnedSessions == true)
        #expect(decodedState.agentHookConfig.notifyOnCompletion == true)
        #expect(decodedState.agentHookConfig.autoInstallDetectedAgents == true)
        #expect(decodedState.agentHookConfig.disabledAgents.isEmpty)

        #expect(AgentHookPhase.needsAttention.shouldNotify(notifyOnCompletion: true) == true)
        #expect(AgentHookPhase.failed.shouldNotify(notifyOnCompletion: true) == true)
        #expect(AgentHookPhase.completed.shouldNotify(notifyOnCompletion: true) == true)
        #expect(AgentHookPhase.working.shouldNotify(notifyOnCompletion: true) == false)
        #expect(AgentHookPhase.idle.shouldNotify(notifyOnCompletion: true) == false)
        #expect(AgentHookPhase.completed.shouldNotify(notifyOnCompletion: false) == false)
        #expect(AgentHookPhase.needsAttention.shouldNotify(notifyOnCompletion: false) == true)
        #expect(AgentHookPhase.failed.shouldNotify(notifyOnCompletion: false) == true)
    }

    @Test("AgentHookInstaller cleanly installs, preserves user config/backups, and uninstalls all 9 agents")
    func installerLifecycleAllNineAgents() throws {
        let fm = FileManager.default
        let fakeHome = fm.temporaryDirectory.appendingPathComponent("tally-hook-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fakeHome) }

        let fakeBin = fakeHome.appendingPathComponent("bin/tally-hook").path
        let installer = AgentHookInstaller(
            homeDirectory: fakeHome,
            hookBinaryPath: fakeBin,
            executableExists: { _ in false }
        )

        // Pre-seed Claude settings with existing user keys and custom Stop hook
        let claudeDir = installer.configDirectoryURL(for: .claudeCode)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let claudeSettingsURL = installer.primaryConfigURL(for: .claudeCode)
        let initialClaudeJSON = """
        {
          "theme": "dark",
          "hooks": {
            "Stop": [
              {
                "matcher": "user",
                "hooks": [{ "type": "command", "command": "echo keep-me" }]
              }
            ]
          }
        }
        """
        try initialClaudeJSON.write(to: claudeSettingsURL, atomically: true, encoding: .utf8)

        // Pre-seed WorkBuddy ~/.workbuddy/settings.json with existing settings keys
        let wbDir = installer.configDirectoryURL(for: .workBuddy)
        try fm.createDirectory(at: wbDir, withIntermediateDirectories: true)
        let wbSettingsURL = installer.primaryConfigURL(for: .workBuddy)
        try #"{"claw":{"enabled":true},"enabledPlugins":{"demo":true}}"#.write(to: wbSettingsURL, atomically: true, encoding: .utf8)

        // Pre-seed DeepSeek ~/.dsh/cordis.patch.yml with existing Orca block
        let dshDir = installer.configDirectoryURL(for: .deepSeekHarness)
        try fm.createDirectory(at: dshDir, withIntermediateDirectories: true)
        let dshPatchURL = dshDir.appendingPathComponent("cordis.patch.yml")
        try """
        # >>> orca-managed-dsh-hooks (managed by Orca; do not edit) >>>
        - insert:
            - id: orca-agent-hooks
              name: '@deepseek-ai/dsh-hooks-claude-code'
              config:
                configPath: '/tmp/orca-dsh-hooks.json'
        # <<< orca-managed-dsh-hooks <<<
        """.write(to: dshPatchURL, atomically: true, encoding: .utf8)

        // Pre-seed Cline ~/Documents/Cline/Hooks/PreToolUse with a custom user script
        let clineDir = installer.configDirectoryURL(for: .cline)
        try fm.createDirectory(at: clineDir, withIntermediateDirectories: true)
        let customClineHook = clineDir.appendingPathComponent("PreToolUse")
        try "#!/bin/sh\necho keep-custom-cline\n".write(to: customClineHook, atomically: true, encoding: .utf8)

        // Pre-seed Antigravity ~/.gemini/config/hooks.json with an existing orca-status block
        let agyHooksURL = installer.primaryConfigURL(for: .antigravity)
        try fm.createDirectory(at: agyHooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        {
          "orca-status": {
            "Stop": [{ "type": "command", "command": "echo keep-orca" }]
          }
        }
        """.write(to: agyHooksURL, atomically: true, encoding: .utf8)

        // Pre-seed Codex config.toml with user [features]
        let codexDir = installer.configDirectoryURL(for: .codex)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexTomlURL = codexDir.appendingPathComponent("config.toml")
        try "model = \"gpt-5\"\n\n[features]\nfoo = true\n".write(to: codexTomlURL, atomically: true, encoding: .utf8)

        // Install all 13 agents -> idempotent -> uninstall
        for kind in AgentKind.installableCases {
            try installer.install(kind)
            #expect(installer.detectStatus(for: kind) == .installed)

            let primaryURL = installer.primaryConfigURL(for: kind)
            let content = try String(contentsOf: primaryURL, encoding: .utf8)
            #expect(content.contains("tally-hook"))

            // Idempotent re-install
            try installer.install(kind)
            #expect(installer.detectStatus(for: kind) == .installed)
        }

        // Verify Antigravity preserved "orca-status", narrowed PreToolUse matcher, and dropped SessionStart/PreInvocation
        let installedAgy = try String(contentsOf: agyHooksURL, encoding: .utf8)
        #expect(installedAgy.contains("\"orca-status\""))
        #expect(installedAgy.contains("echo keep-orca"))
        #expect(installedAgy.contains("--agent antigravity --event Stop --json-stdout"))
        #expect(installedAgy.contains("--agent antigravity --event PreToolUse\""))
        #expect(installedAgy.contains("ask_question|request_user_input"))
        #expect(!installedAgy.contains("--event SessionStart"))
        #expect(!installedAgy.contains("--event PreInvocation"))

        // Verify .tally.bak exists for pre-seeded Claude config and custom hook survived
        let claudeBackup = claudeDir.appendingPathComponent("settings.json.tally.bak")
        #expect(fm.fileExists(atPath: claudeBackup.path))
        let installedClaude = try String(contentsOf: claudeSettingsURL, encoding: .utf8)
        #expect(installedClaude.contains("echo keep-me"))
        #expect(installedClaude.contains("\"theme\""))

        // Verify Codex config.toml kept model & added hooks = true
        let installedCodexToml = try String(contentsOf: codexTomlURL, encoding: .utf8)
        #expect(installedCodexToml.contains("model = \"gpt-5\""))
        #expect(installedCodexToml.contains("hooks = true"))

        // Verify WorkBuddy settings.json backup, existing keys, and 7 expected hook events
        let wbBackup = wbDir.appendingPathComponent("settings.json.tally.bak")
        #expect(fm.fileExists(atPath: wbBackup.path))
        let installedWB = try String(contentsOf: wbSettingsURL, encoding: .utf8)
        #expect(installedWB.contains("\"claw\""))
        #expect(installedWB.contains("\"enabledPlugins\""))
        for ev in AgentHookInstaller.expectedEventNames(for: .workBuddy) {
            #expect(installedWB.contains("--agent workbuddy --event \(ev)"))
        }

        // Verify DeepSeek Harness kept Orca patch block and added tally-agent-hooks + tally-hooks.json
        let installedDshPatch = try String(contentsOf: dshPatchURL, encoding: .utf8)
        #expect(installedDshPatch.contains("orca-agent-hooks"))
        #expect(installedDshPatch.contains("tally-agent-hooks"))
        #expect(fm.fileExists(atPath: installer.primaryConfigURL(for: .deepSeekHarness).path))

        // Verify Cline preserved custom PreToolUse and created executable TaskComplete script
        let customClineAfterInstall = try String(contentsOf: customClineHook, encoding: .utf8)
        #expect(customClineAfterInstall.contains("echo keep-custom-cline"))
        #expect(!customClineAfterInstall.contains("tally-hook"))
        let installedClineComplete = try String(contentsOf: clineDir.appendingPathComponent("TaskComplete"), encoding: .utf8)
        #expect(installedClineComplete.contains("tally-hook"))
        #expect(installedClineComplete.contains(#"{"cancel":false}"#))
        #expect(fm.isExecutableFile(atPath: clineDir.appendingPathComponent("TaskComplete").path))

        // Uninstall all 19 and confirm user data remains intact while tally-hook markers are gone
        for kind in AgentKind.installableCases {
            try installer.uninstall(kind)
            #expect(installer.detectStatus(for: kind) != .installed)
        }

        let cleanedDshPatch = try String(contentsOf: dshPatchURL, encoding: .utf8)
        #expect(cleanedDshPatch.contains("orca-agent-hooks"))
        #expect(!cleanedDshPatch.contains("tally-agent-hooks"))
        #expect(!fm.fileExists(atPath: installer.primaryConfigURL(for: .deepSeekHarness).path))

        let cleanedCustomCline = try String(contentsOf: customClineHook, encoding: .utf8)
        #expect(cleanedCustomCline.contains("echo keep-custom-cline"))
        #expect(!fm.fileExists(atPath: clineDir.appendingPathComponent("TaskComplete").path))

        let cleanedWB = try String(contentsOf: wbSettingsURL, encoding: .utf8)
        #expect(!cleanedWB.contains("tally-hook"))
        #expect(cleanedWB.contains("\"claw\""))
        #expect(cleanedWB.contains("\"enabledPlugins\""))

        let cleanedAgy = try String(contentsOf: agyHooksURL, encoding: .utf8)
        #expect(!cleanedAgy.contains("tally-hook"))
        #expect(cleanedAgy.contains("\"orca-status\""))
        #expect(cleanedAgy.contains("echo keep-orca"))

        let cleanedClaude = try String(contentsOf: claudeSettingsURL, encoding: .utf8)
        #expect(!cleanedClaude.contains("tally-hook"))
        #expect(cleanedClaude.contains("echo keep-me"))
        #expect(cleanedClaude.contains("\"theme\""))

        let cleanedCodexToml = try String(contentsOf: codexTomlURL, encoding: .utf8)
        #expect(!cleanedCodexToml.contains("tally-hook"))
        #expect(cleanedCodexToml.contains("model = \"gpt-5\""))
    }

    @Test("autoInstallDetected upgrades partial Codex hooks, preserves Orca entries, and skips opt-out agents")
    func autoInstallUpgradesAndRespectsOptOut() throws {
        let fm = FileManager.default
        let fakeHome = fm.temporaryDirectory.appendingPathComponent("tally-auto-hook-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fakeHome) }

        let fakeBin = fakeHome.appendingPathComponent("bin/tally-hook").path
        let installer = AgentHookInstaller(
            homeDirectory: fakeHome,
            hookBinaryPath: fakeBin,
            executableExists: { _ in false }
        )

        // Seed ~/.codex with an Orca hook, a stale SessionStart tally-hook entry, AND a Stop entry
        let codexDir = installer.configDirectoryURL(for: .codex)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexHooksURL = installer.primaryConfigURL(for: .codex)
        let staleCodexHooks = """
        {
          "hooks": {
            "SessionStart": [
              { "hooks": [{ "type": "command", "command": "\\"\(fakeBin)\\" --agent codex --event SessionStart" }] }
            ],
            "Stop": [
              { "hooks": [{ "type": "command", "command": ": orca-agent-hook-form=2; echo orca" }] },
              { "hooks": [{ "type": "command", "command": "\\"\(fakeBin)\\" --agent codex --event Stop" }] }
            ]
          }
        }
        """
        try staleCodexHooks.write(to: codexHooksURL, atomically: true, encoding: .utf8)
        try "[features]\nmemories = true\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        // Seed ~/.claude directory but mark claude as manually disabled
        let claudeDir = installer.configDirectoryURL(for: .claudeCode)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        #expect(installer.detectStatus(for: .codex) == .needsUpdate)
        #expect(installer.detectStatus(for: .claudeCode) == .available)

        let installed = installer.autoInstallDetected(disabledAgents: ["claude"])
        #expect(installed == [.codex])
        #expect(installer.detectStatus(for: .codex) == .installed)
        #expect(installer.detectStatus(for: .claudeCode) == .available)

        let updatedHooks = try String(contentsOf: codexHooksURL, encoding: .utf8)
        #expect(updatedHooks.contains("orca-agent-hook-form=2"))
        #expect(!updatedHooks.contains("--event SessionStart"))
        #expect(!updatedHooks.contains("--event PreToolUse"))
        #expect(updatedHooks.contains("--event Interrupt"))
        #expect(updatedHooks.contains("--event PermissionRequest"))
        #expect(updatedHooks.contains("--event Stop"))
        // Stop should have only 1 Orca + 1 Tally entry
        #expect(updatedHooks.components(separatedBy: "--event Stop\"").count == 2)
    }

    @Test("First launch detects Codex Desktop and repairs only Tally commands in place")
    func codexFirstLaunchAndTrustPositions() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let installer = AgentHookInstaller(homeDirectory: home, hookBinaryPath: "/new/tally-hook", executableExists: { _ in false })
        try fm.createDirectory(at: home.appendingPathComponent("Applications/Codex.app"), withIntermediateDirectories: true)
        #expect(installer.detectStatus(for: .codex) == .available)
        let dir = installer.configDirectoryURL(for: .codex)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let toml = dir.appendingPathComponent("config.toml")
        let hooks = installer.primaryConfigURL(for: .codex)
        let disabled = "# hooks = true\n[features] # global\nhooks=false\n"
        try disabled.write(to: toml, atomically: true, encoding: .utf8)
        #expect(installer.autoInstallDetected().isEmpty)
        #expect(!fm.fileExists(atPath: hooks.path))
        #expect(try String(contentsOf: toml, encoding: .utf8) == disabled)
        let trusted = "[features] # global\nhooks=true\n[hooks.state.other]\nenabled=false\n"
        try trusted.write(to: toml, atomically: true, encoding: .utf8)
        try #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"orca"},{"type":"command","command":"\"/old/tally-hook\" --agent codex --event Stop"}]},{"hooks":[{"type":"command","command":"echo tally-hook"}]}]}}"#.write(to: hooks, atomically: true, encoding: .utf8)
        #expect(installer.autoInstallDetected() == [.codex])
        #expect(installer.autoInstallDetected().isEmpty)
        #expect(try String(contentsOf: toml, encoding: .utf8) == trusted)
        func commands() throws -> [[String]] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: hooks)) as? [String: Any]
            let events = object?["hooks"] as? [String: Any]
            let stop = try #require(events?["Stop"] as? [[String: Any]])
            return stop.map { ($0["hooks"] as? [[String: String]])?.compactMap { $0["command"] } ?? [] }
        }
        #expect(try commands() == [["orca", "\"/new/tally-hook\" --agent codex --event Stop"], ["echo tally-hook"]])
        try installer.uninstall(.codex)
        #expect(try commands() == [["orca"], ["echo tally-hook"]])
    }

    @Test("AlertPresenceRouter stays silent inside focused agent windows and escalates when away")
    func presenceRouterMatrix() {
        // 1. Paused overrides everything
        let paused = PresenceSnapshot(
            isScreenLocked: true,
            idleSeconds: 600,
            isTargetWindowFocused: false,
            hasConnectedMobile: true,
            alertsPaused: true
        )
        #expect(AlertPresenceRouter.route(paused, allowRemote: true, externalPushConfigured: true) == .silent)

        // 2. Actively focused and interacting -> stays completely silent (no popup annoyance!)
        let activeTarget = PresenceSnapshot(
            isScreenLocked: false,
            idleSeconds: 3,
            isTargetWindowFocused: true,
            hasConnectedMobile: false
        )
        #expect(AlertPresenceRouter.route(activeTarget, allowRemote: true, externalPushConfigured: true) == .silent)

        // 3. Focused target but idle past away threshold -> away routing
        let idleOnTarget = PresenceSnapshot(
            isScreenLocked: false,
            idleSeconds: 60,
            isTargetWindowFocused: true,
            hasConnectedMobile: false,
            awayThresholdSeconds: 45
        )
        #expect(AlertPresenceRouter.route(idleOnTarget, allowRemote: true, externalPushConfigured: true) == AlertRoutingDecision(
            showDesktopBanner: true,
            updateCapsuleAndDock: true,
            pushOnlineMobile: true,
            dispatchExternalWebhook: true
        ))

        // 4. Elsewhere at desk -> desktop only by default
        let elsewhere = PresenceSnapshot(
            isScreenLocked: false,
            idleSeconds: 4,
            isTargetWindowFocused: false,
            hasConnectedMobile: false,
            alwaysExternalPush: false
        )
        #expect(AlertPresenceRouter.route(elsewhere, allowRemote: true, externalPushConfigured: true) == AlertRoutingDecision(
            showDesktopBanner: true,
            updateCapsuleAndDock: true,
            pushOnlineMobile: false,
            dispatchExternalWebhook: false
        ))

        // 5. Elsewhere at desk + alwaysExternalPush -> also fires webhook
        let elsewherePush = PresenceSnapshot(
            isScreenLocked: false,
            idleSeconds: 4,
            isTargetWindowFocused: false,
            hasConnectedMobile: false,
            alwaysExternalPush: true
        )
        #expect(AlertPresenceRouter.route(elsewherePush, allowRemote: false, externalPushConfigured: true).dispatchExternalWebhook == true)
    }

    @Test("AgentFocusMatcher auto-dismisses matching window or session title and protects unrelated windows")
    func focusMatcherAutoDismiss() {
        // Exact window ID match clears immediately
        #expect(AgentFocusMatcher.matchesFocusedWindow(
            frontPID: 400,
            frontBundleID: "com.todesktop.230313mzl4w4u92",
            frontAppName: "Cursor",
            focusedWindowID: 901,
            focusedWindowTitle: "Other Window",
            frontAppWindowCount: 3,
            alertAgent: .cursor,
            alertPID: 400,
            alertAncestorPIDs: [400],
            alertWindowID: 901,
            alertProjectName: "tally-agent",
            alertCwd: "/Users/dev/tally-agent",
            unreadCountForSamePID: 2
        ) == true)

        // Different window in same multi-window IDE with unrelated title does NOT clear
        #expect(AgentFocusMatcher.matchesFocusedWindow(
            frontPID: 400,
            frontBundleID: "com.todesktop.230313mzl4w4u92",
            frontAppName: "Cursor",
            focusedWindowID: 902,
            focusedWindowTitle: "unrelated-repo — Cursor",
            frontAppWindowCount: 3,
            alertAgent: .cursor,
            alertPID: 400,
            alertAncestorPIDs: [400],
            alertWindowID: 901,
            alertProjectName: "tally-agent",
            alertCwd: "/Users/dev/tally-agent",
            unreadCountForSamePID: 2
        ) == false)

        // Matching project title in same multi-window IDE clears
        #expect(AgentFocusMatcher.matchesFocusedWindow(
            frontPID: 400,
            frontBundleID: "com.todesktop.230313mzl4w4u92",
            frontAppName: "Cursor",
            focusedWindowID: 902,
            focusedWindowTitle: "AgentHookCenter.swift — tally-agent",
            frontAppWindowCount: 3,
            alertAgent: .cursor,
            alertPID: 400,
            alertAncestorPIDs: [400],
            alertWindowID: 901,
            alertProjectName: "tally-agent",
            alertCwd: "/Users/dev/tally-agent",
            unreadCountForSamePID: 2
        ) == true)

        // Unrelated app (browser) never clears
        #expect(AgentFocusMatcher.matchesFocusedWindow(
            frontPID: 999,
            frontBundleID: "com.apple.Safari",
            frontAppName: "Safari",
            focusedWindowID: 1200,
            focusedWindowTitle: "tally-agent — GitHub",
            frontAppWindowCount: 1,
            alertAgent: .claudeCode,
            alertPID: 400,
            alertAncestorPIDs: [400],
            alertWindowID: 901,
            alertProjectName: "tally-agent",
            alertCwd: "/Users/dev/tally-agent",
            unreadCountForSamePID: 1
        ) == false)
    }

    @Test("WebhookPayloadBuilder supports ntfy, Bark group, and hideDetails redaction")
    func webhookNtfyBarkAndPrivacy() throws {
        let alert = WatchAlertEvent(
            pinID: UUID(),
            pinTitle: "Claude Code · DingPin",
            ruleKind: .awaitingConfirmation,
            severity: .warning,
            headline: "Waiting approval for rm -rf /tmp/secret",
            ocrExcerpt: "SECRET_LINE_SHOULD_HIDE"
        )

        let ntfyReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .ntfy, endpointURL: "https://ntfy.sh/tally-topic"),
            alert: alert,
            remoteURL: "https://tally.example.com/remote/?code=123456789",
            hideDetails: true
        ))
        #expect(ntfyReq.headers["Priority"] == "high")
        #expect(ntfyReq.headers["Click"] == "https://tally.example.com/remote/?code=123456789")
        let ntfyBody = String(data: ntfyReq.body, encoding: .utf8) ?? ""
        #expect(!ntfyBody.contains("rm -rf /tmp/secret"))
        #expect(!ntfyBody.contains("SECRET_LINE_SHOULD_HIDE"))
        #expect(ntfyBody.contains("有新的关注提醒"))

        let barkReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .bark, endpointURL: "https://api.day.app/mykey"),
            alert: alert,
            remoteURL: "tally://remote?code=123456789",
            hideDetails: false
        ))
        let barkObj = try #require(try JSONSerialization.jsonObject(with: barkReq.body) as? [String: Any])
        #expect(barkObj["group"] as? String == "Tally")
        #expect(barkObj["url"] as? String == "tally://remote?code=123456789")
    }

    @Test("AgentHookNormalizer strips Markdown for preview and preserves sanitized multiline Markdown")
    func markdownPreviewAndNormalization() {
        let rawMD = """
        ### 结果摘要
        三次转图 **页面内容相同，分辨率不同**，详见 [文档](https://example.com)：

        ```java
        ImageMaker imageMaker = new ImageMaker(reader, 15 + count);
        ```

        | 次数 | 参数 | 换算约等于 |
        | --- | --- | --- |
        | 1 | 16 | 1.6 px/mm |
        """

        let preview = AgentHookNormalizer.stripMarkdownForPreview(rawMD, maxLength: 220)
        #expect(!preview.contains("**"))
        #expect(!preview.contains("```"))
        #expect(!preview.contains("| --- |"))
        #expect(!preview.contains("###"))
        #expect(!preview.contains("https://example.com"))
        #expect(preview.contains("页面内容相同，分辨率不同"))
        #expect(preview.contains("文档"))

        let sanitized = AgentHookNormalizer.sanitizeMarkdown(rawMD, maxLength: 110)
        #expect(sanitized.contains("### 结果摘要"))
        #expect(sanitized.contains("```java"))
        // Truncated inside code block -> auto-closed fence
        let closingFenceCount = sanitized
            .components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .count
        #expect(closingFenceCount % 2 == 0)

        let payload = AgentHookRawPayload(
            agent: "codex",
            event: "Stop",
            rawJSON: "{\"last_assistant_message\":\"## Done\\n- Updated **API**\\n\\n```swift\\nlet ok = true\\n```\"}",
            cwd: "/work/one-api",
            pid: 4242
        )
        let event = AgentHookNormalizer.normalize(payload)
        #expect(event != nil)
        #expect(event?.detail.contains("**") == false)
        #expect(event?.detail.contains("```") == false)
        #expect(event?.markdownBody.contains("## Done") == true)
        #expect(event?.markdownText.contains("```swift") == true)
        #expect(event?.displayTitle == "[Codex] \(event?.headline ?? "")")

        let obs = ObservationEvent(
            source: "Codex",
            text: "plain preview",
            title: "Codex · 已完成",
            markdown: "**粗体** 与 `code`",
            severity: "info"
        )
        #expect(obs.bodyMarkdown == "**粗体** 与 `code`")
        #expect(obs.previewText == "plain preview")
        #expect(!obs.line.contains("**"))

        let obsRawMd = ObservationEvent(
            source: "Codex",
            text: "**粗体** 与 `code`"
        )
        #expect(obsRawMd.previewText == "粗体 与 code")
    }

    @Test("AgentWindowTargetResolver skips headless helper ancestors, excludes Antigravity Manager, and resolves exact project windows")
    func agentWindowTargetResolution() {
        let apps: [AgentWindowTargetResolver.RunningAppCandidate] = [
            .init(pid: 93848, bundleID: "", appName: "language_server", isRegularApp: false),
            .init(pid: 54982, bundleID: "com.antigravity.manager", appName: "Antigravity Manager", isRegularApp: true),
            .init(pid: 93773, bundleID: "com.google.antigravity", appName: "Antigravity", isRegularApp: true),
            .init(pid: 11359, bundleID: "com.apple.Terminal", appName: "终端", isRegularApp: true),
            .init(pid: 79851, bundleID: "com.openai.codex", appName: "ChatGPT", isRegularApp: true)
        ]
        let windows: [AgentWindowTargetResolver.WindowCandidate] = [
            .init(pid: 54982, windowID: 10, title: "Antigravity Manager", bundleID: "com.antigravity.manager", appName: "Antigravity Manager"),
            .init(pid: 93773, windowID: 21, title: "Antigravity — tally", bundleID: "com.google.antigravity", appName: "Antigravity"),
            .init(pid: 93773, windowID: 22, title: "Antigravity — config", bundleID: "com.google.antigravity", appName: "Antigravity"),
            .init(pid: 11359, windowID: 31, title: "zsh — backend-api", bundleID: "com.apple.Terminal", appName: "终端")
        ]

        // 1. Antigravity hook from dead /bin/sh -> language_server -> Antigravity.app picks PID 93773 and project window 22 ("config")
        let agyResolved = AgentWindowTargetResolver.resolveTarget(
            agent: .antigravity,
            projectName: "config",
            cwd: "/Users/dev/.gemini/config",
            matchedPID: 99999,
            ancestorPIDs: [99999, 93848, 93773],
            matchedWindowID: nil,
            runningApps: apps,
            windows: windows
        )
        #expect(agyResolved == .init(pid: 93773, windowID: 22))

        // 2. Even when all ancestor PIDs are detached/gone AND window title does not contain projectName,
        // direct agent lookup picks Antigravity (93773), NEVER Antigravity Manager (54982).
        let agyFallback = AgentWindowTargetResolver.resolveTarget(
            agent: .antigravity,
            projectName: "unknown-workspace",
            cwd: "/tmp/unknown-workspace",
            matchedPID: 88888,
            ancestorPIDs: [88888],
            matchedWindowID: nil,
            runningApps: apps,
            windows: windows
        )
        #expect(agyFallback?.pid == 93773)
        #expect(agyFallback?.windowID == 21)

        // 3. Detached CLI agent (Claude Code inside Terminal.app) resolves container window by projectName.
        let cliResolved = AgentWindowTargetResolver.resolveTarget(
            agent: .claudeCode,
            projectName: "backend-api",
            cwd: "/work/backend-api",
            matchedPID: nil,
            ancestorPIDs: [],
            matchedWindowID: nil,
            runningApps: apps,
            windows: windows
        )
        #expect(cliResolved == .init(pid: 11359, windowID: 31))

        // 4. Codex matches ChatGPT.app (com.openai.codex) even with zero windows listed in CGWindowList.
        let codexResolved = AgentWindowTargetResolver.resolveTarget(
            agent: .codex,
            projectName: "tally",
            cwd: "/work/tally",
            matchedPID: nil,
            ancestorPIDs: [],
            matchedWindowID: nil,
            runningApps: apps,
            windows: windows
        )
        #expect(codexResolved == .init(pid: 79851, windowID: nil))
    }

    @Test("Antigravity normalizer prioritizes stdin workspace cwd over hook config directory and extracts session topic")
    func antigravityWorkspaceCwdAndConfigFiltering() {
        let withWorkspace = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "antigravity",
            event: "PreToolUse",
            rawJSON: #"{"conversationId":"conv-tally","cwd":"/Users/dev/Documents/tally","workspacePaths":["/Users/dev/Documents/tally"],"lastUserInput":"/plan 修复卡片命名","toolCall":{"name":"edit_file"}}"#,
            cwd: "/Users/dev/.gemini/config",
            pid: 501
        ))
        #expect(withWorkspace?.cwd == "/Users/dev/Documents/tally")
        #expect(withWorkspace?.projectName == "tally")
        #expect(withWorkspace?.projectName != "config")
        #expect(withWorkspace?.sessionTitle == "修复卡片命名")
        #expect(withWorkspace?.headline.contains("修复卡片命名") == true)
        #expect(withWorkspace?.headline.contains("正在修改代码") == true)

        let configOnly = AgentHookNormalizer.normalize(AgentHookRawPayload(
            agent: "antigravity",
            event: "PreInvocation",
            rawJSON: #"{"conversationId":"conv-cfg","lastUserInput":"检查配置"}"#,
            cwd: "/Users/dev/.gemini/config",
            pid: 502
        ))
        #expect(configOnly?.cwd == "")
        #expect(configOnly?.projectName == "")
        #expect(configOnly?.projectName != "config")
        #expect(configOnly?.sessionTitle == "检查配置")
        #expect(configOnly?.headline.contains("正在思考与执行") == true)
    }

    @Test("AgentTranscriptReader prefers transcript_full.jsonl, extracts full redacted reply, avoids stale turns, and enforces root boundary")
    func transcriptReaderFullReplyAndSafety() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tally-transcript-test-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("tally-transcript-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let longBody = "### 修复说明\n\n" + String(repeating: "已完成完整诊断并补充回归测试，支持展开阅读全文。\n", count: 140) + "\nKey: sk-testsecret1234567890"
        let firstTurn: [String: Any] = [
            "step_index": 0,
            "type": "USER_INPUT",
            "content": "<USER_REQUEST>\n修复 Antigravity 卡片标题与推送全文\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nlocal time: 2026-12-23\n</ADDITIONAL_METADATA>"
        ]
        let replyTurn: [String: Any] = [
            "step_index": 1,
            "type": "PLANNER_RESPONSE",
            "content": longBody
        ]
        let truncatedReplyTurn: [String: Any] = [
            "step_index": 1,
            "type": "PLANNER_RESPONSE",
            "content": "truncated-only"
        ]

        func writeJSONL(_ rows: [[String: Any]], to url: URL) throws {
            let lines = try rows.map { row -> String in
                let data = try JSONSerialization.data(withJSONObject: row)
                return String(decoding: data, as: UTF8.self)
            }
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }

        let compactURL = root.appendingPathComponent("transcript.jsonl")
        let fullURL = root.appendingPathComponent("transcript_full.jsonl")
        try writeJSONL([firstTurn, truncatedReplyTurn], to: compactURL)
        try writeJSONL([firstTurn, replyTurn], to: fullURL)

        let rawJSONData = try JSONSerialization.data(withJSONObject: [
            "conversationId": "conv-full",
            "cwd": "/Users/dev/Documents/tally",
            "transcriptPath": compactURL.path,
            "terminationReason": "NO_TOOL_CALL",
            "lastUserInput": "补充完整推送"
        ])
        let ev = try #require(AgentHookNormalizer.normalize(
            AgentHookRawPayload(
                agent: "antigravity",
                event: "Stop",
                rawJSON: String(decoding: rawJSONData, as: UTF8.self),
                cwd: "/Users/dev/.gemini/config",
                pid: 601
            ),
            transcriptAllowedRoot: root
        ))
        #expect(ev.projectName == "tally")
        #expect(ev.sessionTitle == "修复 Antigravity 卡片标题与推送全文")
        #expect(ev.markdownBody.count > 3200)
        #expect(ev.markdownBody.contains("修复说明"))
        #expect(!ev.markdownBody.contains("truncated-only"))
        #expect(!ev.markdownBody.contains("sk-testsecret1234567890"))
        #expect(ev.markdownBody.contains("[REDACTED]"))

        // Newer USER_INPUT after previous PLANNER_RESPONSE must NOT leak stale prior-turn reply.
        let staleURL = root.appendingPathComponent("stale.jsonl")
        let newUserTurn: [String: Any] = [
            "step_index": 2,
            "type": "USER_INPUT",
            "content": "<USER_REQUEST>第二轮新问题</USER_REQUEST>"
        ]
        try writeJSONL([firstTurn, replyTurn, newUserTurn], to: staleURL)
        let staleExtract = AgentTranscriptReader.extract(
            from: staleURL.path,
            agent: .antigravity,
            includeLatestReply: true,
            allowedRoot: root
        )
        #expect(staleExtract.firstUserPrompt == "修复 Antigravity 卡片标题与推送全文")
        #expect(staleExtract.latestUserPrompt == "第二轮新问题")
        #expect(staleExtract.latestAssistantReply == nil)

        // Outside allowedRoot must be rejected cleanly.
        let outsideURL = outside.appendingPathComponent("transcript.jsonl")
        try writeJSONL([firstTurn, replyTurn], to: outsideURL)
        let rejected = AgentTranscriptReader.extract(
            from: outsideURL.path,
            agent: .antigravity,
            includeLatestReply: true,
            allowedRoot: root
        )
        #expect(rejected == .empty)
    }

    @Test("markStaleWorkingSessions downgrades only stale working sessions without altering updatedAt")
    func staleWorkingSessionsDowngrade() {
        let now = Date(timeIntervalSince1970: 10_000)
        let staleAt = now.addingTimeInterval(-200)
        let freshAt = now.addingTimeInterval(-30)
        let completedAt = now.addingTimeInterval(-500)

        let sessions: [String: AgentSessionSnapshot] = [
            "stale": AgentSessionSnapshot(
                id: "stale",
                agent: .antigravity,
                sessionID: "stale",
                cwd: "/work/tally",
                projectName: "tally",
                sessionTitle: "修卡片 Bug",
                phase: .working,
                headline: "修卡片 Bug · 正在思考与执行",
                detail: "",
                updatedAt: staleAt
            ),
            "fresh": AgentSessionSnapshot(
                id: "fresh",
                agent: .codex,
                sessionID: "fresh",
                cwd: "/work/tally",
                projectName: "tally",
                sessionTitle: "跑单测",
                phase: .working,
                headline: "跑单测 · 正在执行命令：swift test",
                detail: "",
                updatedAt: freshAt
            ),
            "done": AgentSessionSnapshot(
                id: "done",
                agent: .claudeCode,
                sessionID: "done",
                cwd: "/work/tally",
                projectName: "tally",
                sessionTitle: "文档",
                phase: .completed,
                headline: "文档 · 已完成回复",
                detail: "done",
                updatedAt: completedAt
            )
        ]

        let result = AgentSessionSnapshot.markStaleWorkingSessions(sessions, now: now, timeoutSeconds: 180)
        #expect(result.changed == true)
        #expect(result.updated["stale"]?.phase == .idle)
        #expect(result.updated["stale"]?.headline == "修卡片 Bug · 已暂停或等待中")
        #expect(result.updated["stale"]?.updatedAt == staleAt)
        #expect(result.updated["fresh"]?.phase == .working)
        #expect(result.updated["done"]?.phase == .completed)
    }

    @Test("WebhookPayloadBuilder delivers full markdownBody across channels while honoring hideDetails")
    func webhookFullBodyAndPrivacy() throws {
        let longBody = "### 完成摘要\n" + String(repeating: "第 1 段详细说明包含修改文件与验证结果。\n", count: 16) + "尾部标记_END"
        let alert = WatchAlertEvent(
            pinID: UUID(),
            pinTitle: "Antigravity (反重力) · tally",
            ruleKind: .idleCompletion,
            severity: .success,
            headline: "修复卡片 Bug · 已完成回复",
            ocrExcerpt: "短摘要",
            markdownBody: longBody
        )

        // WeCom sends multiline markdown without wrapping it in inline single backticks.
        let wecomReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .wecom, endpointURL: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=k"),
            alert: alert
        ))
        let wecomObj = try #require(try JSONSerialization.jsonObject(with: wecomReq.body) as? [String: Any])
        let wecomContent = (wecomObj["markdown"] as? [String: Any])?["content"] as? String ?? ""
        #expect(wecomContent.contains("尾部标记_END"))
        #expect(!wecomContent.contains("\n\n`### 完成摘要"))

        // Bark sets subtitle and UTF-8-bounded full body.
        let barkReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .bark, endpointURL: "https://api.day.app/k"),
            alert: alert
        ))
        let barkObj = try #require(try JSONSerialization.jsonObject(with: barkReq.body) as? [String: Any])
        #expect(barkObj["subtitle"] as? String == "修复卡片 Bug · 已完成回复")
        let barkBody = barkObj["body"] as? String ?? ""
        #expect(barkBody.utf8.count <= 1500)
        #expect(barkBody.count > 240)

        // Feishu & Telegram include full plain text beyond 240 chars.
        let feishuReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .feishu, endpointURL: "https://open.feishu.cn/hook/abc"),
            alert: alert
        ))
        let feishuObj = try #require(try JSONSerialization.jsonObject(with: feishuReq.body) as? [String: Any])
        let feishuText = (feishuObj["content"] as? [String: Any])?["text"] as? String ?? ""
        #expect(feishuText.contains("尾部标记_END"))

        let tgReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .telegram, endpointURL: "https://api.telegram.org/bot123/sendMessage", telegramChatID: "42"),
            alert: alert
        ))
        let tgObj = try #require(try JSONSerialization.jsonObject(with: tgReq.body) as? [String: Any])
        #expect((tgObj["text"] as? String)?.contains("尾部标记_END") == true)

        // ntfy includes full body.
        let ntfyReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .ntfy, endpointURL: "https://ntfy.sh/topic"),
            alert: alert
        ))
        #expect((String(data: ntfyReq.body, encoding: .utf8) ?? "").contains("尾部标记_END"))

        // Generic JSON includes markdown_body.
        let jsonReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .genericJSON, endpointURL: "https://example.com/hook"),
            alert: alert
        ))
        let jsonObj = try #require(try JSONSerialization.jsonObject(with: jsonReq.body) as? [String: Any])
        #expect((jsonObj["markdown_body"] as? String)?.contains("尾部标记_END") == true)

        // hideDetails scrubs markdown_body on EVERY provider.
        let hiddenJSONReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .genericJSON, endpointURL: "https://example.com/hook"),
            alert: alert,
            hideDetails: true
        ))
        let hiddenJSONObj = try #require(try JSONSerialization.jsonObject(with: hiddenJSONReq.body) as? [String: Any])
        #expect(hiddenJSONObj["markdown_body"] as? String == "")
        #expect(hiddenJSONObj["ocr_excerpt"] as? String == "")
        #expect(hiddenJSONObj["headline"] as? String == "有新的关注提醒")

        let hiddenWecomReq = try #require(WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .wecom, endpointURL: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=k"),
            alert: alert,
            hideDetails: true
        ))
        #expect(!(String(data: hiddenWecomReq.body, encoding: .utf8) ?? "").contains("尾部标记_END"))
    }

    @Test("DeepSeek Harness installer writes @will2zhaoyc/dsh-hooks profile patch and strips legacy duplicate blocks")
    func deepSeekHarnessDshHooksProfileInstall() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tally-dsh-hooks-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempHome) }

        let dshDir = tempHome.appendingPathComponent(".dsh", isDirectory: true)
        let desktopDir = dshDir.appendingPathComponent("profiles/desktop", isDirectory: true)
        let pluginDir = desktopDir.appendingPathComponent("node_modules/@will2zhaoyc/dsh-hooks", isDirectory: true)
        try fm.createDirectory(at: pluginDir, withIntermediateDirectories: true)

        let globalPatchURL = dshDir.appendingPathComponent("cordis.patch.yml")
        try """
        # >>> orca-managed-dsh-hooks >>>
        - insert:
            - id: orca-agent-hooks
              name: '@deepseek-ai/dsh-hooks-claude-code'
        # <<< orca-managed-dsh-hooks <<<
        # >>> tally-agent-hook >>>
        - insert:
            - id: tally-agent-hooks
              name: '@deepseek-ai/dsh-hooks-claude-code'
              config:
                configPath: '/old/dead/path.json'
        # <<< tally-agent-hook <<<
        """.write(to: globalPatchURL, atomically: true, encoding: .utf8)

        let desktopPatchURL = desktopDir.appendingPathComponent("cordis.patch.yml")
        try """
        - id: agent-default-model
          config:
            model: "demo"
        """.write(to: desktopPatchURL, atomically: true, encoding: .utf8)

        let installer = AgentHookInstaller(
            homeDirectory: tempHome,
            hookBinaryPath: "/Applications/Tally Agent.app/Contents/MacOS/tally-hook",
            executableExists: { _ in false }
        )

        #expect(installer.detectStatus(for: .deepSeekHarness) == .available)
        try installer.install(.deepSeekHarness)
        #expect(installer.detectStatus(for: .deepSeekHarness) == .installed)

        let desktopText = try String(contentsOf: desktopPatchURL, encoding: .utf8)
        #expect(desktopText.contains("agent-default-model"))
        #expect(desktopText.contains("@will2zhaoyc/dsh-hooks"))
        #expect(desktopText.contains("--event Notification"))
        #expect(desktopText.contains("--event Stop"))
        #expect(desktopText.contains("async: true"))

        let globalText = try String(contentsOf: globalPatchURL, encoding: .utf8)
        #expect(globalText.contains("orca-agent-hooks"))
        #expect(!globalText.contains("tally-agent-hooks"))

        try installer.uninstall(.deepSeekHarness)
        let cleanedDesktop = try String(contentsOf: desktopPatchURL, encoding: .utf8)
        #expect(cleanedDesktop.contains("agent-default-model"))
        #expect(!cleanedDesktop.contains("@will2zhaoyc/dsh-hooks"))
    }

    @Test func alertPresenceRouterRespectsAlwaysExternalPushWhenWindowFocused() {
        let focusedDefault = PresenceSnapshot(
            isScreenLocked: false,
            idleSeconds: 2,
            isTargetWindowFocused: true,
            hasConnectedMobile: false,
            alwaysExternalPush: false,
            alertsPaused: false
        )
        #expect(AlertPresenceRouter.route(focusedDefault, allowRemote: true, externalPushConfigured: true) == .silent)

        let focusedAlwaysPush = PresenceSnapshot(
            isScreenLocked: false,
            idleSeconds: 2,
            isTargetWindowFocused: true,
            hasConnectedMobile: false,
            alwaysExternalPush: true,
            alertsPaused: false
        )
        let decision = AlertPresenceRouter.route(focusedAlwaysPush, allowRemote: true, externalPushConfigured: true)
        #expect(decision.showDesktopBanner == false)
        #expect(decision.updateCapsuleAndDock == false)
        #expect(decision.pushOnlineMobile == true)
        #expect(decision.dispatchExternalWebhook == true)
    }
}
