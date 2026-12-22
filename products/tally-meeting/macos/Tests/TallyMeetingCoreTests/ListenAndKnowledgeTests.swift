import CoreVideo
import TallyMeetingCore
import Foundation
import Testing

@Suite("Module 4 Listen Echo Guard, Auto-Answer Gate, SQLite FTS5 & Context Fusion")
struct ListenAndKnowledgeTests {
    @Test("Previewing a long statement never consumes audio or commits during a short pause")
    func previewPreservesFullStatement() throws {
        let segmenter = AdaptiveSpeechSegmenter(silenceCommitDuration: 0.75)
        let first = [Float](repeating: 0.05, count: 4 * 16_000)
        let last = [Float](repeating: 0.08, count: 16_000)
        _ = segmenter.appendChunk(samples: first, rms: 0.05, atElapsed: 4)
        #expect(segmenter.previewIfSpeaking(after: 9, atElapsed: 4) == nil)
        let preview = try #require(segmenter.previewIfSpeaking(after: 4, atElapsed: 4.05))
        #expect(preview.samples == first)
        #expect(segmenter.previewIfSpeaking(after: 4, atElapsed: 4.5) == nil)
        #expect(segmenter.flushIfIdle(atElapsed: 4.5) == nil)
        _ = segmenter.appendChunk(samples: last, rms: 0.08, atElapsed: 5.5)
        let final = try #require(segmenter.flushAll())
        #expect(final.samples == first + last)
        #expect(segmenter.flushAll() == nil)
    }

    @Test("Local short replies survive surrounding silence without admitting clicks or duplicate speaker audio")
    func localShortReplies() {
        let silence = [Float](repeating: 0, count: 16_000)
        let reply = (0..<2_560).map { Float(0.05 * sin(Double($0) * 0.08)) }
        let padded = Array(silence.prefix(5_600)) + reply + silence
        #expect(LocalONNXModelCatalog.prepareSegmentForInference(samples: padded) != nil)
        let click = Array(reply.prefix(320))
        #expect(LocalONNXModelCatalog.prepareSegmentForInference(samples: silence + click + silence) == nil)
        let sparse = Array(repeating: click + silence, count: 7).flatMap { $0 }
        #expect(LocalONNXModelCatalog.prepareSegmentForInference(samples: sparse) == nil)
        let echo = MicEchoGuard()
        #expect(echo.shouldAcceptMicTranscript("好。", allowShortReply: true))
        #expect(!echo.shouldAcceptMicTranscript("。", allowShortReply: true))
        echo.recordWindowTranscript("好")
        #expect(!echo.shouldAcceptMicTranscript("好。", allowShortReply: true))
        #expect(!LocalONNXModelCatalog.isLikelyHallucinationOrLoop("感谢收看，本节课的作业是实现二分查找。"))
    }

    @Test("Course notes cover every section beyond the live timeline, including a long uninterrupted lecture and the last sentence")
    @MainActor
    func fullCourseSummary() async throws {
        var entries = (0..<420).map { i in
            TranscriptEntry(elapsedSeconds: Double(i), speaker: .window, text: "章节#\(i)#，本节课介绍二分查找。", isFinal: true)
        }
        entries[200].text += String(repeating: "甲", count: 2_100) + "中间重点"
        var originalParts: [String] = []
        let summary = ListenSessionSummary(modeID: "study")
        let result = try await summary.makePrompt(entries: entries, notepad: "课后练习", dictionaryTerms: ["二分查找"], characterBudget: 800) { prompt, _, _ in
            if prompt.userPrompt.contains("本场转写与速记") { originalParts.append(prompt.userPrompt) }
            let marks = ["章节#0#", "中间重点", "章节#419#", "课后练习"].filter { prompt.userPrompt.contains($0) }
            return marks.joined() + String(repeating: "要点", count: 40)
        }
        #expect(originalParts.count > 10)
        let all = originalParts.joined()
        #expect(all.filter { $0 == "甲" }.count == 2_100)
        #expect(all.components(separatedBy: "章节#").count == 421)
        #expect(result.userPrompt.contains("章节#0#"))
        #expect(result.userPrompt.contains("中间重点"))
        #expect(result.userPrompt.contains("章节#419#"))
        #expect(result.userPrompt.contains("课后练习"))
        #expect(result.systemInstructions.contains("复习提纲"))
        #expect(!result.systemInstructions.contains("责任人"))
    }

    @Test("Short meetings need one pass and a missing section must never become a complete summary")
    @MainActor
    func fullMeetingSummary() async throws {
        let summary = ListenSessionSummary(modeID: "meeting")
        let entry = TranscriptEntry(elapsedSeconds: 25, speaker: .mic, text: "下周三交付", isFinal: true, isTodo: true)
        let result = try await summary.makePrompt(entries: [entry], notepad: "", dictionaryTerms: [], characterBudget: 800) { _, _, _ in
            Issue.record("Short meeting should not require intermediate calls")
            return ""
        }
        #expect(result.userPrompt.contains("下周三交付"))
        #expect(result.userPrompt.contains("[待办]"))
        #expect(result.systemInstructions.contains("责任人"))
        do {
            _ = try await summary.makePrompt(entries: Array(repeating: entry, count: 100), notepad: "", dictionaryTerms: [], characterBudget: 800) { _, part, _ in
                part == 2 ? " " : "第一部分"
            }
            Issue.record("An empty middle section should fail the summary")
        } catch ListenSessionSummary.SummaryError.empty {}
    }

    @Test("MicEchoGuard suppresses speaker-bleed echo while allowing close-talk override")
    func micEchoGuardAcousticAndTextDeduplication() {
        let guardEngine = MicEchoGuard()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        // Window speaker is active; weak mic frame is suppressed, loud close-talk overrides
        guardEngine.recordWindowRMS(0.10, at: base)
        #expect(!guardEngine.shouldForwardMicAudioFrame(micRMS: 0.08, at: base.addingTimeInterval(0.2)))
        #expect(guardEngine.shouldForwardMicAudioFrame(micRMS: 0.25, at: base.addingTimeInterval(0.2)))

        // After acoustic lookback passes, normal mic volume flows through
        #expect(guardEngine.shouldForwardMicAudioFrame(micRMS: 0.05, at: base.addingTimeInterval(1.0)))

        // Text-side echo check drops matching window transcript & partial substrings
        guardEngine.recordWindowTranscript("请介绍一下你在高并发场景下的数据库索引优化方案", at: base)
        #expect(!guardEngine.shouldAcceptMicTranscript("请介绍一下你在高并发场景下的数据库索引优化方案", at: base.addingTimeInterval(0.5)))
        #expect(!guardEngine.shouldAcceptMicTranscript("高并发场景下的数据库索引优化方案", at: base.addingTimeInterval(1.0)))

        // Genuinely different user response is accepted
        #expect(guardEngine.shouldAcceptMicTranscript("我们通过组合索引覆盖查询把响应降到八毫秒", at: base.addingTimeInterval(1.2)))
    }

    @Test("AutoAnswerGate enforces silence tail, question/keyword match, and anti-interrupt cooldown")
    func autoAnswerGateLifecycle() {
        let gate = AutoAnswerGate()
        let t0 = Date(timeIntervalSince1970: 1_700_001_000)

        // Non-question chatter should be ignored even after silence tail
        gate.ingestWindowSpeech("好的我们继续往下看第三页", isFinal: true, at: t0)
        let dChat = gate.evaluateSilenceTail(
            at: t0.addingTimeInterval(1.2),
            silenceTailDuration: 0.9,
            cooldownSeconds: 8.0,
            autoAnswerEnabled: true,
            isStreaming: false,
            customKeywords: ["预算", "报错"]
        )
        #expect(dChat == .ignore(reason: "非问句或关键词"))

        // Question waits for 900ms tail then triggers cleanly
        let t1 = t0.addingTimeInterval(3.0)
        gate.ingestWindowSpeech("你们这个架构在多节点部署时怎么解决锁冲突的？", isFinal: true, at: t1)
        let tooEarly = gate.evaluateSilenceTail(
            at: t1.addingTimeInterval(0.4),
            silenceTailDuration: 0.9,
            cooldownSeconds: 8.0,
            autoAnswerEnabled: true,
            isStreaming: false,
            customKeywords: ["预算"]
        )
        #expect(tooEarly == .ignore(reason: "停顿时间未满"))

        let triggered = gate.evaluateSilenceTail(
            at: t1.addingTimeInterval(1.0),
            silenceTailDuration: 0.9,
            cooldownSeconds: 8.0,
            autoAnswerEnabled: true,
            isStreaming: false,
            customKeywords: ["预算"]
        )
        #expect(triggered == .trigger(reason: .silenceQuestion, promptText: "你们这个架构在多节点部署时怎么解决锁冲突的？"))

        // Custom keyword within cooldown window is suppressed by cooldown
        let t2 = t1.addingTimeInterval(2.5)
        gate.ingestWindowSpeech("顺便核对一下今年的服务器预算", isFinal: true, at: t2)
        let inCooldown = gate.evaluateSilenceTail(
            at: t2.addingTimeInterval(1.1),
            silenceTailDuration: 0.9,
            cooldownSeconds: 8.0,
            autoAnswerEnabled: true,
            isStreaming: false,
            customKeywords: ["预算"]
        )
        #expect(inCooldown == .ignore(reason: "冷却期内"))

        // After cooldown elapses, screen OCR fatal error triggers automatically once
        let t3 = t1.addingTimeInterval(10.0)
        let screenTrigger = gate.evaluateScreenOCR(
            "FATAL ERROR: PostgreSQL connection pool exhausted on port 5432",
            at: t3,
            cooldownSeconds: 8.0,
            autoAnswerEnabled: true,
            isStreaming: false
        )
        if case .trigger(let reason, _) = screenTrigger {
            #expect(reason == .screenError)
        } else {
            Issue.record("Expected .screenError trigger, got \(screenTrigger)")
        }
    }

    @Test("LocalKnowledgeFTSStore indexes Chinese & English docs and retrieves matching snippets")
    func sqliteFTSKnowledgeStore() throws {
        let store = try LocalKnowledgeFTSStore(inMemory: true)
        let doc = try store.upsertKnowledgeSource(
            id: "resume-1",
            title: "个人技术简历",
            kind: "md",
            filePath: "/tmp/resume.md",
            rawText: """
            # 核心项目经验
            主导设计高并发秒杀系统，使用 Redis 预减库存与异步 Kafka 削峰，峰值 QPS 达到 120,000。
            # 数据库调优
            排查 MySQL B+Tree 联合索引最左前缀失效问题，P99 延迟由 340ms 优化至 11ms。
            """
        )
        #expect(doc.chunkCount == 2)
        #expect(try store.listKnowledgeSources().count == 1)

        let chineseHits = try store.searchKnowledge(query: "讲一下高并发秒杀系统的架构设计", limit: 3)
        #expect(!chineseHits.isEmpty)
        #expect(chineseHits[0].sourceTitle == "个人技术简历")
        #expect(chineseHits[0].content.contains("Redis"))

        let englishHits = try store.searchKnowledge(query: "MySQL B+Tree P99", limit: 3)
        #expect(!englishHits.isEmpty)
        #expect(englishHits.contains { $0.content.contains("340ms") })

        let session = MeetingSessionRecord(
            id: "sess-1",
            windowTitle: "腾讯会议",
            appBundleId: "com.tencent.meeting",
            modeId: "interview"
        )
        try store.saveMeetingSession(session)
        try store.appendTranscriptLine(
            sessionId: "sess-1",
            entry: TranscriptEntry(elapsedSeconds: 42, speaker: .window, text: "能介绍一下秒杀系统的库存超卖防护吗？", isFinal: true)
        )
        let transcriptHits = try store.searchTranscripts(query: "超卖防护", sessionId: "sess-1")
        #expect(transcriptHits.count == 1)
        #expect(transcriptHits[0].contains("00:42"))

        try store.deleteKnowledgeSource(id: "resume-1")
        #expect(try store.listKnowledgeSources().isEmpty)
        #expect(try store.searchKnowledge(query: "Redis", limit: 3).isEmpty)
    }

    @Test("ContextFusionBuilder extracts Mermaid blocks and exports valid Obsidian Markdown")
    func contextFusionAndObsidianExport() {
        let mode = ListenModePreset.builtInPresets.first { $0.id == "coding" }!
        let transcripts = [
            TranscriptEntry(elapsedSeconds: 15, speaker: .window, text: "这里为什么报权限被拒绝错误？", isFinal: true, isTodo: true),
            TranscriptEntry(elapsedSeconds: 22, speaker: .mic, text: "我先检查一下钥匙串权限和端口监听", isFinal: true)
        ]
        let kbHits = [
            KnowledgeChunkMatch(id: 1, sourceId: "k1", sourceTitle: "运维手册", heading: "常见报错", content: "检查 /etc/hosts 与本地 TLS 证书信任状态。", score: 9.5)
        ]

        let prompt = ContextFusionBuilder.buildPrompt(
            mode: mode,
            windowTitle: "zsh — build",
            appName: "Ghostty",
            recentTranscripts: transcripts,
            screenOCRText: "fatal error: permission denied on /var/run/docker.sock",
            knowledgeMatches: kbHits,
            triggerQuestion: "帮我看下这个 Docker 报错"
        )
        #expect(prompt.citedSourceTitles == ["运维手册"])
        #expect(prompt.userPrompt.contains("docker.sock"))
        #expect(prompt.userPrompt.contains("[待办]"))
        #expect(prompt.systemInstructions.contains("mermaid"))

        let rawAI = """
        当前用户不在 `docker` 权限组中。

        ```mermaid
        flowchart LR
            A[CLI 请求] --> B[docker.sock 权限拒绝]
        ```

        建议执行 `sudo dseditgroup`。
        """
        let extracted = ContextFusionBuilder.extractMermaidBlock(from: rawAI)
        #expect(extracted.mermaidCode == "flowchart LR\n    A[CLI 请求] --> B[docker.sock 权限拒绝]")
        #expect(!extracted.cleanMarkdown.contains("```mermaid"))
        #expect(extracted.cleanMarkdown.contains("sudo dseditgroup"))

        let session = MeetingSessionRecord(
            id: "s-export",
            startedAt: Date(timeIntervalSince1970: 1_700_002_000),
            windowTitle: "Ghostty / Docker 排错",
            appBundleId: "com.mitchellh.ghostty",
            modeId: "coding"
        )
        let card = CopilotAnswerCard(
            triggerReason: .manualAction,
            questionSummary: "为什么权限被拒绝",
            markdownAnswer: extracted.cleanMarkdown,
            mermaidBlock: extracted.mermaidCode,
            citedSources: ["运维手册"],
            providerLabel: "本地 Ollama 服务",
            isStreaming: false
        )
        let md = ObsidianNoteExporter.renderMarkdown(
            session: session,
            modeName: mode.name,
            transcripts: transcripts,
            answers: [card],
            summaryMarkdown: "确认系 docker.sock 权限问题。"
        )
        #expect(md.hasPrefix("---\ntitle: \"Ghostty / Docker 排错\""))
        #expect(md.contains("- [ ] [00:15] 这里为什么报权限被拒绝错误？"))
        #expect(md.contains("```mermaid"))
        #expect(ObsidianNoteExporter.suggestedFilename(for: session).hasSuffix(".md"))
    }

    @Test("MermaidDiagramParser parses flowchart chains, sequence diagrams, and rejects plain text")
    func mermaidOfflineParser() {
        let flowSrc = """
        %% 注释应跳过
        flowchart LR
            A[网关入口] -->|JWT 校验通过| B{核心路由} -. 异常超时 .-> C((飞书推送))
        """
        let flow = MermaidDiagramParser.parse(flowSrc)
        #expect(flow != nil)
        #expect(flow?.kind == .flowchartLeftRight)
        #expect(flow?.nodes.count == 3)
        #expect(flow?.nodes[0].shape == .rectangle)
        #expect(flow?.nodes[1].shape == .diamond)
        #expect(flow?.nodes[2].shape == .circle)
        #expect(flow?.edges.count == 2)
        #expect(flow?.edges[0].label == "JWT 校验通过")
        #expect(flow?.edges[0].isDashed == false)
        #expect(flow?.edges[1].label == "异常超时")
        #expect(flow?.edges[1].isDashed == true)

        let seqSrc = """
        sequenceDiagram
            participant U as 用户
            participant CLI as 只读深脑
            U->>CLI: 排查权限错误
            CLI-->>U: 返回 QuickActController.swift:82
        """
        let seq = MermaidDiagramParser.parse(seqSrc)
        #expect(seq?.kind == .sequenceDiagram)
        #expect(seq?.nodes.map(\.label) == ["用户", "只读深脑"])
        #expect(seq?.edges.count == 2)
        #expect(seq?.edges[1].isDashed == true)

        #expect(MermaidDiagramParser.parse("这不是流程图只是一段普通文字") == nil)
    }

    @Test("History pages keep tied sessions, simultaneous speakers and late search hits after reopening")
    func historyPages() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.db")
        do {
            let store = try LocalKnowledgeFTSStore(databaseURL: db)
            let start = Date()
            for i in 0...30 {
                try store.saveMeetingSession(MeetingSessionRecord(id: String(i), startedAt: start, windowTitle: "例会", appBundleId: "app", modeId: "meeting"))
            }
            for i in 0...250 {
                try store.appendTranscriptLine(sessionId: "0", entry: TranscriptEntry(elapsedSeconds: Double(min(i, 249)),
                    speaker: i == 250 ? .mic : .window, text: i >= 249 ? "网关延迟" : "发言 \(i)", isFinal: true))
            }
        }
        let store = try LocalKnowledgeFTSStore(databaseURL: db)
        let first = try store.listMeetingSessions()
        #expect(first.count == 30)
        #expect(try store.listMeetingSessions(after: first.last).map(\.id) == ["0"])
        let hits = try store.searchAcrossPastMeetings(query: "网关延迟")
        #expect(hits.count == 2)
        #expect(try hits.map { try store.transcriptOffset(for: $0) }.sorted() == [249, 250])
        let hit = try #require(hits.first)
        #expect(try store.listMeetingSessions(id: hit.sessionId).first?.id == "0")
        let tail = try store.fetchTranscriptLines(sessionId: hit.sessionId, offset: 250)
        #expect(tail.count == 1 && tail.first?.speaker == .mic)
        try store.deleteMeetingSession(id: hit.sessionId)
        #expect(try store.searchAcrossPastMeetings(query: "网关延迟").isEmpty)
        #expect(throws: LocalKnowledgeStoreError.self) { try store.transcriptOffset(for: hit) }
    }

    @Test("LocalKnowledgeFTSStore supports cross-meeting RAG search, listing, and deletion")
    func crossMeetingHistorySearch() throws {
        let store = try LocalKnowledgeFTSStore(inMemory: true)
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newDate = Date(timeIntervalSince1970: 1_700_010_000)

        try store.saveMeetingSession(MeetingSessionRecord(
            id: "sess-old",
            startedAt: oldDate,
            endedAt: oldDate.addingTimeInterval(600),
            windowTitle: "周三架构评审会",
            appBundleId: "com.tencent.meeting",
            modeId: "meeting",
            notepadText: "记录老王关注点"
        ))
        try store.appendTranscriptLine(
            sessionId: "sess-old",
            entry: TranscriptEntry(elapsedSeconds: 125, speaker: .window, text: "老王要求网关 P99 延迟必须压到二十毫秒以内", isFinal: true)
        )

        try store.saveMeetingSession(MeetingSessionRecord(
            id: "sess-new",
            startedAt: newDate,
            windowTitle: "今日跟进会",
            appBundleId: "us.zoom.xos",
            modeId: "meeting"
        ))

        let listed = try store.listMeetingSessions(limit: 10)
        #expect(listed.map(\.id) == ["sess-new", "sess-old"])
        #expect(listed[1].notepadText == "记录老王关注点")

        let hits = try store.searchAcrossPastMeetings(query: "网关延迟", excludingSessionId: "sess-new", limit: 5)
        #expect(hits.count == 1)
        #expect(hits[0].windowTitle == "周三架构评审会")
        #expect(hits[0].content.contains("二十毫秒"))

        try store.deleteMeetingSession(id: "sess-old")
        #expect(try store.listMeetingSessions(limit: 10).map(\.id) == ["sess-new"])
        #expect(try store.searchAcrossPastMeetings(query: "网关延迟").isEmpty)
    }

    @Test("ContextFusionBuilder & ListenSettingsConfig handle M4.5 grounding, 8k cap & legacy decode")
    func contextFusionM45AndConfigDecode() throws {
        let mode = ListenModePreset.builtInPresets[0]
        let oversizedBrief = String(repeating: "背景", count: 5000) // 10,000 chars
        let pastHit = PastMeetingHit(
            id: "h1",
            sessionId: "s0",
            windowTitle: "需求对齐会",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            speaker: "window",
            elapsedSeconds: 75,
            content: "客户确认五月上线"
        )

        let fused = ContextFusionBuilder.buildPrompt(
            mode: mode,
            windowTitle: "腾讯会议",
            appName: "TencentMeeting",
            recentTranscripts: [],
            screenOCRText: "",
            knowledgeMatches: [],
            triggerQuestion: "客户说什么时候上线？",
            answerLength: .concise,
            seminarStrictMode: true,
            preBriefNotes: oversizedBrief,
            userNotepad: "重点核对五一假期排期",
            customDictionaryTerms: ["DingPin", "SCStream"],
            pastMeetingHits: [pastHit],
            forceMermaidDiagram: true
        )
        #expect(fused.systemInstructions.contains("极简 3 点"))
        #expect(fused.systemInstructions.contains("严格资料模式已开启"))
        #expect(fused.systemInstructions.contains("flowchart TD"))
        #expect(fused.userPrompt.contains("【会前背景卡】"))
        #expect(fused.userPrompt.contains("DingPin、SCStream"))
        #expect(fused.userPrompt.contains("客户确认五月上线"))
        #expect(fused.userPrompt.contains("重点核对五一假期排期"))

        // 验证旧版 JSON 解码向后兼容默认值
        let legacyJSON = #"{"defaultModeId":"coding","silenceTailMs":1000}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ListenSettingsConfig.self, from: legacyJSON)
        #expect(decoded.defaultModeId == "coding")
        #expect(decoded.answerLength == .concise)
        #expect(decoded.seminarStrictMode == false)
        #expect(decoded.crossMeetingMemoryEnabled == true)
        #expect(decoded.deepBrainCLICommand == "claude")

        // 验证 Obsidian 导出包含我的随手速记
        let md = ObsidianNoteExporter.renderMarkdown(
            session: MeetingSessionRecord(windowTitle: "评审", appBundleId: "com.test", modeId: "meeting"),
            modeName: "会议纪要",
            transcripts: [],
            answers: [],
            summaryMarkdown: "",
            notepadText: "记住先压测再上线"
        )
        #expect(md.contains("## 我的随手速记"))
        #expect(md.contains("记住先压测再上线"))
    }

    @Test("UtteranceCommitTracker commits on 1.4s pause, splits long monologues, and merges live partials")
    func utteranceCommitTrackerAndContextMerge() {
        let tracker = UtteranceCommitTracker()
        let t0 = Date(timeIntervalSince1970: 1_700_010_000)

        // Short partial does not commit prematurely
        let early = tracker.ingestPartial(speaker: .window, text: "请问你们网关现在", elapsedSeconds: 3.0, at: t0)
        #expect(early == nil)
        #expect(tracker.currentPartial(for: .window)?.text == "请问你们网关现在")

        // After 1.4s pause without speech change, auto-commits into history!
        let timedOut = tracker.flushTimedOutPartials(at: t0.addingTimeInterval(1.5), silenceCommitSeconds: 1.4)
        #expect(timedOut.count == 1)
        #expect(timedOut[0].speaker == .window)
        #expect(timedOut[0].entry.text == "请问你们网关现在")
        #expect(tracker.currentPartial(for: .window) == nil)

        // Subsequent callback containing previously committed prefix strips duplicate prefix cleanly!
        let continued = tracker.ingestPartial(
            speaker: .window,
            text: "请问你们网关现在支持限流吗？",
            elapsedSeconds: 5.0,
            at: t0.addingTimeInterval(2.0)
        )
        #expect(continued == nil)
        #expect(tracker.currentPartial(for: .window)?.text == "支持限流吗？")

        // Long monologue >= 180 chars with terminal punctuation auto-splits cleanly
        let longSpeech = "这是一个非常完整的长句测试，用来验证当某位发言人在一分钟内持续输出大量技术细节而完全没有一点四秒静音间隔时，系统依然能够在句末标点处精准切段并写入历史会话存储当中而绝对不丢失任何关键信息，同时结合同人气泡原地合并机制避免在实时语音流上出现每隔几秒就裂开一条短气泡导致阅读体验高度碎片化和上下文割裂的工程问题，从而保证实时会议转写和历史全文检索始终准确连贯可靠。"
        #expect(longSpeech.count >= 180)
        let longSplit = tracker.ingestPartial(speaker: .mic, text: longSpeech, elapsedSeconds: 8.0, at: t0.addingTimeInterval(3.0))
        #expect(longSplit != nil)
        #expect(longSplit?.speaker == .mic)

        // Merged context includes both finalized entries AND live uncommitted partial in chronological order
        let liveWin = tracker.currentPartial(for: .window)
        let merged = UtteranceCommitTracker.mergedTranscriptsForContext(
            committed: [timedOut[0].entry, longSplit!],
            activeWindowPartial: liveWin,
            activeMicPartial: nil
        )
        #expect(merged.count == 3)
        #expect(merged.map(\.speaker) == [.window, .window, .mic])
    }

    @Test("PCM16WAVEncoder writes valid RIFF/WAVE header, and Store fetches chronological transcript lines")
    func wavEncoderAndSessionTranscriptFetch() throws {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.2, -1.2]
        let wav = PCM16WAVEncoder.encodeMono16BitWAV(samples: samples, sampleRate: 16_000)
        #expect(wav.count == 44 + samples.count * 2)
        #expect(String(data: wav.subdata(in: 0..<4), encoding: .ascii) == "RIFF")
        #expect(String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE")

        let store = try LocalKnowledgeFTSStore(inMemory: true)
        try store.saveMeetingSession(MeetingSessionRecord(
            id: "sess-history",
            windowTitle: "技术对齐会",
            appBundleId: "com.test.meet",
            modeId: "meeting"
        ))
        try store.appendTranscriptLine(sessionId: "sess-history", entry: TranscriptEntry(elapsedSeconds: 20, speaker: .mic, text: "我们下周上线", isFinal: true))
        try store.appendTranscriptLine(sessionId: "sess-history", entry: TranscriptEntry(elapsedSeconds: 5, speaker: .window, text: "下周可以发版吗", isFinal: true))

        let lines = try store.fetchTranscriptLines(sessionId: "sess-history", limit: 50)
        #expect(lines.count == 2)
        #expect(lines[0].speaker == .window)
        #expect(lines[0].text == "下周可以发版吗")
        #expect(lines[1].speaker == .mic)

        let badge = ContextFusionBuilder.summarizeContextBadges(transcriptCount: 4, hasScreenOCR: true, kbCount: 2, pastCount: 0, hasBrief: true)
        #expect(badge == "已融合 4 条对话 · 当前画面 · 2 份资料 · 背景卡")
        #expect(TranscriptSpeaker.window.displayBadge == "对方")
        #expect(TranscriptSpeaker.mic.displayBadge == "我")

        let legacyCfg = try JSONDecoder().decode(ListenSettingsConfig.self, from: #"{}"#.data(using: .utf8)!)
        #expect(legacyCfg.sttEngine == .appleNative)
        #expect(legacyCfg.sttModel == "whisper-1")
    }

    @Test("ActiveSpeakerNameParser extracts explicit banners, rejects UI chrome, and locates bright green speaker border ROI")
    func activeSpeakerParserAndBorderROI() throws {
        #expect(ActiveSpeakerNameParser.extractExplicitSpeakingName(from: "正在讲话：张三 (主持人)") == "张三")
        #expect(ActiveSpeakerNameParser.extractExplicitSpeakingName(from: "Speaking: Alice Chen") == "Alice Chen")
        #expect(ActiveSpeakerNameParser.extractExplicitSpeakingName(from: "正在讲话：共享屏幕") == nil)
        #expect(ActiveSpeakerNameParser.sanitizeCandidateName("12:30") == nil)

        // 构造一张 640x360 BGRA 测试帧，在左半部分绘制亮绿色高亮参会人框（x: 40..<300, y: 40..<240）
        let width = 640
        let height = 360
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        let pb = try #require(pixelBuffer)

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(pb)).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)

        // 清零为黑底
        for y in 0..<height {
            let row = base + y * bytesPerRow
            memset(row, 0, width * 4)
        }

        // 画 6px 亮绿色矩形框（Zoom/Tencent 发言人边框风格）
        func paintGreen(x: Int, y: Int) {
            let off = y * bytesPerRow + x * 4
            base[off] = 20      // B
            base[off + 1] = 230 // G
            base[off + 2] = 20  // R
            base[off + 3] = 255 // A
        }
        for x in 40..<300 {
            for t in 0..<6 {
                paintGreen(x: x, y: 40 + t)
                paintGreen(x: x, y: 234 + t)
            }
        }
        for y in 40..<240 {
            for t in 0..<6 {
                paintGreen(x: 40 + t, y: y)
                paintGreen(x: 294 + t, y: y)
            }
        }

        let roi = ActiveSpeakerNameParser.detectActiveSpeakerBorderNameROI(from: pb)
        #expect(roi != nil)
        if let roi {
            #expect(roi.minX >= 0.05 && roi.minX <= 0.12)
            #expect(roi.minY >= 0.30 && roi.minY <= 0.42)
            #expect(roi.width > 0.15 && roi.height > 0.03)
        }
    }

    @Test("RemoteSpeakerTracker clusters distinct vocal profiles into 对方 A/B, binds visual names, and respects manual rename")
    func remoteSpeakerAcousticClusteringAndRename() {
        let tracker = RemoteSpeakerTracker()

        func makeHarmonicWave(baseHz: Float, harmonics: [Float], count: Int = 36_000) -> [Float] {
            (0..<count).map { i in
                let t = Float(i) / 16_000.0
                var val: Float = 0
                for (idx, h) in harmonics.enumerated() {
                    val += h * sin(2.0 * .pi * baseHz * Float(idx + 1) * t)
                }
                return val * 0.18
            }
        }

        // 说话人 1：低频 ~125Hz 稳重男声
        let waveA = makeHarmonicWave(baseHz: 125, harmonics: [1.0, 0.7, 0.4, 0.1])
        tracker.ingestWindowAudioSamples(waveA, rms: 0.12)
        let spkA1 = tracker.resolveCurrentSpeaker(visualNameHint: nil)
        #expect(spkA1.clusterID == "spk-1")
        #expect(spkA1.displayName == "对方 A")

        // 说话人 2：高频 ~310Hz 且带强高频泛音
        let waveB = makeHarmonicWave(baseHz: 310, harmonics: [0.6, 0.8, 1.0, 0.9, 0.7, 0.5])
        tracker.ingestWindowAudioSamples(waveB, rms: 0.12)
        let spkB1 = tracker.resolveCurrentSpeaker(visualNameHint: "张三")
        #expect(spkB1.clusterID != spkA1.clusterID)
        #expect(spkB1.displayName == "张三")
        #expect(spkB1.colorIndex != spkA1.colorIndex)

        // 手动改名为「王总」后，后续哪怕画面再出现旧名字「张三」也必须优先保留「王总」
        tracker.renameCluster(clusterID: spkB1.clusterID, to: "王总")
        tracker.ingestWindowAudioSamples(waveB, rms: 0.12)
        let spkB2 = tracker.resolveCurrentSpeaker(visualNameHint: "张三")
        #expect(spkB2.clusterID == spkB1.clusterID)
        #expect(spkB2.displayName == "王总")
    }

    @Test("LocalKnowledgeFTSStore & Exporters preserve speaker labels and support batch speaker rename")
    func storeSpeakerPersistenceAndBatchRename() throws {
        let store = try LocalKnowledgeFTSStore(inMemory: true)
        try store.saveMeetingSession(MeetingSessionRecord(
            id: "sess-spk",
            windowTitle: "产品周会",
            appBundleId: "com.tencent.meeting",
            modeId: "meeting"
        ))

        let entryA = TranscriptEntry(
            elapsedSeconds: 10,
            speaker: .window,
            text: "网关超时时间先设三秒",
            isFinal: true,
            speakerClusterID: "spk-1",
            speakerName: "对方 A"
        )
        let entryB = TranscriptEntry(
            elapsedSeconds: 20,
            speaker: .window,
            text: "审批流需要在周五前上线",
            isFinal: true,
            speakerClusterID: "spk-2",
            speakerName: "对方 B"
        )
        let entryMic = TranscriptEntry(
            elapsedSeconds: 30,
            speaker: .mic,
            text: "收到，我来跟进压测",
            isFinal: true
        )
        try store.appendTranscriptLine(sessionId: "sess-spk", entry: entryA)
        try store.appendTranscriptLine(sessionId: "sess-spk", entry: entryB)
        try store.appendTranscriptLine(sessionId: "sess-spk", entry: entryMic)

        // 批量把 spk-1 改名为「王总」
        try store.updateSpeakerNameInSession(sessionId: "sess-spk", clusterID: "spk-1", newName: "王总")

        let fetched = try store.fetchTranscriptLines(sessionId: "sess-spk", limit: 20)
        #expect(fetched.count == 3)
        #expect(fetched[0].resolvedSpeakerLabel == "王总")
        #expect(fetched[0].speakerClusterID == "spk-1")
        #expect(fetched[1].resolvedSpeakerLabel == "对方 B")
        #expect(fetched[2].resolvedSpeakerLabel == "我")

        let searchHits = try store.searchAcrossPastMeetings(query: "网关超时", excludingSessionId: nil, limit: 5)
        #expect(searchHits.count == 1)
        #expect(searchHits[0].speaker == "王总")

        let mode = ListenModePreset.builtInPresets[0]
        let prompt = ContextFusionBuilder.buildPrompt(
            mode: mode,
            windowTitle: "产品周会",
            appName: "TencentMeeting",
            recentTranscripts: fetched,
            screenOCRText: "",
            knowledgeMatches: [],
            triggerQuestion: "王总刚才说了什么？"
        )
        #expect(prompt.userPrompt.contains("[00:10][王总] 网关超时时间先设三秒"))
        #expect(prompt.userPrompt.contains("[00:20][对方 B] 审批流需要在周五前上线"))

        let md = ObsidianNoteExporter.renderMarkdown(
            session: MeetingSessionRecord(id: "sess-spk", windowTitle: "产品周会", appBundleId: "com.tencent.meeting", modeId: "meeting"),
            modeName: mode.name,
            transcripts: fetched,
            answers: [],
            summaryMarkdown: ""
        )
        #expect(md.contains("**[00:10] 王总**：网关超时时间先设三秒"))
        #expect(md.contains("**[00:20] 对方 B**：审批流需要在周五前上线"))
    }

    @Test("LocalONNXModelCatalog handles presets, mirrors, locale quality hints, file discovery, WebSocket framing & tag cleanup")
    func localONNXCatalogProtocolAndDiscovery() throws {
        // 1. Catalog presets, runtime URLs & mirror prefixing
        #expect(LocalONNXModelCatalog.presets.count == 8)
        let sensePreset = LocalONNXModelCatalog.preset(id: "sensevoice-small-int8")
        #expect(sensePreset.isRecommended)
        #expect(sensePreset.downloadURLString.contains("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2"))
        #expect(!LocalONNXModelCatalog.preset(id: "sensevoice-small-fp32").preferInt8)
        #expect(LocalONNXModelCatalog.preset(id: "qwen3-asr-0.6b-int8").architecture == .qwen3ASR)
        #expect(LocalONNXModelCatalog.speakerEmbeddingPreset.fileName.hasSuffix(".onnx"))
        #expect(LocalONNXModelCatalog.recommendedThreads(for: sensePreset, processorCount: 10, onBattery: true) == 2)
        #expect(LocalONNXModelCatalog.recommendedThreads(for: sensePreset, processorCount: 10, onBattery: false) == 4)
        #expect(LocalONNXModelCatalog.isValidBZip2Header(Data([0x42, 0x5A, 0x68, 0x39])))
        #expect(!LocalONNXModelCatalog.isValidBZip2Header(Data([0x3C, 0x68, 0x74, 0x6D, 0x6C, 0x3E])))
        #expect(LocalONNXModelCatalog.isLikelyHTMLPayload(Data([0x3C, 0x68, 0x74, 0x6D, 0x6C, 0x3E])))
        #expect(!LocalONNXModelCatalog.isLikelyHTMLPayload(Data([0x08, 0x07, 0x12, 0x04])))
        #expect(LocalONNXModelCatalog.runtimeArchiveURL(isARM64: true).contains("osx-arm64"))
        #expect(LocalONNXModelCatalog.runtimeArchiveURL(isARM64: false).contains("osx-x64"))

        #expect(LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: "auto") == nil)
        #expect(LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: " ") == nil)
        #expect(LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: "zh-CN") == "zh")
        #expect(LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: "en-US") == "en")

        let rawURL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/test.tar.bz2"
        #expect(LocalONNXModelCatalog.applyMirror(to: rawURL, mirrorPrefix: "")?.absoluteString == rawURL)
        #expect(LocalONNXModelCatalog.applyMirror(to: rawURL, mirrorPrefix: "https://ghfast.top")?.absoluteString == "https://ghfast.top/" + rawURL)
        #expect(LocalONNXModelCatalog.applyMirror(to: rawURL, mirrorPrefix: "https://ghfast.top/")?.absoluteString == "https://ghfast.top/" + rawURL)

        // 2. Locale-aware quality assessment (Orca 表格语种判定)
        let senseZH = LocalONNXModelCatalog.preset(id: "sensevoice-small-int8").qualityAssessment(forLocale: "zh-CN")
        #expect(senseZH.label == "极佳")
        #expect(senseZH.isSupported)
        #expect(senseZH.isRecommendedForLocale)

        let parakeetV2ZH = LocalONNXModelCatalog.preset(id: "parakeet-tdt-v2-int8").qualityAssessment(forLocale: "zh-CN")
        #expect(parakeetV2ZH.label == "不支持你的语言")
        #expect(!parakeetV2ZH.isSupported)
        #expect(!parakeetV2ZH.isRecommendedForLocale)

        let parakeetV2EN = LocalONNXModelCatalog.preset(id: "parakeet-tdt-v2-int8").qualityAssessment(forLocale: "en-US")
        #expect(parakeetV2EN.label == "极佳")
        #expect(parakeetV2EN.isSupported)
        #expect(parakeetV2EN.isRecommendedForLocale)

        let senseAuto = LocalONNXModelCatalog.preset(id: "sensevoice-small-int8").qualityAssessment(forLocale: "auto")
        #expect(senseAuto.isSupported)
        #expect(senseAuto.isRecommendedForLocale)
        let whisperAuto = LocalONNXModelCatalog.preset(id: "whisper-turbo-onnx").qualityAssessment(forLocale: "auto")
        #expect(whisperAuto.isSupported)
        let parakeetAuto = LocalONNXModelCatalog.preset(id: "parakeet-tdt-v2-int8").qualityAssessment(forLocale: "auto")
        #expect(!parakeetAuto.isSupported)
        #expect(parakeetAuto.label == "不支持中英双语")

        // 3. File discovery across all 4 architectures (nested dirs + .int8.onnx preference + *tokens*.txt)
        let rootTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("dingpin-onnx-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootTemp) }

        func norm(_ p: String?) -> String? {
            p?.replacingOccurrences(of: "/private/var/", with: "/var/")
        }

        func touch(_ relPath: String) throws -> String {
            let url = rootTemp.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("stub".utf8).write(to: url)
            return norm(url.path)!
        }

        // SenseVoice nested
        let svTokens = try touch("sv/sherpa-onnx-sense-voice/tokens.txt")
        _ = try touch("sv/sherpa-onnx-sense-voice/model.onnx")
        let svInt8 = try touch("sv/sherpa-onnx-sense-voice/model.int8.onnx")
        let svDiscovered = LocalONNXModelCatalog.discoverModelFiles(
            in: rootTemp.appendingPathComponent("sv"),
            architecture: .senseVoice
        )
        #expect(norm(svDiscovered?.tokensPath) == svTokens)
        #expect(norm(svDiscovered?.singleModelPath) == svInt8)
        let svArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "sensevoice-small-int8"),
            files: svDiscovered!,
            port: 16006,
            localeIdentifier: "zh-CN",
            numThreads: 4
        )
        #expect(svArgs.map { norm($0) ?? $0 }.contains("--sense-voice-model=\(svInt8)"))
        #expect(svArgs.contains("--sense-voice-use-itn=true"))
        #expect(svArgs.contains("--sense-voice-language=zh"))

        let svAutoArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "sensevoice-small-int8"),
            files: svDiscovered!,
            port: 16006,
            localeIdentifier: "auto"
        )
        #expect(svAutoArgs.contains("--sense-voice-language=auto"))

        let svENArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "sensevoice-small-int8"),
            files: svDiscovered!,
            port: 16006,
            localeIdentifier: "en-US"
        )
        #expect(svENArgs.contains("--sense-voice-language=en"))

        // Paraformer nested
        let pfTokens = try touch("pf/sherpa-onnx-paraformer-zh/tokens.txt")
        let pfModel = try touch("pf/sherpa-onnx-paraformer-zh/model.int8.onnx")
        let pfDiscovered = LocalONNXModelCatalog.discoverModelFiles(
            in: rootTemp.appendingPathComponent("pf"),
            architecture: .paraformer
        )
        #expect(norm(pfDiscovered?.tokensPath) == pfTokens)
        #expect(norm(pfDiscovered?.singleModelPath) == pfModel)
        #expect(LocalONNXModelCatalog.inferPreset(forExtractedDirectory: rootTemp.appendingPathComponent("pf"))?.id == "paraformer-zh-int8")
        let pfArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "paraformer-zh-int8"),
            files: pfDiscovered!,
            port: 16007,
            localeIdentifier: "zh-CN"
        )
        #expect(pfArgs.map { norm($0) ?? $0 }.contains("--paraformer=\(pfModel)"))

        // Parakeet NeMo Transducer nested
        let pkTokens = try touch("pk/parakeet-tdt-0.6b-v3/tokens.txt")
        let pkEnc = try touch("pk/parakeet-tdt-0.6b-v3/encoder.int8.onnx")
        let pkDec = try touch("pk/parakeet-tdt-0.6b-v3/decoder.int8.onnx")
        let pkJoin = try touch("pk/parakeet-tdt-0.6b-v3/joiner.int8.onnx")
        let pkDiscovered = LocalONNXModelCatalog.discoverModelFiles(
            in: rootTemp.appendingPathComponent("pk"),
            architecture: .nemoTransducer
        )
        #expect(norm(pkDiscovered?.tokensPath) == pkTokens)
        #expect(norm(pkDiscovered?.encoderPath) == pkEnc)
        #expect(norm(pkDiscovered?.decoderPath) == pkDec)
        #expect(norm(pkDiscovered?.joinerPath) == pkJoin)
        let pkArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "parakeet-tdt-v3-int8"),
            files: pkDiscovered!,
            port: 16008,
            localeIdentifier: "en-US"
        )
        #expect(pkArgs.contains("--model-type=nemo_transducer"))
        #expect(pkArgs.map { norm($0) ?? $0 }.contains("--joiner=\(pkJoin)"))

        // Whisper nested (*tokens*.txt)
        let whTokens = try touch("wh/sherpa-onnx-whisper-turbo/turbo-tokens.txt")
        let whEnc = try touch("wh/sherpa-onnx-whisper-turbo/turbo-encoder.int8.onnx")
        let whDec = try touch("wh/sherpa-onnx-whisper-turbo/turbo-decoder.int8.onnx")
        let whDiscovered = LocalONNXModelCatalog.discoverModelFiles(
            in: rootTemp.appendingPathComponent("wh"),
            architecture: .whisper
        )
        #expect(norm(whDiscovered?.tokensPath) == whTokens)
        #expect(norm(whDiscovered?.encoderPath) == whEnc)
        #expect(norm(whDiscovered?.decoderPath) == whDec)
        let whArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "whisper-turbo-onnx"),
            files: whDiscovered!,
            port: 16009,
            localeIdentifier: "zh-CN"
        )
        #expect(whArgs.map { norm($0) ?? $0 }.contains("--whisper-encoder=\(whEnc)"))
        #expect(whArgs.map { norm($0) ?? $0 }.contains("--whisper-decoder=\(whDec)"))
        #expect(whArgs.contains("--whisper-language=zh"))

        let whAutoArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "whisper-turbo-onnx"),
            files: whDiscovered!,
            port: 16009,
            localeIdentifier: "auto"
        )
        #expect(!whAutoArgs.contains(where: { $0.hasPrefix("--whisper-language=") }))

        let whENArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "whisper-turbo-onnx"),
            files: whDiscovered!,
            port: 16009,
            localeIdentifier: "en-US"
        )
        #expect(whENArgs.contains("--whisper-language=en"))

        // Legacy Yue SenseVoice directory detection
        _ = try touch("legacy_dir/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09/tokens.txt")
        #expect(LocalONNXModelCatalog.isLegacyYueSenseVoiceDirectory(rootTemp.appendingPathComponent("legacy_dir")))
        let readmeLegacy = try touch("legacy_readme/sub/README.md")
        try "converted from https://huggingface.co/ASLP-lab/WSYue-ASR/tree/main/sensevoice_small_yue".write(toFile: readmeLegacy, atomically: true, encoding: .utf8)
        #expect(LocalONNXModelCatalog.isLegacyYueSenseVoiceDirectory(rootTemp.appendingPathComponent("legacy_readme")))
        _ = try touch("clean_2024/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17/tokens.txt")
        #expect(!LocalONNXModelCatalog.isLegacyYueSenseVoiceDirectory(rootTemp.appendingPathComponent("clean_2024")))

        // 4. WebSocket binary header & IEEE-754 Float32 payload encoding
        let samples: [Float] = [0.0, 0.5, -1.0]
        let payload = LocalONNXModelCatalog.encodeWebSocketPayload(sampleRate: 16_000, samples: samples)
        #expect(payload.count == 8 + 12)
        let bytes = [UInt8](payload)
        let sr = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
        let len = UInt32(bytes[4]) | (UInt32(bytes[5]) << 8) | (UInt32(bytes[6]) << 16) | (UInt32(bytes[7]) << 24)
        #expect(sr == 16_000)
        #expect(len == 12)
        // Check third Float32 sample (-1.0 -> 0xBF800000 little-endian: 00 00 80 BF)
        let bits2 = UInt32(bytes[16]) | (UInt32(bytes[17]) << 8) | (UInt32(bytes[18]) << 16) | (UInt32(bytes[19]) << 24)
        #expect(Float(bitPattern: bits2) == -1.0)

        // 5. Server JSON response & SenseVoice tag stripping + plain text fallback
        let jsonResp = #"{"text":"<|zh|><|NEUTRAL|><|Speech|><|withitn|>你好，Redis 延迟降到 5ms"}"#
        #expect(LocalONNXModelCatalog.parseServerResponseText(jsonResp) == "你好，Redis 延迟降到 5ms")
        #expect(LocalONNXModelCatalog.parseServerResponseText("  <|en|>Hello  world  ") == "Hello world")

        // 6. Legacy ListenSettingsConfig defaults
        let legacyCfg = try JSONDecoder().decode(ListenSettingsConfig.self, from: #"{}"#.data(using: .utf8)!)
        #expect(legacyCfg.localONNXModelId == "sensevoice-small-int8")
        #expect(legacyCfg.localONNXDownloadMirror == "")
        #expect(legacyCfg.ambientNoAudioMode == false)
        #expect(legacyCfg.fallbackProviderEnabled == true)
        #expect(legacyCfg.skipSensitiveWindowsInVision == true)
        #expect(legacyCfg.skills.count == LocalSkillItem.builtIns.count)
    }

    @Test("v0.2 AIProviderPreset catalog, LocalSkillItem parser, Skills/RepetitionGuard prompt fusion & SensitivePrivacyGuard")
    func v2SkillsPresetsAndPrivacyGuard() throws {
        // 1. AI provider catalog presets
        #expect(AIProviderPreset.catalog.count >= 7)
        #expect(AIProviderPreset.catalog.contains(where: { $0.id == "deepseek" && $0.baseURL.contains("deepseek.com") }))
        #expect(AIProviderPreset.catalog.contains(where: { $0.id == "gemini" && $0.baseURL.contains("generativelanguage") }))

        // 2. LocalSkillItem Markdown & YAML frontmatter parser
        let sampleSkillMD = """
        ---
        name: "Code Security Audit"
        description: "Check SQL injection and auth bypass first"
        ---
        # Ignored heading
        Always verify parameter binding and permission checks.
        """
        let parsed = LocalSkillItem.parseSkillMarkdown(sampleSkillMD, filename: "sec.md")
        #expect(parsed.name == "Code Security Audit")
        #expect(parsed.slug == "code-security-audit")
        #expect(parsed.summary == "Check SQL injection and auth bypass first")
        #expect(parsed.instructionsMarkdown.contains("Always verify parameter binding"))

        // 3. ContextFusionBuilder engages enabled skills + slash-triggered skill + repetition guard + mermaid toggle
        let prompt = ContextFusionBuilder.buildPrompt(
            mode: ListenModePreset.builtInPresets[0],
            windowTitle: "Weekly Architecture Sync",
            appName: "Zoom",
            recentTranscripts: [
                TranscriptEntry(elapsedSeconds: 15, speaker: .window, text: "我们怎么保证分布式锁高可用？", isFinal: true)
            ],
            screenOCRText: "",
            knowledgeMatches: [],
            triggerQuestion: "/arch 请分析这个锁设计",
            activeSkills: LocalSkillItem.builtIns + [parsed],
            previousAnswerOpening: "建议使用 Redis Redlock 方案",
            renderMermaidDiagrams: false
        )
        #expect(prompt.systemInstructions.contains("/humanize"))
        #expect(prompt.systemInstructions.contains("/arch"))
        #expect(!prompt.systemInstructions.contains("/biz"))
        #expect(prompt.systemInstructions.contains("防重复约束"))
        #expect(prompt.systemInstructions.contains("建议使用 Redis Redlock 方案"))
        #expect(prompt.systemInstructions.contains("不要输出 ```mermaid 代码块"))

        // 4. SensitivePrivacyGuard blocks banking / password / sign-in windows and allows normal IDE/docs
        #expect(SensitivePrivacyGuard.isSensitiveWindow(bundleID: "com.1password.1password", appName: "1Password", windowTitle: "Vault"))
        #expect(SensitivePrivacyGuard.isSensitiveWindow(bundleID: "com.apple.Safari", appName: "Safari", windowTitle: "中国招商银行个人网银登录"))
        #expect(SensitivePrivacyGuard.isSensitiveWindow(bundleID: "com.google.Chrome", appName: "Chrome", windowTitle: "Sign in to GitHub"))
        #expect(!SensitivePrivacyGuard.isSensitiveWindow(bundleID: "com.microsoft.VSCode", appName: "VS Code", windowTitle: "CaptureEngine.swift — DingPin"))
    }

    @Test("AdaptiveSpeechSegmenter handles valley soft-cut, 350ms overlap dedup, same-speaker merge, and AutoAnswer defaults")
    func adaptiveSpeechSegmenterSameSpeakerMergeAndDefaults() throws {
        let seg = AdaptiveSpeechSegmenter(
            sampleRate: 16_000,
            silenceCommitDuration: 0.95,
            softMaxDuration: 5.0,
            hardMaxDuration: 8.0,
            shortPauseDuration: 0.22,
            minSegmentDuration: 0.40,
            preRollDuration: 0.35,
            overlapDuration: 0.35
        )
        let loudChunk = [Float](repeating: 0.08, count: 1600)
        let quietChunk = [Float](repeating: 0.001, count: 1600)

        var emittedCount = 0
        var elapsed = 0.0
        for step in 0..<56 {
            let chunk = (48...51).contains(step) ? quietChunk : loudChunk
            if let out = seg.appendChunk(samples: chunk, rms: (48...51).contains(step) ? 0.001 : 0.08, atElapsed: elapsed) {
                emittedCount += 1
                #expect(out.samples.count >= 16_000 * 2)
            }
            elapsed += 0.1
        }
        #expect(emittedCount >= 1)

        let merged = AdaptiveSpeechSegmenter.mergeTranscriptOverlap(
            previous: "今天我们会用到三个文件，先收回来",
            incoming: "先收回来，接下来再看配置文档。"
        )
        #expect(merged.appendedSuffix == "接下来再看配置文档。")
        #expect(merged.combined == "今天我们会用到三个文件，先收回来接下来再看配置文档。")

        let prompt = AdaptiveSpeechSegmenter.buildContextualPrompt(dictionaryHint: "DingPin", previousTail: "刚才提到EDURA docker", maxTailChars: 30)
        #expect(prompt.contains("DingPin"))
        #expect(prompt.contains("EDURA docker"))

        // Same speaker continuous bubble merge vs intervening AI card split
        let t0 = Date(timeIntervalSince1970: 1_700_100_000)
        let e1 = TranscriptEntry(timestamp: t0, elapsedSeconds: 10, speaker: .window, text: "第一段话", isFinal: true, speakerClusterID: "spk-a")
        let e2 = TranscriptEntry(timestamp: t0.addingTimeInterval(11), elapsedSeconds: 21, speaker: .window, text: "第二段话", isFinal: true, speakerClusterID: "spk-a")
        let e3Other = TranscriptEntry(timestamp: t0.addingTimeInterval(12), elapsedSeconds: 22, speaker: .window, text: "换人说话", isFinal: true, speakerClusterID: "spk-b")

        let mergedBubble = AdaptiveSpeechSegmenter.mergedConsecutiveBubbleText(
            last: e1,
            lastUpdatedAt: t0,
            incoming: e2,
            now: t0.addingTimeInterval(11),
            latestCardCreatedAt: nil
        )
        #expect(mergedBubble == "第一段话第二段话")

        #expect(AdaptiveSpeechSegmenter.mergedConsecutiveBubbleText(
            last: e1,
            lastUpdatedAt: t0,
            incoming: e3Other,
            now: t0.addingTimeInterval(12),
            latestCardCreatedAt: nil
        ) == nil)

        #expect(AdaptiveSpeechSegmenter.mergedConsecutiveBubbleText(
            last: e1,
            lastUpdatedAt: t0,
            incoming: e2,
            now: t0.addingTimeInterval(12),
            latestCardCreatedAt: t0.addingTimeInterval(5)
        ) == nil)

        // SQLite FTS updateTranscriptLineText updates row cleanly without duplication
        let store = try LocalKnowledgeFTSStore(inMemory: true)
        try store.saveMeetingSession(MeetingSessionRecord(id: "s-merge", windowTitle: "Chrome", appBundleId: "com.google.Chrome", modeId: "study"))
        var storedEntry = TranscriptEntry(timestamp: t0, elapsedSeconds: 5, speaker: .window, text: "先讲原理", isFinal: true, speakerClusterID: "spk-a")
        try store.appendTranscriptLine(sessionId: "s-merge", entry: storedEntry)
        storedEntry.text = "先讲原理然后再做微调"
        try store.updateTranscriptLineText(sessionId: "s-merge", entry: storedEntry)
        let fetched = try store.fetchTranscriptLines(sessionId: "s-merge", limit: 10)
        #expect(fetched.count == 1)
        #expect(fetched[0].text == "先讲原理然后再做微调")

        // New defaults: auto-answer disabled, 2500ms tail, 15s cooldown, tightened cues
        let cfg = ListenSettingsConfig()
        #expect(cfg.autoAnswerEnabled == false)
        #expect(cfg.silenceTailMs == 2500)
        #expect(cfg.autoAnswerCooldownSeconds == 15.0)
        #expect(!AutoAnswerGate.looksLikeQuestionOrRequest("好呢我们看看下一个配置"))
        #expect(!AutoAnswerGate.looksLikeQuestionOrRequest("这个可以放在这里"))
        #expect(AutoAnswerGate.looksLikeQuestionOrRequest("这个地方呢？"))
    }

    @Test("Qwen3-ASR discovery, SenseVoice fp32 preference, segment normalization, hallucination filter & neural diarizer")
    func qwen3SenseVoiceFP32NormalizationAndNeuralDiarizer() throws {
        let rootTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("dingpin-onnx-v2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootTemp) }

        func norm(_ p: String?) -> String? {
            p?.replacingOccurrences(of: "/private/var/", with: "/var/")
        }

        func touch(_ relPath: String) throws -> String {
            let url = rootTemp.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("stub".utf8).write(to: url)
            return norm(url.path)!
        }

        // 1. SenseVoice fp32 prefers model.onnx over model.int8.onnx when preferInt8 == false
        _ = try touch("svfp/tokens.txt")
        let svFP = try touch("svfp/model.onnx")
        _ = try touch("svfp/model.int8.onnx")
        let svFPDiscovered = LocalONNXModelCatalog.discoverModelFiles(
            in: rootTemp.appendingPathComponent("svfp"),
            architecture: .senseVoice,
            preferInt8: false
        )
        #expect(norm(svFPDiscovered?.singleModelPath) == svFP)
        let svDir = rootTemp.appendingPathComponent("svfp")
        #expect(LocalONNXModelCatalog.inferPreset(forExtractedDirectory: svDir)?.id == "sensevoice-small-fp32")
        try FileManager.default.removeItem(at: svDir.appendingPathComponent("model.onnx"))
        #expect(LocalONNXModelCatalog.discoverModelFiles(in: svDir, architecture: .senseVoice, preferInt8: false) == nil)
        #expect(LocalONNXModelCatalog.inferPreset(forExtractedDirectory: svDir)?.id == "sensevoice-small-int8")

        // 2. Qwen3-ASR discovery & CLI arguments (no --tokens=)
        let qConv = try touch("qw/sherpa-onnx-qwen3-asr-0.6B-int8/conv_frontend.onnx")
        let qEnc = try touch("qw/sherpa-onnx-qwen3-asr-0.6B-int8/encoder.int8.onnx")
        let qDec = try touch("qw/sherpa-onnx-qwen3-asr-0.6B-int8/decoder.int8.onnx")
        _ = try touch("qw/sherpa-onnx-qwen3-asr-0.6B-int8/tokenizer/vocab.json")
        _ = try touch("qw/sherpa-onnx-qwen3-asr-0.6B-int8/tokenizer/merges.txt")
        _ = try touch("qw/elsewhere/tokenizer_config.json")
        #expect(LocalONNXModelCatalog.discoverModelFiles(in: rootTemp.appendingPathComponent("qw"), architecture: .qwen3ASR) == nil)
        _ = try touch("qw/sherpa-onnx-qwen3-asr-0.6B-int8/tokenizer/tokenizer_config.json")
        let qDiscovered = LocalONNXModelCatalog.discoverModelFiles(
            in: rootTemp.appendingPathComponent("qw"),
            architecture: .qwen3ASR
        )
        #expect(qDiscovered != nil)
        #expect(norm(qDiscovered?.convFrontendPath) == qConv)
        #expect(norm(qDiscovered?.encoderPath) == qEnc)
        #expect(norm(qDiscovered?.decoderPath) == qDec)
        #expect(qDiscovered?.tokenizerDirectoryPath?.hasSuffix("/tokenizer") == true)
        #expect(LocalONNXModelCatalog.inferPreset(forExtractedDirectory: rootTemp.appendingPathComponent("qw"))?.id == "qwen3-asr-0.6b-int8")

        let qArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "qwen3-asr-0.6b-int8"),
            files: qDiscovered!,
            port: 16010,
            localeIdentifier: "zh-CN",
            numThreads: 4,
            dictionaryTerms: [" 坤元，API", "api", "<|audio_pad|>", "二分查找\n智凭中枢", String(repeating: "长词", count: 20)]
        )
        #expect(qArgs.contains("--qwen3-asr-hotwords=坤元,API,二分查找,智凭中枢"))
        let svArgs = LocalONNXModelCatalog.buildServerArguments(
            preset: LocalONNXModelCatalog.preset(id: "sensevoice-small-fp32"), files: svFPDiscovered!,
            port: 16010, localeIdentifier: "zh-CN", dictionaryTerms: ["坤元"]
        )
        #expect(!svArgs.contains(where: { $0.contains("hotwords") }))
        #expect(!qArgs.contains(where: { $0.hasPrefix("--tokens=") }))
        #expect(qArgs.map { norm($0) ?? $0 }.contains("--qwen3-asr-conv-frontend=\(qConv)"))
        #expect(qArgs.map { norm($0) ?? $0 }.contains("--qwen3-asr-encoder=\(qEnc)"))
        #expect(qArgs.map { norm($0) ?? $0 }.contains("--qwen3-asr-decoder=\(qDec)"))
        #expect(qArgs.contains(where: { $0.hasPrefix("--qwen3-asr-tokenizer=") }))

        // 3. Segment normalization rejects near-silence and gently normalizes valid speech
        let silentNoise = [Float](repeating: 0.001, count: 16_000)
        #expect(LocalONNXModelCatalog.prepareSegmentForInference(samples: silentNoise) == nil)

        let softSpeech: [Float] = (0..<16_000).map { i in
            0.03 * sin(2.0 * .pi * 220.0 * Float(i) / 16_000.0)
        }
        let prepared = LocalONNXModelCatalog.prepareSegmentForInference(
            samples: softSpeech,
            sampleRate: 16_000,
            appendTrailingSilence: true
        )
        #expect(prepared != nil)
        #expect(prepared?.count == 16_000 + 1_920)
        if let prepared {
            let maxVal = prepared.map { abs($0) }.max() ?? 0
            #expect(maxVal > 0.05 && maxVal <= 1.0)
        }

        // 4. Hallucination & loop filter
        #expect(LocalONNXModelCatalog.isLikelyHallucinationOrLoop("谢谢观看"))
        #expect(LocalONNXModelCatalog.isLikelyHallucinationOrLoop("Subtitles by Amara.org"))
        #expect(LocalONNXModelCatalog.isLikelyHallucinationOrLoop("是的，是的，是的，是的"))
        #expect(!LocalONNXModelCatalog.isLikelyHallucinationOrLoop("我们下周二把网关灰度切到 20%"))

        // 5. RemoteSpeakerTracker with CAM++-sized embeddings
        let tracker = RemoteSpeakerTracker(customEmbeddingExtractor: { samples, _ in
            guard !samples.isEmpty else { return nil }
            var vec = [Float](repeating: 0, count: 192)
            let isFirst = samples[0] >= 0
            vec[isFirst ? 0 : 1] = 1.0
            return vec
        })
        let spk1Wave = [Float](repeating: 0.05, count: 16_000)
        tracker.ingestWindowAudioSamples(spk1Wave, rms: 0.05)
        let r1 = tracker.resolveCurrentSpeaker(visualNameHint: nil)
        #expect(r1.clusterID == "spk-1")

        let spk2Wave = [Float](repeating: -0.05, count: 36_000)
        tracker.ingestWindowAudioSamples(spk2Wave, rms: 0.05)
        let r2 = tracker.resolveCurrentSpeaker(visualNameHint: nil)
        #expect(r2.clusterID == "spk-2")
    }

    @Test("CAM++ keeps speaker labels through short audio, transient extraction failure and recovery")
    func neuralSpeakerIdentityAcrossShortAudio() {
        let tracker = RemoteSpeakerTracker(customEmbeddingExtractor: { samples, _ in
            guard samples.count >= 8000, samples.last != 0 else { return nil }
            var vector = [Float](repeating: 0, count: 192)
            vector[samples.last! > 0 ? 0 : 1] = 1
            return vector
        })
        let short = (0..<4000).map { 0.05 * sin(Float($0) * 0.1) }
        tracker.ingestWindowAudioSamples(short, rms: 0.035)
        let first = tracker.resolveCurrentSpeaker(visualNameHint: "张三")
        tracker.renameCluster(clusterID: first.clusterID, to: "张老师")
        tracker.ingestWindowAudioSamples([Float](repeating: 0.04, count: 8000), rms: 0.04)
        #expect(tracker.resolveCurrentSpeaker(visualNameHint: nil).displayName == "张老师")
        tracker.ingestWindowAudioSamples(short + [0], rms: 0.035)
        #expect(tracker.resolveCurrentSpeaker(visualNameHint: nil).clusterID == first.clusterID)
        tracker.ingestWindowAudioSamples([Float](repeating: -0.04, count: 8000), rms: 0.04)
        #expect(tracker.resolveCurrentSpeaker(visualNameHint: nil).clusterID != first.clusterID)
        tracker.ingestWindowAudioSamples([Float](repeating: 0.04, count: 8000), rms: 0.04)
        #expect(tracker.resolveCurrentSpeaker(visualNameHint: nil).displayName == "张老师")
    }

    @Test("Loud samples stay monotonic and speech after repetitions is preserved")
    func speechPeakAndTranscriptPreservation() {
        let levels: [Float] = [-2, -1, -0.921, -0.92, 0, 0.92, 0.921, 1, 2]
        let output = levels.map(LocalONNXModelCatalog.softLimit)
        #expect(output == output.sorted())
        #expect(output.allSatisfy { abs($0) <= 1 })
        #expect(!LocalONNXModelCatalog.isLikelyHallucinationOrLoop("对，对，对，对，明天八点开会。"))
        #expect(!LocalONNXModelCatalog.isLikelyHallucinationOrLoop("片尾把谢谢观看换成联系方式。"))
    }

    @Test("Resolves summary and live_qa mode aliases cleanly for Tally Meeting")
    func listenModeAliases() {
        let cfg = ListenSettingsConfig()
        #expect(cfg.resolvedMode(id: "summary").id == "meeting")
        #expect(cfg.resolvedMode(id: "summary").name == "会议总结")
        #expect(cfg.resolvedMode(id: "live_qa").id == "interview")
        #expect(cfg.resolvedMode(id: "live_qa").name == "实时解答")
    }
}
