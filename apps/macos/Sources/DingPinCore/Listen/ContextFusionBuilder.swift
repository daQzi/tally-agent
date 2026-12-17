import Foundation

/// 三源融合上下文提示词拼装器 + Mermaid 提取 + Obsidian Markdown 导出器
public enum ContextFusionBuilder {
    public static func buildPrompt(
        mode: ListenModePreset,
        windowTitle: String,
        appName: String,
        recentTranscripts: [TranscriptEntry],
        screenOCRText: String,
        knowledgeMatches: [KnowledgeChunkMatch],
        triggerQuestion: String,
        answerLength: ListenAnswerLength = .standard,
        seminarStrictMode: Bool = false,
        preBriefNotes: String = "",
        userNotepad: String = "",
        customDictionaryTerms: [String] = [],
        pastMeetingHits: [PastMeetingHit] = [],
        forceMermaidDiagram: Bool = false,
        transcriptCharBudget: Int = 1800,
        ocrCharBudget: Int = 900,
        knowledgeCharBudget: Int = 1200,
        activeSkills: [LocalSkillItem] = [],
        previousAnswerOpening: String? = nil,
        autoDetectMeetingType: Bool = true,
        includeSpeakerLabelsInNotes: Bool = true,
        renderMermaidDiagrams: Bool = true
    ) -> FusedCopilotPrompt {
        var systemParts = [
            "你正在作为 Tally 实时听窗 AI 副驾协助用户处理窗口「\(windowTitle)」(\(appName))。",
            "工作模式：【\(mode.name)】",
            mode.systemPrompt,
            answerLength.promptDirective,
            "核心要求：必须紧密结合下方【近期实时对话】（严格区分『对方』说的内容与『我』说的内容）和【窗口画面当前视觉文字】进行针对性推理与回答，绝不能无视正在发生的对话而泛泛而谈。"
        ]

        if autoDetectMeetingType {
            systemParts.append("【自动场景感知】请根据对话语义自动判断当前属于技术面试、架构评审、日常周会还是商务谈判，并采用最贴合该场景的专业口吻与决策维度。")
        }

        if includeSpeakerLabelsInNotes {
            systemParts.append("若提炼纪要、决策或待办，请尽量保留发言者标签（如对方/我/说话人姓名）与责任归属。")
        }

        if let prevOpening = previousAnswerOpening?.trimmingCharacters(in: .whitespacesAndNewlines), !prevOpening.isEmpty {
            let cappedPrev = String(prevOpening.prefix(48)).replacingOccurrences(of: "\n", with: " ")
            systemParts.append("【防重复约束】上一次回答已以「\(cappedPrev)...」开头，本次切勿复读相同结论或开场白，请直接推进新信息。")
        }

        let trimmedTrigger = triggerQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let slashMatchedSlugs: Set<String> = {
            var set: Set<String> = []
            for skill in activeSkills where !skill.slug.isEmpty {
                let token = "/\(skill.slug.lowercased())"
                if trimmedTrigger.lowercased().hasPrefix(token) || trimmedTrigger.lowercased().contains(" \(token)") {
                    set.insert(skill.id)
                }
            }
            return set
        }()

        let engagedSkills = activeSkills.filter { $0.isEnabled || slashMatchedSlugs.contains($0.id) }
        if !engagedSkills.isEmpty {
            let skillText = engagedSkills.map { skill in
                "- [/\(skill.slug)] \(skill.name)：\(skill.instructionsMarkdown)"
            }.joined(separator: "\n")
            systemParts.append("【已激活本地 Skills】\n\(skillText)")
        }

        if seminarStrictMode {
            systemParts.append("【严格资料模式已开启】你必须严格依据用户提供的会前背景卡、本地知识库命中段落、当前窗口画面与实时对话作答。任何证据不足或资料未覆盖的结论，必须明确说明“当前绑定资料未提及”，严禁臆测或编造数据，并在关键陈述后标注 [来源标题]。")
        } else {
            systemParts.append("输出纪律：1) 优先直接给可用结论与话术/命令；2) 若使用了本地资料请标注 [资料名]；3) 未知信息切勿编造；4) 全程使用简洁自然的简体中文。")
        }

        if forceMermaidDiagram {
            systemParts.append("请务必输出一段标准的 ```mermaid ... ``` 代码块（仅限 flowchart TD / flowchart LR 或 sequenceDiagram），节点标签简短清晰，配合简要文字说明。")
        } else if renderMermaidDiagrams && mode.preferMermaid {
            systemParts.append("当梳理流程、架构或因果关系更有帮助时，可附带最多一段标准 ```mermaid ... ``` 代码块（flowchart 或 sequenceDiagram）。")
        } else if !renderMermaidDiagrams {
            systemParts.append("请仅使用纯文字和要点作答，不要输出 ```mermaid 代码块。")
        }

        var sections: [String] = []

        // 0. 会前背景卡 & 专有名词词典
        let trimmedPreBrief = preBriefNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPreBrief.isEmpty {
            sections.append("【会前背景卡】\n\(String(trimmedPreBrief.prefix(8000)))")
        }

        let cleanTerms = customDictionaryTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanTerms.isEmpty {
            sections.append("【专有名词词典（注意拼写与术语对齐）】\n\(cleanTerms.prefix(50).joined(separator: "、"))")
        }

        // 1. 屏幕当前画面文字
        let cleanOCR = screenOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanOCR.isEmpty {
            let trimmedOCR = String(cleanOCR.prefix(ocrCharBudget))
            sections.append("【窗口画面当前视觉文字】\n\(trimmedOCR)")
        }

        // 2. 本地知识库命中片段
        if !knowledgeMatches.isEmpty {
            var remaining = knowledgeCharBudget
            var kbLines: [String] = []
            for match in knowledgeMatches where remaining > 80 {
                let snippet = String(match.content.prefix(min(360, remaining)))
                let line = "- [\(match.sourceTitle) / \(match.heading)] \(snippet)"
                kbLines.append(line)
                remaining -= line.count
            }
            if !kbLines.isEmpty {
                sections.append("【本地知识库检索命中】\n" + kbLines.joined(separator: "\n"))
            }
        }

        // 3. 跨历史会议记忆命中
        if !pastMeetingHits.isEmpty {
            let df = DateFormatter()
            df.dateFormat = "MM-dd HH:mm"
            let pastLines = pastMeetingHits.prefix(4).map { hit -> String in
                let mins = Int(hit.elapsedSeconds) / 60
                let secs = Int(hit.elapsedSeconds) % 60
                return "- [历史会议《\(hit.windowTitle)》 \(df.string(from: hit.startedAt)) \(hit.speaker) \(String(format: "%02d:%02d", mins, secs))] \(hit.content)"
            }
            sections.append("【跨历史会议记忆命中】\n" + pastLines.joined(separator: "\n"))
        }

        // 4. 我的本场随手速记
        let trimmedNotepad = userNotepad.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotepad.isEmpty {
            sections.append("【我的本场随手速记】\n\(String(trimmedNotepad.prefix(1200)))")
        }

        // 5. 近期实时对话切片（逆序裁剪保留最新对话）
        let finalized = recentTranscripts.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !finalized.isEmpty {
            var remaining = transcriptCharBudget
            var selected: [String] = []
            for item in finalized.reversed() {
                let tag = item.resolvedSpeakerLabel
                let todoMark = item.isTodo ? " [待办]" : ""
                let line = "[\(item.formattedElapsedTime)][\(tag)\(todoMark)] \(item.text)"
                if line.count > remaining && !selected.isEmpty { break }
                selected.append(line)
                remaining -= line.count
                if remaining <= 0 { break }
            }
            sections.append("【近期实时对话】\n" + selected.reversed().joined(separator: "\n"))
        }

        sections.append("【当前需要你立刻回应的问题或指令】\n\(triggerQuestion)")

        let cited = Array(NSOrderedSet(array: knowledgeMatches.map(\.sourceTitle)).compactMap { $0 as? String })
        return FusedCopilotPrompt(
            systemInstructions: systemParts.joined(separator: "\n"),
            userPrompt: sections.joined(separator: "\n\n"),
            citedSourceTitles: cited
        )
    }

    /// 摘要展示给用户的本次真实融合上下文标签（透明验证 AI 确实“听见并看见”）
    public static func summarizeContextBadges(
        transcriptCount: Int,
        hasScreenOCR: Bool,
        kbCount: Int,
        pastCount: Int,
        hasBrief: Bool
    ) -> String {
        var parts: [String] = []
        if transcriptCount > 0 {
            parts.append("\(transcriptCount) 条对话")
        }
        if hasScreenOCR {
            parts.append("当前画面")
        }
        if kbCount > 0 {
            parts.append("\(kbCount) 份资料")
        }
        if pastCount > 0 {
            parts.append("\(pastCount) 条往期记忆")
        }
        if hasBrief {
            parts.append("背景卡")
        }
        if parts.isEmpty {
            return "直接推理（暂无语音或画面输入）"
        }
        return "已融合 " + parts.joined(separator: " · ")
    }

    /// 从 AI Markdown 输出中分离出第一段 Mermaid 代码块，便于渲染或一键复制
    public static func extractMermaidBlock(from markdown: String) -> (cleanMarkdown: String, mermaidCode: String?) {
        let pattern = #"```mermaid\s*\n([\s\S]*?)```"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return (markdown, nil)
        }
        let ns = markdown as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: markdown, options: [], range: range),
              match.numberOfRanges >= 2 else {
            return (markdown, nil)
        }
        let code = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = regex.stringByReplacingMatches(in: markdown, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stripped, code.isEmpty ? nil : code)
    }
}

/// Obsidian 兼容 Markdown 笔记导出器（YAML Frontmatter + 结构化复盘 + 完整时间戳转写）
public enum ObsidianNoteExporter {
    public static func renderMarkdown(
        session: MeetingSessionRecord,
        modeName: String,
        transcripts: [TranscriptEntry],
        answers: [CopilotAnswerCard],
        summaryMarkdown: String,
        notepadText: String = ""
    ) -> String {
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        let safeTitle = session.windowTitle.replacingOccurrences(of: "\"", with: "'")
        let todos = transcripts.filter(\.isTodo)

        var lines: [String] = [
            "---",
            "title: \"\(safeTitle)\"",
            "date: \(isoFormatter.string(from: session.startedAt))",
            "source_app: \"\(session.appBundleId)\"",
            "listen_mode: \"\(modeName)\"",
            "tags:",
            "  - dingpin",
            "  - listen-notes",
            "---",
            "",
            "# 听窗速记：\(session.windowTitle)",
            ""
        ]

        let effectiveNotepad = notepadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? session.notepadText.trimmingCharacters(in: .whitespacesAndNewlines)
            : notepadText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !effectiveNotepad.isEmpty {
            lines.append("## 我的随手速记")
            lines.append("")
            lines.append(effectiveNotepad)
            lines.append("")
        }

        let trimmedSummary = summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty {
            lines.append("## AI 结构化复盘")
            lines.append("")
            lines.append(trimmedSummary)
            lines.append("")
        }

        if !todos.isEmpty {
            lines.append("## 标记待办")
            lines.append("")
            for item in todos {
                lines.append("- [ ] [\(item.formattedElapsedTime)] \(item.text)")
            }
            lines.append("")
        }

        if !answers.isEmpty {
            lines.append("## 副驾关键回答记录")
            lines.append("")
            for card in answers {
                lines.append("### \(card.triggerReason.displayName)：\(card.questionSummary)")
                lines.append("")
                if !card.citedSources.isEmpty {
                    lines.append("> 引用资料：\(card.citedSources.joined(separator: "、"))")
                    lines.append("")
                }
                lines.append(card.markdownAnswer)
                if let mermaid = card.mermaidBlock, !mermaid.isEmpty {
                    lines.append("")
                    lines.append("```mermaid")
                    lines.append(mermaid)
                    lines.append("```")
                }
                lines.append("")
            }
        }

        lines.append("## 完整时间戳转写")
        lines.append("")
        if transcripts.isEmpty {
            lines.append("_本次未记录有效语音转写。_")
        } else {
            for item in transcripts {
                let todoTag = item.isTodo ? " `#待办`" : ""
                lines.append("- **[\(item.formattedElapsedTime)] \(item.resolvedSpeakerLabel)**：\(item.text)\(todoTag)")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func suggestedFilename(for session: MeetingSessionRecord) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HHmmss"
        let stamp = df.string(from: session.startedAt)
        let invalid = CharacterSet(charactersIn: "/\\:?*|\"<>")
        let cleanTitle = session.windowTitle
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePart = cleanTitle.isEmpty ? "Tally听窗笔记" : String(cleanTitle.prefix(40))
        return "\(stamp) \(titlePart).md"
    }
}
