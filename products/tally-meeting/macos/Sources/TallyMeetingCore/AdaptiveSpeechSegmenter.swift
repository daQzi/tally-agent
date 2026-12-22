import Foundation

/// 自适应语音分段器与重叠文本去重工具：
/// - 基于 EMA 动态估计背景噪声底，替代固定 RMS 阈值，提升小音量网页音频检出率；
/// - 停顿达到 `silenceCommitDuration` 时自然句末切分；
/// - 连续说话达 `softMaxDuration`（默认 15s）后优先寻找 >= 220ms 的短气口谷点切分，
///   最迟在 `hardMaxDuration`（默认 20s）处选取尾部最低能量谷点并保留 350ms 重叠缓冲，避免词句腰斩。
public final class AdaptiveSpeechSegmenter: @unchecked Sendable {
    public struct SegmentOutput: Sendable {
        public let samples: [Float]
        public let startElapsed: TimeInterval
        public let isForcedContinuation: Bool

        public init(samples: [Float], startElapsed: TimeInterval, isForcedContinuation: Bool) {
            self.samples = samples
            self.startElapsed = startElapsed
            self.isForcedContinuation = isForcedContinuation
        }
    }

    public let sampleRate: Int
    public let silenceCommitDuration: TimeInterval
    public let softMaxDuration: TimeInterval
    public let hardMaxDuration: TimeInterval
    public let shortPauseDuration: TimeInterval
    public let minSegmentSamples: Int
    public let preRollSamples: Int
    public let overlapSamples: Int

    private let lock = NSLock()
    private var samples: [Float] = []
    private var preRoll: [Float] = []
    private var speechActive = false
    private var segmentStartElapsed: TimeInterval = 0
    private var lastLoudElapsed: TimeInterval = 0
    private var consecutiveQuietSamples = 0
    private var noiseFloor: Float = 0.0025
    private var nextIsForcedContinuation = false

    public init(
        sampleRate: Int = 16_000,
        silenceCommitDuration: TimeInterval = 0.95,
        softMaxDuration: TimeInterval = 15.0,
        hardMaxDuration: TimeInterval = 20.0,
        shortPauseDuration: TimeInterval = 0.22,
        minSegmentDuration: TimeInterval = 0.40,
        preRollDuration: TimeInterval = 0.35,
        overlapDuration: TimeInterval = 0.35
    ) {
        self.sampleRate = max(8_000, sampleRate)
        self.silenceCommitDuration = max(0.35, silenceCommitDuration)
        self.softMaxDuration = max(4.0, softMaxDuration)
        self.hardMaxDuration = max(self.softMaxDuration + 1.0, hardMaxDuration)
        self.shortPauseDuration = max(0.10, shortPauseDuration)
        self.minSegmentSamples = Int(Double(self.sampleRate) * max(0.20, minSegmentDuration))
        self.preRollSamples = Int(Double(self.sampleRate) * max(0.10, preRollDuration))
        self.overlapSamples = Int(Double(self.sampleRate) * max(0.10, overlapDuration))
    }

    public var currentNoiseFloor: Float {
        lock.withLock { noiseFloor }
    }

    public var currentActivationThreshold: Float {
        lock.withLock { activationThresholdLocked() }
    }

    public func reset() {
        lock.withLock {
            samples.removeAll()
            preRoll.removeAll()
            speechActive = false
            segmentStartElapsed = 0
            lastLoudElapsed = 0
            consecutiveQuietSamples = 0
            noiseFloor = 0.0025
            nextIsForcedContinuation = false
        }
    }

    /// 喂入一帧单声道 16kHz 音频及 RMS；若命中连续说话软/硬上限切分点则返回待推理音频段
    public func appendChunk(samples incoming: [Float], rms: Float, atElapsed elapsed: TimeInterval) -> SegmentOutput? {
        guard !incoming.isEmpty else { return nil }

        return lock.withLock {
            let activateThresh = activationThresholdLocked()
            let holdThresh = max(0.0032, activateThresh * 0.72)

            if !speechActive {
                if rms < max(0.022, noiseFloor * 3.5) {
                    noiseFloor = Self.clampedNoiseFloor(noiseFloor * 0.90 + rms * 0.10)
                }
                if rms >= activateThresh {
                    speechActive = true
                    let preRollDur = Double(preRoll.count) / Double(sampleRate)
                    segmentStartElapsed = max(0, elapsed - preRollDur)
                    self.samples.append(contentsOf: preRoll)
                    preRoll.removeAll()
                    self.samples.append(contentsOf: incoming)
                    lastLoudElapsed = elapsed
                    consecutiveQuietSamples = 0
                } else {
                    preRoll.append(contentsOf: incoming)
                    if preRoll.count > preRollSamples {
                        preRoll.removeFirst(preRoll.count - preRollSamples)
                    }
                }
            } else {
                self.samples.append(contentsOf: incoming)
                if rms >= holdThresh {
                    lastLoudElapsed = elapsed
                    consecutiveQuietSamples = 0
                } else {
                    consecutiveQuietSamples += incoming.count
                    if rms < max(0.018, noiseFloor * 2.5) {
                        noiseFloor = Self.clampedNoiseFloor(noiseFloor * 0.95 + rms * 0.05)
                    }
                }
            }

            guard speechActive else { return nil }

            let softMaxSamples = Int(Double(sampleRate) * softMaxDuration)
            let hardMaxSamples = Int(Double(sampleRate) * hardMaxDuration)
            let shortPauseSamples = Int(Double(sampleRate) * shortPauseDuration)

            if self.samples.count >= softMaxSamples && consecutiveQuietSamples >= shortPauseSamples {
                return cutContinuousSegmentLocked(searchWindowSeconds: 0.45, atElapsed: elapsed)
            }

            if self.samples.count >= hardMaxSamples {
                return cutContinuousSegmentLocked(searchWindowSeconds: 1.5, atElapsed: elapsed)
            }

            return nil
        }
    }

    /// 定时检查是否达到句末自然停顿阈值，若是则输出完整句段
    public func flushIfIdle(atElapsed elapsed: TimeInterval) -> SegmentOutput? {
        lock.withLock {
            guard speechActive else { return nil }
            guard elapsed - lastLoudElapsed >= silenceCommitDuration else { return nil }
            return flushCurrentLocked(forceMinLengthCheck: true)
        }
    }

    /// 只读快照；预览不切开原句，也不改变下次切分的边界。已在停顿时直接等定稿。
    public func previewIfSpeaking(after duration: TimeInterval, atElapsed elapsed: TimeInterval) -> SegmentOutput? {
        lock.withLock {
            guard speechActive, elapsed - lastLoudElapsed < 0.15,
                  Double(samples.count) >= duration * Double(sampleRate) else { return nil }
            return SegmentOutput(samples: samples, startElapsed: segmentStartElapsed, isForcedContinuation: nextIsForcedContinuation)
        }
    }

    /// 停止监听时强制冲刷剩余语音缓冲
    public func flushAll() -> SegmentOutput? {
        lock.withLock {
            guard speechActive else { return nil }
            return flushCurrentLocked(forceMinLengthCheck: true)
        }
    }

    // MARK: - Overlap / Transcript Stitching Helpers

    /// 将当前分段文本拼接到前文之后：
    /// - 自动去除切分重叠导致的 2~16 字符/单词首尾重复；
    /// - 智能在中英文/英文单词之间保留必要空格。
    public static func mergeTranscriptOverlap(
        previous: String,
        incoming: String
    ) -> (combined: String, appendedSuffix: String) {
        let prevTrimmed = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let inTrimmed = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inTrimmed.isEmpty else {
            return (prevTrimmed, "")
        }
        guard !prevTrimmed.isEmpty else {
            return (inTrimmed, inTrimmed)
        }

        let trimmedIncoming = stripBoundaryOverlap(previous: prevTrimmed, incoming: inTrimmed)
        guard !trimmedIncoming.isEmpty else {
            return (prevTrimmed, "")
        }

        let separator = needsSpaceBetween(previous: prevTrimmed, next: trimmedIncoming) ? " " : ""
        return (prevTrimmed + separator + trimmedIncoming, trimmedIncoming)
    }

    /// 判定是否可将紧邻的同说话人转写条目合并为同一连续气泡（返回拼接后的文本；不可合并返回 nil）
    public static func mergedConsecutiveBubbleText(
        last: TranscriptEntry,
        lastUpdatedAt: Date,
        incoming: TranscriptEntry,
        now: Date,
        latestCardCreatedAt: Date?,
        maxGapSeconds: TimeInterval = 18.0,
        maxMergedLength: Int = 600
    ) -> String? {
        guard incoming.speaker != .note, last.speaker == incoming.speaker else {
            return nil
        }
        if last.speaker == .window && last.speakerClusterID != incoming.speakerClusterID {
            return nil
        }
        if let latestCardCreatedAt, latestCardCreatedAt > last.timestamp {
            return nil
        }
        guard now.timeIntervalSince(lastUpdatedAt) <= maxGapSeconds else {
            return nil
        }

        let stitched = mergeTranscriptOverlap(previous: last.text, incoming: incoming.text).combined
        guard !stitched.isEmpty else { return nil }
        if stitched.count > maxMergedLength {
            // 超过阈值时，若上段已以句末标点结尾则另起一段，避免超大单气泡难以定位
            let tails: [Character] = ["。", "！", "？", ".", "!", "?"]
            if let lastChar = last.text.trimmingCharacters(in: .whitespacesAndNewlines).last,
               tails.contains(lastChar) {
                return nil
            }
        }
        return stitched
    }

    /// 供云端 Whisper `prompt` 参数拼接自定义词典与前一段末尾约 30 字上下文
    public static func buildContextualPrompt(dictionaryHint: String, previousTail: String, maxTailChars: Int = 30) -> String {
        let dict = dictionaryHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(previousTail.trimmingCharacters(in: .whitespacesAndNewlines).suffix(max(0, maxTailChars)))
        if !dict.isEmpty && !tail.isEmpty {
            return "\(dict)\n\(tail)"
        }
        return tail.isEmpty ? dict : tail
    }

    private static func stripBoundaryOverlap(previous: String, incoming: String) -> String {
        let trailingPunct = CharacterSet(charactersIn: "。，、！？；：.,!?;: \t\n")
        let prevCore = previous.trimmingCharacters(in: trailingPunct)
        let maxSearch = min(18, prevCore.count, incoming.count)
        guard maxSearch >= 2 else { return incoming }

        let prevChars = Array(prevCore.suffix(maxSearch))
        let inChars = Array(incoming)

        var bestMatchLen = 0
        for len in stride(from: maxSearch, through: 2, by: -1) {
            let suffixSlice = String(prevChars.suffix(len)).lowercased()
            let prefixSlice = String(inChars.prefix(len)).lowercased()
            if suffixSlice == prefixSlice {
                let containsCJK = suffixSlice.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
                if containsCJK || len >= 4 {
                    bestMatchLen = len
                    break
                }
            }
        }

        guard bestMatchLen > 0 else { return incoming }
        let remainder = String(inChars.dropFirst(bestMatchLen))
            .trimmingCharacters(in: CharacterSet(charactersIn: "，、；：,; \t\n"))
        return remainder
    }

    private static func needsSpaceBetween(previous: String, next: String) -> Bool {
        guard let last = previous.unicodeScalars.last,
              let first = next.unicodeScalars.first else { return false }
        let isLatinAlphaNum: (UnicodeScalar) -> Bool = { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        }
        return isLatinAlphaNum(last) && isLatinAlphaNum(first)
    }

    // MARK: - Private Locked Helpers

    private func activationThresholdLocked() -> Float {
        max(0.0045, min(0.035, noiseFloor * 2.8))
    }

    private static func clampedNoiseFloor(_ value: Float) -> Float {
        min(max(value, 0.0012), 0.015)
    }

    private func flushCurrentLocked(forceMinLengthCheck: Bool) -> SegmentOutput? {
        let captured = samples
        let elapsed = segmentStartElapsed
        let isCont = nextIsForcedContinuation
        samples.removeAll()
        speechActive = false
        consecutiveQuietSamples = 0
        nextIsForcedContinuation = false
        if forceMinLengthCheck && captured.count < minSegmentSamples {
            return nil
        }
        return SegmentOutput(samples: captured, startElapsed: elapsed, isForcedContinuation: isCont)
    }

    private func cutContinuousSegmentLocked(searchWindowSeconds: TimeInterval, atElapsed elapsed: TimeInterval) -> SegmentOutput? {
        let totalCount = samples.count
        let minCut = max(minSegmentSamples, totalCount / 2)
        guard totalCount > minCut else {
            return flushCurrentLocked(forceMinLengthCheck: true)
        }

        let searchCount = min(totalCount - minCut, Int(Double(sampleRate) * searchWindowSeconds))
        let searchStart = max(minCut, totalCount - searchCount)
        let cutIndex = findLowestEnergyValleyIndexLocked(from: searchStart, to: totalCount)

        let emitted = Array(samples[0..<cutIndex])
        let emitElapsed = segmentStartElapsed
        let isCont = nextIsForcedContinuation

        let retainStart = max(0, cutIndex - overlapSamples)
        let retained = Array(samples[retainStart..<totalCount])
        let emittedDuration = Double(cutIndex - retainStart) / Double(sampleRate)

        samples = retained
        segmentStartElapsed = max(0, elapsed - Double(retained.count) / Double(sampleRate))
        if segmentStartElapsed < emitElapsed {
            segmentStartElapsed = emitElapsed + max(0.1, emittedDuration)
        }
        speechActive = !retained.isEmpty
        consecutiveQuietSamples = 0
        nextIsForcedContinuation = true

        guard emitted.count >= minSegmentSamples else { return nil }
        return SegmentOutput(samples: emitted, startElapsed: emitElapsed, isForcedContinuation: isCont)
    }

    private func findLowestEnergyValleyIndexLocked(from startIndex: Int, to endIndex: Int) -> Int {
        let windowSize = max(400, Int(Double(sampleRate) * 0.10)) // 100ms 窗口
        let stepSize = max(200, windowSize / 2)                   // 50ms 步进
        guard endIndex - startIndex >= windowSize else {
            return max(startIndex, endIndex - min(overlapSamples / 2, (endIndex - startIndex) / 2))
        }

        var bestMidpoint = endIndex - windowSize / 2
        var bestEnergy = Float.greatestFiniteMagnitude
        var idx = startIndex
        while idx + windowSize <= endIndex {
            var sumSq: Float = 0
            for j in idx..<(idx + windowSize) {
                let s = samples[j]
                sumSq += s * s
            }
            if sumSq < bestEnergy {
                bestEnergy = sumSq
                bestMidpoint = idx + windowSize / 2
            }
            idx += stepSize
        }
        return bestMidpoint
    }
}
