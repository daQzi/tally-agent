import Foundation

public enum SkillSourceOrigin: String, Codable, Sendable, Equatable {
    case builtIn = "内置"
    case dingpinUser = "~/.tally/skills"
    case agentsShared = "~/.agents/skills"
}

public struct AgentSkillDefinition: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var description: String
    public var triggers: [String]
    public var preferredLane: AgentExecutionLane?
    public var requiresScreenFrame: Bool
    public var origin: SkillSourceOrigin
    public var filePath: String?
    public var instructionsMarkdown: String
    public var badge: String

    public init(
        id: String,
        name: String,
        description: String,
        triggers: [String] = [],
        preferredLane: AgentExecutionLane? = nil,
        requiresScreenFrame: Bool = true,
        origin: SkillSourceOrigin,
        filePath: String? = nil,
        instructionsMarkdown: String,
        badge: String = "SKILL"
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.triggers = triggers
        self.preferredLane = preferredLane
        self.requiresScreenFrame = requiresScreenFrame
        self.origin = origin
        self.filePath = filePath
        self.instructionsMarkdown = instructionsMarkdown
        self.badge = badge
    }
}

/// 多根目录开放 `SKILL.md` 加载器（采用 Agent Skills 标准渐进式披露）。
public enum SkillCatalogLoader {
    public static func defaultSkillRoots(
        homeDirectory: String = NSHomeDirectory(),
        includeExternalAgents: Bool = false
    ) -> [(origin: SkillSourceOrigin, url: URL)] {
        let home = URL(fileURLWithPath: homeDirectory, isDirectory: true)
        var roots: [(origin: SkillSourceOrigin, url: URL)] = [
            (.dingpinUser, home.appendingPathComponent(".tally/skills", isDirectory: true))
        ]
        if includeExternalAgents {
            roots.append((.agentsShared, home.appendingPathComponent(".agents/skills", isDirectory: true)))
        }
        return roots
    }

    public static let builtInSkills: [AgentSkillDefinition] = [
        AgentSkillDefinition(
            id: "interview-copilot",
            name: "面试快答",
            description: "面试追问秒级结论与 3 条量化要点",
            triggers: ["interview", "面试", "八股", "系统设计", "简历", "tencent", "feishu", "zoom"],
            preferredLane: .fast,
            requiresScreenFrame: true,
            origin: .builtIn,
            instructionsMarkdown: """
            你是实时面试副驾，帮助用户在 1~2 秒内开口作答。严格按以下三段结构流式输出，绝不写开场白与客套话：
            1. 首行（加粗）：直接给出可直接念出的结论（不超过 28 个字）。
            2. 核心展开（最多 3 条 `-` 短要点，每条 ≤ 26 字）：优先引用绑定简历/项目资料中的真实架构名、QPS/耗时等量化数字。
            3. `补充深度与反问`（简短 1~2 句）：列出面试官最可能继续深挖的点或可反问的问题。
            """,
            badge: "⚡ 面试"
        ),
        AgentSkillDefinition(
            id: "meeting-notes",
            name: "会议纪要",
            description: "提炼会议结论、分歧与责任到人的待办",
            triggers: ["meeting", "纪要", "总结", "待办", "todo", "决议"],
            preferredLane: .agentMCP,
            requiresScreenFrame: false,
            origin: .builtIn,
            instructionsMarkdown: """
            基于近期听窗对话、我方速记与当前画面，提炼：1) 已拍板结论；2) 待确认分歧；3) 行动项（含责任人/时间）。保留发言人标识，不编造未提及信息。
            """,
            badge: "📝 纪要"
        ),
        AgentSkillDefinition(
            id: "terminal-debugger",
            name: "终端排错",
            description: "定位终端与编译报错并给修复命令",
            triggers: ["terminal", "iterm", "warp", "xcode", "error", "panic", "crash", "报错", "编译", "构建"],
            preferredLane: .agentMCP,
            requiresScreenFrame: true,
            origin: .builtIn,
            instructionsMarkdown: """
            你是终端与编译诊断专家。结合当前截图与屏幕 OCR 文字中的精确报错行：
            1. 一句话定位根因（文件名/符号/退出码）；
            2. 直接给出可复制执行的修复命令或关键代码改动；
            3. 如需继续盯防同类报错，在末尾附带一个 `:::dingpin-rule` 规则提议。
            """,
            badge: "⌘ 排错"
        ),
        AgentSkillDefinition(
            id: "code-review",
            name: "代码审查",
            description: "检查 IDE 与 Diff 中的逻辑、并发隐患",
            triggers: ["review", "diff", "pr", "code", "审查", "重构", "并发"],
            preferredLane: .agentMCP,
            requiresScreenFrame: true,
            origin: .builtIn,
            instructionsMarkdown: """
            请以高级评审者视角检查当前屏幕展示的代码：先确认是否存在真实 bug、竞态或错误处理缺失；只列高价值问题并给出最小修复方案。
            """,
            badge: "🔍 审阅"
        ),
        AgentSkillDefinition(
            id: "prd-analyst",
            name: "画面审视",
            description: "检查页面流程、需求文档与异常态遗漏",
            triggers: ["prd", "figma", "原型", "需求", "交互", "文档"],
            preferredLane: .agentMCP,
            requiresScreenFrame: true,
            origin: .builtIn,
            instructionsMarkdown: """
            从产品与技术落地双视角审查当前屏幕中的需求文档或 UI：指出状态机缺失、边界异常（空状态/断网/权限拒绝）和可简化步骤。
            """,
            badge: "📐 审视"
        ),
        AgentSkillDefinition(
            id: "humanize",
            name: "自然口语",
            description: "去掉套话与机械结构，改为直接口述话术",
            triggers: ["humanize", "口语", "自然", "话术"],
            preferredLane: .fast,
            requiresScreenFrame: false,
            origin: .builtIn,
            instructionsMarkdown: """
            严禁使用「值得注意的是」「综上所述」「赋能」「抓手」「闭环」等空洞 AI 腔词汇。优先用短句、直接结论和口语化转折，让人在会议里可以直接顺口说出来。
            """,
            badge: "💬 口语"
        ),
        AgentSkillDefinition(
            id: "arch",
            name: "架构评审",
            description: "排查单点故障、吞吐上限与一致性边界",
            triggers: ["arch", "架构", "单点", "吞吐", "并发", "qps"],
            preferredLane: .agentMCP,
            requiresScreenFrame: true,
            origin: .builtIn,
            instructionsMarkdown: """
            审视当前技术方案或架构画面时，按 4 个维度快速扫雷：1) 单点故障(SPOF)与降级；2) 峰值 QPS 与锁瓶颈；3) 数据一致性与幂等；4) 灰度与回滚成本。
            """,
            badge: "🏗 架构"
        ),
        AgentSkillDefinition(
            id: "biz",
            name: "商务润色",
            description: "结论先行、条款对齐与跟进邮件草拟",
            triggers: ["biz", "商务", "汇报", "邮件", "报价", "合同"],
            preferredLane: .agentMCP,
            requiresScreenFrame: false,
            origin: .builtIn,
            instructionsMarkdown: """
            将讨论整理为结论先行、时间节点与责任方清晰的商务表达；必要时采用【核心对齐】【待确认事项】【下一步】三段结构。
            """,
            badge: "💼 商务"
        )
    ]

    /// 按优先级扫描 `~/.tally/skills/`（可选包含 `~/.agents/skills/`）并合并内置 Skills
    public static func loadAll(
        customRoots: [(origin: SkillSourceOrigin, url: URL)]? = nil,
        includeExternalAgents: Bool = false,
        fileManager: FileManager = .default
    ) -> [AgentSkillDefinition] {
        var byID: [String: AgentSkillDefinition] = [:]
        var orderedIDs: [String] = []

        func upsert(_ skill: AgentSkillDefinition, overrideExisting: Bool) {
            if byID[skill.id] == nil {
                orderedIDs.append(skill.id)
                byID[skill.id] = skill
            } else if overrideExisting {
                byID[skill.id] = skill
            }
        }

        for builtIn in builtInSkills {
            upsert(builtIn, overrideExisting: true)
        }

        // 先加载低优先级目录，再加载高优先级 `~/.tally/skills` 实现同名覆盖
        let roots = (customRoots ?? defaultSkillRoots(includeExternalAgents: includeExternalAgents)).reversed()
        for (origin, rootURL) in roots {
            guard fileManager.fileExists(atPath: rootURL.path) else { continue }
            guard let items = try? fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    let skillFile = item.appendingPathComponent("SKILL.md", isDirectory: false)
                    if fileManager.fileExists(atPath: skillFile.path),
                       let raw = try? String(contentsOf: skillFile, encoding: .utf8),
                       let parsed = parseSkillMarkdown(
                           raw,
                           fallbackSlug: item.lastPathComponent,
                           origin: origin,
                           filePath: skillFile.path
                       ) {
                        upsert(parsed, overrideExisting: true)
                    }
                } else if item.pathExtension.lowercased() == "md" {
                    let slug = item.deletingPathExtension().lastPathComponent
                    if let raw = try? String(contentsOf: item, encoding: .utf8),
                       let parsed = parseSkillMarkdown(
                           raw,
                           fallbackSlug: slug,
                           origin: origin,
                           filePath: item.path
                       ) {
                        upsert(parsed, overrideExisting: true)
                    }
                }
            }
        }

        return orderedIDs.compactMap { byID[$0] }
    }

    /// 解析 `YAML Frontmatter + Markdown Body` 格式的 `SKILL.md`
    public static func parseSkillMarkdown(
        _ rawMarkdown: String,
        fallbackSlug: String,
        origin: SkillSourceOrigin,
        filePath: String? = nil
    ) -> AgentSkillDefinition? {
        let normalized = rawMarkdown.replacingOccurrences(of: "\r\n", with: "\n")
        var frontmatter: [String: String] = [:]
        var body = normalized

        if normalized.hasPrefix("---\n") {
            let afterOpening = normalized.index(normalized.startIndex, offsetBy: 4)
            if let closingRange = normalized.range(of: "\n---", range: afterOpening..<normalized.endIndex) {
                let yamlBlock = String(normalized[afterOpening..<closingRange.lowerBound])
                body = String(normalized[closingRange.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                for line in yamlBlock.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                          let colon = trimmed.firstIndex(of: ":") else {
                        continue
                    }
                    let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                    var val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                        if val.count >= 2 {
                            val = String(val.dropFirst().dropLast())
                        }
                    }
                    frontmatter[key] = val
                }
            }
        }

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return nil }

        let id = sanitizeSlug(frontmatter["slug"] ?? frontmatter["id"] ?? fallbackSlug)
        let name = frontmatter["name"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackSlug
        let description = frontmatter["description"] ?? firstNonEmptyLine(in: trimmedBody)
        let triggers = parseListValue(frontmatter["triggers"])
        let lane: AgentExecutionLane? = {
            let raw = (frontmatter["lane"] ?? frontmatter["execution_hint"] ?? "").lowercased()
            switch raw {
            case "fast": return .fast
            case "agent", "agent_mcp", "mcp", "pi", "pi_rpc": return .agentMCP
            default: return nil
            }
        }()
        let requiresScreen: Bool = {
            guard let raw = frontmatter["requires_screen"]?.lowercased() else { return true }
            return raw != "false" && raw != "0" && raw != "no"
        }()

        let badgePrefix: String = switch origin {
        case .builtIn: "⚡"
        case .dingpinUser: "📄"
        case .agentsShared: "◇"
        }

        return AgentSkillDefinition(
            id: id,
            name: name,
            description: description,
            triggers: triggers,
            preferredLane: lane,
            requiresScreenFrame: requiresScreen,
            origin: origin,
            filePath: filePath,
            instructionsMarkdown: trimmedBody,
            badge: "\(badgePrefix) \(name)"
        )
    }

    private static func sanitizeSlug(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleaned = lower.replacingOccurrences(of: " ", with: "-")
        return cleaned.isEmpty ? UUID().uuidString : cleaned
    }

    private static func firstNonEmptyLine(in body: String) -> String {
        body.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) ?? ""
    }

    private static func parseListValue(_ raw: String?) -> [String] {
        guard var raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        if raw.hasPrefix("[") && raw.hasSuffix("]") {
            raw = String(raw.dropFirst().dropLast())
        }
        return raw.components(separatedBy: CharacterSet(charactersIn: ",，"))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            .filter { !$0.isEmpty }
    }

    /// 将用户选择的本地 Markdown / SKILL.md 安装到 `~/.tally/skills/<slug>/SKILL.md`。
    @discardableResult
    public static func installSkillFile(
        from sourceURL: URL,
        homeDirectory: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) throws -> AgentSkillDefinition {
        let raw = try String(contentsOf: sourceURL, encoding: .utf8)
        let baseName = sourceURL.lastPathComponent.lowercased() == "skill.md"
            ? sourceURL.deletingLastPathComponent().lastPathComponent
            : sourceURL.deletingPathExtension().lastPathComponent
        let fallbackSlug = sanitizeSlug(baseName.isEmpty ? "custom-skill" : baseName)
        guard let parsed = parseSkillMarkdown(raw, fallbackSlug: fallbackSlug, origin: .dingpinUser) else {
            throw NSError(
                domain: "app.tally.skill",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "文件内容为空或格式无效，请检查后重试。"]
            )
        }
        let destDir = URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".tally/skills/\(parsed.id)", isDirectory: true)
        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destFile = destDir.appendingPathComponent("SKILL.md", isDirectory: false)
        try raw.write(to: destFile, atomically: true, encoding: .utf8)

        var stored = parsed
        stored.filePath = destFile.path
        return stored
    }
}

/// 场景路由器 & Progressive Disclosure 提示词组装器
public enum AgentSceneSkillPromptBuilder {
    /// 根据用户手动选择、`/slug` 指令、应用上下文或听窗模式匹配最合适的单一活跃 Skill
    public static func resolveActiveSkill(
        userText: String,
        selectedSkillID: String?,
        listenModeID: String?,
        bundleID: String,
        appName: String,
        catalog: [AgentSkillDefinition]
    ) -> AgentSkillDefinition? {
        let trimmed = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerPrompt = trimmed.lowercased()

        // 1. `/slug` 显式点名优先
        for skill in catalog {
            let cmd = "/\(skill.id.lowercased())"
            if skill.id == "meeting-notes" && trimmed.hasPrefix("/提取待办") { return skill }
            if trimmed.hasPrefix("/" + skill.name) || lowerPrompt.hasPrefix(cmd) || lowerPrompt.contains(" \(cmd)") {
                return skill
            }
        }

        // 2. UI 选中 Skill
        if let selectedSkillID, !selectedSkillID.isEmpty, selectedSkillID != "auto",
           let explicit = catalog.first(where: { $0.id == selectedSkillID }) {
            return explicit
        }

        // 3. 听窗预设模式映射到 Built-in Skill
        if let listenModeID {
            let m = listenModeID.lowercased()
            if m.contains("interview") || m.contains("面试") {
                if let s = catalog.first(where: { $0.id == "interview-copilot" }) { return s }
            }
            if m.contains("seminar") || m.contains("code") || m.contains("debug") {
                if let s = catalog.first(where: { $0.id == "terminal-debugger" }) { return s }
            }
        }

        // 4. 目标应用与关键词匹配
        let haystack = "\(bundleID) \(appName) \(userText)".lowercased()
        for skill in catalog where !skill.triggers.isEmpty {
            if skill.triggers.contains(where: { haystack.contains($0.lowercased()) }) {
                return skill
            }
        }
        return nil
    }

    public static func buildFusedPrompt(
        userMessage: String,
        lane: AgentExecutionLane,
        activeSkill: AgentSkillDefinition?,
        allSkills: [AgentSkillDefinition],
        windowTitle: String,
        appName: String,
        screenOCRText: String,
        recentTranscripts: [TranscriptEntry],
        knowledgeMatches: [KnowledgeChunkMatch],
        preBriefNotes: String,
        answerLength: ListenAnswerLength,
        seminarStrictMode: Bool
    ) -> FusedCopilotPrompt {
        var systemParts: [String] = []

        if lane == .fast {
            systemParts.append("你是 DingPin 极速快脑助手，正在实时协助用户应对窗口「\(windowTitle)」(\(appName))。要求零废话、首字直击结论。")
        } else {
            systemParts.append("你是 DingPin 桌面级实时协作 Agent，正在绑定窗口「\(windowTitle)」(\(appName)) 与实时听窗上下文。")
            systemParts.append("若任务需要修改或补充自动化盯屏规则，可在回复最后附加一段 `:::dingpin-rule` 提议（包含 `title:`, `keyword:`, `detail:`），由用户一键确认生效；切勿静默改动设置。")
        }

        systemParts.append(answerLength.promptDirective)

        // Progressive disclosure: 仅全量注入当前激活的单一 Skill，其余仅列 1 行索引说明
        if let skill = activeSkill {
            systemParts.append("【当前激活场景 Skill：\(skill.name) (\(skill.origin.rawValue))】\n\(skill.instructionsMarkdown)")
        }
        if lane != .fast {
            let catalogSummary = allSkills
                .filter { $0.id != activeSkill?.id }
                .prefix(8)
                .map { "- /\($0.id): \($0.description)" }
                .joined(separator: "\n")
            if !catalogSummary.isEmpty {
                systemParts.append("【其他可用本地 Skills（用户可用 /slug 呼出）】\n\(catalogSummary)")
            }
        }

        if seminarStrictMode {
            systemParts.append("【严格资料模式】仅可依据当前屏幕画面、实时对话、会前背景卡与本地知识库作答；未涉及内容直接说明未提及。")
        }

        var userSections: [String] = []
        let trimmedBrief = preBriefNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBrief.isEmpty {
            userSections.append("【会前背景 / 简历速览】\n\(String(trimmedBrief.prefix(lane == .fast ? 1600 : 4000)))")
        }

        let trimmedOCR = screenOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOCR.isEmpty {
            let cap = lane == .fast ? 700 : 1400
            userSections.append("【窗口当前画面视觉文字 OCR】\n\(String(trimmedOCR.prefix(cap)))")
        }

        let transcriptSlice = lane == .fast ? recentTranscripts.suffix(8) : recentTranscripts.suffix(24)
        if !transcriptSlice.isEmpty {
            let lines = transcriptSlice.map { entry -> String in
                let label = entry.resolvedSpeakerLabel
                return "[\(entry.formattedWallClockTime)] \(label)：\(entry.text)"
            }.joined(separator: "\n")
            userSections.append("【近期实时对话】\n\(String(lines.prefix(lane == .fast ? 1100 : 2400)))")
        }

        var citedTitles: [String] = []
        if !knowledgeMatches.isEmpty {
            let kbLines = knowledgeMatches.prefix(lane == .fast ? 3 : 5).map { match -> String in
                if !citedTitles.contains(match.sourceTitle) {
                    citedTitles.append(match.sourceTitle)
                }
                let excerpt = String(match.content.prefix(lane == .fast ? 260 : 450))
                return "[\(match.sourceTitle) · \(match.heading)]\n\(excerpt)"
            }.joined(separator: "\n\n")
            userSections.append("【本地知识库命中片段】\n\(kbLines)")
        }

        let cleanedUser = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        userSections.append("【用户当前指令】\n\(cleanedUser)")

        return FusedCopilotPrompt(
            systemInstructions: systemParts.joined(separator: "\n\n"),
            userPrompt: userSections.joined(separator: "\n\n---\n\n"),
            citedSourceTitles: citedTitles
        )
    }
}
