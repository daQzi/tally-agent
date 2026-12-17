import DingPinCore
import Foundation
import Testing

@Suite("Watch Rule Engine, Numeric Extractor & Cooldown")
struct WatchRuleEngineTests {
    @Test("NumericExtractor parses currencies, percentages, signed numbers and summarizes KPI chips")
    func numericExtractionAndKPISummary() {
        let numbers = NumericExtractor.extractNumbers(from: "BTC $96,420.50 (+3.4%) · Build 78%")
        #expect(numbers.count == 3)
        #expect(abs(numbers[0] - 96420.50) < 0.01)
        #expect(abs(numbers[1] - 3.4) < 0.01)
        #expect(abs(numbers[2] - 78.0) < 0.01)

        #expect(NumericExtractor.evaluateThreshold(96420.50, comparator: .greaterThan, threshold: 95000))
        #expect(!NumericExtractor.evaluateThreshold(78.0, comparator: .greaterOrEqual, threshold: 80.0))

        let summary = NumericExtractor.compactKPISummary(
            from: "Status OK\nBTC $96,420\nLogs running...",
            fallbackLabel: "BTC",
            maxLength: 18
        )
        #expect(summary.text == "BTC $96,420")
        #expect(summary.number == 96420.0)
    }

    @Test("Detects awaiting confirmation, errors, zero-error immunity, red spikes, and numeric rules")
    func bilingualSentinelRules() {
        var engine = WatchRuleEngine()
        let pinID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        var config = WatchRuleConfig(
            awaitingConfirmationEnabled: true,
            errorAnomalyEnabled: true,
            redPixelThreshold: 0.08,
            numericOrKeywordEnabled: true,
            keyword: "VRAM",
            numericThreshold: 20.0,
            numericComparator: .greaterThan,
            cooldownSeconds: 15.0
        )

        // Benign log containing "0 errors" must NOT trigger error alert
        let benign = engine.evaluateL2(
            ocrText: "Build finished with 0 errors in 1.4s",
            redRatio: 0.01,
            pinID: pinID,
            pinTitle: "iTerm2",
            timestamp: t0,
            config: config
        )
        #expect(benign.alerts.isEmpty)

        // Confirmation prompt + numeric keyword hit simultaneously
        let confirmAndNumeric = engine.evaluateL2(
            ocrText: "Allow tool to write Package.swift? [y/n] VRAM 22.5GB",
            redRatio: 0.01,
            pinID: pinID,
            pinTitle: "Claude Code",
            timestamp: t0.addingTimeInterval(2),
            config: config
        )
        let firedRules = Set(confirmAndNumeric.alerts.map(\.ruleKind))
        #expect(firedRules.contains(.awaitingConfirmation))
        #expect(firedRules.contains(.numericOrKeyword))

        // Cooldown suppresses duplicate awaitingConfirmation within 15s, while allowing errorAnomaly
        let errorWithinCooldown = engine.evaluateL2(
            ocrText: "Allow? [y/n] Build Failed panic: out of memory",
            redRatio: 0.12,
            pinID: pinID,
            pinTitle: "Claude Code",
            timestamp: t0.addingTimeInterval(5),
            config: config
        )
        #expect(errorWithinCooldown.alerts.count == 1)
        #expect(errorWithinCooldown.alerts.first?.ruleKind == .errorAnomaly)

        // Once cooldown expires (> 15s), awaitingConfirmation can fire again
        config.numericOrKeywordEnabled = false
        let afterCooldown = engine.evaluateL2(
            ocrText: "等待确认：是否继续",
            redRatio: 0.0,
            pinID: pinID,
            pinTitle: "Claude Code",
            timestamp: t0.addingTimeInterval(25),
            config: config
        )
        #expect(afterCooldown.alerts.contains(where: { $0.ruleKind == .awaitingConfirmation }))
    }

    @Test("Idle completion triggers only after sustained motion burst settles")
    func idleCompletionRequiresPriorMotion() {
        var engine = WatchRuleEngine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let config = WatchRuleConfig(
            idleCompletionEnabled: true,
            idleCompletionSeconds: 15.0,
            cooldownSeconds: 20.0
        )

        // Pure static screen (0 motion frames) must NOT fire even after 30s
        let d0 = engine.evaluateL1(mad: 0.001, redRatio: 0, timestamp: t0, config: config, kpiEnabled: false)
        let d1 = engine.evaluateL1(mad: 0.001, redRatio: 0, timestamp: t0.addingTimeInterval(30), config: config, kpiEnabled: false)
        #expect(!d0.idleCompletionFired)
        #expect(!d1.idleCompletionFired)

        // Simulate >= 3 active motion frames, then 16s stillness
        _ = engine.evaluateL1(mad: 0.04, redRatio: 0, timestamp: t0.addingTimeInterval(31), config: config, kpiEnabled: false)
        _ = engine.evaluateL1(mad: 0.04, redRatio: 0, timestamp: t0.addingTimeInterval(32), config: config, kpiEnabled: false)
        _ = engine.evaluateL1(mad: 0.04, redRatio: 0, timestamp: t0.addingTimeInterval(33), config: config, kpiEnabled: false)

        let beforeDelay = engine.evaluateL1(mad: 0.001, redRatio: 0, timestamp: t0.addingTimeInterval(40), config: config, kpiEnabled: false)
        #expect(!beforeDelay.idleCompletionFired)

        let afterDelay = engine.evaluateL1(mad: 0.001, redRatio: 0, timestamp: t0.addingTimeInterval(49), config: config, kpiEnabled: false)
        #expect(afterDelay.idleCompletionFired)

        // Must not fire repeatedly for the same idle settle period
        let duplicateStatic = engine.evaluateL1(mad: 0.001, redRatio: 0, timestamp: t0.addingTimeInterval(80), config: config, kpiEnabled: false)
        #expect(!duplicateStatic.idleCompletionFired)
    }

    @Test("AIVisionWatchConfig defaults OFF, clamps thresholds, and WatchRuleConfig decodes legacy JSON safely")
    func aiVisionConfigDefaultsAndLegacyDecode() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let legacyWatch = try JSONDecoder().decode(WatchRuleConfig.self, from: legacyData)
        #expect(!legacyWatch.aiVision.isEnabled)
        #expect(!legacyWatch.hasAnyActiveRule)
        #expect(legacyWatch.aiVision.triggerPolicy == .onChangeSettled)
        #expect(legacyWatch.aiVision.minIntervalSeconds == 30)
        #expect(legacyWatch.aiVision.maxCallsPerHour == 30)

        let clamped = AIVisionWatchConfig(
            isEnabled: true,
            minIntervalSeconds: 2,
            maxCallsPerHour: 999,
            changeThresholdMAD: 0.9
        )
        #expect(clamped.minIntervalSeconds == 10)
        #expect(clamped.maxCallsPerHour == 240)
        #expect(clamped.changeThresholdMAD == 0.25)

        var onlyAI = WatchRuleConfig()
        onlyAI.aiVision.isEnabled = true
        #expect(onlyAI.hasAnyActiveRule)
    }

    @Test("AIVisionBudgetGovernor enforces opt-in toggle, policy match, cooldown, MAD dedup, hourly cap, and manual bypass")
    func aiVisionBudgetGovernorProtectsTokens() {
        var governor = AIVisionBudgetGovernor()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let lumaA = Array(repeating: UInt8(40), count: 64 * 64)
        var lumaNear = lumaA
        lumaNear[0] = 41
        let lumaDifferent = Array(repeating: UInt8(210), count: 64 * 64)

        var config = AIVisionWatchConfig(
            isEnabled: false,
            strategyPreset: .agentSupervisor,
            triggerPolicy: .onChangeSettled,
            minIntervalSeconds: 30,
            maxCallsPerHour: 5,
            changeThresholdMAD: 0.02
        )

        #expect(governor.evaluateGate(config: config, triggerSource: .changeSettled, currentLuma: lumaA, now: t0) == .skippedDisabled)
        #expect(governor.evaluateGate(config: config, triggerSource: .manual, currentLuma: lumaA, now: t0) == .allow)

        config.isEnabled = true
        #expect(governor.evaluateGate(config: config, triggerSource: .periodicTick, currentLuma: lumaA, now: t0) == .skippedPolicyMismatch)

        #expect(governor.evaluateGate(config: config, triggerSource: .changeSettled, currentLuma: lumaA, now: t0) == .allow)
        governor.recordCall(at: t0, luma: lumaA)

        // Inside cooldown window
        #expect(
            governor.evaluateGate(config: config, triggerSource: .changeSettled, currentLuma: lumaDifferent, now: t0.addingTimeInterval(10))
                == .skippedCooldown(remainingSeconds: 20)
        )

        // Past cooldown, but frame nearly identical -> L1 dedup blocks redundant token spend
        let dedupResult = governor.evaluateGate(
            config: config,
            triggerSource: .changeSettled,
            currentLuma: lumaNear,
            now: t0.addingTimeInterval(35)
        )
        if case .skippedUnchangedFrame = dedupResult {
            // expected
        } else {
            Issue.record("Expected skippedUnchangedFrame, got \(dedupResult)")
        }

        // Fill up to hourly cap (5 calls) with alternating visually distinct frames
        for callIndex in 1..<5 {
            let tickTime = t0.addingTimeInterval(TimeInterval(callIndex * 40))
            let frameLuma = callIndex % 2 == 1 ? lumaDifferent : lumaA
            #expect(governor.evaluateGate(config: config, triggerSource: .changeSettled, currentLuma: frameLuma, now: tickTime) == .allow)
            governor.recordCall(at: tickTime, luma: frameLuma)
        }

        // Hourly cap reached (5 / 5)
        let capTime = t0.addingTimeInterval(240)
        #expect(
            governor.evaluateGate(config: config, triggerSource: .changeSettled, currentLuma: lumaDifferent, now: capTime)
                == .skippedHourlyBudgetReached(used: 5, cap: 5)
        )
        // Manual diagnosis always bypasses circuit breakers
        #expect(governor.evaluateGate(config: config, triggerSource: .manual, currentLuma: lumaDifferent, now: capTime) == .allow)
    }

    @Test("AIVisionAnalysisParser parses fenced JSON, maps actions/styles, caps actions at 4, and rejects non-JSON")
    func aiVisionAnalysisParserParsesStructuredJSON() {
        let fenced = """
        ```json
        {
          "shouldAlert": true,
          "severity": "warning",
          "headline": "需要允许执行命令",
          "summary": "Agent 正在等待输入 y 放行",
          "suggestedActions": [
            {"label": "允许 y", "kind": "sendText", "payload": "y", "pressReturn": true, "style": "primary"},
            {"label": "中断", "kind": "interruptCtrlC", "payload": "", "style": "destructive"},
            {"label": "点击 Allow", "kind": "axClickButton", "payload": "Allow", "style": "secondary"},
            {"label": "查看原窗", "kind": "locateSource", "payload": "", "style": "secondary"},
            {"label": "多余第5项", "kind": "sendText", "payload": "extra", "style": "secondary"}
          ]
        }
        ```
        """
        let decision = AIVisionAnalysisParser.parse(rawResponse: fenced, defaultHeadline: "默认标题")
        #expect(decision != nil)
        #expect(decision?.shouldAlert == true)
        #expect(decision?.severity == .warning)
        #expect(decision?.headline == "需要允许执行命令")
        #expect(decision?.suggestedActions.count == 4)
        #expect(decision?.suggestedActions[0].kind == .sendText)
        #expect(decision?.suggestedActions[0].payload == "y")
        #expect(decision?.suggestedActions[0].style == .primary)
        #expect(decision?.suggestedActions[1].kind == .interruptCtrlC)
        #expect(decision?.suggestedActions[1].style == .destructive)
        #expect(decision?.suggestedActions[2].kind == .axClickButton)
        #expect(decision?.suggestedActions[3].kind == .locateSource)

        #expect(AIVisionAnalysisParser.parse(rawResponse: "This is plain text without json", defaultHeadline: "fallback") == nil)
    }

    @Test("AIVisionAnalysisParser parses complexity & needsQuickInput, and WatchAlertEvent deduplicates fingerprints & decodes legacy JSON")
    func alertComplexityAndDedupFingerprint() throws {
        let complexJSON = """
        {
          "shouldAlert": true,
          "severity": "critical",
          "complexity": "complex",
          "needsQuickInput": false,
          "headline": "Xcode 编译存在 3 处并发报错",
          "summary": "涉及多个 Actor 隔离改动，建议直接回到 Xcode 处理。",
          "suggestedActions": [
            {"label": "定位 Xcode", "kind": "locateSource", "payload": "", "style": "primary"}
          ]
        }
        """
        let complexDecision = AIVisionAnalysisParser.parse(rawResponse: complexJSON, defaultHeadline: "默认")
        #expect(complexDecision?.complexity == .complex)
        #expect(complexDecision?.needsQuickInput == false)

        let replyJSON = """
        {
          "shouldAlert": true,
          "severity": "info",
          "complexity": "simple",
          "needsQuickInput": true,
          "headline": "企业微信 @你：确认发布单",
          "summary": "可以直接简短回复确认。",
          "suggestedActions": [
            {"label": "收到马上看", "kind": "sendText", "payload": "收到，我马上处理", "style": "primary"}
          ]
        }
        """
        let replyDecision = AIVisionAnalysisParser.parse(rawResponse: replyJSON, defaultHeadline: "默认")
        #expect(replyDecision?.complexity == .simple)
        #expect(replyDecision?.needsQuickInput == true)

        // Legacy JSON missing new fields defaults safely
        let legacyAlertJSON = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "pinID": "00000000-0000-0000-0000-000000000002",
          "pinTitle": "Codex",
          "ruleKind": "aiVision",
          "severity": "warning",
          "headline": "等待选择 1/2/3",
          "ocrExcerpt": "test prompt",
          "triggeredAt": 0
        }
        """
        let decodedLegacy = try JSONDecoder().decode(WatchAlertEvent.self, from: Data(legacyAlertJSON.utf8))
        #expect(decodedLegacy.complexity == .simple)
        #expect(decodedLegacy.needsQuickInput == false)

        let pinID = UUID()
        let ev1 = WatchAlertEvent(
            pinID: pinID,
            pinTitle: "Codex",
            ruleKind: .aiVision,
            severity: .info,
            headline: "  等待选择测试选项  ",
            ocrExcerpt: "选择 1 / 2 / 3",
            aiSummary: "等待选择 1、2 或 3"
        )
        let ev2 = WatchAlertEvent(
            pinID: pinID,
            pinTitle: "Codex",
            ruleKind: .aiVision,
            severity: .info,
            headline: "等待选择测试选项",
            ocrExcerpt: "different raw ocr",
            aiSummary: "等待选择 1、2 或 3"
        )
        let ev3 = WatchAlertEvent(
            pinID: pinID,
            pinTitle: "Codex",
            ruleKind: .aiVision,
            severity: .critical,
            headline: "编译失败",
            ocrExcerpt: "error",
            aiSummary: "3 处错误"
        )
        #expect(ev1.dedupFingerprint == ev2.dedupFingerprint)
        #expect(ev1.dedupFingerprint != ev3.dedupFingerprint)
    }

    @Test("WatchAlertNotificationPolicy defaults safely in legacy WatchRuleConfig and WatchHubCoordinatorLogic resolves state transitions")
    func watchHubCoordinatorAndAlertPolicy() throws {
        // Legacy JSON missing notificationPolicy / soundAlertEnabled / keepDockBadgeVisibleWhenUnread defaults safely
        let legacyRuleJSON = #"{}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WatchRuleConfig.self, from: legacyRuleJSON)
        #expect(decoded.notificationPolicy == .redDotOnly)
        #expect(decoded.soundAlertEnabled == true)
        #expect(decoded.keepDockBadgeVisibleWhenUnread == true)

        let pinA = UUID()
        let pinB = UUID()

        // Tapping hidden drawer opens and selects tapped pin
        let openA = WatchHubCoordinatorLogic.nextVisibilityAndScopeOnPinDockTap(
            isDrawerVisible: false,
            isDrawerMinimized: false,
            currentScope: .all,
            tappedPinID: pinA
        )
        #expect(openA.visible == true)
        #expect(openA.minimized == false)
        #expect(openA.scope == .pin(pinA))

        // Tapping Pin B while open on Pin A switches tab without closing
        let switchToB = WatchHubCoordinatorLogic.nextVisibilityAndScopeOnPinDockTap(
            isDrawerVisible: true,
            isDrawerMinimized: false,
            currentScope: .pin(pinA),
            tappedPinID: pinB
        )
        #expect(switchToB.visible == true)
        #expect(switchToB.minimized == false)
        #expect(switchToB.scope == .pin(pinB))

        // Tapping Pin B again while already open & focused on Pin B closes
        let toggleCloseB = WatchHubCoordinatorLogic.nextVisibilityAndScopeOnPinDockTap(
            isDrawerVisible: true,
            isDrawerMinimized: false,
            currentScope: .pin(pinB),
            tappedPinID: pinB
        )
        #expect(toggleCloseB.visible == false)

        // Notification auto-expand policy matrix
        #expect(WatchHubCoordinatorLogic.shouldAutoExpandDrawer(policy: .redDotOnly, severity: .critical) == false)
        #expect(WatchHubCoordinatorLogic.shouldAutoExpandDrawer(policy: .autoExpandOnCritical, severity: .warning) == false)
        #expect(WatchHubCoordinatorLogic.shouldAutoExpandDrawer(policy: .autoExpandOnCritical, severity: .critical) == true)
        #expect(WatchHubCoordinatorLogic.shouldAutoExpandDrawer(policy: .autoExpandAll, severity: .info) == true)

        // Exclusive microphone ownership across multiple active Listen sessions
        let micMap = WatchHubCoordinatorLogic.resolveExclusiveMicOwner(
            sessions: [pinA, pinB],
            requestedOwner: pinB
        )
        #expect(micMap[pinA] == false)
        #expect(micMap[pinB] == true)
    }

    @Test("Static windows never re-run L2 OCR after initial baseline scan")
    func staticWindowsDoNotTriggerPeriodicOCR() {
        var engine = WatchRuleEngine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let config = WatchRuleConfig(
            awaitingConfirmationEnabled: true,
            errorAnomalyEnabled: true,
            numericOrKeywordEnabled: true,
            keyword: "Done"
        )

        let first = engine.evaluateL1(mad: 0.0, redRatio: 0.0, timestamp: t0, config: config, kpiEnabled: false)
        #expect(first.shouldRunL2OCR == true)

        // Static frames across 10+ seconds must never schedule redundant L2 OCR
        for sec in stride(from: 1.0, through: 12.0, by: 1.0) {
            let staticTick = engine.evaluateL1(mad: 0.0, redRatio: 0.0, timestamp: t0.addingTimeInterval(sec), config: config, kpiEnabled: false)
            #expect(staticTick.shouldRunL2OCR == false)
            let staticWithKpiFlag = engine.evaluateL1(mad: 0.001, redRatio: 0.0, timestamp: t0.addingTimeInterval(sec + 0.5), config: config, kpiEnabled: true)
            #expect(staticWithKpiFlag.shouldRunL2OCR == false)
        }
    }
}
