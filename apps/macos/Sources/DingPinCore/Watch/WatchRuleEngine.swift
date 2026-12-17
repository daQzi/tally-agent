import Foundation

public struct L1EvaluationDecision: Sendable, Equatable {
    public let shouldRunL2OCR: Bool
    public let idleCompletionFired: Bool

    public init(shouldRunL2OCR: Bool, idleCompletionFired: Bool) {
        self.shouldRunL2OCR = shouldRunL2OCR
        self.idleCompletionFired = idleCompletionFired
    }
}

public struct WatchEvaluationOutcome: Sendable, Equatable {
    public let alerts: [WatchAlertEvent]
    public let kpiReading: KPIChipReading?

    public init(alerts: [WatchAlertEvent], kpiReading: KPIChipReading?) {
        self.alerts = alerts
        self.kpiReading = kpiReading
    }
}

/// Stateful per-pin local `$0` sentinel rule engine supporting 4 regex-free rule presets,
/// cooldown throttling, active-motion gating for idle completion, and KPI extraction.
public struct WatchRuleEngine: Sendable {
    public private(set) var lastChangedAt: Date?
    public private(set) var activeMotionFrameCount: Int = 0
    public private(set) var hasTriggeredIdleSinceLastMotion: Bool = false
    private var lastAlertByRule: [WatchRuleKind: Date] = [:]
    private var lastL2RunAt: Date?
    private var matchedKeyword: String?
    private var misses = 0

    public static let l1ChangeThreshold: Double = 0.008

    public init() {}

    public mutating func reset() {
        lastChangedAt = nil
        activeMotionFrameCount = 0
        hasTriggeredIdleSinceLastMotion = false
        lastAlertByRule.removeAll()
        lastL2RunAt = nil
        matchedKeyword = nil
        misses = 0
    }

    public mutating func evaluateL1(
        mad: Double,
        redRatio: Double,
        timestamp: Date,
        config: WatchRuleConfig,
        kpiEnabled: Bool
    ) -> L1EvaluationDecision {
        if lastChangedAt == nil {
            lastChangedAt = timestamp
        }

        let moved = mad >= Self.l1ChangeThreshold
        if moved {
            lastChangedAt = timestamp
            activeMotionFrameCount += 1
            hasTriggeredIdleSinceLastMotion = false
        }

        let idleFired = checkIdleCompletion(timestamp: timestamp, config: config)

        let needsTextRules = config.awaitingConfirmationEnabled ||
            config.errorAnomalyEnabled ||
            config.numericOrKeywordEnabled ||
            kpiEnabled

        guard needsTextRules else {
            return L1EvaluationDecision(shouldRunL2OCR: false, idleCompletionFired: idleFired)
        }

        let redSpike = config.errorAnomalyEnabled && redRatio >= config.redPixelThreshold
        let initialScanNeeded = lastL2RunAt == nil

        let refresh = matchedKeyword != nil && misses == 1 && timestamp.timeIntervalSince(lastL2RunAt ?? .distantPast) >= 2
        let shouldRunL2 = initialScanNeeded || moved || redSpike || refresh
        if shouldRunL2 {
            lastL2RunAt = timestamp
        }

        return L1EvaluationDecision(shouldRunL2OCR: shouldRunL2, idleCompletionFired: idleFired)
    }

    public mutating func checkIdleCompletion(timestamp: Date, config: WatchRuleConfig) -> Bool {
        guard config.idleCompletionEnabled,
              activeMotionFrameCount >= 3,
              !hasTriggeredIdleSinceLastMotion,
              let lastChanged = lastChangedAt,
              timestamp.timeIntervalSince(lastChanged) >= config.idleCompletionSeconds,
              canFire(.idleCompletion, at: timestamp, cooldown: config.cooldownSeconds)
        else {
            return false
        }
        hasTriggeredIdleSinceLastMotion = true
        lastAlertByRule[.idleCompletion] = timestamp
        return true
    }

    public func makeIdleCompletionAlert(pinID: UUID, pinTitle: String, at timestamp: Date) -> WatchAlertEvent {
        WatchAlertEvent(
            pinID: pinID,
            pinTitle: pinTitle,
            ruleKind: .idleCompletion,
            severity: .success,
            headline: "\(pinTitle) 已完成输出",
            ocrExcerpt: "画面在持续变化后已恢复静止。",
            detectedValue: nil,
            triggeredAt: timestamp
        )
    }

    public mutating func evaluateL2(
        ocrText: String,
        redRatio: Double,
        pinID: UUID,
        pinTitle: String,
        timestamp: Date,
        config: WatchRuleConfig
    ) -> WatchEvaluationOutcome {
        let trimmedOCR = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerOCR = trimmedOCR.lowercased()
        let excerpt = Self.cleanExcerpt(from: trimmedOCR)

        var alerts: [WatchAlertEvent] = []
        var kpiState: KPIState = .neutral

        // 1. Awaiting Confirmation
        if config.awaitingConfirmationEnabled,
           let matchedPattern = Self.matchConfirmation(in: lowerOCR),
           canFire(.awaitingConfirmation, at: timestamp, cooldown: config.cooldownSeconds) {
            lastAlertByRule[.awaitingConfirmation] = timestamp
            kpiState = .alert
            alerts.append(WatchAlertEvent(
                pinID: pinID,
                pinTitle: pinTitle,
                ruleKind: .awaitingConfirmation,
                severity: .warning,
                headline: "\(pinTitle) 正在等待确认（\(matchedPattern)）",
                ocrExcerpt: excerpt,
                triggeredAt: timestamp
            ))
        }

        // 2. Error / Red Anomaly
        if config.errorAnomalyEnabled {
            let errorMatch = Self.matchErrorKeyword(in: lowerOCR)
            let redSpike = redRatio >= config.redPixelThreshold
            if (errorMatch != nil || redSpike),
               canFire(.errorAnomaly, at: timestamp, cooldown: config.cooldownSeconds) {
                lastAlertByRule[.errorAnomaly] = timestamp
                kpiState = .alert
                let reason = errorMatch ?? String(format: "红字异常 %.0f%%", redRatio * 100.0)
                alerts.append(WatchAlertEvent(
                    pinID: pinID,
                    pinTitle: pinTitle,
                    ruleKind: .errorAnomaly,
                    severity: .critical,
                    headline: "\(pinTitle) 检测到异常（\(reason)）",
                    ocrExcerpt: excerpt.isEmpty ? "检测到红色告警像素异常" : excerpt,
                    triggeredAt: timestamp
                ))
            }
        }

        // 3. Numeric Threshold / Keyword
        let kpiSummary = NumericExtractor.compactKPISummary(from: trimmedOCR, fallbackLabel: config.kpiLabel)
        if config.numericOrKeywordEnabled {
            let cleanKeyword = config.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let hasKeyword = cleanKeyword.isEmpty ? nil : lowerOCR.contains(cleanKeyword)
            let extracted = NumericExtractor.extractNumbers(from: trimmedOCR)
            let thresholdMatch: Double?
            if let threshold = config.numericThreshold {
                thresholdMatch = extracted.first(where: {
                    NumericExtractor.evaluateThreshold($0, comparator: config.numericComparator, threshold: threshold)
                })
            } else {
                thresholdMatch = nil
            }

            let ruleSatisfied: Bool
            switch (hasKeyword, config.numericThreshold) {
            case (.some(let kwHit), .some):
                ruleSatisfied = kwHit && thresholdMatch != nil
            case (.some(let kwHit), .none):
                ruleSatisfied = kwHit
            case (.none, .some):
                ruleSatisfied = thresholdMatch != nil
            case (.none, .none):
                ruleSatisfied = false
            }

            let keywordOnly = !cleanKeyword.isEmpty && config.numericThreshold == nil
            if keywordOnly && !trimmedOCR.isEmpty {
                misses = ruleSatisfied ? 0 : misses + 1
                if misses >= 2 { matchedKeyword = nil }
            }
            if ruleSatisfied {
                kpiState = .alert
                if keywordOnly ? matchedKeyword != cleanKeyword : canFire(.numericOrKeyword, at: timestamp, cooldown: config.cooldownSeconds) {
                    matchedKeyword = keywordOnly ? cleanKeyword : nil
                    lastAlertByRule[.numericOrKeyword] = timestamp
                    let valText = thresholdMatch.map { String(format: "%.2f", $0) } ?? config.keyword
                    alerts.append(WatchAlertEvent(
                        pinID: pinID,
                        pinTitle: pinTitle,
                        ruleKind: .numericOrKeyword,
                        severity: .warning,
                        headline: "\(pinTitle) 触发盯屏条件（\(valText)）",
                        ocrExcerpt: keywordOnly ? String(trimmedOCR.split(whereSeparator: \.isNewline)
                            .first { $0.lowercased().contains(cleanKeyword) }?.prefix(320) ?? Substring(excerpt)) : excerpt,
                        detectedValue: thresholdMatch,
                        triggeredAt: timestamp
                    ))
                }
            } else if kpiSummary.number != nil {
                kpiState = .positive
            }
        } else if kpiSummary.number != nil && kpiState == .neutral {
            kpiState = .positive
        }

        let kpi = KPIChipReading(
            displayText: kpiSummary.text,
            numericValue: kpiSummary.number,
            state: kpiState,
            updatedAt: timestamp
        )
        return WatchEvaluationOutcome(alerts: alerts, kpiReading: kpi)
    }

    private func canFire(_ kind: WatchRuleKind, at timestamp: Date, cooldown: TimeInterval) -> Bool {
        guard let last = lastAlertByRule[kind] else { return true }
        return timestamp.timeIntervalSince(last) >= max(1.0, cooldown)
    }

    private static let confirmationPatterns: [String] = [
        "[y/n]", "(y/n)", "[yes/no]", "allow?", "approve", "waiting for confirmation",
        "proceed?", "continue?", "press enter", "press return", "do you want to",
        "等待确认", "是否允许", "是否继续", "按回车"
    ]

    private static func matchConfirmation(in lowerOCR: String) -> String? {
        for pattern in confirmationPatterns where lowerOCR.contains(pattern) {
            return pattern
        }
        return nil
    }

    private static let errorPatterns: [String] = [
        "panic:", "exception", "fatal:", "traceback", "build failed",
        "segmentation fault", "uncaught", "exit status 1", "exit code 1",
        "error:", "报错", "异常", "构建失败", "运行失败"
    ]

    private static func matchErrorKeyword(in lowerOCR: String) -> String? {
        if lowerOCR.contains("0 error") || lowerOCR.contains("0 errors") || lowerOCR.contains("no error") {
            let cleaned = lowerOCR
                .replacingOccurrences(of: "0 errors", with: "")
                .replacingOccurrences(of: "0 error", with: "")
                .replacingOccurrences(of: "no error", with: "")
            for pattern in errorPatterns where cleaned.contains(pattern) {
                return pattern
            }
            return nil
        }
        for pattern in errorPatterns where lowerOCR.contains(pattern) {
            return pattern
        }
        return nil
    }

    public static func cleanExcerpt(from text: String) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if singleLine.count <= 140 {
            return singleLine
        }
        return String(singleLine.prefix(139)) + "…"
    }
}
