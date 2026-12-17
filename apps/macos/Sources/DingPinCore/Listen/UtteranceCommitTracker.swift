import Foundation

/// 每个说话人独立的持续转写断句状态机：
/// - 停顿 >= 1.4s 自动把实时草稿固化进历史记录（彻底解决 SFSpeechRecognizer 长期不给 isFinal 导致历史为空的问题）
/// - 长句带标点 >= 85 字自动切句落盘并记录前缀去重（绝不重复、绝不丢词）
/// - 合并已落盘历史与未定稿草稿，确保大模型每次都能看到 100% 完整上下文
public final class UtteranceCommitTracker: @unchecked Sendable {
    private struct ChannelBuffer {
        var activeText: String = ""
        var committedPrefixNormalized: String = ""
        var startedElapsed: TimeInterval = 0
        var lastChangedAt: Date = .distantPast
        var lastCommittedNormalized: String = ""
        var lastCommittedAt: Date = .distantPast
    }

    private let lock = NSLock()
    private var channels: [TranscriptSpeaker: ChannelBuffer] = [
        .window: ChannelBuffer(),
        .mic: ChannelBuffer()
    ]

    public init() {}

    /// 写入一段实时草稿（partial）；返回非空表示触发了长句自动切分落盘
    @discardableResult
    public func ingestPartial(
        speaker: TranscriptSpeaker,
        text: String,
        elapsedSeconds: TimeInterval,
        at now: Date = Date()
    ) -> TranscriptEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return lock.withLock {
            var buf = channels[speaker] ?? ChannelBuffer()
            let residual = stripCommittedPrefix(trimmed, prefixNormalized: buf.committedPrefixNormalized)
            let residualNorm = MicEchoGuard.normalizeText(residual)
            guard !residual.isEmpty, !residualNorm.isEmpty else {
                buf.activeText = ""
                channels[speaker] = buf
                return nil
            }

            // 若刚提交过完全相同的句意且未到 2.5s，忽略尾部余震回调
            if residualNorm == buf.lastCommittedNormalized && now.timeIntervalSince(buf.lastCommittedAt) < 2.5 {
                channels[speaker] = buf
                return nil
            }

            let prevNorm = MicEchoGuard.normalizeText(buf.activeText)
            if buf.activeText.isEmpty {
                buf.startedElapsed = elapsedSeconds
            }
            if prevNorm != residualNorm {
                buf.activeText = residual
                buf.lastChangedAt = now
            }

            // 长独白满 180 字且以句末标点结尾时，主动切段固化
            if residual.count >= 180 && Self.endsWithSentencePunctuation(residual) {
                let committed = TranscriptEntry(
                    timestamp: now,
                    elapsedSeconds: buf.startedElapsed,
                    speaker: speaker,
                    text: residual,
                    isFinal: true
                )
                buf.lastCommittedNormalized = residualNorm
                buf.lastCommittedAt = now
                buf.committedPrefixNormalized = MicEchoGuard.normalizeText(trimmed)
                buf.activeText = ""
                channels[speaker] = buf
                return committed
            }

            channels[speaker] = buf
            return nil
        }
    }

    /// 写入语音引擎主动定稿的 final 语句（如 SpeechAnalyzer / Cloud Whisper）
    public func ingestFinal(
        speaker: TranscriptSpeaker,
        text: String,
        elapsedSeconds: TimeInterval,
        at now: Date = Date()
    ) -> TranscriptEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return lock.withLock {
            var buf = channels[speaker] ?? ChannelBuffer()
            let residual = stripCommittedPrefix(trimmed, prefixNormalized: buf.committedPrefixNormalized)
            let residualNorm = MicEchoGuard.normalizeText(residual)
            let anchorElapsed = buf.activeText.isEmpty ? elapsedSeconds : buf.startedElapsed

            buf.activeText = ""
            buf.committedPrefixNormalized = ""

            guard !residual.isEmpty, !residualNorm.isEmpty else {
                channels[speaker] = buf
                return nil
            }
            if residualNorm == buf.lastCommittedNormalized && now.timeIntervalSince(buf.lastCommittedAt) < 2.5 {
                channels[speaker] = buf
                return nil
            }

            buf.lastCommittedNormalized = residualNorm
            buf.lastCommittedAt = now
            channels[speaker] = buf

            return TranscriptEntry(
                timestamp: now,
                elapsedSeconds: anchorElapsed,
                speaker: speaker,
                text: residual,
                isFinal: true
            )
        }
    }

    /// 检查停顿超过阈值（默认 1.4s）仍未提交的草稿，自动固化进历史记录
    public func flushTimedOutPartials(
        at now: Date = Date(),
        silenceCommitSeconds: TimeInterval = 1.4
    ) -> [(speaker: TranscriptSpeaker, entry: TranscriptEntry)] {
        lock.withLock {
            var results: [(TranscriptSpeaker, TranscriptEntry)] = []
            for speaker in [TranscriptSpeaker.window, TranscriptSpeaker.mic] {
                guard var buf = channels[speaker], !buf.activeText.isEmpty else { continue }
                guard now.timeIntervalSince(buf.lastChangedAt) >= silenceCommitSeconds else { continue }

                let committedText = buf.activeText.trimmingCharacters(in: .whitespacesAndNewlines)
                let committedNorm = MicEchoGuard.normalizeText(committedText)
                buf.activeText = ""

                guard !committedText.isEmpty, !committedNorm.isEmpty else {
                    channels[speaker] = buf
                    continue
                }
                if committedNorm == buf.lastCommittedNormalized && now.timeIntervalSince(buf.lastCommittedAt) < 2.5 {
                    channels[speaker] = buf
                    continue
                }

                buf.lastCommittedNormalized = committedNorm
                buf.lastCommittedAt = now
                buf.committedPrefixNormalized = buf.committedPrefixNormalized + committedNorm
                channels[speaker] = buf

                let entry = TranscriptEntry(
                    timestamp: now,
                    elapsedSeconds: buf.startedElapsed,
                    speaker: speaker,
                    text: committedText,
                    isFinal: true
                )
                results.append((speaker, entry))
            }
            return results
        }
    }

    /// 识别器新建轮次前清除旧前缀记录，避免下轮误裁
    public func markPipelineRotated(for speaker: TranscriptSpeaker) {
        lock.withLock {
            var buf = channels[speaker] ?? ChannelBuffer()
            buf.committedPrefixNormalized = ""
            buf.activeText = ""
            channels[speaker] = buf
        }
    }

    /// 提交并清空指定说话人当前的未定稿内容（适合长独白平滑换轮次，绝不丢字）
    public func flushChannel(_ speaker: TranscriptSpeaker, at now: Date = Date()) -> TranscriptEntry? {
        lock.withLock {
            guard var buf = channels[speaker], !buf.activeText.isEmpty else { return nil }
            let text = buf.activeText.trimmingCharacters(in: .whitespacesAndNewlines)
            let norm = MicEchoGuard.normalizeText(text)
            buf.activeText = ""
            buf.committedPrefixNormalized = ""
            guard !text.isEmpty, !norm.isEmpty else {
                channels[speaker] = buf
                return nil
            }
            if norm == buf.lastCommittedNormalized && now.timeIntervalSince(buf.lastCommittedAt) < 2.5 {
                channels[speaker] = buf
                return nil
            }
            buf.lastCommittedNormalized = norm
            buf.lastCommittedAt = now
            channels[speaker] = buf
            return TranscriptEntry(
                timestamp: now,
                elapsedSeconds: buf.startedElapsed,
                speaker: speaker,
                text: text,
                isFinal: true
            )
        }
    }

    /// 暂停或结束监听时把所有未定稿文字全部提交
    public func flushAll(at now: Date = Date()) -> [TranscriptEntry] {
        lock.withLock {
            var committed: [TranscriptEntry] = []
            for speaker in [TranscriptSpeaker.window, TranscriptSpeaker.mic] {
                guard var buf = channels[speaker], !buf.activeText.isEmpty else { continue }
                let text = buf.activeText.trimmingCharacters(in: .whitespacesAndNewlines)
                let norm = MicEchoGuard.normalizeText(text)
                buf.activeText = ""
                buf.committedPrefixNormalized = ""
                if !text.isEmpty && !norm.isEmpty && !(norm == buf.lastCommittedNormalized && now.timeIntervalSince(buf.lastCommittedAt) < 2.5) {
                    buf.lastCommittedNormalized = norm
                    buf.lastCommittedAt = now
                    committed.append(TranscriptEntry(
                        timestamp: now,
                        elapsedSeconds: buf.startedElapsed,
                        speaker: speaker,
                        text: text,
                        isFinal: true
                    ))
                }
                channels[speaker] = buf
            }
            return committed.sorted { $0.elapsedSeconds < $1.elapsedSeconds }
        }
    }

    public func currentPartial(for speaker: TranscriptSpeaker) -> TranscriptEntry? {
        lock.withLock {
            guard let buf = channels[speaker], !buf.activeText.isEmpty else { return nil }
            return TranscriptEntry(
                elapsedSeconds: buf.startedElapsed,
                speaker: speaker,
                text: buf.activeText,
                isFinal: false
            )
        }
    }

    public func reset() {
        lock.withLock {
            channels[.window] = ChannelBuffer()
            channels[.mic] = ChannelBuffer()
        }
    }

    /// 合并“已定稿历史 + 正在识别的双方草稿”，确保 AI 推理永远拿到完整连续上下文
    public static func mergedTranscriptsForContext(
        committed: [TranscriptEntry],
        activeWindowPartial: TranscriptEntry?,
        activeMicPartial: TranscriptEntry?
    ) -> [TranscriptEntry] {
        var all = committed
        if let w = activeWindowPartial, !w.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            all.append(w)
        }
        if let m = activeMicPartial, !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            all.append(m)
        }
        return all.sorted { lhs, rhs in
            if lhs.elapsedSeconds != rhs.elapsedSeconds {
                return lhs.elapsedSeconds < rhs.elapsedSeconds
            }
            return lhs.timestamp < rhs.timestamp
        }
    }

    private func stripCommittedPrefix(_ fullText: String, prefixNormalized: String) -> String {
        guard !prefixNormalized.isEmpty else { return fullText }
        var matchedNormCount = 0
        let targetNorm = prefixNormalized
        var cutIndex = fullText.startIndex

        for idx in fullText.indices {
            let ch = String(fullText[idx])
            let chNorm = MicEchoGuard.normalizeText(ch)
            guard !chNorm.isEmpty else {
                cutIndex = fullText.index(after: idx)
                continue
            }
            let remainingStart = targetNorm.index(targetNorm.startIndex, offsetBy: matchedNormCount, limitedBy: targetNorm.endIndex) ?? targetNorm.endIndex
            if remainingStart < targetNorm.endIndex && targetNorm[remainingStart...].hasPrefix(chNorm) {
                matchedNormCount += chNorm.count
                cutIndex = fullText.index(after: idx)
                if matchedNormCount >= targetNorm.count {
                    break
                }
            } else {
                // 前缀未完全对齐，直接保留全文防止误切
                return fullText
            }
        }

        if matchedNormCount < targetNorm.count {
            return fullText
        }
        var remainder = String(fullText[cutIndex...])
        let leadingTrimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        while let firstScalar = remainder.unicodeScalars.first, leadingTrimSet.contains(firstScalar) {
            remainder.removeFirst()
        }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return ["。", "！", "？", ".", "!", "?", "；", ";"].contains(last)
    }
}
