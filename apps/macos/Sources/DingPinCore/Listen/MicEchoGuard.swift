import Foundation

/// 双轨采集防回声与串音门控（声学 RMS + 文本相似度双重去重）
public final class MicEchoGuard: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        /// 判定窗口轨正在发声的最低 RMS
        public var windowActiveRMSThreshold: Float
        /// 麦克风明显强于窗口声音时允许破门覆盖（近讲压过外放）
        public var micOverrideRatio: Float
        /// 声学活跃回顾时间窗（秒）
        public var acousticLookbackSeconds: TimeInterval
        /// 文本回声去重时间窗（秒）
        public var textEchoLookbackSeconds: TimeInterval
        /// 二元组相似度阈值，超过则视为外放回声
        public var similarityThreshold: Double

        public init(
            windowActiveRMSThreshold: Float = 0.02,
            micOverrideRatio: Float = 2.2,
            acousticLookbackSeconds: TimeInterval = 0.65,
            textEchoLookbackSeconds: TimeInterval = 4.5,
            similarityThreshold: Double = 0.62
        ) {
            self.windowActiveRMSThreshold = windowActiveRMSThreshold
            self.micOverrideRatio = micOverrideRatio
            self.acousticLookbackSeconds = acousticLookbackSeconds
            self.textEchoLookbackSeconds = textEchoLookbackSeconds
            self.similarityThreshold = similarityThreshold
        }
    }

    private struct WindowUtterance {
        let timestamp: Date
        let normalizedText: String
    }

    private let lock = NSLock()
    private let config: Configuration
    private var lastWindowRMS: Float = 0
    private var lastWindowRMSDate: Date = .distantPast
    private var recentWindowUtterances: [WindowUtterance] = []

    public init(configuration: Configuration = Configuration()) {
        self.config = configuration
    }

    /// 记录窗口轨实时音量 RMS
    public func recordWindowRMS(_ rms: Float, at date: Date = Date()) {
        lock.withLock {
            if rms >= config.windowActiveRMSThreshold || date.timeIntervalSince(lastWindowRMSDate) > config.acousticLookbackSeconds {
                lastWindowRMS = rms
                lastWindowRMSDate = date
            } else {
                // 保持短窗口衰减记忆，防止词间停顿误放行尾部混响
                lastWindowRMS = max(rms, lastWindowRMS * 0.8)
            }
        }
    }

    /// 评估当前麦克风音频帧是否应进入语音识别（false 表示疑似外放回声压制）
    public func shouldForwardMicAudioFrame(micRMS: Float, at date: Date = Date()) -> Bool {
        lock.withLock {
            let age = date.timeIntervalSince(lastWindowRMSDate)
            guard age <= config.acousticLookbackSeconds, lastWindowRMS >= config.windowActiveRMSThreshold else {
                return true
            }
            // 若用户近讲音量显著压过外放回声，则保留人声打断权利
            return micRMS >= max(0.015, lastWindowRMS * config.micOverrideRatio)
        }
    }

    /// 记录窗口轨识别出的文字，用于文本侧外放回声比对
    public func recordWindowTranscript(_ text: String, at date: Date = Date()) {
        let normalized = Self.normalizeText(text)
        guard !normalized.isEmpty else { return }
        lock.withLock {
            pruneOldUtterances(before: date.addingTimeInterval(-config.textEchoLookbackSeconds))
            recentWindowUtterances.append(WindowUtterance(timestamp: date, normalizedText: normalized))
            if recentWindowUtterances.count > 40 {
                recentWindowUtterances.removeFirst(recentWindowUtterances.count - 40)
            }
        }
    }

    /// 评估麦克风识别文本是否为外放回声；true 表示合法的我方发言
    public func shouldAcceptMicTranscript(_ text: String, at date: Date = Date(), allowShortReply: Bool = false) -> Bool {
        let normalizedMic = Self.normalizeText(text)
        let shortReply = allowShortReply && ["好", "对", "行", "是", "不", "没", "能", "有", "要", "嗯"].contains(normalizedMic)
        guard normalizedMic.count >= 2 || shortReply else { return false }

        return lock.withLock {
            pruneOldUtterances(before: date.addingTimeInterval(-config.textEchoLookbackSeconds))
            for item in recentWindowUtterances {
                let win = item.normalizedText
                if win.isEmpty { continue }

                // 完全包含关系：外放被麦拾取出一部分或整句
                if normalizedMic.count >= 4 && (win.contains(normalizedMic) || normalizedMic.contains(win)) {
                    let shorter = min(win.count, normalizedMic.count)
                    let longer = max(win.count, normalizedMic.count)
                    if Double(shorter) / Double(longer) >= 0.45 {
                        return false
                    }
                }

                let sim = Self.bigramJaccardSimilarity(normalizedMic, win)
                if sim >= config.similarityThreshold {
                    return false
                }
            }
            return true
        }
    }

    public func reset() {
        lock.withLock {
            lastWindowRMS = 0
            lastWindowRMSDate = .distantPast
            recentWindowUtterances.removeAll()
        }
    }

    private func pruneOldUtterances(before cutoff: Date) {
        recentWindowUtterances.removeAll { $0.timestamp < cutoff }
    }

    /// 去除中英文标点与空白、统一小写，便于跨说话切片相似度比较
    public static func normalizeText(_ input: String) -> String {
        let lower = input.lowercased()
        let scalars = lower.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF)
                || (scalar.value >= 0x3400 && scalar.value <= 0x4DBF)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// 字符二元组 Jaccard 相似度，适合中英混排短句去重
    public static func bigramJaccardSimilarity(_ a: String, _ b: String) -> Double {
        let lhs = bigrams(a)
        let rhs = bigrams(b)
        if lhs.isEmpty || rhs.isEmpty {
            return a == b && !a.isEmpty ? 1.0 : 0.0
        }
        let intersection = lhs.intersection(rhs).count
        let union = lhs.union(rhs).count
        return union == 0 ? 0.0 : Double(intersection) / Double(union)
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else {
            return chars.isEmpty ? [] : [String(chars)]
        }
        var result: Set<String> = []
        result.reserveCapacity(chars.count - 1)
        for i in 0..<(chars.count - 1) {
            result.insert(String([chars[i], chars[i + 1]]))
        }
        return result
    }
}
