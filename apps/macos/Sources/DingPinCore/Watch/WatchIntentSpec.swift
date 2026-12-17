import Foundation

/// Compiled natural-language watch intent separating deterministic local keyword hints
/// from semantic AI evaluation rules.
public struct WatchIntentSpec: Sendable, Equatable {
    public let rawFocus: String
    public let extractedKeywords: [String]
    public let wantsSemanticAI: Bool
    public let wantsAlertOnNotesTemplate: Bool
    public let alertOnInitialState: Bool
    public let visualChangeTriggersAI: Bool

    private static let explicitAlertMarkers = [
        "提醒", "叫我", "通知", "报错", "失败", "异常", "警告", "警报", "错误", "alert", "notify"
    ]

    private static let presetLocalFocuses: Set<String> = [
        "只在失败时提醒",
        "只在需要确认时提醒",
        "只在完成时提醒",
        "只在失败或等我确认时提醒",
        "新动态、失败或等我确认时提醒",
        "只看失败",
        "只等确认",
        "只看完成",
        "全部动态"
    ]

    private static let stopPhrases: Set<String> = [
        "提醒我", "叫我", "通知我", "告诉我", "报错", "失败", "完成", "确认", "消息",
        "页面", "变化", "提醒", "通知", "时候", "如果", "或者", "的时候", "就提醒", "问题"
    ]

    private static let deltaOnlyMarkers = ["新增", "新出现", "接下来", "以后", "之后再", "下次"]

    private static let visualCueWords = [
        "颜色", "变绿", "变红", "进度条", "图标", "红点", "蓝点", "弹窗", "画面",
        "图表", "曲线", "按钮", "显示", "闪烁", "加载完", "转圈", "绿色", "红色", "消失", "出现"
    ]

    private static let extractionRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"[「“"『']([^「」“”"『』'\r\n]{1,40})[」”"』']"#),
        try! NSRegularExpression(pattern: #"(?:出现|提到|包含|看到|收到)\s*[「“"']?([^\s，,。；;！？?!」”"']{1,24}?)(?=(?:的时候|时|后)?(?:就|再)?(?:提醒|叫我|通知|告诉我)|[，,。；;！？?!」”"'\s]|$)"#),
        try! NSRegularExpression(pattern: #"有\s*([^\s，,。；;！？?!]{1,18}?)\s*(?:就|时|后)\s*(?:提醒|叫我|通知|告诉我)"#),
        try! NSRegularExpression(pattern: #"[@＠]([A-Za-z0-9_\-\u4e00-\u9fa5]{1,24})"#)
    ]

    public init(
        rawFocus: String,
        extractedKeywords: [String],
        wantsSemanticAI: Bool,
        wantsAlertOnNotesTemplate: Bool = false,
        alertOnInitialState: Bool,
        visualChangeTriggersAI: Bool
    ) {
        self.rawFocus = rawFocus
        self.extractedKeywords = extractedKeywords
        self.wantsSemanticAI = wantsSemanticAI
        self.wantsAlertOnNotesTemplate = wantsAlertOnNotesTemplate
        self.alertOnInitialState = alertOnInitialState
        self.visualChangeTriggersAI = visualChangeTriggersAI
    }

    public static func compile(
        focus: String,
        templateID: String = "",
        templatePurpose: String = ""
    ) -> WatchIntentSpec {
        let trimmed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return WatchIntentSpec(
                rawFocus: "",
                extractedKeywords: [],
                wantsSemanticAI: false,
                wantsAlertOnNotesTemplate: false,
                alertOnInitialState: ["coding", "build", "data", "approval"].contains(templateID),
                visualChangeTriggersAI: false
            )
        }

        var keywords: [String] = []
        var seen = Set<String>()
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。：:「」“”\"'"))

        func addKeyword(_ raw: String) {
            let kw = raw.trimmingCharacters(in: trimSet)
            guard kw.count >= 1, kw.count <= 40 else { return }
            let lower = kw.lowercased()
            guard lower != "我", lower != "@我" else { return }
            guard !stopPhrases.contains(lower) else { return }
            if seen.insert(lower).inserted {
                keywords.append(kw)
            }
        }

        let nsText = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        for regex in extractionRegexes {
            for match in regex.matches(in: trimmed, options: [], range: fullRange) where match.numberOfRanges > 1 {
                let range = match.range(at: 1)
                if range.location != NSNotFound, range.length > 0 {
                    addKeyword(nsText.substring(with: range))
                }
            }
        }

        let isPresetFilter = presetLocalFocuses.contains(trimmed)
            || trimmed.hasPrefix("关键词：")
            || trimmed.hasPrefix("关键词:")
            || trimmed == templatePurpose.trimmingCharacters(in: .whitespacesAndNewlines)

        let wantsSemanticAI = !isPresetFilter
        let wantsAlertOnNotes = wantsSemanticAI && explicitAlertMarkers.contains(where: { trimmed.localizedCaseInsensitiveContains($0) })
        let deltaOnly = deltaOnlyMarkers.contains(where: trimmed.contains)
        let alertOnInitial = !deltaOnly || ["coding", "build", "data", "approval"].contains(templateID)
        let visualTrigger = wantsSemanticAI || visualCueWords.contains(where: trimmed.contains)

        return WatchIntentSpec(
            rawFocus: trimmed,
            extractedKeywords: keywords,
            wantsSemanticAI: wantsSemanticAI,
            wantsAlertOnNotesTemplate: wantsAlertOnNotes,
            alertOnInitialState: alertOnInitial,
            visualChangeTriggersAI: visualTrigger
        )
    }
}

/// Structured AI decision for background Bot observation alerts with resilient SILENT fallback.
public struct BotAIDecision: Sendable, Equatable {
    public let shouldAlert: Bool
    public let confidence: Double
    public let category: String
    public let headline: String
    public let evidence: String
    public let reason: String

    public init(
        shouldAlert: Bool,
        confidence: Double,
        category: String,
        headline: String,
        evidence: String,
        reason: String
    ) {
        self.shouldAlert = shouldAlert
        self.confidence = confidence
        self.category = category
        self.headline = headline
        self.evidence = evidence
        self.reason = reason
    }

    public var displayMessage: String {
        let head = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let ev = evidence.trimmingCharacters(in: .whitespacesAndNewlines)
        let rsn = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = ev.isEmpty ? rsn : ev
        if detail.isEmpty
            || detail.caseInsensitiveCompare(head) == .orderedSame
            || head.localizedCaseInsensitiveContains(detail) {
            return String(head.prefix(180))
        }
        return String("\(head) · \(detail)".prefix(200))
    }

    private struct RawPayload: Decodable {
        var shouldAlert: Bool?
        var confidence: Double?
        var category: String?
        var headline: String?
        var evidence: String?
        var reason: String?
        var summary: String?
    }

    public static func parse(_ raw: String) -> BotAIDecision? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = stripMarkdownFences(trimmed)
        guard !stripped.isEmpty else { return nil }

        if let start = stripped.firstIndex(of: "{"),
           let end = stripped.lastIndex(of: "}"),
           start <= end {
            let jsonSlice = String(stripped[start...end])
            if let data = jsonSlice.data(using: .utf8),
               let payload = try? JSONDecoder().decode(RawPayload.self, from: data) {
                let rawAlert = payload.shouldAlert ?? false
                let confidence = payload.confidence ?? 1.0
                let category = (payload.category ?? "custom").trimmingCharacters(in: .whitespacesAndNewlines)
                let reason = (payload.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let evidence = (payload.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var headline = (payload.headline ?? payload.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if headline.isEmpty && !reason.isEmpty {
                    headline = String(reason.prefix(60))
                }
                let active = rawAlert && confidence >= 0.55 && !headline.isEmpty
                return BotAIDecision(
                    shouldAlert: active,
                    confidence: confidence,
                    category: category.isEmpty ? "custom" : category,
                    headline: headline,
                    evidence: evidence,
                    reason: reason
                )
            }
        }

        // Plain-text fallback: tolerate "SILENT.", "`SILENT`", "SILENT (无变化)", etc.
        let compact = stripped
            .replacingOccurrences(of: #"[\s`'\"\.。!！,，:：\-—\(\)（）]+"#, with: "", options: .regularExpression)
            .uppercased()
        if compact.hasPrefix("SILENT")
            || ["无变化", "无需提醒", "暂无需提醒", "无需打扰", "NONE"].contains(compact) {
            return BotAIDecision(
                shouldAlert: false,
                confidence: 1.0,
                category: "none",
                headline: "",
                evidence: "",
                reason: ""
            )
        }

        return BotAIDecision(
            shouldAlert: true,
            confidence: 0.8,
            category: "custom",
            headline: String(stripped.prefix(160)),
            evidence: "",
            reason: ""
        )
    }

    private static func stripMarkdownFences(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("```") {
            if let firstNewline = result.firstIndex(of: "\n") {
                result = String(result[result.index(after: firstNewline)...])
            }
            if let closing = result.range(of: "```", options: .backwards) {
                result = String(result[..<closing.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Builds diff-first and tail-prioritized window text payloads so long chat/terminal logs
/// never lose the newest bottom lines before reaching the model.
public enum BotObservationContext {
    public static func build(
        previousText: String,
        currentText: String,
        recentDeltas: [String] = [],
        maxBudget: Int = 3200
    ) -> String {
        let added = extractAddedLines(previousText: previousText, currentText: currentText)
        var deltaItems: [String] = []
        for item in recentDeltas {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !deltaItems.contains(trimmed) {
                deltaItems.append(trimmed)
            }
        }
        if !added.isEmpty, !deltaItems.contains(added) {
            deltaItems.append(added)
        }

        var parts: [String] = []
        if !deltaItems.isEmpty {
            let joined = String(deltaItems.joined(separator: "\n---\n").suffix(1100))
            parts.append("[刚刚变化]\n" + joined)
        }

        let trimmedCurrent = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCurrent.count <= 2000 {
            if !trimmedCurrent.isEmpty {
                parts.append("[当前窗口全文]\n" + trimmedCurrent)
            }
        } else {
            let head = String(trimmedCurrent.prefix(400))
            let tailBudget = max(1200, maxBudget - head.count - 1100)
            let tail = String(trimmedCurrent.suffix(tailBudget))
            parts.append("[窗口顶部上下文]\n\(head)\n...\n[窗口底部最新内容]\n\(tail)")
        }

        let combined = parts.joined(separator: "\n\n")
        if combined.count <= maxBudget {
            return combined
        }
        return String(combined.suffix(maxBudget))
    }

    public static func extractAddedLines(previousText: String, currentText: String) -> String {
        let trimmedCurrent = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCurrent.isEmpty else { return "" }
        let trimmedPrev = previousText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrev.isEmpty else {
            return String(trimmedCurrent.suffix(1000))
        }

        let prevLines = Set(
            trimmedPrev
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let added = trimmedCurrent
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !prevLines.contains($0) }

        guard !added.isEmpty else { return "" }
        return String(added.joined(separator: "\n").suffix(1000))
    }

    public static func tailWindowText(_ text: String, maxLength: Int = 2400) -> String {
        guard text.count > maxLength else { return text }
        let head = String(text.prefix(min(400, maxLength / 4)))
        let tailLen = max(400, maxLength - head.count - 5)
        return head + "\n...\n" + String(text.suffix(tailLen))
    }
}

/// Normalizes leading unread badges like `(1)`, `[3]`, `• ` out of browser tab titles
/// so incoming messages on the watched page do not falsely kill the watch run.
public enum BrowserTitleMatcher {
    private static let leadingBadgeRegex = try! NSRegularExpression(
        pattern: #"^(?:\(\s*\d+\+?\s*\)|\[\s*\d+\+?\s*\]|[（【]\s*\d+\+?\s*[）】]|[•●·*🔴🔔])\s*"#
    )
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)

    public static func normalize(_ title: String) -> String {
        var current = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return "" }
        for _ in 0..<4 {
            let ns = current as NSString
            let next = leadingBadgeRegex.stringByReplacingMatches(
                in: current,
                options: [],
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if next == current { break }
            current = next
        }
        let ns = current as NSString
        return whitespaceRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let videoPlatformMarkers = [
        "_哔哩哔哩_bilibili", "- bilibili", "- youtube", "youtube",
        "腾讯课堂", "网易云课堂", "coursera", "慕课网", "极客时间", "udemy", "vimeo", "知乎视频"
    ]

    public static func sameVideoPlatform(expected: String, live: String) -> Bool {
        let normExpected = normalize(expected).lowercased()
        let normLive = normalize(live).lowercased()
        guard !normExpected.isEmpty, !normLive.isEmpty else { return false }
        return videoPlatformMarkers.contains { marker in
            normExpected.contains(marker) && normLive.contains(marker)
        }
    }

    public static func matches(expected: String, live: String) -> Bool {
        let normExpected = normalize(expected)
        let normLive = normalize(live)
        if normExpected.isEmpty || normLive.isEmpty {
            return expected.trimmingCharacters(in: .whitespacesAndNewlines)
                == live.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normExpected == normLive
    }
}
