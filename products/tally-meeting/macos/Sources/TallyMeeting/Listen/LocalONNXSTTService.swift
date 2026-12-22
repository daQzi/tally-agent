import Darwin
import TallyMeetingCore
import TallySharedUI
import Foundation
import IOKit.ps

/// 离线本地 ONNX 启动包：由 `LocalONNXModelManager` 按需下载并校验完整后提供给推理服务
public struct LocalONNXLaunchBundle: Sendable {
    public let preset: LocalONNXModelPreset
    public let serverBinary: URL
    public let libDirectory: URL
    public let modelFiles: DiscoveredModelFiles

    public init(
        preset: LocalONNXModelPreset,
        serverBinary: URL,
        libDirectory: URL,
        modelFiles: DiscoveredModelFiles
    ) {
        self.preset = preset
        self.serverBinary = serverBinary
        self.libDirectory = libDirectory
        self.modelFiles = modelFiles
    }
}

/// 基于本机 `sherpa-onnx-offline-websocket-server` 热常驻子进程的零网络延迟离线语音转写服务
public final class LocalONNXSTTService: @unchecked Sendable {
    private struct PendingSegment {
        let segment: AdaptiveSpeechSegmenter.SegmentOutput
        let isPreview: Bool
    }

    private final class ChannelPipeline: @unchecked Sendable {
        let segmenter = AdaptiveSpeechSegmenter(
            sampleRate: 16_000,
            silenceCommitDuration: 0.75,
            softMaxDuration: 10.0,
            hardMaxDuration: 20.0,
            shortPauseDuration: 0.32,
            minSegmentDuration: 0.20,
            preRollDuration: 0.35,
            overlapDuration: 0.35
        )
        var queue: [PendingSegment] = []
        var worker: Task<Void, Never>?
        var lastEmittedText = ""
        var nextPreviewAt: TimeInterval = 4
    }

    private final class DiagnosticLogRing: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""

        func append(_ data: Data) {
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            lock.withLock {
                text.append(chunk)
                if text.count > 2400 {
                    text = String(text.suffix(1800))
                }
            }
        }

        func snapshot() -> String {
            lock.withLock { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    private let lock = NSLock()
    private var channels: [TranscriptSpeaker: ChannelPipeline] = [
        .window: ChannelPipeline(),
        .mic: ChannelPipeline()
    ]
    private var sessionStartedAt = Date()
    private var activePort: Int = 0
    private var serverProcess: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var isActive = false
    private var isFinishing = false
    private var flushTimer: DispatchSourceTimer?

    private let wsSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 35
        return URLSession(configuration: cfg)
    }()

    public typealias FinalHandler = @MainActor @Sendable (TranscriptSpeaker, String, TimeInterval) -> Void
    public var onFinalSegment: FinalHandler?
    public var onErrorMessage: (@Sendable (String) -> Void)?
    public typealias PreviewHandler = @MainActor @Sendable (TranscriptSpeaker, TranscriptEntry?) -> Void
    private var onPreview: PreviewHandler?

    public func setPreviewHandler(_ handler: PreviewHandler?) {
        lock.withLock { onPreview = handler }
    }

    public init() {}

    deinit {
        stop()
        wsSession.invalidateAndCancel()
    }

    public func start(bundle: LocalONNXLaunchBundle, localeIdentifier: String, dictionaryTerms: [String] = []) async throws {
        stop()

        let port = Self.allocateFreeLocalPort()
        let proc = Process()
        proc.executableURL = bundle.serverBinary
        proc.currentDirectoryURL = bundle.serverBinary.deletingLastPathComponent()
        let onBattery = Self.isRunningOnBattery()
        let numThreads = LocalONNXModelCatalog.recommendedThreads(
            for: bundle.preset,
            processorCount: ProcessInfo.processInfo.activeProcessorCount,
            onBattery: onBattery
        )
        proc.arguments = LocalONNXModelCatalog.buildServerArguments(
            preset: bundle.preset,
            files: bundle.modelFiles,
            port: port,
            localeIdentifier: localeIdentifier,
            numThreads: numThreads,
            dictionaryTerms: dictionaryTerms
        )

        var env = ProcessInfo.processInfo.environment
        let prevDyld = env["DYLD_LIBRARY_PATH"] ?? ""
        env["DYLD_LIBRARY_PATH"] = prevDyld.isEmpty
            ? bundle.libDirectory.path
            : "\(bundle.libDirectory.path):\(prevDyld)"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        let stderrRing = DiagnosticLogRing()
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty {
                stderrRing.append(data)
            }
        }
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()

        lock.withLock {
            self.serverProcess = proc
            self.stdoutPipe = outPipe
            self.stderrPipe = errPipe
            self.activePort = port
            self.sessionStartedAt = Date()
            self.channels[.window] = ChannelPipeline()
            self.channels[.mic] = ChannelPipeline()
            self.isFinishing = false
            self.isActive = true
        }

        // 等待本地 WebSocket 服务加载完 ONNX 权重并开始监听端口（大模型如 Qwen3-ASR / Whisper 放宽至 38 秒）
        let startupTimeout: TimeInterval = (bundle.preset.architecture == .qwen3ASR || bundle.preset.architecture == .whisper) ? 38.0 : 24.0
        let deadline = Date().addingTimeInterval(startupTimeout)
        while Date() < deadline {
            if !proc.isRunning {
                let errDetail = stderrRing.snapshot()
                stop()
                let reason = errDetail.isEmpty ? "exit=\(proc.terminationStatus)" : String(errDetail.suffix(240))
                throw NSError(
                    domain: "app.tally.local-onnx",
                    code: -10,
                    userInfo: [NSLocalizedDescriptionKey: "本地 ONNX 引擎启动退出：\(reason)"]
                )
            }
            if Self.isLocalPortListening(port: port) {
                startFlushTimer()
                return
            }
            try await Task.sleep(for: .milliseconds(120))
        }

        let tail = stderrRing.snapshot()
        stop()
        throw NSError(
            domain: "app.tally.local-onnx",
            code: -11,
            userInfo: [NSLocalizedDescriptionKey: "本地 ONNX 模型加载超时（\(tail.suffix(160))）"]
        )
    }

    public func appendSamples(_ chunk: SendablePCMChunk, speaker: TranscriptSpeaker) {
        lock.withLock {
            guard isActive, !isFinishing, let pipe = channels[speaker] else { return }
            let elapsed = max(0, Date().timeIntervalSince(sessionStartedAt))
            if let ready = pipe.segmenter.appendChunk(samples: chunk.monoSamples, rms: chunk.rms, atElapsed: elapsed) {
                enqueueLocked(ready, speaker: speaker, pipe: pipe)
            }
        }
    }

    /// 停止接收音频，送出尚未等到自然停顿的尾句，并等待两轨结果都交给主线程。
    public func finishPendingAudio() async {
        let workers: [Task<Void, Never>] = lock.withLock {
            guard isActive else { return [] }
            isFinishing = true
            for (speaker, pipe) in channels {
                if let tail = pipe.segmenter.flushAll() {
                    enqueueLocked(tail, speaker: speaker, pipe: pipe)
                }
            }
            return channels.values.compactMap(\.worker)
        }
        for worker in workers { await worker.value }
    }

    /// 监听中清空画布：丢弃旧句及其预览，但保留已经加载的模型。
    public func resetSession() {
        lock.withLock {
            guard isActive, !isFinishing else { return }
            for pipe in channels.values { pipe.worker?.cancel() }
            channels = [.window: ChannelPipeline(), .mic: ChannelPipeline()]
            sessionStartedAt = Date()
        }
    }

    /// 供「测试当前模型」按钮验证本地 WebSocket ONNX 闭环推理是否正常
    public func runSelfTestPing() async throws {
        let port = lock.withLock { isActive ? activePort : 0 }
        guard port > 0 else {
            throw NSError(
                domain: "app.tally.local-onnx",
                code: -12,
                userInfo: [NSLocalizedDescriptionKey: "本地 ONNX 服务未在运行"]
            )
        }
        let silentHalfSecond = [Float](repeating: 0, count: 8000)
        _ = try await transcribeOverWebSocket(port: port, samples: silentHalfSecond)
    }

    public func stop() {
        let state = lock.withLock { () -> (timer: DispatchSourceTimer?, proc: Process?, out: Pipe?, err: Pipe?) in
            isActive = false
            for pipe in channels.values { pipe.worker?.cancel() }
            activePort = 0
            channels[.window] = ChannelPipeline()
            channels[.mic] = ChannelPipeline()
            let t = flushTimer
            let p = serverProcess
            let o = stdoutPipe
            let e = stderrPipe
            flushTimer = nil
            serverProcess = nil
            stdoutPipe = nil
            stderrPipe = nil
            return (t, p, o, e)
        }

        state.timer?.cancel()
        state.out?.fileHandleForReading.readabilityHandler = nil
        state.err?.fileHandleForReading.readabilityHandler = nil
        if let proc = state.proc, proc.isRunning {
            proc.terminate()
        }
        try? state.out?.fileHandleForReading.close()
        try? state.err?.fileHandleForReading.close()
    }

    // MARK: - VAD Segment Check & Localhost WebSocket Inference

    private func startFlushTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.checkSegmentsDue()
        }
        lock.withLock { flushTimer = timer }
        timer.resume()
    }

    private func checkSegmentsDue() {
        lock.withLock {
            guard isActive, !isFinishing else { return }
            let elapsed = max(0, Date().timeIntervalSince(sessionStartedAt))
            for (speaker, pipe) in channels {
                if let ready = pipe.segmenter.flushIfIdle(atElapsed: elapsed) {
                    enqueueLocked(ready, speaker: speaker, pipe: pipe)
                }
            }
            // 两轨都空闲才预览，每段最多两次；不让草稿排在已有定稿前面。
            guard onPreview != nil, channels.values.allSatisfy({ $0.worker == nil }) else { return }
            for (speaker, pipe) in channels {
                if let draft = pipe.segmenter.previewIfSpeaking(after: pipe.nextPreviewAt, atElapsed: elapsed) {
                    pipe.nextPreviewAt = pipe.nextPreviewAt == 4 ? 9 : .infinity
                    enqueueLocked(draft, speaker: speaker, pipe: pipe, isPreview: true)
                    break
                }
            }
        }
    }

    // 分段、入队和取得 worker 在同一把锁下完成，避免暂停时漏掉刚切好的句子。
    private func enqueueLocked(_ segment: AdaptiveSpeechSegmenter.SegmentOutput, speaker: TranscriptSpeaker, pipe: ChannelPipeline, isPreview: Bool = false) {
        if !isPreview { pipe.nextPreviewAt = 4 }
        // 按音频时长限制积压（每轨约 12 MB），避免连续短回答挤掉前面的发言。
        if pipe.queue.reduce(segment.samples.count, { $0 + $1.segment.samples.count }) > 180 * 16_000 {
            let report = onErrorMessage
            Task { report?("本地转写积压超过 3 分钟，部分音频未能识别。请切换较快的模型。") }
            return
        }
        pipe.queue.append(PendingSegment(segment: segment, isPreview: isPreview))
        guard pipe.worker == nil else { return }
        pipe.worker = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runSerialWorker(speaker: speaker, pipe: pipe)
        }
    }

    private func runSerialWorker(speaker: TranscriptSpeaker, pipe: ChannelPipeline) async {
        while !Task.isCancelled {
            let nextJob: (PendingSegment, Int)? = lock.withLock {
                guard isActive, channels[speaker] === pipe, !pipe.queue.isEmpty else {
                    pipe.worker = nil
                    return nil
                }
                return (pipe.queue.removeFirst(), activePort)
            }
            guard let (job, port) = nextJob else { return }
            let segment = job.segment
            if job.isPreview && lock.withLock({ isFinishing || !pipe.queue.isEmpty || onPreview == nil }) { continue }
            var text = ""
            if let samples = LocalONNXModelCatalog.prepareSegmentForInference(
                samples: segment.samples,
                appendTrailingSilence: segment.isForcedContinuation || job.isPreview
            ) {
                do {
                    let raw = try await transcribeOverWebSocket(port: port, samples: samples)
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !LocalONNXModelCatalog.isLikelyHallucinationOrLoop(trimmed) {
                        text = segment.isForcedContinuation
                            ? AdaptiveSpeechSegmenter.mergeTranscriptOverlap(previous: pipe.lastEmittedText, incoming: trimmed).appendedSuffix
                            : trimmed
                        if !job.isPreview { pipe.lastEmittedText = trimmed }
                    }
                } catch {
                    if job.isPreview { continue }
                    let report = lock.withLock { channels[speaker] === pipe ? onErrorMessage : nil }
                    report?("本地 ONNX 推理失败：\(error.localizedDescription)")
                }
            }
            await MainActor.run { [text] in
                guard !Task.isCancelled else { return }
                let (preview, commit) = lock.withLock { () -> (PreviewHandler?, FinalHandler?) in
                    guard channels[speaker] === pipe else { return (nil, nil) }
                    if job.isPreview && (isFinishing || !pipe.queue.isEmpty) { return (nil, nil) }
                    return (onPreview, onFinalSegment)
                }
                if job.isPreview {
                    guard !text.isEmpty else { return }
                    preview?(speaker, TranscriptEntry(elapsedSeconds: segment.startElapsed, speaker: speaker, text: text, isFinal: false))
                } else {
                    preview?(speaker, nil)
                    if !text.isEmpty { commit?(speaker, text, segment.startElapsed) }
                }
            }
        }
    }

    private func transcribeOverWebSocket(port: Int, samples: [Float]) async throws -> String {
        guard let url = URL(string: "ws://127.0.0.1:\(port)") else { return "" }
        let wsTask = wsSession.webSocketTask(with: url)
        wsTask.resume()

        let payload = LocalONNXModelCatalog.encodeWebSocketPayload(sampleRate: 16_000, samples: samples)
        let chunkSize = 10_240
        var offset = 0
        while offset < payload.count {
            let end = min(payload.count, offset + chunkSize)
            try await wsTask.send(.data(payload.subdata(in: offset..<end)))
            offset = end
        }

        let message = try await wsTask.receive()
        try? await wsTask.send(.string("Done"))
        wsTask.cancel(with: .normalClosure, reason: nil)

        let raw: String
        switch message {
        case let .string(s):
            raw = s
        case let .data(d):
            raw = String(data: d, encoding: .utf8) ?? ""
        @unknown default:
            raw = ""
        }
        return LocalONNXModelCatalog.parseServerResponseText(raw)
    }

    private static func allocateFreeLocalPort() -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 16006 }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(0)
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else { return 16006 }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &len)
            }
        }
        guard nameRes == 0 else { return 16006 }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    private static func isLocalPortListening(port: Int) -> Bool {
        guard port > 0, port <= Int(UInt16.max) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    private static func isRunningOnBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as? String else {
            return false
        }
        return type == kIOPSBatteryPowerValue
    }
}
