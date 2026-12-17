import Accelerate
import Foundation

/// 纯原生 Accelerate (`vDSP`) 声学特征提取器与在线轻量声纹聚类跟踪器（区分 `对方 A` / `对方 B`，并支持视听姓名绑定与手动改名）
public enum SpeakerDiarizer {
    private static let fftSize = 512
    private static let halfFFT = 256
    private static let log2N: vDSP_Length = 9

    /// 从 16kHz 单声道 Float32 音频中提取 16 维 L2 归一化声色特征（均值消元频段能量 + 谱质心 + 滚降 + 过零率 + F0 音高）
    public static func extractVoiceEmbedding(from samples: [Float], sampleRate: Double = 16_000) -> [Float]? {
        guard samples.count >= fftSize * 4 else { return nil }
        guard let fftSetup = vDSP_create_fftsetup(log2N, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let bandEdges = [2, 4, 7, 11, 16, 23, 33, 46, 64, 89, 123, 170, 240] // 12 log bands (~62Hz..7.5kHz)
        var featureSum = [Float](repeating: 0, count: 16)
        var voicedFrames = 0

        let hop = 256
        var frame = [Float](repeating: 0, count: fftSize)
        var realPart = [Float](repeating: 0, count: halfFFT)
        var imagPart = [Float](repeating: 0, count: halfFFT)
        var magnitudes = [Float](repeating: 0, count: halfFFT)

        var offset = 0
        while offset + fftSize <= samples.count {
            let slice = Array(samples[offset..<(offset + fftSize)])
            var meanSq: Float = 0
            vDSP_measqv(slice, 1, &meanSq, vDSP_Length(fftSize))
            let rms = sqrt(meanSq)

            if rms >= 0.008 {
                vDSP_vmul(slice, 1, window, 1, &frame, 1, vDSP_Length(fftSize))

                realPart.withUnsafeMutableBufferPointer { rBuf in
                    imagPart.withUnsafeMutableBufferPointer { iBuf in
                        var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                        frame.withUnsafeBufferPointer { fBuf in
                            fBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfFFT) { complexPtr in
                                vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(halfFFT))
                            }
                        }
                        vDSP_fft_zrip(fftSetup, &split, 1, log2N, FFTDirection(kFFTDirection_Forward))
                        vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(halfFFT))
                    }
                }

                // 12 维对数频带能量，减去本帧均值，抑制音量高低变化影响
                var bands = [Float](repeating: 0, count: 12)
                var bandMean: Float = 0
                for b in 0..<12 {
                    let lo = bandEdges[b]
                    let hi = bandEdges[b + 1]
                    var sum: Float = 0
                    for bin in lo..<hi {
                        sum += magnitudes[bin]
                    }
                    let val = log1p(sum / Float(max(1, hi - lo)))
                    bands[b] = val
                    bandMean += val
                }
                bandMean /= 12.0
                for b in 0..<12 {
                    featureSum[b] += (bands[b] - bandMean)
                }

                // 第 13 维：归一化频谱质心
                var totalMag: Float = 1e-6
                var weightedBin: Float = 0
                for bin in 2..<halfFFT {
                    totalMag += magnitudes[bin]
                    weightedBin += Float(bin) * magnitudes[bin]
                }
                let centroid = (weightedBin / totalMag) / Float(halfFFT)
                featureSum[12] += centroid * 2.5

                // 第 14 维：85% 能量滚降点
                let target85 = totalMag * 0.85
                var cum: Float = 0
                var rolloffBin = halfFFT - 1
                for bin in 2..<halfFFT {
                    cum += magnitudes[bin]
                    if cum >= target85 {
                        rolloffBin = bin
                        break
                    }
                }
                featureSum[13] += (Float(rolloffBin) / Float(halfFFT)) * 2.0

                // 第 15 维：过零率
                var zc = 0
                for i in 1..<fftSize {
                    if (slice[i] >= 0 && slice[i - 1] < 0) || (slice[i] < 0 && slice[i - 1] >= 0) {
                        zc += 1
                    }
                }
                featureSum[14] += Float(zc) / Float(fftSize) * 4.0

                // 第 16 维：自相关估计基频音高 F0 (75Hz .. 380Hz)
                let minLag = max(16, Int(sampleRate / 380.0))
                let maxLag = min(fftSize - 32, Int(sampleRate / 75.0))
                var zeroLag: Float = 1e-6
                for i in 0..<fftSize {
                    zeroLag += slice[i] * slice[i]
                }
                var bestCorr: Float = 0
                var bestLag = minLag
                if minLag < maxLag {
                    for lag in minLag...maxLag {
                        var corr: Float = 0
                        let n = fftSize - lag
                        for i in 0..<n {
                            corr += slice[i] * slice[i + lag]
                        }
                        let normCorr = corr / zeroLag
                        if normCorr > bestCorr {
                            bestCorr = normCorr
                            bestLag = lag
                        }
                    }
                }
                let pitchScore: Float = bestCorr >= 0.30
                    ? Float(bestLag - minLag) / Float(max(1, maxLag - minLag))
                    : 0.5
                featureSum[15] += pitchScore * 2.0

                voicedFrames += 1
            }
            offset += hop
        }

        guard voicedFrames >= 4 else { return nil }
        var averaged = featureSum.map { $0 / Float(voicedFrames) }
        var sqSum: Float = 0
        vDSP_svesq(averaged, 1, &sqSum, vDSP_Length(averaged.count))
        let norm = sqrt(sqSum)
        guard norm > 1e-5 else { return nil }
        var divisor = norm
        vDSP_vsdiv(averaged, 1, &divisor, &averaged, 1, vDSP_Length(averaged.count))
        return averaged
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        return dot
    }
}

/// 在线对方说话人追踪器：结合“会议画面正在讲话姓名 + Accelerate 本机声纹聚类”自动区分并命名发言人
public final class RemoteSpeakerTracker: @unchecked Sendable {
    public struct ResolvedSpeaker: Sendable, Equatable {
        public let clusterID: String
        public let displayName: String
        public let colorIndex: Int
    }

    private struct Cluster {
        let id: String
        let defaultName: String
        var visualName: String?
        var customName: String?
        var embedding: [Float]
        var colorIndex: Int

        var displayName: String {
            if let customName, !customName.isEmpty { return customName }
            if let visualName, !visualName.isEmpty { return visualName }
            return defaultName
        }
    }

    private let lock = NSLock()
    private var clusters: [Cluster] = []
    private var voicedBuffer: [Float] = []
    private var lastClusterID: String?
    private let similarityThreshold: Float
    private let neuralSimilarityThreshold: Float
    private let maxClusters: Int
    private var customEmbeddingExtractor: (@Sendable ([Float], Double) -> [Float]?)?

    public init(
        similarityThreshold: Float = 0.86,
        neuralSimilarityThreshold: Float = 0.52,
        maxClusters: Int = 6,
        customEmbeddingExtractor: (@Sendable ([Float], Double) -> [Float]?)? = nil
    ) {
        self.similarityThreshold = similarityThreshold
        self.neuralSimilarityThreshold = neuralSimilarityThreshold
        self.maxClusters = maxClusters
        self.customEmbeddingExtractor = customEmbeddingExtractor
    }

    /// 运行时注入或清除深度声纹提取器，未配置时自动回退至 Accelerate 16 维声学特征
    public func setCustomEmbeddingExtractor(_ extractor: (@Sendable ([Float], Double) -> [Float]?)?) {
        lock.withLock {
            customEmbeddingExtractor = extractor
        }
    }

    /// 持续写入对方窗的 16kHz 音频帧，保留最近 ~2.2 秒有声样本做当前说话人判定
    public func ingestWindowAudioSamples(_ samples: [Float], rms: Float) {
        guard rms >= 0.008, !samples.isEmpty else { return }
        lock.withLock {
            voicedBuffer.append(contentsOf: samples)
            let cap = 35_200
            if voicedBuffer.count > cap {
                voicedBuffer.removeFirst(voicedBuffer.count - cap)
            }
        }
    }

    /// 解析当前对方说话人（优先匹配画面真名 / 已改名，否则按声纹聚成 对方 A / 对方 B ...）
    public func resolveCurrentSpeaker(visualNameHint: String?) -> ResolvedSpeaker {
        let cleanVisual = visualNameHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validVisual = (cleanVisual?.isEmpty == false) ? cleanVisual : nil

        let (audioSnapshot, extractor) = lock.withLock { (voicedBuffer, customEmbeddingExtractor) }
        // CAM++ 需要至少半秒音频。短句先沿用最近的发言人，避免混入另一套特征、冲掉已命名的声纹。
        let embedding: [Float]?
        if let extractor {
            embedding = extractor(audioSnapshot, 16_000)
        } else {
            embedding = SpeakerDiarizer.extractVoiceEmbedding(from: audioSnapshot)
        }

        return lock.withLock {
            // 1. 若画面显示了已知说话人的名字，先定位该聚类并更新质心
            if let validVisual {
                if let idx = clusters.firstIndex(where: { $0.customName == validVisual || $0.visualName == validVisual }) {
                    if let embedding {
                        clusters[idx].embedding = blendNormalized(clusters[idx].embedding, embedding, alpha: 0.22)
                    }
                    lastClusterID = clusters[idx].id
                    let c = clusters[idx]
                    return ResolvedSpeaker(clusterID: c.id, displayName: c.displayName, colorIndex: c.colorIndex)
                }
            }

            // 2. 用声纹向量匹配已有聚类
            if let embedding {
                let isNeural = extractor != nil
                let baseThreshold = isNeural ? neuralSimilarityThreshold : similarityThreshold
                let relaxedThreshold: Float = isNeural ? max(0.38, neuralSimilarityThreshold - 0.10) : 0.72

                var bestIndex: Int?
                var bestSim: Float = -1
                for i in clusters.indices where clusters[i].embedding.count == embedding.count {
                    let sim = SpeakerDiarizer.cosineSimilarity(clusters[i].embedding, embedding)
                    if sim > bestSim {
                        bestSim = sim
                        bestIndex = i
                    }
                }

                let effectiveThreshold: Float = clusters.count >= maxClusters ? relaxedThreshold : baseThreshold
                if let bestIndex, bestSim >= effectiveThreshold {
                    clusters[bestIndex].embedding = blendNormalized(clusters[bestIndex].embedding, embedding, alpha: 0.22)
                    // 仅当聚类尚未被命名或 visualName 未被其他已知聚类占用时才绑定画面姓名
                    if let validVisual, clusters[bestIndex].customName == nil, clusters[bestIndex].visualName == nil {
                        clusters[bestIndex].visualName = validVisual
                    }
                    lastClusterID = clusters[bestIndex].id
                    let c = clusters[bestIndex]
                    return ResolvedSpeaker(clusterID: c.id, displayName: c.displayName, colorIndex: c.colorIndex)
                }

                // 画面或手动改名可能先于第一份有效声纹到达。
                if bestIndex == nil, let lastClusterID,
                   let idx = clusters.firstIndex(where: { $0.id == lastClusterID && $0.embedding.isEmpty }),
                   validVisual == nil || clusters[idx].visualName == nil {
                    clusters[idx].embedding = embedding
                    clusters[idx].visualName = validVisual ?? clusters[idx].visualName
                    let c = clusters[idx]
                    return ResolvedSpeaker(clusterID: c.id, displayName: c.displayName, colorIndex: c.colorIndex)
                }

                // 3. 发现新声音（或达到上限前创建新聚类）
                if clusters.count < maxClusters {
                    let newIdx = clusters.count
                    let id = "spk-\(newIdx + 1)"
                    let letter = String(UnicodeScalar(65 + newIdx) ?? "A")
                    let created = Cluster(
                        id: id,
                        defaultName: "对方 \(letter)",
                        visualName: validVisual,
                        customName: nil,
                        embedding: embedding,
                        colorIndex: newIdx
                    )
                    clusters.append(created)
                    lastClusterID = id
                    return ResolvedSpeaker(clusterID: id, displayName: created.displayName, colorIndex: created.colorIndex)
                } else if let bestIndex {
                    lastClusterID = clusters[bestIndex].id
                    let c = clusters[bestIndex]
                    return ResolvedSpeaker(clusterID: c.id, displayName: c.displayName, colorIndex: c.colorIndex)
                }
            }

            // 4. 音频尚短不足 0.15s 时复用最近活跃说话人或初始化第一位
            if let lastID = lastClusterID, let idx = clusters.firstIndex(where: { $0.id == lastID }) {
                if let validVisual, clusters[idx].customName == nil, clusters[idx].visualName == nil {
                    clusters[idx].visualName = validVisual
                }
                let c = clusters[idx]
                return ResolvedSpeaker(clusterID: c.id, displayName: c.displayName, colorIndex: c.colorIndex)
            }

            if let validVisual {
                if clusters.isEmpty {
                    let created = Cluster(
                        id: "spk-1",
                        defaultName: "对方 A",
                        visualName: validVisual,
                        customName: nil,
                        embedding: [],
                        colorIndex: 0
                    )
                    clusters.append(created)
                    lastClusterID = created.id
                    return ResolvedSpeaker(clusterID: created.id, displayName: created.displayName, colorIndex: 0)
                }
                return ResolvedSpeaker(clusterID: "spk-1", displayName: validVisual, colorIndex: 0)
            }

            return ResolvedSpeaker(clusterID: "spk-1", displayName: "对方", colorIndex: 0)
        }
    }

    /// 用户一键改名后，后续相同声纹自动沿用该真实姓名，不再被画面猜测覆盖
    public func renameCluster(clusterID: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            if let idx = clusters.firstIndex(where: { $0.id == clusterID }) {
                clusters[idx].customName = trimmed
            } else {
                clusters.append(Cluster(
                    id: clusterID,
                    defaultName: trimmed,
                    visualName: nil,
                    customName: trimmed,
                    embedding: [],
                    colorIndex: clusters.count
                ))
            }
        }
    }

    public func colorIndex(for clusterID: String?) -> Int {
        guard let clusterID else { return 0 }
        return lock.withLock {
            clusters.first(where: { $0.id == clusterID })?.colorIndex ?? Self.fallbackColorIndex(for: clusterID)
        }
    }

    public static func fallbackColorIndex(for clusterID: String?) -> Int {
        guard let clusterID else { return 0 }
        if clusterID.hasPrefix("spk-"), let num = Int(clusterID.dropFirst(4)), num >= 1 {
            return (num - 1) % 6
        }
        return abs(clusterID.hashValue) % 6
    }

    public func reset() {
        lock.withLock {
            clusters.removeAll()
            voicedBuffer.removeAll()
            lastClusterID = nil
        }
    }

    private func blendNormalized(_ old: [Float], _ new: [Float], alpha: Float) -> [Float] {
        guard old.count == new.count, !old.isEmpty else { return new }
        var out = [Float](repeating: 0, count: old.count)
        let keep = 1.0 - alpha
        for i in 0..<old.count {
            out[i] = old[i] * keep + new[i] * alpha
        }
        var sq: Float = 0
        for v in out { sq += v * v }
        let norm = sqrt(sq)
        if norm > 1e-5 {
            for i in 0..<out.count { out[i] /= norm }
        }
        return out
    }
}
