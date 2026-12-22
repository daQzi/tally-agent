@preconcurrency import AVFoundation
import CoreMedia
import TallyMeetingCore
import TallySharedUI
import Foundation
@preconcurrency import Speech

/// 三层连续语音转写引擎（根治 60 秒断流、无历史记录与准确率问题）：
/// - Tier A（可选）：BYO 云端 Whisper / SenseVoice 高精度分段识别；
/// - Tier B（macOS 26+ 优先）：Apple `SpeechAnalyzer + SpeechTranscriber`（无时间上限、端侧高精度、自动断句定稿）；
/// - Tier C（兼容与即时兜底）：带 `generationID` 代数防冲突锁 + `1.4s` 静音自动定稿的连续 `SFSpeechRecognizer`。
public final class SpeechTranscriptionService: @unchecked Sendable {
    private final class LegacyPipeline {
        let speaker: TranscriptSpeaker
        var generation: UInt64 = 0
        var recognizer: SFSpeechRecognizer?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var startedAt: Date = Date()
        var isRunning: Bool = false

        init(speaker: TranscriptSpeaker) {
            self.speaker = speaker
        }
    }

    private final class ModernAnalyzerSlot: @unchecked Sendable {
        var continuationBox: (any Sendable)?
        var converter: AVAudioConverter?
        var converterSourceFormat: AVAudioFormat?
        var targetFormat: AVAudioFormat?
        var readerTask: Task<Void, Never>?
        var analyzerBox: AnyObject?
        var isRunning: Bool = false
    }

    private let lock = NSLock()
    private let echoGuard: MicEchoGuard
    private let commitTracker: UtteranceCommitTracker
    private let cloudWhisper = CloudWhisperSTTService()
    private let localONNX = LocalONNXSTTService()

    private var sessionStartedAt: Date = Date()
    private var locale: Locale = Locale(identifier: "zh-CN")
    private var contextualStrings: [String] = []
    private var activeEngineKind: ListenSTTEngineKind = .appleNative
    private var micEnabled: Bool = false
    private var isActive: Bool = false
    private var isUsingModernAnalyzer = false

    private var legacyWindow = LegacyPipeline(speaker: .window)
    private var legacyMic = LegacyPipeline(speaker: .mic)

    private var modernWindowSlot = ModernAnalyzerSlot()
    private var modernMicSlot = ModernAnalyzerSlot()

    private var maintenanceTimer: DispatchSourceTimer?

    public var onTranscriptCommitted: (@MainActor @Sendable (TranscriptEntry) -> Void)?
    public var onPartialChanged: (@Sendable (TranscriptSpeaker, TranscriptEntry?) -> Void)?
    public var onAudioLevel: (@Sendable (TranscriptSpeaker, Float) -> Void)?
    public var onEngineStatusChanged: (@Sendable (String) -> Void)?
    public var onErrorMessage: (@Sendable (String) -> Void)?

    public struct ModernSTTAssetStatus: Sendable, Equatable {
        public let code: String
        public let summary: String
        public let canDownload: Bool
        public let isInstalled: Bool

        public init(code: String, summary: String, canDownload: Bool, isInstalled: Bool) {
            self.code = code
            self.summary = summary
            self.canDownload = canDownload
            self.isInstalled = isInstalled
        }
    }

    /// 将设置页语种标识（含 `"auto"`）映射为 Apple Speech (`SpeechTranscriber` / `SFSpeechRecognizer`) 可识别的合法单语 `Locale`
    public static func resolveAppleSpeechLocale(for identifier: String) -> Locale {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
            if preferred.hasPrefix("en") { return Locale(identifier: "en-US") }
            if preferred.hasPrefix("ja") { return Locale(identifier: "ja-JP") }
            if preferred.hasPrefix("ko") { return Locale(identifier: "ko-KR") }
            return Locale(identifier: "zh-CN")
        }
        return Locale(identifier: trimmed)
    }

    public static func inspectModernAnalyzerStatus(localeIdentifier: String) async -> ModernSTTAssetStatus {
        let isAuto = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "auto"
        let targetLocale = resolveAppleSpeechLocale(for: localeIdentifier)
        func appendingAutoNote(_ base: String, matchedLocale: Locale) -> String {
            guard isAuto else { return base }
            return base + "（Apple 原生仅支持单语种，当前按 \(matchedLocale.identifier) 运行；中英双语推荐切至「本机离线 → SenseVoice」）"
        }

        guard #available(macOS 26.0, *) else {
            return ModernSTTAssetStatus(
                code: "legacy",
                summary: appendingAutoNote("当前系统为 macOS 15（使用连续语音识别；升级 macOS 26 可启用 SpeechAnalyzer，或选用下方云端 Whisper/SenseVoice）", matchedLocale: targetLocale),
                canDownload: false,
                isInstalled: false
            )
        }

        guard SpeechTranscriber.isAvailable else {
            return ModernSTTAssetStatus(
                code: "unavailable",
                summary: appendingAutoNote("当前设备暂不支持 Apple SpeechAnalyzer，请改用下方云端 Whisper/SenseVoice", matchedLocale: targetLocale),
                canDownload: false,
                isInstalled: false
            )
        }

        let matched = await SpeechTranscriber.supportedLocale(equivalentTo: targetLocale) ?? targetLocale
        let probe = SpeechTranscriber(locale: matched, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [probe])

        switch status {
        case .installed:
            return ModernSTTAssetStatus(
                code: "installed",
                summary: appendingAutoNote("已就绪：Apple SpeechAnalyzer 高精度端侧语音包（\(matched.identifier)）", matchedLocale: matched),
                canDownload: false,
                isInstalled: true
            )
        case .supported:
            return ModernSTTAssetStatus(
                code: "supported",
                summary: appendingAutoNote("可安装系统高精度 SpeechAnalyzer 端侧语音包（\(matched.identifier)），建议点击下载以显著提升准确率", matchedLocale: matched),
                canDownload: true,
                isInstalled: false
            )
        case .downloading:
            return ModernSTTAssetStatus(
                code: "downloading",
                summary: appendingAutoNote("正在后台下载 Apple SpeechAnalyzer 高精度语音包（\(matched.identifier)）…", matchedLocale: matched),
                canDownload: false,
                isInstalled: false
            )
        case .unsupported:
            return ModernSTTAssetStatus(
                code: "unsupported",
                summary: appendingAutoNote("当前语种（\(matched.identifier)）暂不支持端侧 SpeechAnalyzer，将自动使用连续识别或可选云端 STT", matchedLocale: matched),
                canDownload: false,
                isInstalled: false
            )
        @unknown default:
            return ModernSTTAssetStatus(
                code: "unknown",
                summary: appendingAutoNote("未知语音包状态，可直接使用或切换云端 Whisper/SenseVoice", matchedLocale: matched),
                canDownload: false,
                isInstalled: false
            )
        }
    }

    public static func downloadModernAnalyzerAsset(localeIdentifier: String) async -> (ok: Bool, message: String) {
        guard #available(macOS 26.0, *) else {
            return (false, "需要 macOS 26 及以上系统")
        }
        guard SpeechTranscriber.isAvailable else {
            return (false, "当前设备不支持 Apple SpeechAnalyzer")
        }

        let targetLocale = resolveAppleSpeechLocale(for: localeIdentifier)
        let matched = await SpeechTranscriber.supportedLocale(equivalentTo: targetLocale) ?? targetLocale
        let probe = SpeechTranscriber(locale: matched, preset: .progressiveTranscription)

        do {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                try await req.downloadAndInstall()
                return (true, "高精度端侧语音包安装完成，下次开始听窗将自动启用")
            }
            let current = await AssetInventory.status(forModules: [probe])
            if current == .installed {
                return (true, "高精度端侧语音包已处于安装完成状态")
            }
            return (false, "未能创建语音包下载请求，请检查网络后重试")
        } catch {
            return (false, "下载语音包失败：\(error.localizedDescription)")
        }
    }

    public init(echoGuard: MicEchoGuard = MicEchoGuard(), commitTracker: UtteranceCommitTracker = UtteranceCommitTracker()) {
        self.echoGuard = echoGuard
        self.commitTracker = commitTracker
    }

    public func start(
        config: ListenSettingsConfig,
        apiKey: String,
        enableMicrophone: Bool,
        contextualStrings: [String]
    ) async throws {
        await stop()

        let cleanedTerms = contextualStrings
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let targetLocale = Self.resolveAppleSpeechLocale(for: config.speechLocaleIdentifier)

        lock.withLock {
            sessionStartedAt = Date()
            locale = targetLocale
            self.contextualStrings = Array(cleanedTerms.prefix(80))
            micEnabled = enableMicrophone
            isActive = true
            isUsingModernAnalyzer = false
            echoGuard.reset()
            commitTracker.reset()
        }

        // 1. 本地 ONNX 语音大模型（按需下载的 sherpa-onnx 离线热进程，永久免 Key）
        if config.sttEngine == .localONNX {
            let selectedPreset = LocalONNXModelCatalog.preset(id: config.localONNXModelId)
            if let bundle = LocalONNXModelManager.resolveLaunchBundle(modelID: selectedPreset.id) {
                lock.withLock { activeEngineKind = .localONNX }
                localONNX.onFinalSegment = { [weak self] speaker, text, elapsed in
                    guard let self, let entry = self.ingestSegment(speaker: speaker, text: text, elapsedSeconds: elapsed, allowShortReply: true) else { return }
                    self.onTranscriptCommitted?(entry)
                }
                localONNX.onErrorMessage = { [weak self] msg in
                    self?.emitError(msg)
                }
                emitStatus("加载本地 \(bundle.preset.shortName)…")
                do {
                    try await localONNX.start(bundle: bundle, localeIdentifier: config.speechLocaleIdentifier, dictionaryTerms: cleanedTerms)
                    emitStatus("本地 ONNX（\(bundle.preset.shortName)）")
                    return
                } catch {
                    emitError("本地 ONNX 启动失败（\(error.localizedDescription)），已自动切回 Apple 原生识别。")
                }
            } else {
                emitError("尚未安装本地 ONNX 模型「\(selectedPreset.name)」，已自动切回 Apple 原生识别，请在「设置 → 听窗与 AI」一键下载安装。")
            }
        }

        // 2. 用户主动选择了自带 Key 云端 Whisper / SenseVoice
        if config.sttEngine == .openAICompatibleSTT {
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBase = config.sttBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? config.openAIBaseURL
                : config.sttBaseURL
            if !trimmedKey.isEmpty && !effectiveBase.isEmpty {
                lock.withLock { activeEngineKind = .openAICompatibleSTT }
                cloudWhisper.onFinalSegment = { [weak self] speaker, text, elapsed in
                    if let entry = self?.ingestSegment(speaker: speaker, text: text, elapsedSeconds: elapsed) {
                        self?.emitCommittedAndClearPartial(entry)
                    }
                }
                cloudWhisper.onErrorMessage = { [weak self] msg in
                    self?.emitError(msg)
                }
                cloudWhisper.start(
                    baseURL: effectiveBase,
                    model: config.sttModel,
                    apiKey: trimmedKey,
                    localeIdentifier: config.speechLocaleIdentifier,
                    dictionaryTerms: cleanedTerms
                )
                emitStatus("云端高精度识别（\(config.sttModel)）")
                return
            } else {
                emitError("未填写云端语音接口 Key，已自动切回 Apple 原生语音识别。")
            }
        }

        lock.withLock { activeEngineKind = .appleNative }

        // 2. macOS 26+ 优先尝试全新高精度端侧 SpeechAnalyzer + SpeechTranscriber
        if #available(macOS 26.0, *) {
            let startedModern = await tryStartModernAnalyzerIfInstalled(
                targetLocale: targetLocale,
                enableMic: enableMicrophone,
                terms: Array(cleanedTerms.prefix(80))
            )
            if startedModern {
                startMaintenanceTimer()
                emitStatus("Apple SpeechAnalyzer 端侧高精度（无限时长）")
                return
            }
        }

        // 3. 稳健连续 SFSpeechRecognizer 兜底（代数锁 + 1.4s 停顿自动成句落盘）
        try startLegacyChannel(.window)
        if enableMicrophone {
            try startLegacyChannel(.mic)
        }
        startMaintenanceTimer()
        emitStatus("Apple 连续语音识别（自动断句落盘）")
    }

    public func setLocalPreviewHandler(_ handler: LocalONNXSTTService.PreviewHandler?) {
        localONNX.setPreviewHandler(handler)
    }

    @MainActor
    public func resetLocalSession() {
        guard lock.withLock({ isActive && activeEngineKind == .localONNX }) else { return }
        localONNX.resetSession()
        echoGuard.reset()
        commitTracker.reset()
    }

    public func updateContextualStrings(_ terms: [String]) {
        let cleaned = Array(
            terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(80)
        )
        lock.withLock { contextualStrings = cleaned }
        cloudWhisper.updateDictionaryTerms(cleaned)
    }

    public func setMicrophoneEnabled(_ enabled: Bool) async {
        let state = lock.withLock { () -> (active: Bool, kind: ListenSTTEngineKind, modern: Bool, loc: Locale, terms: [String]) in
            micEnabled = enabled
            return (isActive, activeEngineKind, isUsingModernAnalyzer, locale, contextualStrings)
        }
        guard state.active, state.kind == .appleNative else { return }

        if state.modern {
            if #available(macOS 26.0, *) {
                if enabled {
                    await startModernChannel(.mic, targetLocale: state.loc, terms: state.terms)
                } else {
                    await stopModernChannel(.mic)
                }
            }
        } else {
            if enabled {
                try? startLegacyChannel(.mic)
            } else {
                stopLegacyChannel(.mic)
            }
        }
    }

    public func appendAudioChunk(_ chunk: SendablePCMChunk, speaker: TranscriptSpeaker) {
        let rms = chunk.rms
        let levelCb = lock.withLock { onAudioLevel }
        if rms > 0.0005 {
            levelCb?(speaker, rms)
        }

        if speaker == .window {
            echoGuard.recordWindowRMS(rms)
        } else if speaker == .mic {
            guard echoGuard.shouldForwardMicAudioFrame(micRMS: rms) else {
                return
            }
        }

        let mode = lock.withLock { (active: isActive, kind: activeEngineKind, modern: isUsingModernAnalyzer) }
        guard mode.active else { return }

        if mode.kind == .localONNX {
            localONNX.appendSamples(chunk, speaker: speaker)
            return
        }

        if mode.kind == .openAICompatibleSTT {
            cloudWhisper.appendSamples(chunk, speaker: speaker)
            return
        }

        if mode.modern {
            if #available(macOS 26.0, *) {
                feedModernChunk(chunk, speaker: speaker)
            }
            return
        }

        let req: SFSpeechAudioBufferRecognitionRequest? = lock.withLock {
            let pipe = (speaker == .window) ? legacyWindow : legacyMic
            return pipe.isRunning ? pipe.request : nil
        }
        req?.append(chunk.buffer)
    }

    public func stop() async {
        await localONNX.finishPendingAudio()
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            isActive = false
            let t = maintenanceTimer
            maintenanceTimer = nil
            return t
        }
        timer?.cancel()
        localONNX.stop()
        cloudWhisper.stop()

        stopLegacyChannel(.window)
        stopLegacyChannel(.mic)

        if #available(macOS 26.0, *) {
            await stopModernChannel(.window)
            await stopModernChannel(.mic)
        }

        let remaining = commitTracker.flushAll()
        for entry in remaining {
            let commitCb = lock.withLock { onTranscriptCommitted }
            await commitCb?(entry)
        }
        let partialCb = lock.withLock { onPartialChanged }
        partialCb?(.window, nil)
        partialCb?(.mic, nil)
        echoGuard.reset()
        commitTracker.reset()
    }

    // MARK: - Tier B: macOS 26+ SpeechAnalyzer + SpeechTranscriber

    @available(macOS 26.0, *)
    private func tryStartModernAnalyzerIfInstalled(
        targetLocale: Locale,
        enableMic: Bool,
        terms: [String]
    ) async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        let matched = await SpeechTranscriber.supportedLocale(equivalentTo: targetLocale) ?? targetLocale
        let probeModule = SpeechTranscriber(locale: matched, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [probeModule])

        switch status {
        case .installed:
            let okWindow = await startModernChannel(.window, targetLocale: matched, terms: terms)
            guard okWindow else { return false }
            if enableMic {
                _ = await startModernChannel(.mic, targetLocale: matched, terms: terms)
            }
            lock.withLock { isUsingModernAnalyzer = true }
            return true

        case .supported:
            // 触发后台静默下载端侧模型，本次先立即启用连续 SFSpeechRecognizer，用户零等待
            Task.detached(priority: .background) { [weak self] in
                if let req = try? await AssetInventory.assetInstallationRequest(supporting: [probeModule]) {
                    try? await req.downloadAndInstall()
                    self?.emitStatus("SpeechAnalyzer 高精度语料已就绪，下次开启听窗自动启用")
                }
            }
            return false

        case .downloading, .unsupported:
            return false

        @unknown default:
            return false
        }
    }

    @available(macOS 26.0, *)
    @discardableResult
    private func startModernChannel(_ speaker: TranscriptSpeaker, targetLocale: Locale, terms: [String]) async -> Bool {
        await stopModernChannel(speaker)

        let transcriber = SpeechTranscriber(locale: targetLocale, preset: .progressiveTranscription)
        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            return false
        }

        let (inputStream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let ctx = AnalysisContext()
        if !terms.isEmpty {
            ctx.contextualStrings[.general] = terms
        }

        let analyzer = SpeechAnalyzer(
            inputSequence: inputStream,
            modules: [transcriber],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse),
            analysisContext: ctx
        )

        let readerTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { break }
                    let isRunning = self.lock.withLock { self.isActive && self.isUsingModernAnalyzer }
                    guard isRunning else { break }

                    let rawText = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawText.isEmpty else { continue }
                    self.handleTranscribedText(speaker: speaker, text: rawText, isFinal: result.isFinal)
                }
            } catch is CancellationError {
                // ignore
            } catch {
                self?.emitError("端侧转写异常（\(speaker.displayBadge)）：\(error.localizedDescription)")
            }
        }

        lock.withLock {
            let slot = (speaker == .window) ? modernWindowSlot : modernMicSlot
            slot.continuationBox = continuation
            slot.targetFormat = targetFormat
            slot.converter = nil
            slot.converterSourceFormat = nil
            slot.readerTask = readerTask
            slot.analyzerBox = analyzer
            slot.isRunning = true
        }
        return true
    }

    @available(macOS 26.0, *)
    private func stopModernChannel(_ speaker: TranscriptSpeaker) async {
        let (cont, analyzer, reader) = lock.withLock { () -> (AsyncStream<AnalyzerInput>.Continuation?, SpeechAnalyzer?, Task<Void, Never>?) in
            let slot = (speaker == .window) ? modernWindowSlot : modernMicSlot
            slot.isRunning = false
            let c = slot.continuationBox as? AsyncStream<AnalyzerInput>.Continuation
            let a = slot.analyzerBox as? SpeechAnalyzer
            let r = slot.readerTask
            slot.continuationBox = nil
            slot.analyzerBox = nil
            slot.readerTask = nil
            slot.converter = nil
            slot.converterSourceFormat = nil
            return (c, a, r)
        }
        cont?.finish()
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        reader?.cancel()
    }

    @available(macOS 26.0, *)
    private func feedModernChunk(_ chunk: SendablePCMChunk, speaker: TranscriptSpeaker) {
        let slotInfo = lock.withLock { () -> (ModernAnalyzerSlot, AsyncStream<AnalyzerInput>.Continuation?, AVAudioFormat?) in
            let slot = (speaker == .window) ? modernWindowSlot : modernMicSlot
            return (slot, slot.isRunning ? (slot.continuationBox as? AsyncStream<AnalyzerInput>.Continuation) : nil, slot.targetFormat)
        }
        guard let continuation = slotInfo.1, let targetFormat = slotInfo.2 else { return }

        let srcBuffer = chunk.buffer
        if srcBuffer.format == targetFormat {
            continuation.yield(AnalyzerInput(buffer: srcBuffer))
            return
        }

        let converter: AVAudioConverter? = lock.withLock {
            let slot = slotInfo.0
            if slot.converter == nil || slot.converterSourceFormat != srcBuffer.format {
                slot.converterSourceFormat = srcBuffer.format
                slot.converter = AVAudioConverter(from: srcBuffer.format, to: targetFormat)
            }
            return slot.converter
        }
        guard let converter else { return }

        let ratio = targetFormat.sampleRate / max(1.0, srcBuffer.format.sampleRate)
        let cap = AVAudioFrameCount(max(64, ceil(Double(srcBuffer.frameLength) * ratio) + 32))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else { return }

        final class FeedOnce: @unchecked Sendable {
            var fed = false
            let b: AVAudioPCMBuffer
            init(_ b: AVAudioPCMBuffer) { self.b = b }
        }
        let box = FeedOnce(srcBuffer)
        var convErr: NSError?
        let status = converter.convert(to: outBuf, error: &convErr) { _, outStatus in
            if box.fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            box.fed = true
            outStatus.pointee = .haveData
            return box.b
        }
        if status != .error, convErr == nil, outBuf.frameLength > 0 {
            continuation.yield(AnalyzerInput(buffer: outBuf))
        }
    }

    // MARK: - Tier C: Repaired Continuous SFSpeechRecognizer

    private func startLegacyChannel(_ speaker: TranscriptSpeaker) throws {
        let (targetLocale, terms, gen) = lock.withLock { () -> (Locale, [String], UInt64) in
            let pipe = (speaker == .window) ? legacyWindow : legacyMic
            pipe.task?.cancel()
            pipe.request?.endAudio()
            pipe.generation &+= 1
            pipe.isRunning = false
            return (locale, contextualStrings, pipe.generation)
        }

        guard let recognizer = SFSpeechRecognizer(locale: targetLocale) ?? SFSpeechRecognizer() else {
            throw NSError(
                domain: "app.tally.speech",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "无法初始化 SFSpeechRecognizer（\(targetLocale.identifier)）。"]
            )
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if !terms.isEmpty {
            request.contextualStrings = terms
        }
        if #available(macOS 13.0, *) {
            request.addsPunctuation = true
        }
        // 注：不强行锁定 requiresOnDeviceRecognition，让系统在在线时使用全量高精度识别并自动离线降级

        lock.withLock {
            let pipe = (speaker == .window) ? legacyWindow : legacyMic
            pipe.recognizer = recognizer
            pipe.request = request
            pipe.startedAt = Date()
            pipe.isRunning = true
        }

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handleLegacyEvent(speaker: speaker, expectedGeneration: gen, result: result, error: error)
        }
        lock.withLock {
            let pipe = (speaker == .window) ? legacyWindow : legacyMic
            if pipe.generation == gen {
                pipe.task = task
            } else {
                task.cancel()
            }
        }
    }

    private func stopLegacyChannel(_ speaker: TranscriptSpeaker) {
        let (req, task) = lock.withLock { () -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?) in
            let pipe = (speaker == .window) ? legacyWindow : legacyMic
            pipe.generation &+= 1
            pipe.isRunning = false
            let r = pipe.request
            let t = pipe.task
            pipe.request = nil
            pipe.task = nil
            return (r, t)
        }
        req?.endAudio()
        task?.cancel()
    }

    private func handleLegacyEvent(
        speaker: TranscriptSpeaker,
        expectedGeneration: UInt64,
        result: SFSpeechRecognitionResult?,
        error: Error?
    ) {
        // 关键：代数校验，彻底防止已取消的旧任务误伤新轮次
        let stillValid = lock.withLock { () -> Bool in
            guard isActive, !isUsingModernAnalyzer, activeEngineKind == .appleNative else { return false }
            let pipe = (speaker == .window) ? legacyWindow : legacyMic
            return pipe.isRunning && pipe.generation == expectedGeneration
        }
        guard stillValid else { return }

        if let result {
            let formatted = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !formatted.isEmpty {
                handleTranscribedText(speaker: speaker, text: formatted, isFinal: result.isFinal)
            }
            if result.isFinal {
                commitTracker.markPipelineRotated(for: speaker)
                try? startLegacyChannel(speaker)
                return
            }
        }

        if let err = error as NSError? {
            // 42 秒以内超时/无声错误安全重启，不再被旧任务取消回调误判
            if let flushed = commitTracker.flushChannel(speaker) {
                emitCommittedAndClearPartial(flushed)
            }
            commitTracker.markPipelineRotated(for: speaker)
            let benign = [1110, 203, 216, 301, 1101].contains(err.code)
            if !benign {
                emitError("语音识别重连中（\(speaker.displayBadge)）：\(err.localizedDescription)")
            }
            try? startLegacyChannel(speaker)
        }
    }

    private func ingestSegment(speaker: TranscriptSpeaker, text: String, elapsedSeconds: TimeInterval, allowShortReply: Bool = false) -> TranscriptEntry? {
        let active = lock.withLock { isActive }
        guard active else { return nil }
        if speaker == .window {
            echoGuard.recordWindowTranscript(text)
        } else if speaker == .mic, !echoGuard.shouldAcceptMicTranscript(text, allowShortReply: allowShortReply) {
            return nil
        }
        return commitTracker.ingestFinal(speaker: speaker, text: text, elapsedSeconds: elapsedSeconds)
    }

    private func handleTranscribedText(speaker: TranscriptSpeaker, text: String, isFinal: Bool) {
        let start = lock.withLock { sessionStartedAt }
        let elapsed = max(0, Date().timeIntervalSince(start))

        if speaker == .window {
            echoGuard.recordWindowTranscript(text)
        } else if speaker == .mic {
            guard echoGuard.shouldAcceptMicTranscript(text) else {
                return
            }
        }

        if isFinal {
            if let entry = commitTracker.ingestFinal(speaker: speaker, text: text, elapsedSeconds: elapsed) {
                emitCommittedAndClearPartial(entry)
            } else {
                let partialCb = lock.withLock { onPartialChanged }
                partialCb?(speaker, nil)
            }
        } else {
            if let splitEntry = commitTracker.ingestPartial(speaker: speaker, text: text, elapsedSeconds: elapsed) {
                let commitCb = lock.withLock { onTranscriptCommitted }
                Task { @MainActor in commitCb?(splitEntry) }
            }
            let partial = commitTracker.currentPartial(for: speaker)
            let partialCb = lock.withLock { onPartialChanged }
            partialCb?(speaker, partial)
        }
    }

    // MARK: - Silence Auto-Commit & Safe Rollover Maintenance

    private func startMaintenanceTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(400), repeating: .milliseconds(400))
        timer.setEventHandler { [weak self] in
            self?.runMaintenanceTick()
        }
        lock.withLock { maintenanceTimer = timer }
        timer.resume()
    }

    private func runMaintenanceTick() {
        let state = lock.withLock { (active: isActive, modern: isUsingModernAnalyzer, kind: activeEngineKind) }
        guard state.active, state.kind == .appleNative else { return }

        // 1. 停顿 >= 1.4s 自动固化成句进入历史，不再永远挂在草稿里！
        let timedOut = commitTracker.flushTimedOutPartials(at: Date(), silenceCommitSeconds: 1.4)
        for item in timedOut {
            emitCommittedAndClearPartial(item.entry)
            // Legacy 模式下：如果本句刚自动定稿且任务已运行 >= 20s，顺便在句末自然空隙无损重建下一轮
            if !state.modern {
                let age = lock.withLock { () -> TimeInterval in
                    let pipe = (item.speaker == .window) ? legacyWindow : legacyMic
                    return pipe.isRunning ? Date().timeIntervalSince(pipe.startedAt) : 0
                }
                if age >= 20.0 {
                    commitTracker.markPipelineRotated(for: item.speaker)
                    try? startLegacyChannel(item.speaker)
                }
            }
        }

        // 2. Legacy 模式下防止连续讲话逼近 60 秒上限：到 45 秒强制刷盘并无缝轮转
        if !state.modern {
            let now = Date()
            let expiredSpeakers = lock.withLock { () -> [TranscriptSpeaker] in
                var list: [TranscriptSpeaker] = []
                if legacyWindow.isRunning && now.timeIntervalSince(legacyWindow.startedAt) >= 45.0 {
                    list.append(.window)
                }
                if micEnabled && legacyMic.isRunning && now.timeIntervalSince(legacyMic.startedAt) >= 45.0 {
                    list.append(.mic)
                }
                return list
            }
            for spk in expiredSpeakers {
                if let flushed = commitTracker.flushChannel(spk, at: now) {
                    emitCommittedAndClearPartial(flushed)
                }
                commitTracker.markPipelineRotated(for: spk)
                try? startLegacyChannel(spk)
            }
        }
    }

    private func emitCommittedAndClearPartial(_ entry: TranscriptEntry) {
        let (commitCb, partialCb) = lock.withLock { (onTranscriptCommitted, onPartialChanged) }
        Task { @MainActor in commitCb?(entry) }
        partialCb?(entry.speaker, nil)
    }

    private func emitStatus(_ message: String) {
        let cb = lock.withLock { onEngineStatusChanged }
        cb?(message)
    }

    private func emitError(_ message: String) {
        let cb = lock.withLock { onErrorMessage }
        cb?(message)
    }
}
