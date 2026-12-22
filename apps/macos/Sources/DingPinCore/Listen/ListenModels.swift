import Foundation

/// 实时语音转写引擎选择
public enum ListenSTTEngineKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case appleNative
    case localONNX
    case openAICompatibleSTT

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleNative:
            return "Apple 端侧原生识别（macOS 26 自动启用 SpeechAnalyzer）"
        case .localONNX:
            return "本地 ONNX 语音大模型（按需下载 · 永久离线免 Key）"
        case .openAICompatibleSTT:
            return "自带 Key 云端 Whisper / SenseVoice（极高准确率）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .appleNative: return "Apple 端侧"
        case .localONNX: return "本地 ONNX"
        case .openAICompatibleSTT: return "云端高精度"
        }
    }
}

/// 推理服务提供方
public enum ReasoningProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case appleIntelligence
    case openAICompatible
    case ollama
    case localCLIAgent

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleIntelligence:
            return "Apple 端侧模型 (macOS 26+)"
        case .openAICompatible:
            return "自带 Key / OpenAI 兼容"
        case .ollama:
            return "本地 Ollama 服务"
        case .localCLIAgent:
            return "只读本地 CLI Agent"
        }
    }

    public var helpDescription: String {
        switch self {
        case .appleIntelligence:
            return "零费用、断网可用的苹果系统原生推理引擎（需要 macOS 26 及开启 Apple Intelligence）。"
        case .openAICompatible:
            return "使用您自己的 API Key（存入系统钥匙串）调用 OpenAI / DeepSeek / OpenRouter / Kimi 等 SSE 流式接口。"
        case .ollama:
            return "连接本机 127.0.0.1:11434 运行的 Ollama 本地大模型，完全离线不出网。"
        case .localCLIAgent:
            return "以安全只读模式调用本机已安装的 Claude Code / Codex / Ollama CLI 进行代码或复杂上下文推理。"
        }
    }
}

/// 听窗自动触发条件
public enum AutoAnswerTriggerReason: String, Codable, Sendable, Equatable {
    case silenceQuestion
    case customKeyword
    case screenError
    case manualAction

    public var displayName: String {
        switch self {
        case .silenceQuestion:
            return "停顿自动接话"
        case .customKeyword:
            return "命中关键词"
        case .screenError:
            return "画面报错异常"
        case .manualAction:
            return "手动触发"
        }
    }
}

/// AI 回答长度档位
public enum ListenAnswerLength: String, Codable, Sendable, CaseIterable, Identifiable {
    case concise
    case standard
    case deep

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .concise: return "极简 3 点"
        case .standard: return "标准推理"
        case .deep: return "深度展开"
        }
    }

    public var promptDirective: String {
        switch self {
        case .concise:
            return "回答长度要求【极简 3 点】：先用 1 句话点明结论，再用不超过 3 条短要点给出可直接口述的话术，总字数控制在 160 字内，扫一眼即可脱口而出。"
        case .standard:
            return "回答长度要求【标准推理】：给出核心结论 + 2~4 条关键推理依据（若有资料出处请标注）+ 下一步行动或反问建议，总字数 200~450 字。"
        case .deep:
            return "回答长度要求【深度展开】：系统拆解背景前提、方案对比、风险边界与完整话术或可执行步骤，必要时给出步骤清单或结构图。"
        }
    }

    public var tooltip: String {
        switch self {
        case .concise:
            return "极简 3 点：只输出结论与 3 条以内要点，会议中最快扫一眼就能脱口而出"
        case .standard:
            return "标准推理：结论与核心推理依据并重，兼顾口述提示与准确性"
        case .deep:
            return "深度展开：全面剖析前提假设、技术权衡、潜在风险与完整方案"
        }
    }
}

/// 用户自定义大白话快捷按钮
public struct CustomListenActionButton: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var label: String
    public var instruction: String
    public var useDeepBrainCLI: Bool

    public init(
        id: UUID = UUID(),
        label: String,
        instruction: String,
        useDeepBrainCLI: Bool = false
    ) {
        self.id = id
        self.label = label
        self.instruction = instruction
        self.useDeepBrainCLI = useDeepBrainCLI
    }
}

/// 跨历史会议转写命中条目
public struct PastMeetingHit: Sendable, Equatable, Identifiable {
    public let id: String
    public let sessionId: String
    public let windowTitle: String
    public let startedAt: Date
    public let speaker: String
    public let elapsedSeconds: TimeInterval
    public let content: String

    public init(
        id: String,
        sessionId: String,
        windowTitle: String,
        startedAt: Date,
        speaker: String,
        elapsedSeconds: TimeInterval,
        content: String
    ) {
        self.id = id
        self.sessionId = sessionId
        self.windowTitle = windowTitle
        self.startedAt = startedAt
        self.speaker = speaker
        self.elapsedSeconds = elapsedSeconds
        self.content = content
    }
}

/// 听窗快捷操作按钮
public enum ListenQuickActionKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case answerNow
    case suggestFollowUp
    case catchUpMissed
    case drawArchitecture
    case askCodebase
    case explainScreen
    case extractTodos
    case draftFollowUpEmail

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .answerNow:
            return "帮我接话"
        case .suggestFollowUp:
            return "建议反问"
        case .catchUpMissed:
            return "刚才漏了啥"
        case .drawArchitecture:
            return "画架构图"
        case .askCodebase:
            return "问代码库"
        case .explainScreen:
            return "看图解惑"
        case .extractTodos:
            return "提炼待办"
        case .draftFollowUpEmail:
            return "跟进邮件"
        }
    }

    public var symbolName: String {
        switch self {
        case .answerNow:
            return "bolt.fill"
        case .suggestFollowUp:
            return "questionmark.bubble"
        case .catchUpMissed:
            return "gobackward.30"
        case .drawArchitecture:
            return "flowchart"
        case .askCodebase:
            return "terminal.fill"
        case .explainScreen:
            return "eye.trianglebadge.exclamationmark"
        case .extractTodos:
            return "checklist"
        case .draftFollowUpEmail:
            return "envelope.badge"
        }
    }

    public var tooltip: String {
        switch self {
        case .answerNow:
            return "立即融合最新对话、画面文字与本地资料生成实时回答建议"
        case .suggestFollowUp:
            return "分析对方方案隐含的前提漏洞或模糊点，推荐 2 个高质量专业追问"
        case .catchUpMissed:
            return "开小差后一键提炼过去 2 分钟对话的核心结论、分歧与行动项"
        case .drawArchitecture:
            return "用流程图或时序图把复杂系统调用链与业务逻辑直观画在面板中"
        case .askCodebase:
            return "调用只读本地深脑 CLI（Claude / Codex）核对绑定代码库的文件与实现细节"
        case .explainScreen:
            return "根据当前画面和报错信息，分析原因并给出解决步骤"
        case .extractTodos:
            return "从近期对话与我的速记中提取责任人、动作项与时间节点"
        case .draftFollowUpEmail:
            return "基于本场讨论、待办与速记一键起草专业简洁的会后跟进邮件"
        }
    }
}

/// 听窗模式预设
public struct ListenModePreset: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var systemPrompt: String
    public var preferMermaid: Bool
    public var customKeywords: [String]
    public var isBuiltIn: Bool

    public init(
        id: String,
        name: String,
        systemPrompt: String,
        preferMermaid: Bool = false,
        customKeywords: [String] = [],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.systemPrompt = systemPrompt
        self.preferMermaid = preferMermaid
        self.customKeywords = customKeywords
        self.isBuiltIn = isBuiltIn
    }

    public static let builtInPresets: [ListenModePreset] = [
        ListenModePreset(
            id: "meeting",
            name: "会议总结",
            systemPrompt: "你是高精度会议总结助手。请基于实时转写、屏幕内容和本地资料，先给出 1 句话核心结论，再用简洁要点列出关键依据、行动项（含责任人与时间节点）与下一步建议。语气克制务实，全部使用简体中文。",
            preferMermaid: false,
            customKeywords: ["结论", "方案", "排期", "风险", "待办"],
            isBuiltIn: true
        ),
        ListenModePreset(
            id: "interview",
            name: "实时解答",
            systemPrompt: "你是高精度实时解答助手，擅长在会议问答、技术交流、方案答辩、商务沟通与面试中边听边给出可直接口述的回答。面对对方提问，直接给出：1) 1 句话核心结论；2) 2~3 条可直接脱口而出的关键依据；3) 若命中了我的背景卡或本地知识库请自然结合举例。简洁清晰，少废话。",
            preferMermaid: false,
            customKeywords: ["原理", "区别", "为什么", "优缺点", "怎么看", "方案"],
            isBuiltIn: true
        ),
        ListenModePreset(
            id: "coding",
            name: "编程排错",
            systemPrompt: "你是驻场首席架构师。请结合终端/编辑器画面中的报错与最新讨论，快速定位根因、指出涉事文件或命令，并给出最小可行修复命令或结构流。必要时附 1 段简短的 mermaid 流程图帮助理解调用链。",
            preferMermaid: true,
            customKeywords: ["error", "exception", "panic", "报错", "失败", "超时"],
            isBuiltIn: true
        ),
        ListenModePreset(
            id: "sales",
            name: "商务沟通",
            systemPrompt: "你是资深解决方案顾问。当客户提出异议、价格对比或交付疑虑时，结合产品知识库，立刻提供：1) 共情确认句；2) 2 点差异化价值应答；3) 推进下一步的封闭式提问。",
            preferMermaid: false,
            customKeywords: ["预算", "报价", "竞品", "上线时间", "安全合规"],
            isBuiltIn: true
        ),
        ListenModePreset(
            id: "study",
            name: "课程伴学",
            systemPrompt: "你是耐心的双语助教。用通俗直觉的一句话解释当前概念或英文术语，如有易混对比则用简表或简短 mermaid 结构图梳理脉络。",
            preferMermaid: true,
            customKeywords: ["定义", "公式", "架构", "总结一下"],
            isBuiltIn: true
        )
    ]
}

/// 主流 AI 提供商快捷预设
public struct AIProviderPreset: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let baseURL: String
    public let defaultModel: String
    public let badge: String

    public init(id: String, name: String, baseURL: String, defaultModel: String, badge: String) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.badge = badge
    }

    public static let code1024 = AIProviderPreset(
        id: "code1024",
        name: "Code1024",
        baseURL: "https://api.code1024.cc/v1",
        defaultModel: "gpt-4o-mini",
        badge: "默认"
    )

    public static let catalog: [AIProviderPreset] = [
        code1024,
        AIProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1",
            defaultModel: "deepseek-chat",
            badge: "推荐 · 性价比"
        ),
        AIProviderPreset(
            id: "openai",
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            badge: "通用标杆"
        ),
        AIProviderPreset(
            id: "anthropic",
            name: "Claude (兼容网关)",
            baseURL: "https://api.anthropic.com/v1",
            defaultModel: "claude-sonnet-4-20250514",
            badge: "深度推理"
        ),
        AIProviderPreset(
            id: "gemini",
            name: "Google Gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            defaultModel: "gemini-2.5-flash",
            badge: "超快长窗"
        ),
        AIProviderPreset(
            id: "qwen",
            name: "通义千问 DashScope",
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            defaultModel: "qwen-plus",
            badge: "中文极优"
        ),
        AIProviderPreset(
            id: "groq",
            name: "Groq",
            baseURL: "https://api.groq.com/openai/v1",
            defaultModel: "llama-3.3-70b-versatile",
            badge: "毫秒级"
        ),
        AIProviderPreset(
            id: "openrouter",
            name: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1",
            defaultModel: "openai/gpt-4o-mini",
            badge: "聚合路由"
        )
    ]
}

/// 本地 AI Skill 技能插件（支持全局常开或对话中 `/slug` 单次触发）
public struct LocalSkillItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var slug: String
    public var summary: String
    public var instructionsMarkdown: String
    public var isEnabled: Bool
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        slug: String,
        summary: String,
        instructionsMarkdown: String,
        isEnabled: Bool = false,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.summary = summary
        self.instructionsMarkdown = instructionsMarkdown
        self.isEnabled = isEnabled
        self.isBuiltIn = isBuiltIn
    }

    public static let builtIns: [LocalSkillItem] = [
        LocalSkillItem(
            id: "humanize-ai-text",
            name: "去 AI 味自然口语",
            slug: "humanize",
            summary: "去掉官话套话与机械总分结构，改为自然可脱口而出的口语表达。",
            instructionsMarkdown: "严禁使用「值得注意的是」「综上所述」「赋能」「抓手」「闭环」等空洞 AI 腔词汇。优先用短句、直接结论和口语化转折，让人在会议里可以直接顺口说出来。",
            isEnabled: true,
            isBuiltIn: true
        ),
        LocalSkillItem(
            id: "arch-review",
            name: "架构评审视角",
            slug: "arch",
            summary: "优先检查单点故障、吞吐上限、一致性边界与可灰度回滚方案。",
            instructionsMarkdown: "审视当前技术方案或报错时，固定按 4 个维度快速扫雷：1) 单点故障(SPOF)与降级方案；2) 峰值 QPS/并发锁瓶颈；3) 数据一致性与幂等；4) 灰度与回滚成本。",
            isEnabled: false,
            isBuiltIn: true
        ),
        LocalSkillItem(
            id: "biz-polish",
            name: "商务汇报与邮件润色",
            slug: "biz",
            summary: "结论先行、量化对齐、条款与时间节点清晰，适合对外同步。",
            instructionsMarkdown: "将口语讨论整理为结论先行、主谓宾完整、时间节点与责任方清晰的商务表达；必要时采用【核心对齐】【待确认事项】【下一步】三段结构。",
            isEnabled: false,
            isBuiltIn: true
        )
    ]

    public static func parseSkillMarkdown(_ markdown: String, filename: String) -> LocalSkillItem {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedName = (filename as NSString).deletingPathExtension
        var parsedSummary = "自定义导入本地 Skill"
        var body = trimmed

        if trimmed.hasPrefix("---") {
            let lines = trimmed.components(separatedBy: .newlines)
            if let endIndex = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                let headerLines = lines[1..<endIndex]
                for line in headerLines {
                    let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if key == "name" && !val.isEmpty {
                        parsedName = val
                    } else if key == "description" && !val.isEmpty {
                        parsedSummary = String(val.prefix(90))
                    }
                }
                body = lines.dropFirst(endIndex + 1).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if let headingLine = trimmed.components(separatedBy: .newlines).first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) {
            let cleanHeading = headingLine.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).trimmingCharacters(in: .whitespaces)
            if !cleanHeading.isEmpty {
                parsedName = cleanHeading
            }
        }

        if parsedSummary == "自定义导入本地 Skill" {
            let firstBodyLine = body.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("#") }
            if let firstBodyLine {
                parsedSummary = String(firstBodyLine.prefix(84))
            }
        }

        let slugChars = parsedName.lowercased().map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber) { return ch }
            return "-"
        }
        let rawSlug = String(slugChars)
            .components(separatedBy: "-")
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let finalSlug = rawSlug.isEmpty ? "skill-\(Int.random(in: 100...999))" : String(rawSlug.prefix(24))

        return LocalSkillItem(
            id: UUID().uuidString,
            name: parsedName.isEmpty ? "未命名 Skill" : String(parsedName.prefix(40)),
            slug: finalSlug,
            summary: parsedSummary,
            instructionsMarkdown: String((body.isEmpty ? trimmed : body).prefix(4000)),
            isEnabled: false,
            isBuiltIn: false
        )
    }
}

/// 敏感隐私页面守护：识别银行、密码器、登录验证页等，跳过云端视觉截图上传
public enum SensitivePrivacyGuard {
    private static let sensitiveBundleKeywords = [
        "1password", "bitwarden", "keepass", "dashlane", "keychainaccess", "lastpass", "enpass"
    ]

    private static let sensitiveTitleKeywords = [
        "1password", "keychain", "钥匙串", "密码", "password", "passkey",
        "网银", "银行", "alipay", "支付宝", "收银台", "付款", "checkout", "payment",
        "验证码", "two-factor", "sign in", "log in", "登录", "private browsing", "无痕", "incognito"
    ]

    private static let shortTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:otp|2fa|bank)\b"#,
        options: .caseInsensitive
    )

    static func containsSensitiveText(_ text: String) -> Bool {
        let lower = text.lowercased()
        if sensitiveTitleKeywords.contains(where: lower.contains) {
            return true
        }
        let ns = text as NSString
        return shortTokenRegex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    public static func isSensitiveWindow(
        bundleID: String,
        appName: String,
        windowTitle: String,
        ocrExcerpt: String = ""
    ) -> Bool {
        let lowerBundle = bundleID.lowercased()
        if sensitiveBundleKeywords.contains(where: { lowerBundle.contains($0) }) {
            return true
        }
        let hay = "\(appName) \(windowTitle) \(String(ocrExcerpt.prefix(280)))".lowercased()
        return containsSensitiveText(hay)
    }
}

/// Module 4 听窗全局设置（持久化到 state.json）
public struct ListenSettingsConfig: Codable, Sendable, Equatable {
    public var defaultModeId: String
    public var preferredProvider: ReasoningProviderKind
    public var speechLocaleIdentifier: String
    public var micDualTrackEnabled: Bool
    public var autoAnswerEnabled: Bool
    public var silenceTailMs: Int
    public var autoAnswerCooldownSeconds: Double
    public var stealthShareHidden: Bool
    public var openAIBaseURL: String
    public var openAIModel: String
    public var ollamaBaseURL: String
    public var ollamaModel: String
    public var localCLICommand: String
    public var obsidianExportDirectory: String
    public var customModes: [ListenModePreset]
    public var answerLength: ListenAnswerLength
    public var seminarStrictMode: Bool
    public var preBriefNotes: String
    public var customDictionaryTerms: [String]
    public var customActionButtons: [CustomListenActionButton]
    public var deepBrainWorkspacePath: String
    public var deepBrainCLICommand: String
    public var crossMeetingMemoryEnabled: Bool
    public var sttEngine: ListenSTTEngineKind
    public var sttBaseURL: String
    public var sttModel: String
    public var localONNXModelId: String
    public var localONNXDownloadMirror: String
    public var ambientNoAudioMode: Bool
    public var preferredMicDeviceUID: String
    public var aiProviderPresetID: String
    public var fallbackProviderEnabled: Bool
    public var autoDetectMeetingType: Bool
    public var includeSpeakerLabelsInNotes: Bool
    public var repetitionGuardEnabled: Bool
    public var renderMermaidDiagrams: Bool
    public var skipSensitiveWindowsInVision: Bool
    public var skills: [LocalSkillItem]
    public var fastModelName: String
    public var fastLaneDisableThinking: Bool
    public var interviewSpeculativePrefetch: Bool
    public var preferredAgentLane: String
    public var mcpConfigPath: String
    public var openAIAPIKeysByPreset: [String: String]
    public var sttAPIKey: String
    public var disabledSkillIDs: [String]
    public var scanExternalAgentSkills: Bool
    public var useTallyCloudManagedAI: Bool
    public var useTallyCloudManagedSTT: Bool
    public var syncLiveQAToMobile: Bool

    public init(
        defaultModeId: String = "meeting",
        preferredProvider: ReasoningProviderKind = .openAICompatible,
        speechLocaleIdentifier: String = "zh-CN",
        micDualTrackEnabled: Bool = false,
        autoAnswerEnabled: Bool = false,
        silenceTailMs: Int = 2500,
        autoAnswerCooldownSeconds: Double = 15.0,
        stealthShareHidden: Bool = false,
        openAIBaseURL: String = AIProviderPreset.code1024.baseURL,
        openAIModel: String = "gpt-4o-mini",
        ollamaBaseURL: String = "http://127.0.0.1:11434",
        ollamaModel: String = "qwen2.5:7b",
        localCLICommand: String = "claude",
        obsidianExportDirectory: String = "",
        customModes: [ListenModePreset] = [],
        answerLength: ListenAnswerLength = .concise,
        seminarStrictMode: Bool = false,
        preBriefNotes: String = "",
        customDictionaryTerms: [String] = [],
        customActionButtons: [CustomListenActionButton] = [],
        deepBrainWorkspacePath: String = "",
        deepBrainCLICommand: String = "claude",
        crossMeetingMemoryEnabled: Bool = true,
        sttEngine: ListenSTTEngineKind = .appleNative,
        sttBaseURL: String = "",
        sttModel: String = "whisper-1",
        localONNXModelId: String = "sensevoice-small-int8",
        localONNXDownloadMirror: String = "",
        ambientNoAudioMode: Bool = false,
        preferredMicDeviceUID: String = "",
        aiProviderPresetID: String = AIProviderPreset.code1024.id,
        fallbackProviderEnabled: Bool = true,
        autoDetectMeetingType: Bool = true,
        includeSpeakerLabelsInNotes: Bool = true,
        repetitionGuardEnabled: Bool = true,
        renderMermaidDiagrams: Bool = true,
        skipSensitiveWindowsInVision: Bool = true,
        skills: [LocalSkillItem] = LocalSkillItem.builtIns,
        fastModelName: String = "",
        fastLaneDisableThinking: Bool = true,
        interviewSpeculativePrefetch: Bool = true,
        preferredAgentLane: String = "auto",
        mcpConfigPath: String = "",
        openAIAPIKeysByPreset: [String: String] = [:],
        sttAPIKey: String = "",
        disabledSkillIDs: [String] = [],
        scanExternalAgentSkills: Bool = false,
        useTallyCloudManagedAI: Bool = true,
        useTallyCloudManagedSTT: Bool = true,
        syncLiveQAToMobile: Bool = true
    ) {
        self.defaultModeId = defaultModeId
        self.preferredProvider = preferredProvider
        self.speechLocaleIdentifier = speechLocaleIdentifier
        self.micDualTrackEnabled = micDualTrackEnabled
        self.autoAnswerEnabled = autoAnswerEnabled
        self.silenceTailMs = silenceTailMs
        self.autoAnswerCooldownSeconds = autoAnswerCooldownSeconds
        self.stealthShareHidden = stealthShareHidden
        self.openAIBaseURL = openAIBaseURL
        self.openAIModel = openAIModel
        self.ollamaBaseURL = ollamaBaseURL
        self.ollamaModel = ollamaModel
        self.localCLICommand = localCLICommand
        self.obsidianExportDirectory = obsidianExportDirectory
        self.customModes = customModes
        self.answerLength = answerLength
        self.seminarStrictMode = seminarStrictMode
        self.preBriefNotes = String(preBriefNotes.prefix(8000))
        self.customDictionaryTerms = customDictionaryTerms
        self.customActionButtons = customActionButtons
        self.deepBrainWorkspacePath = deepBrainWorkspacePath
        self.deepBrainCLICommand = deepBrainCLICommand
        self.crossMeetingMemoryEnabled = crossMeetingMemoryEnabled
        self.sttEngine = sttEngine
        self.sttBaseURL = sttBaseURL
        self.sttModel = sttModel
        self.localONNXModelId = localONNXModelId
        self.localONNXDownloadMirror = localONNXDownloadMirror
        self.ambientNoAudioMode = ambientNoAudioMode
        self.preferredMicDeviceUID = preferredMicDeviceUID
        self.aiProviderPresetID = aiProviderPresetID
        self.fallbackProviderEnabled = fallbackProviderEnabled
        self.autoDetectMeetingType = autoDetectMeetingType
        self.includeSpeakerLabelsInNotes = includeSpeakerLabelsInNotes
        self.repetitionGuardEnabled = repetitionGuardEnabled
        self.renderMermaidDiagrams = renderMermaidDiagrams
        self.skipSensitiveWindowsInVision = skipSensitiveWindowsInVision
        self.skills = skills
        self.fastModelName = fastModelName
        self.fastLaneDisableThinking = fastLaneDisableThinking
        self.interviewSpeculativePrefetch = interviewSpeculativePrefetch
        self.preferredAgentLane = preferredAgentLane
        self.mcpConfigPath = mcpConfigPath
        self.openAIAPIKeysByPreset = openAIAPIKeysByPreset
        self.sttAPIKey = sttAPIKey
        self.disabledSkillIDs = disabledSkillIDs
        self.scanExternalAgentSkills = scanExternalAgentSkills
        self.useTallyCloudManagedAI = useTallyCloudManagedAI
        self.useTallyCloudManagedSTT = useTallyCloudManagedSTT
        self.syncLiveQAToMobile = syncLiveQAToMobile
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultModeId = try c.decodeIfPresent(String.self, forKey: .defaultModeId) ?? "meeting"
        preferredProvider = try c.decodeIfPresent(ReasoningProviderKind.self, forKey: .preferredProvider) ?? .openAICompatible
        speechLocaleIdentifier = try c.decodeIfPresent(String.self, forKey: .speechLocaleIdentifier) ?? "zh-CN"
        micDualTrackEnabled = try c.decodeIfPresent(Bool.self, forKey: .micDualTrackEnabled) ?? false
        autoAnswerEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoAnswerEnabled) ?? false
        silenceTailMs = max(1000, min(8000, try c.decodeIfPresent(Int.self, forKey: .silenceTailMs) ?? 2500))
        autoAnswerCooldownSeconds = max(5.0, min(60.0, try c.decodeIfPresent(Double.self, forKey: .autoAnswerCooldownSeconds) ?? 15.0))
        stealthShareHidden = try c.decodeIfPresent(Bool.self, forKey: .stealthShareHidden) ?? false
        openAIBaseURL = try c.decodeIfPresent(String.self, forKey: .openAIBaseURL) ?? "https://api.openai.com/v1"
        openAIModel = try c.decodeIfPresent(String.self, forKey: .openAIModel) ?? "gpt-4o-mini"
        ollamaBaseURL = try c.decodeIfPresent(String.self, forKey: .ollamaBaseURL) ?? "http://127.0.0.1:11434"
        ollamaModel = try c.decodeIfPresent(String.self, forKey: .ollamaModel) ?? "qwen2.5:7b"
        localCLICommand = try c.decodeIfPresent(String.self, forKey: .localCLICommand) ?? "claude"
        obsidianExportDirectory = try c.decodeIfPresent(String.self, forKey: .obsidianExportDirectory) ?? ""
        customModes = try c.decodeIfPresent([ListenModePreset].self, forKey: .customModes) ?? []
        answerLength = try c.decodeIfPresent(ListenAnswerLength.self, forKey: .answerLength) ?? .concise
        seminarStrictMode = try c.decodeIfPresent(Bool.self, forKey: .seminarStrictMode) ?? false
        preBriefNotes = String((try c.decodeIfPresent(String.self, forKey: .preBriefNotes) ?? "").prefix(8000))
        customDictionaryTerms = try c.decodeIfPresent([String].self, forKey: .customDictionaryTerms) ?? []
        customActionButtons = try c.decodeIfPresent([CustomListenActionButton].self, forKey: .customActionButtons) ?? []
        deepBrainWorkspacePath = try c.decodeIfPresent(String.self, forKey: .deepBrainWorkspacePath) ?? ""
        deepBrainCLICommand = try c.decodeIfPresent(String.self, forKey: .deepBrainCLICommand) ?? "claude"
        crossMeetingMemoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .crossMeetingMemoryEnabled) ?? true
        sttEngine = try c.decodeIfPresent(ListenSTTEngineKind.self, forKey: .sttEngine) ?? .appleNative
        sttBaseURL = try c.decodeIfPresent(String.self, forKey: .sttBaseURL) ?? ""
        sttModel = try c.decodeIfPresent(String.self, forKey: .sttModel) ?? "whisper-1"
        localONNXModelId = try c.decodeIfPresent(String.self, forKey: .localONNXModelId) ?? "sensevoice-small-int8"
        localONNXDownloadMirror = try c.decodeIfPresent(String.self, forKey: .localONNXDownloadMirror) ?? ""
        ambientNoAudioMode = try c.decodeIfPresent(Bool.self, forKey: .ambientNoAudioMode) ?? false
        preferredMicDeviceUID = try c.decodeIfPresent(String.self, forKey: .preferredMicDeviceUID) ?? ""
        aiProviderPresetID = try c.decodeIfPresent(String.self, forKey: .aiProviderPresetID) ?? "openai"
        fallbackProviderEnabled = try c.decodeIfPresent(Bool.self, forKey: .fallbackProviderEnabled) ?? true
        autoDetectMeetingType = try c.decodeIfPresent(Bool.self, forKey: .autoDetectMeetingType) ?? true
        includeSpeakerLabelsInNotes = try c.decodeIfPresent(Bool.self, forKey: .includeSpeakerLabelsInNotes) ?? true
        repetitionGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .repetitionGuardEnabled) ?? true
        renderMermaidDiagrams = try c.decodeIfPresent(Bool.self, forKey: .renderMermaidDiagrams) ?? true
        skipSensitiveWindowsInVision = try c.decodeIfPresent(Bool.self, forKey: .skipSensitiveWindowsInVision) ?? true
        let decodedSkills = try c.decodeIfPresent([LocalSkillItem].self, forKey: .skills)
        skills = (decodedSkills?.isEmpty == false) ? (decodedSkills ?? LocalSkillItem.builtIns) : LocalSkillItem.builtIns
        fastModelName = try c.decodeIfPresent(String.self, forKey: .fastModelName) ?? ""
        fastLaneDisableThinking = try c.decodeIfPresent(Bool.self, forKey: .fastLaneDisableThinking) ?? true
        interviewSpeculativePrefetch = try c.decodeIfPresent(Bool.self, forKey: .interviewSpeculativePrefetch) ?? true
        preferredAgentLane = try c.decodeIfPresent(String.self, forKey: .preferredAgentLane) ?? "auto"
        mcpConfigPath = try c.decodeIfPresent(String.self, forKey: .mcpConfigPath) ?? ""
        openAIAPIKeysByPreset = try c.decodeIfPresent([String: String].self, forKey: .openAIAPIKeysByPreset) ?? [:]
        sttAPIKey = try c.decodeIfPresent(String.self, forKey: .sttAPIKey) ?? ""
        disabledSkillIDs = try c.decodeIfPresent([String].self, forKey: .disabledSkillIDs) ?? []
        scanExternalAgentSkills = try c.decodeIfPresent(Bool.self, forKey: .scanExternalAgentSkills) ?? false
        useTallyCloudManagedAI = try c.decodeIfPresent(Bool.self, forKey: .useTallyCloudManagedAI) ?? true
        useTallyCloudManagedSTT = try c.decodeIfPresent(Bool.self, forKey: .useTallyCloudManagedSTT) ?? true
        syncLiveQAToMobile = try c.decodeIfPresent(Bool.self, forKey: .syncLiveQAToMobile) ?? true
    }

    public func isSkillEnabled(_ id: String) -> Bool {
        !disabledSkillIDs.contains(id)
    }

    public func resolvedOpenAIAPIKey(for presetID: String? = nil) -> String {
        let targetID = (presetID ?? aiProviderPresetID).trimmingCharacters(in: .whitespacesAndNewlines)
        if !targetID.isEmpty,
           let scoped = openAIAPIKeysByPreset[targetID]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !scoped.isEmpty {
            return scoped
        }
        guard targetID != AIProviderPreset.code1024.id else { return "" }
        return openAIAPIKeysByPreset["default"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public mutating func setOpenAIAPIKey(_ value: String, for presetID: String? = nil) {
        let targetID = (presetID ?? aiProviderPresetID).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveID = targetID.isEmpty ? "openai" : targetID
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            openAIAPIKeysByPreset.removeValue(forKey: effectiveID)
            if effectiveID != AIProviderPreset.code1024.id {
                openAIAPIKeysByPreset.removeValue(forKey: "default")
            }
        } else {
            openAIAPIKeysByPreset[effectiveID] = trimmed
            if effectiveID != AIProviderPreset.code1024.id {
                openAIAPIKeysByPreset["default"] = trimmed
            }
        }
    }

    public func hasStoredOpenAIAPIKey(for presetID: String) -> Bool {
        !(openAIAPIKeysByPreset[presetID]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public func resolvedSTTAPIKey() -> String {
        let dedicated = sttAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dedicated.isEmpty {
            return dedicated
        }
        return resolvedOpenAIAPIKey()
    }

    public var allModes: [ListenModePreset] {
        ListenModePreset.builtInPresets + customModes
    }

    public func resolvedMode(id: String?) -> ListenModePreset {
        let normalized: String? = switch id?.lowercased() {
        case "summary": "meeting"
        case "live_qa", "liveqa": "interview"
        default: id
        }
        if let normalized, let matched = allModes.first(where: { $0.id == normalized }) {
            return matched
        }
        return allModes.first(where: { $0.id == defaultModeId }) ?? ListenModePreset.builtInPresets[0]
    }
}

/// 转写说话人来源
public enum TranscriptSpeaker: String, Codable, Sendable {
    case window
    case mic
    case note

    public var displayBadge: String {
        switch self {
        case .window:
            return "对方"
        case .mic:
            return "我"
        case .note:
            return "标记"
        }
    }
}

/// 单条实时转写记录
public struct TranscriptEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let elapsedSeconds: TimeInterval
    public let speaker: TranscriptSpeaker
    public var text: String
    public var isFinal: Bool
    public var isTodo: Bool
    public var speakerClusterID: String?
    public var speakerName: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        elapsedSeconds: TimeInterval,
        speaker: TranscriptSpeaker,
        text: String,
        isFinal: Bool,
        isTodo: Bool = false,
        speakerClusterID: String? = nil,
        speakerName: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.elapsedSeconds = elapsedSeconds
        self.speaker = speaker
        self.text = text
        self.isFinal = isFinal
        self.isTodo = isTodo
        self.speakerClusterID = speakerClusterID
        self.speakerName = speakerName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        elapsedSeconds = try c.decode(TimeInterval.self, forKey: .elapsedSeconds)
        speaker = try c.decode(TranscriptSpeaker.self, forKey: .speaker)
        text = try c.decode(String.self, forKey: .text)
        isFinal = try c.decode(Bool.self, forKey: .isFinal)
        isTodo = try c.decodeIfPresent(Bool.self, forKey: .isTodo) ?? false
        speakerClusterID = try c.decodeIfPresent(String.self, forKey: .speakerClusterID)
        speakerName = try c.decodeIfPresent(String.self, forKey: .speakerName)
    }

    public var resolvedSpeakerLabel: String {
        switch speaker {
        case .mic:
            return "我"
        case .note:
            return "标记"
        case .window:
            let trimmed = speakerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? speaker.displayBadge : trimmed
        }
    }

    public var formattedElapsedTime: String {
        let total = max(0, Int(elapsedSeconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    public var formattedWallClockTime: String {
        formatWallClockHHMMSS(timestamp)
    }
}

/// AI 副驾回答卡片
public struct CopilotAnswerCard: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let triggerReason: AutoAnswerTriggerReason
    public var questionSummary: String
    public var markdownAnswer: String
    public var mermaidBlock: String?
    public var citedSources: [String]
    public var contextSummary: String
    public var providerLabel: String
    public var isStreaming: Bool
    public var snapshotJPEGData: Data?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        triggerReason: AutoAnswerTriggerReason,
        questionSummary: String,
        markdownAnswer: String = "",
        mermaidBlock: String? = nil,
        citedSources: [String] = [],
        contextSummary: String = "",
        providerLabel: String,
        isStreaming: Bool = true,
        snapshotJPEGData: Data? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.triggerReason = triggerReason
        self.questionSummary = questionSummary
        self.markdownAnswer = markdownAnswer
        self.mermaidBlock = mermaidBlock
        self.citedSources = citedSources
        self.contextSummary = contextSummary
        self.providerLabel = providerLabel
        self.isStreaming = isStreaming
        self.snapshotJPEGData = snapshotJPEGData
    }
    public var formattedWallClockTime: String {
        formatWallClockHHMMSS(createdAt)
    }
}

private func formatWallClockHHMMSS(_ date: Date) -> String {
    let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
    return String(
        format: "%02d:%02d:%02d",
        comps.hour ?? 0,
        comps.minute ?? 0,
        comps.second ?? 0
    )
}
public struct KnowledgeSourceRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let kind: String
    public let filePath: String
    public let updatedAt: Date
    public let chunkCount: Int

    public init(
        id: String,
        title: String,
        kind: String,
        filePath: String,
        updatedAt: Date = Date(),
        chunkCount: Int
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.filePath = filePath
        self.updatedAt = updatedAt
        self.chunkCount = chunkCount
    }
}

/// 本地知识库命中片段
public struct KnowledgeChunkMatch: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let sourceId: String
    public let sourceTitle: String
    public let heading: String
    public let content: String
    public let score: Double

    public init(
        id: Int64,
        sourceId: String,
        sourceTitle: String,
        heading: String,
        content: String,
        score: Double
    ) {
        self.id = id
        self.sourceId = sourceId
        self.sourceTitle = sourceTitle
        self.heading = heading
        self.content = content
        self.score = score
    }
}

/// 会议会话索引元信息
public struct MeetingSessionRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let startedAt: Date
    public var endedAt: Date?
    public let windowTitle: String
    public let appBundleId: String
    public let modeId: String
    public var summaryMarkdown: String
    public var notepadText: String

    public init(
        id: String = UUID().uuidString,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        windowTitle: String,
        appBundleId: String,
        modeId: String,
        summaryMarkdown: String = "",
        notepadText: String = ""
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.windowTitle = windowTitle
        self.appBundleId = appBundleId
        self.modeId = modeId
        self.summaryMarkdown = summaryMarkdown
        self.notepadText = notepadText
    }
}

/// 上下文融合提示词构建结果
public struct FusedCopilotPrompt: Sendable, Equatable {
    public let systemInstructions: String
    public let userPrompt: String
    public let citedSourceTitles: [String]

    public init(systemInstructions: String, userPrompt: String, citedSourceTitles: [String]) {
        self.systemInstructions = systemInstructions
        self.userPrompt = userPrompt
        self.citedSourceTitles = citedSourceTitles
    }
}
