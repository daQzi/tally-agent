import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Dual-Brain Agent, Skills, MCP & Stealth State")
struct DualBrainAgentTests {
    @Test("Agent messages preserve window citations and decode messages saved before multi-window support")
    func windowCitationCompatibility() throws {
        let windowID = UUID()
        let message = AgentChatMessage(
            role: .assistant,
            text: "构建需要检查",
            windowSources: [AgentWindowCitation(id: windowID, title: "Jenkins")]
        )
        let encoded = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(AgentChatMessage.self, from: encoded)
        #expect(decoded.windowSources?.first?.id == windowID)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "windowSources")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        let legacyMessage = try JSONDecoder().decode(AgentChatMessage.self, from: legacyData)
        #expect(legacyMessage.windowSources == nil)
        #expect(legacyMessage.text == message.text)
    }

    @Test("PersistedAppState defaults stealthInScreenShare to false and preserves legacy JSON decode")
    func persistedStealthDefaultsFalse() throws {
        let state = PersistedAppState()
        #expect(state.stealthInScreenShare == false)

        let legacyJSON = """
        {
          "defaultAlwaysOnTop": false
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: legacyJSON)
        #expect(decoded.stealthInScreenShare == false)
        #expect(decoded.defaultAlwaysOnTop == false)
    }

    @Test("SkillCatalogLoader resolves multi-root priority override and YAML frontmatter")
    func multiRootSkillDiscoveryAndOverride() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("dp-skills-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let dingpinDir = tmp.appendingPathComponent("dingpin", isDirectory: true)
        let agentsDir = tmp.appendingPathComponent("agents", isDirectory: true)

        let sharedFolder = agentsDir.appendingPathComponent("interview-copilot", isDirectory: true)
        try fm.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        try """
        ---
        name: Shared Interview
        description: from agents dir
        triggers: ["interview"]
        lane: fast
        ---
        Agents baseline instructions
        """.write(to: sharedFolder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let legacyHintFolder = agentsDir.appendingPathComponent("custom-compat", isDirectory: true)
        try fm.createDirectory(at: legacyHintFolder, withIntermediateDirectories: true)
        try """
        ---
        name: Legacy Hint Skill
        triggers: ["cargo", "rustc"]
        lane: pi_rpc
        requires_screen: false
        ---
        Compatible skill body
        """.write(to: legacyHintFolder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let dpFolder = dingpinDir.appendingPathComponent("interview-copilot", isDirectory: true)
        try fm.createDirectory(at: dpFolder, withIntermediateDirectories: true)
        try """
        ---
        name: User Interview Override
        description: top priority override
        triggers: [面试, system design]
        lane: fast
        ---
        Custom fast interview instructions
        """.write(to: dpFolder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let catalog = SkillCatalogLoader.loadAll(customRoots: [
            (.dingpinUser, dingpinDir),
            (.agentsShared, agentsDir)
        ])

        let overridden = try #require(catalog.first(where: { $0.id == "interview-copilot" }))
        #expect(overridden.origin == .dingpinUser)
        #expect(overridden.name == "User Interview Override")
        #expect(overridden.preferredLane == .fast)
        #expect(overridden.triggers.contains("面试"))

        let mappedLegacy = try #require(catalog.first(where: { $0.id == "custom-compat" }))
        #expect(mappedLegacy.origin == .agentsShared)
        #expect(mappedLegacy.preferredLane == .agentMCP)
        #expect(mappedLegacy.requiresScreenFrame == false)
    }

    @Test("AgentActionBlockParser extracts :::dingpin-rule proposals and preserves Mermaid")
    func parseRuleProposalAndMermaid() throws {
        let raw = """
        核心结论：端口 8080 被占用，先 `lsof -i :8080`。

        ```mermaid
        graph TD
          A[Client] --> B[Port 8080]
        ```

        :::dingpin-rule
        title: 监听编译失败退出
        keyword: exit code 1
        severity: critical
        detail: 终端出现非零退出码时立即提示
        :::
        """
        let parsed = AgentActionBlockParser.parse(rawMarkdown: raw)
        let proposal = try #require(parsed.ruleProposal)
        #expect(proposal.title == "监听编译失败退出")
        #expect(proposal.ocrKeyword == "exit code 1")
        #expect(proposal.severityRaw == "critical")
        #expect(!parsed.cleanMarkdown.contains(":::dingpin-rule"))
        #expect(parsed.mermaidCode?.contains("graph TD") == true)
    }

    @Test("MCPConfigStore decodes, merges, and encodes Claude/Cursor mcpServers JSON")
    func mcpConfigStoreRoundtripAndMerge() throws {
        let initialJSON = """
        {
          "mcpServers": {
            "filesystem": {
              "command": "npx",
              "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"],
              "enabled": true
            },
            "disabled-srv": {
              "url": "https://example.com/mcp",
              "disabled": true
            }
          }
        }
        """.data(using: .utf8)!

        let decoded = try MCPConfigStore.decodeServers(from: initialJSON)
        #expect(decoded.count == 2)
        let fs = try #require(decoded.first(where: { $0.name == "filesystem" }))
        #expect(fs.transport == .stdio)
        #expect(fs.isEnabled == true)

        let disabledSrv = try #require(decoded.first(where: { $0.name == "disabled-srv" }))
        #expect(disabledSrv.transport == .http)
        #expect(disabledSrv.isEnabled == false)

        let importJSON = """
        {
          "mcpServers": {
            "filesystem": {
              "command": "node",
              "args": ["/opt/fs.js"]
            },
            "github": {
              "command": "npx",
              "args": ["-y", "@modelcontextprotocol/server-github"],
              "env": { "GITHUB_TOKEN": "tok" }
            }
          }
        }
        """.data(using: .utf8)!

        let merged = try MCPConfigStore.mergeImportedJSON(importJSON, into: decoded)
        #expect(merged.count == 3)
        #expect(merged.first(where: { $0.name == "filesystem" })?.command == "node")
        #expect(merged.first(where: { $0.name == "github" })?.env["GITHUB_TOKEN"] == "tok")

        let reencoded = try MCPConfigStore.encodeServers(merged)
        let reparsed = try MCPConfigStore.decodeServers(from: reencoded)
        #expect(reparsed.count == 3)
    }

    @Test("AgentSceneSkillPromptBuilder fast lane suppresses non-active skill catalog and includes transcripts + KB")
    func sceneSkillPromptBuilder() throws {
        let catalog = SkillCatalogLoader.builtInSkills
        let active = AgentSceneSkillPromptBuilder.resolveActiveSkill(
            userText: "怎么回答 Redis 缓存雪崩",
            selectedSkillID: nil,
            listenModeID: "interview",
            bundleID: "us.zoom.xos",
            appName: "Zoom",
            catalog: catalog
        )
        #expect(active?.id == "interview-copilot")

        let fastPrompt = AgentSceneSkillPromptBuilder.buildFusedPrompt(
            userMessage: "如何避免 Redis 雪崩",
            lane: .fast,
            activeSkill: active,
            allSkills: catalog,
            windowTitle: "Zoom Meeting",
            appName: "Zoom",
            screenOCRText: "System Design Round",
            recentTranscripts: [
                TranscriptEntry(elapsedSeconds: 12, speaker: .window, text: "聊聊高并发下缓存穿透和雪崩怎么处理？", isFinal: true)
            ],
            knowledgeMatches: [
                KnowledgeChunkMatch(id: 1, sourceId: "cv", sourceTitle: "个人简历.md", heading: "核心项目", content: "多级缓存 + 互斥锁将 P99 从 180ms 降到 14ms", score: 1.0)
            ],
            preBriefNotes: "后端资深工程师面试",
            answerLength: .concise,
            seminarStrictMode: false
        )

        #expect(fastPrompt.systemInstructions.contains("极速快脑"))
        #expect(!fastPrompt.systemInstructions.contains("其他可用本地 Skills"))
        #expect(fastPrompt.userPrompt.contains("多级缓存"))
        #expect(fastPrompt.citedSourceTitles == ["个人简历.md"])
    }

    @Test("Code1024 and legacy providers do not inherit each other's API key")
    func code1024KeyIsolation() throws {
        var config = ListenSettingsConfig()
        config.setOpenAIAPIKey("legacy", for: "openai")
        #expect(config.resolvedOpenAIAPIKey().isEmpty)
        config.setOpenAIAPIKey("personal")
        #expect(config.resolvedOpenAIAPIKey() == "personal")
        #expect(config.resolvedOpenAIAPIKey(for: "openai") == "legacy")
        config.setOpenAIAPIKey("")
        #expect(config.resolvedOpenAIAPIKey().isEmpty)
        let legacy = try JSONDecoder().decode(ListenSettingsConfig.self, from: Data(#"{"openAIAPIKeysByPreset":{"default":"old"}}"#.utf8))
        #expect(legacy.openAIBaseURL == "https://api.openai.com/v1")
        #expect(legacy.resolvedOpenAIAPIKey() == "old")
    }

    @Test("ListenSettingsConfig persists per-preset OpenAI & STT API keys in state JSON and decodes legacy JSON")
    func listenConfigAPIKeyPersistence() throws {
        var config = ListenSettingsConfig()
        config.aiProviderPresetID = "openai"
        config.setOpenAIAPIKey("  sk-openai-local-123  ", for: "openai")
        #expect(config.hasStoredOpenAIAPIKey(for: "openai"))
        #expect(!config.hasStoredOpenAIAPIKey(for: "deepseek"))
        #expect(config.resolvedOpenAIAPIKey(for: "openai") == "sk-openai-local-123")
        #expect(config.resolvedSTTAPIKey() == "sk-openai-local-123")

        config.sttAPIKey = "  sk-stt-only-456  "
        #expect(config.resolvedSTTAPIKey() == "sk-stt-only-456")

        config.setOpenAIAPIKey("sk-deepseek-789", for: "deepseek")
        #expect(config.hasStoredOpenAIAPIKey(for: "deepseek"))

        let state = PersistedAppState(listenConfig: config)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: data)

        #expect(decoded.listenConfig.resolvedOpenAIAPIKey(for: "openai") == "sk-openai-local-123")
        #expect(decoded.listenConfig.resolvedOpenAIAPIKey(for: "deepseek") == "sk-deepseek-789")
        #expect(decoded.listenConfig.resolvedSTTAPIKey() == "sk-stt-only-456")

        config.setOpenAIAPIKey("   ", for: "openai")
        #expect(!config.hasStoredOpenAIAPIKey(for: "openai"))
        #expect(config.resolvedOpenAIAPIKey(for: "openai") == "")

        // Legacy state JSON without new key fields decodes with safe empty defaults
        let legacyDecoded = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(legacyDecoded.listenConfig.openAIAPIKeysByPreset.isEmpty)
        #expect(legacyDecoded.listenConfig.sttAPIKey.isEmpty)
        #expect(legacyDecoded.listenConfig.disabledSkillIDs.isEmpty)
        #expect(legacyDecoded.listenConfig.scanExternalAgentSkills == false)
    }

    @Test("SkillCatalogLoader defaultSkillRoots gates external agents dir and installSkillFile imports into ~/.tally/skills")
    func defaultSkillRootsAndInstallSkillFile() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("dingpin-home-\(UUID().uuidString)", isDirectory: true)
        let srcDir = fm.temporaryDirectory.appendingPathComponent("dingpin-src-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: tempHome)
            try? fm.removeItem(at: srcDir)
        }
        try fm.createDirectory(at: tempHome, withIntermediateDirectories: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let defaultRoots = SkillCatalogLoader.defaultSkillRoots(homeDirectory: tempHome.path)
        #expect(defaultRoots.count == 1)
        #expect(defaultRoots.first?.origin == .dingpinUser)
        #expect(defaultRoots.first?.url.path == tempHome.appendingPathComponent(".tally/skills").path)

        let allRoots = SkillCatalogLoader.defaultSkillRoots(homeDirectory: tempHome.path, includeExternalAgents: true)
        #expect(allRoots.count == 2)
        #expect(allRoots.map(\.origin) == [.dingpinUser, .agentsShared])

        let sampleSkillDir = srcDir.appendingPathComponent("my-demo-skill", isDirectory: true)
        try fm.createDirectory(at: sampleSkillDir, withIntermediateDirectories: true)
        let sampleSkillURL = sampleSkillDir.appendingPathComponent("SKILL.md")
        try """
        ---
        name: "My Demo Skill"
        description: "Quick summary helper."
        ---

        Always reply in 3 concise bullet points.
        """.write(to: sampleSkillURL, atomically: true, encoding: .utf8)

        let imported = try SkillCatalogLoader.installSkillFile(from: sampleSkillURL, homeDirectory: tempHome.path, fileManager: fm)
        #expect(imported.id == "my-demo-skill")
        #expect(imported.origin == .dingpinUser)
        let expectedInstalledFile = tempHome
            .appendingPathComponent(".tally/skills/my-demo-skill/SKILL.md")
        #expect(fm.fileExists(atPath: expectedInstalledFile.path))

        let loaded = SkillCatalogLoader.loadAll(
            customRoots: SkillCatalogLoader.defaultSkillRoots(homeDirectory: tempHome.path, includeExternalAgents: false),
            includeExternalAgents: false,
            fileManager: fm
        )
        #expect(loaded.contains(where: { $0.id == "my-demo-skill" && $0.origin == .dingpinUser }))
    }

    @Test("ListenSettingsConfig persists disabledSkillIDs and scanExternalAgentSkills with isSkillEnabled lookup")
    func listenConfigSkillTogglePersistence() throws {
        var config = ListenSettingsConfig()
        #expect(config.isSkillEnabled("arch"))
        config.disabledSkillIDs = ["arch", "biz"]
        config.scanExternalAgentSkills = true
        #expect(config.isSkillEnabled("arch") == false)
        #expect(config.isSkillEnabled("biz") == false)
        #expect(config.isSkillEnabled("humanize"))

        let state = PersistedAppState(listenConfig: config)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: data)
        #expect(decoded.listenConfig.disabledSkillIDs == ["arch", "biz"])
        #expect(decoded.listenConfig.scanExternalAgentSkills == true)
        #expect(decoded.listenConfig.isSkillEnabled("arch") == false)
    }

    @Test("PersistedAppState persists studio capsule style and collapse triggers with safe legacy defaults")
    func studioCapsulePreferencesPersistence() throws {
        let customAnchor = CapsuleDockAnchor(edge: .right, ratio: 0.24, displayID: 42)
        let customAvatar = StudioCapsuleCustomAvatar(emoji: "🦊", imageFilename: "fox.png", caption: "小狐")
        let state = PersistedAppState(
            studioCapsuleMinimalStyle: .slimBar,
            studioCapsuleIdleEffect: .blink,
            studioAutoShowCapsuleOnLaunch: false,
            studioClickOutsideCollapse: false,
            studioEscCollapseEnabled: false,
            studioHoverPeekEnabled: false,
            studioSnapTopOnCollapse: false,
            studioWakeOnAlertWhenHidden: false,
            studioCapsuleDockAnchor: customAnchor,
            studioCapsulePersona: .edgeCat,
            studioCapsuleSizePreset: .mini,
            studioCapsuleMaterial: .frostedGlass,
            studioCapsuleMotionLevel: .subtle,
            studioCapsuleAutoTuck: false,
            studioCapsuleIdleOpacity: 0.65,
            studioCapsuleAllowFreeFloat: true,
            studioCapsuleAlertPeekSeconds: 8,
            studioCapsuleCustomAvatar: customAvatar
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: data)
        #expect(decoded.studioCapsuleMinimalStyle == .slimBar)
        #expect(decoded.studioCapsuleIdleEffect == .blink)
        #expect(decoded.studioAutoShowCapsuleOnLaunch == false)
        #expect(decoded.studioClickOutsideCollapse == false)
        #expect(decoded.studioEscCollapseEnabled == false)
        #expect(decoded.studioHoverPeekEnabled == false)
        #expect(decoded.studioSnapTopOnCollapse == false)
        #expect(decoded.studioWakeOnAlertWhenHidden == false)
        #expect(decoded.studioCapsuleDockAnchor == customAnchor)
        #expect(decoded.studioCapsulePersona == .edgeCat)
        #expect(decoded.studioCapsuleSizePreset == .mini)
        #expect(decoded.studioCapsuleMaterial == .frostedGlass)
        #expect(decoded.studioCapsuleMotionLevel == .subtle)
        #expect(decoded.studioCapsuleAutoTuck == false)
        #expect(decoded.studioCapsuleIdleOpacity == 0.65)
        #expect(decoded.studioCapsuleAllowFreeFloat == true)
        #expect(decoded.studioCapsuleAlertPeekSeconds == 8)
        #expect(decoded.studioCapsuleCustomAvatar == customAvatar)

        let legacy = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(legacy.studioCapsuleMinimalStyle == .compactIsland)
        #expect(legacy.studioCapsuleIdleEffect == .none)
        #expect(legacy.studioAutoShowCapsuleOnLaunch == true)
        #expect(legacy.studioClickOutsideCollapse == true)
        #expect(legacy.studioEscCollapseEnabled == true)
        #expect(legacy.studioHoverPeekEnabled == true)
        #expect(legacy.studioSnapTopOnCollapse == true)
        #expect(legacy.studioWakeOnAlertWhenHidden == true)
        #expect(legacy.studioCapsuleDockAnchor == .defaultTopCenter)
        #expect(legacy.studioCapsulePersona == .sentryEyes)
        #expect(legacy.studioCapsuleSizePreset == .compact)
        #expect(legacy.studioCapsuleMaterial == .brushedStrip)
        #expect(legacy.studioCapsuleMotionLevel == .lively)
        #expect(legacy.studioCapsuleAutoTuck == true)
        #expect(legacy.studioCapsuleIdleOpacity == 0.85)
        #expect(legacy.studioCapsuleAllowFreeFloat == false)
        #expect(legacy.studioCapsuleAlertPeekSeconds == 5)
        #expect(legacy.studioCapsuleCustomAvatar == StudioCapsuleCustomAvatar())
    }
}
