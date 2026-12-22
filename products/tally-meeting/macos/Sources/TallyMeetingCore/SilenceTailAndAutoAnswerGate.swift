import Foundation

/// 自动接话决策结果
public enum AutoAnswerDecision: Sendable, Equatable {
    case trigger(reason: AutoAnswerTriggerReason, promptText: String)
    case ignore(reason: String)
}

/// 停顿句尾检测 + 屏幕报错触发 + 防打断冷却闸门
public final class AutoAnswerGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingUtterance: String = ""
    private var lastSpeechActivityAt: Date = .distantPast
    private var lastTriggeredNormalizedPrompt: String = ""
    private var lastTriggeredAt: Date = .distantPast
    private var lastScreenErrorFingerprint: String = ""
    private var pendingAlreadyEvaluated: Bool = false

    public init() {}

    /// 收到新的窗口语音文本（partial 或 final）时更新活跃时间
    public func ingestWindowSpeech(_ text: String, isFinal: Bool, at date: Date = Date()) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            pendingUtterance = trimmed
            lastSpeechActivityAt = date
            pendingAlreadyEvaluated = false
            _ = isFinal
        }
    }

    /// 定时器轮询或流末尾检查是否满足停顿自动接话条件
    public func evaluateSilenceTail(
        at now: Date,
        silenceTailDuration: TimeInterval,
        cooldownSeconds: TimeInterval,
        autoAnswerEnabled: Bool,
        isStreaming: Bool,
        customKeywords: [String]
    ) -> AutoAnswerDecision {
        lock.withLock {
            guard autoAnswerEnabled else {
                return .ignore(reason: "自动接话已关闭")
            }
            guard !isStreaming else {
                return .ignore(reason: "正在生成回答")
            }
            guard !pendingAlreadyEvaluated, !pendingUtterance.isEmpty else {
                return .ignore(reason: "无待判定语句")
            }
            let elapsedSinceSpeech = now.timeIntervalSince(lastSpeechActivityAt)
            guard elapsedSinceSpeech >= silenceTailDuration else {
                return .ignore(reason: "停顿时间未满")
            }
            let elapsedSinceLastTrigger = now.timeIntervalSince(lastTriggeredAt)
            guard elapsedSinceLastTrigger >= cooldownSeconds else {
                return .ignore(reason: "冷却期内")
            }

            let candidate = pendingUtterance
            let normalized = MicEchoGuard.normalizeText(candidate)
            if normalized.count < 4 {
                pendingAlreadyEvaluated = true
                return .ignore(reason: "语句过短")
            }
            if !lastTriggeredNormalizedPrompt.isEmpty && normalized == lastTriggeredNormalizedPrompt {
                pendingAlreadyEvaluated = true
                return .ignore(reason: "重复问题已跳过")
            }

            let matchedKeyword = Self.containsCustomKeyword(candidate, keywords: customKeywords)
            let looksLikeQuestion = Self.looksLikeQuestionOrRequest(candidate)
            guard matchedKeyword || looksLikeQuestion else {
                pendingAlreadyEvaluated = true
                return .ignore(reason: "非问句或关键词")
            }

            let reason: AutoAnswerTriggerReason = matchedKeyword && !looksLikeQuestion ? .customKeyword : .silenceQuestion
            pendingAlreadyEvaluated = true
            lastTriggeredAt = now
            lastTriggeredNormalizedPrompt = normalized
            return .trigger(reason: reason, promptText: candidate)
        }
    }

    /// 检查屏幕 OCR 新增报错是否需要自动副驾诊断
    public func evaluateScreenOCR(
        _ ocrText: String,
        at now: Date,
        cooldownSeconds: TimeInterval,
        autoAnswerEnabled: Bool,
        isStreaming: Bool
    ) -> AutoAnswerDecision {
        let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.looksLikeScreenError(trimmed) else {
            return .ignore(reason: "未检测到屏幕报错")
        }

        return lock.withLock {
            guard autoAnswerEnabled else {
                return .ignore(reason: "自动接话已关闭")
            }
            guard !isStreaming else {
                return .ignore(reason: "正在生成回答")
            }
            let fingerprint = String(MicEchoGuard.normalizeText(trimmed).prefix(120))
            guard !fingerprint.isEmpty, fingerprint != lastScreenErrorFingerprint else {
                return .ignore(reason: "同类画面报错已提示")
            }
            guard now.timeIntervalSince(lastTriggeredAt) >= cooldownSeconds else {
                return .ignore(reason: "冷却期内")
            }

            lastScreenErrorFingerprint = fingerprint
            lastTriggeredAt = now
            return .trigger(reason: .screenError, promptText: "屏幕上出现新的异常或报错信息，请结合最近对话分析根因并给出解决建议。")
        }
    }

    /// 手动触发时更新冷却锚点，防止紧接着又自动重复作答
    public func markManualTrigger(promptText: String, at now: Date = Date()) {
        lock.withLock {
            lastTriggeredAt = now
            lastTriggeredNormalizedPrompt = MicEchoGuard.normalizeText(promptText)
            pendingAlreadyEvaluated = true
        }
    }

    public func reset() {
        lock.withLock {
            pendingUtterance = ""
            lastSpeechActivityAt = .distantPast
            lastTriggeredNormalizedPrompt = ""
            lastTriggeredAt = .distantPast
            lastScreenErrorFingerprint = ""
            pendingAlreadyEvaluated = false
        }
    }

    public static func looksLikeQuestionOrRequest(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") {
            return true
        }
        let lower = trimmed.lowercased()
        let cues = [
            "吗？", "呢？", "可以吗", "好吗", "行吗", "对吗", "是吗",
            "怎么", "如何", "为什么", "为何", "什么是", "哪个", "哪些",
            "区别", "原理", "优缺点", "怎么看", "介绍一下", "讲一下", "说说看",
            "能否", "是不是", "对不对", "有没有",
            "how ", "what ", "why ", "when ", "where ", "which ", "explain", "tell me", "could you", "can you"
        ]
        if cues.contains(where: { lower.contains($0) }) {
            return true
        }
        return trimmed.hasSuffix("吗") || trimmed.hasSuffix("？") || trimmed.hasSuffix("?")
    }

    public static func containsCustomKeyword(_ text: String, keywords: [String]) -> Bool {
        let lower = text.lowercased()
        return keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .contains { lower.contains($0) }
    }

    public static func looksLikeScreenError(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "fatal error", "unhandled exception", "traceback", "panic:", "segfault",
            "command failed", "build failed", "compilation failed", "exit code",
            "编译失败", "运行报错", "崩溃", "异常堆栈", "连接超时", "permission denied"
        ]
        return markers.contains { lower.contains($0) }
    }
}
