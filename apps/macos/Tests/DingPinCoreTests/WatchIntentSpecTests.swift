import DingPinCore
import Foundation
import Testing

@Suite("Intent-Driven Watch Engine & Responsiveness")
struct WatchIntentSpecTests {
    @Test("WatchIntentSpec extracts keywords and classifies semantic intents vs preset filters")
    func compilesNaturalLanguageIntents() {
        let rich = WatchIntentSpec.compile(
            focus: "看到「张三」回复或者提到延期就叫我",
            templateID: "messages",
            templatePurpose: "有新的 @我、提及或待我处理的消息时提醒我。"
        )
        #expect(rich.wantsSemanticAI == true)
        #expect(rich.alertOnInitialState == true)
        #expect(rich.visualChangeTriggersAI == true)
        #expect(rich.extractedKeywords.contains("张三"))
        #expect(rich.extractedKeywords.contains("延期"))

        let mention = WatchIntentSpec.compile(focus: "有人 @小陈 时通知我", templateID: "messages")
        #expect(mention.wantsSemanticAI == true)
        #expect(mention.extractedKeywords.contains("小陈"))

        let deltaOnly = WatchIntentSpec.compile(focus: "接下来出现「部署完成」再提醒我", templateID: "build")
        #expect(deltaOnly.wantsSemanticAI == true)
        #expect(deltaOnly.extractedKeywords.contains("部署完成"))

        let preset = WatchIntentSpec.compile(focus: "只在失败时提醒", templateID: "coding")
        #expect(preset.wantsSemanticAI == false)
        #expect(preset.alertOnInitialState == true)

        let keywordCmd = WatchIntentSpec.compile(focus: "关键词：Error", templateID: "region")
        #expect(keywordCmd.wantsSemanticAI == false)
    }

    @Test("BotAIDecision parses structured JSON, confidence thresholds, and SILENT variants safely")
    func parsesStructuredAndSilentResponses() {
        let json = """
        ```json
        {
          "shouldAlert": true,
          "confidence": 0.91,
          "category": "confirmation",
          "headline": "Codex 正在等待授权执行命令",
          "evidence": "Allow once? [y/n]",
          "reason": "满足需要确认时提醒的条件"
        }
        ```
        """
        let parsed = BotAIDecision.parse(json)
        #expect(parsed?.shouldAlert == true)
        #expect(parsed?.displayMessage == "Codex 正在等待授权执行命令 · Allow once? [y/n]")

        let lowConfidence = BotAIDecision.parse(#"{"shouldAlert":true,"confidence":0.3,"headline":"不确定"}"#)
        #expect(lowConfidence?.shouldAlert == false)

        for silentVariant in ["SILENT", "SILENT.", "`SILENT`", "SILENT (无变化)", "无需提醒"] {
            let decision = BotAIDecision.parse(silentVariant)
            #expect(decision?.shouldAlert == false, "Expected \(silentVariant) to remain silent")
        }

        let plainAlert = BotAIDecision.parse("构建失败，Tests failed (2 errors)")
        #expect(plainAlert?.shouldAlert == true)
    }

    @Test("BotObservationContext prioritizes diff and bottom lines in long logs")
    func preservesBottomLinesAndDiffs() {
        let oldLines = (1...120).map { "log line \($0): compiling module_\($0).swift ok" }.joined(separator: "\n")
        let newLines = oldLines + "\n[Codex] Waiting for confirmation: Allow once? [y/n]"
        #expect(newLines.count > 4000)

        let payload = BotObservationContext.build(
            previousText: oldLines,
            currentText: newLines,
            recentDeltas: ["earlier warning: retry 1"]
        )
        #expect(payload.contains("[刚刚变化]"))
        #expect(payload.contains("earlier warning: retry 1"))
        #expect(payload.contains("Allow once? [y/n]"))
        #expect(payload.contains("[窗口底部最新内容]"))

        let tailed = BotObservationContext.tailWindowText(newLines, maxLength: 1000)
        #expect(tailed.count <= 1000)
        #expect(tailed.contains("Allow once? [y/n]"))
    }

    @Test("BrowserTitleMatcher ignores unread badges while catching distinct page changes")
    func normalizesBrowserTitleBadges() {
        #expect(BrowserTitleMatcher.matches(expected: "收件箱 - 邮箱", live: "(1) 收件箱 - 邮箱"))
        #expect(BrowserTitleMatcher.matches(expected: "(2) Slack | general", live: "[99+] Slack | general"))
        #expect(BrowserTitleMatcher.matches(expected: "飞书文档", live: "• 飞书文档"))
        #expect(BrowserTitleMatcher.matches(expected: "工单系统", live: "【3】 工单系统"))
        #expect(!BrowserTitleMatcher.matches(expected: "收件箱 - 邮箱", live: "系统设置 - 邮箱"))
    }

    @Test("BotSignals matches prefixed status lines, multi-number thresholds, and intent keywords")
    func signalsStatusPrefixesThresholdsAndIntentKeywords() throws {
        let coding = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "coding" }))
        var codingSignals = BotSignals()
        _ = codingSignals.check(profile: coding, rows: [], text: "")
        let hits = codingSignals.check(
            profile: coding,
            rows: [],
            text: "没有执行失败\n[Codex] Approval required\n14:22:10 Status: Build failed\n3 tests failed"
        )
        #expect(hits == ["14:22:10 Status: Build failed", "3 tests failed", "[Codex] Approval required"])

        var metric = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "metric" }))
        metric.threshold = "5"
        metric.keyword = "错误率"
        var metricSignals = BotSignals()
        #expect(metricSignals.check(profile: metric, rows: [], text: "19:19 错误率 2.0% / 100%").isEmpty)
        #expect(metricSignals.check(profile: metric, rows: [], text: "19:20 错误率 5.1% / 100%") == ["指标越界 · 5.1"])
        #expect(metricSignals.check(profile: metric, rows: [], text: "19:21 错误率 3.2% / 100%") == ["指标恢复 · 3.2"])

        let region = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "region" }))
        var intentSignals = BotSignals()
        #expect(intentSignals.check(profile: region, rows: [], text: "正常日志", intentKeywords: ["部署完成"]).isEmpty)
        #expect(intentSignals.check(profile: region, rows: [], text: "服务已部署完成，请验证", intentKeywords: ["部署完成"]) == ["服务已部署完成，请验证"])
    }

    @Test("Localized block Max-MAD detects small single-line screen changes")
    func localizedBlockMADDetectsSmallChanges() {
        let gridSize = 64
        let prev = Array(repeating: UInt8(30), count: gridSize * gridSize)
        var curr = prev
        // Modify only one 8x8 block (1/64 of total screen = 1.56% area)
        for y in 48..<56 {
            for x in 8..<16 {
                curr[y * gridSize + x] = 220
            }
        }
        let globalMAD = FramePixelMetrics.computeMAD(previous: prev, current: curr)
        let blockMAD = FramePixelMetrics.computeMaxBlockMAD(previous: prev, current: curr)
        #expect(globalMAD < 0.015)
        #expect(blockMAD > 0.70)
    }

    @Test("Non-audio screen bots filter sensitive lines without going blind on soft keywords")
    func nonAudioBotsPreserveNonSensitiveSignals() throws {
        let build = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "build" }))
        let text = "git checkout feature/login\n正在登录构建节点\nBUILD FAILED: Linker command failed"
        #expect(BotFrame.exposure(text: text, profile: build) == .signalsOnly)
        let frame = BotFrame(text: text, rows: [], jpeg: nil, grid: [], signature: 1)
        let safe = frame.localSignals(for: build)
        #expect(!safe.text.contains("checkout"))
        #expect(!safe.text.contains("登录"))
        #expect(safe.text.contains("BUILD FAILED"))
        #expect(BotFrame.exposure(text: "请输入密码：••••••", profile: build) == .hidden)
    }

    @Test("PersistedAppState defaults watchNotificationHideDetails to false for legacy payloads")
    func persistedNotificationPrivacyDefault() throws {
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(decoded.watchNotificationHideDetails == false)
    }

    @Test("Notes templates ignore passive summary focuses for per-frame alerts and allow same-platform video switches")
    func notesAlertSuppressionAndVideoPlatformSwitch() {
        let passiveSummary = WatchIntentSpec.compile(focus: "总结视频", templateID: "course")
        #expect(passiveSummary.wantsSemanticAI == true)
        #expect(passiveSummary.wantsAlertOnNotesTemplate == false)

        let explicitAlert = WatchIntentSpec.compile(focus: "出现报错就提醒我", templateID: "course")
        #expect(explicitAlert.wantsAlertOnNotesTemplate == true)

        #expect(BrowserTitleMatcher.sameVideoPlatform(
            expected: "恭喜 OpenAI，重回陆地神仙境！_哔哩哔哩_bilibili",
            live: "【全网最全Codex教程】最新GPT6.3_哔哩哔哩_bilibili"
        ))
        #expect(BrowserTitleMatcher.sameVideoPlatform(
            expected: "Lecture 1 - Neural Nets - YouTube",
            live: "Lecture 2 - Backprop - YouTube"
        ))
        #expect(!BrowserTitleMatcher.sameVideoPlatform(
            expected: "一分钟学会 Codex_哔哩哔哩_bilibili",
            live: "使用记录 - AICode"
        ))
    }
}
