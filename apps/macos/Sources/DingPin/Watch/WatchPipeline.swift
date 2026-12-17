import CoreImage
import CoreVideo
import DingPinCore
import Foundation
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import Vision

public struct SendablePixelBuffer: @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public init(buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

public typealias AIVisionFrameAnalyzer = @Sendable (Data?, String, AIVisionWatchConfig) async -> AIVisionWatchDecision?

/// Per-pin local `$0` L1 (64x64 MAD + Red Ratio) -> L2 (Apple Vision OCR) -> opt-in L3 Multimodal AI Sentinel pipeline.
/// Drops frames under backpressure, runs on `.utility` QoS off the main/render path,
/// and enforces 0 extra wakeups when watch rules, AI vision, and KPI mode are inactive.
public final class PinWatchRuntime: @unchecked Sendable {
    public let pinID: UUID

    private let watchQueue: DispatchQueue
    private let lock = NSLock()
    private let snapStore: AutoSnapDiskStore
    private let aiAnalyzer: AIVisionFrameAnalyzer?

    public let identity: UUID
    private var pinTitle: String
    private var config: WatchRuleConfig
    private var kpiEnabled: Bool
    private var engine = WatchRuleEngine()
    private var aiGovernor = AIVisionBudgetGovernor()
    private var previousLuma: [UInt8]?
    private var latestLumaForAI: [UInt8]?
    private var latestBufferForAI: SendablePixelBuffer?
    private var latestOCRForAI: String = ""
    private var latestBufferSequenceForAI: UInt64 = 0
    private var latestOCRSequenceForAI: UInt64 = 0
    private var latestRedRatio: Double = 0.0
    private var isEvaluating = false
    private var isRunningAIAnalysis = false
    private var motionActiveForAI = false
    private var lastMotionAtForAI: Date = .distantPast
    private var lastSubmittedAt: Date = .distantPast
    private var lastOCRRunAt: Date = .distantPast
    private var lastMotionForOCRAt: Date = .distantPast
    private var pendingSettleOCRBuffer: SendablePixelBuffer?
    private var idleTimer: DispatchSourceTimer?
    private var isStopped = false
    private var alertSuppressedUntil: Date = .distantPast
    private var lastExternalAXText: String = ""

    public var onAlert: (@Sendable (WatchAlertEvent, AutoSnapEntry?) -> Void)?
    public var onKPIUpdated: (@Sendable (KPIChipReading) -> Void)?
    public var onAIAnalysisStateChanged: (@Sendable (Bool) -> Void)?

    public init(
        identity: UUID = UUID(),
        pinID: UUID,
        pinTitle: String,
        config: WatchRuleConfig,
        kpiEnabled: Bool,
        snapStore: AutoSnapDiskStore,
        aiAnalyzer: AIVisionFrameAnalyzer? = nil
    ) {
        self.identity = identity
        self.pinID = pinID
        self.pinTitle = pinTitle
        self.config = config
        self.kpiEnabled = kpiEnabled
        self.snapStore = snapStore
        self.aiAnalyzer = aiAnalyzer
        self.watchQueue = DispatchQueue(
            label: "app.tally.watch.\(pinID.uuidString)",
            qos: .utility
        )
        syncIdleTimer()
    }

    deinit {
        idleTimer?.cancel()
    }

    public func update(pinTitle: String, config: WatchRuleConfig, kpiEnabled: Bool) {
        let shouldResetMotion = lock.withLock { () -> Bool in
            let changedRules = self.config != config || self.kpiEnabled != kpiEnabled
            self.pinTitle = pinTitle
            self.config = config
            self.kpiEnabled = kpiEnabled
            if changedRules {
                self.previousLuma = nil
                engine.reset()
                pendingSettleOCRBuffer = nil
            }
            if !config.aiVision.isEnabled {
                self.latestBufferForAI = nil
                self.motionActiveForAI = false
            }
            return changedRules
        }
        if shouldResetMotion {
            syncIdleTimer()
        }
    }

    public func aiCallsInLastHour() -> Int {
        lock.withLock {
            aiGovernor.callsInLastHour(at: Date())
        }
    }

    /// A transcript can arrive between scheduled frame checks. Count the extra
    /// frame against the same limits as a visual trigger, even if OCR is empty.
    func reserveWorkspaceFrame(at date: Date) -> Bool {
        lock.withLock {
            guard !isStopped, !isRunningAIAnalysis, config.aiVision.isEnabled,
                  aiGovernor.callsInLastHour(at: date) < config.aiVision.maxCallsPerHour,
                  date.timeIntervalSince(aiGovernor.lastCallAt ?? .distantPast) >= Double(config.aiVision.minIntervalSeconds)
            else { return false }
            aiGovernor.recordCall(at: date, luma: latestLumaForAI)
            return true
        }
    }

    public func suppressAlerts(forSeconds seconds: TimeInterval) {
        lock.withLock {
            alertSuppressedUntil = Date().addingTimeInterval(max(0.5, seconds))
            previousLuma = nil
            motionActiveForAI = false
            engine.reset()
        }
    }

    public func stop() {
        lock.withLock {
            isStopped = true
            latestBufferForAI = nil
            pendingSettleOCRBuffer = nil
            idleTimer?.cancel()
            idleTimer = nil
        }
    }

    /// Evaluates background Accessibility text (e.g. when source window is minimized/hidden
    /// and ScreenCaptureKit pauses pixels) against zero-Token local watch rules.
    public func evaluateExternalText(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = Date()

        let snapshot = lock.withLock { () -> (title: String, cfg: WatchRuleConfig)? in
            guard !isStopped, now >= alertSuppressedUntil, config.hasAnyActiveRule else {
                return nil
            }
            guard trimmed != lastExternalAXText else {
                return nil
            }
            lastExternalAXText = trimmed
            return (pinTitle, config)
        }
        guard let snapshot else { return }

        watchQueue.async { [weak self] in
            guard let self else { return }
            let outcome = self.lock.withLock {
                self.engine.evaluateL2(
                    ocrText: trimmed,
                    redRatio: 0,
                    pinID: self.pinID,
                    pinTitle: snapshot.title,
                    timestamp: now,
                    config: snapshot.cfg
                )
            }
            if let reading = outcome.kpiReading {
                DispatchQueue.main.async { [weak self] in
                    self?.onKPIUpdated?(reading)
                }
            }
            for alert in outcome.alerts {
                DispatchQueue.main.async { [weak self] in
                    self?.onAlert?(alert, nil)
                }
            }
        }
    }

    public func enqueueFrame(_ frame: SendablePixelBuffer) {
        let now = Date()
        let accepted = lock.withLock { () -> Bool in
            guard !isStopped else { return false }
            guard now >= alertSuppressedUntil else { return false }
            guard config.hasAnyActiveRule || kpiEnabled else { return false }
            guard !isEvaluating else { return false }
            guard now.timeIntervalSince(lastSubmittedAt) >= 0.45 else { return false }
            isEvaluating = true
            lastSubmittedAt = now
            return true
        }
        guard accepted else { return }

        watchQueue.async { [weak self] in
            self?.processFrame(frame.buffer, timestamp: now)
        }
    }

    public func triggerManualAIAnalysis(buffer: CVPixelBuffer) {
        guard let aiAnalyzer else { return }
        let sendable = SendablePixelBuffer(buffer: buffer)
        let titleSnapshot = lock.withLock { pinTitle }
        var mutableAICfg = lock.withLock { config.aiVision }
        if !mutableAICfg.isEnabled {
            mutableAICfg.isEnabled = true
        }
        let aiCfg = mutableAICfg

        let grid = FramePixelMetrics.extractL1Grid(from: sendable.buffer, gridSize: 64)
        let alreadyRunning = lock.withLock { () -> Bool in
            if isRunningAIAnalysis { return true }
            isRunningAIAnalysis = true
            aiGovernor.recordCall(at: Date(), luma: grid?.luma)
            return false
        }
        guard !alreadyRunning else { return }

        DispatchQueue.main.async { [weak self] in
            self?.onAIAnalysisStateChanged?(true)
        }

        watchQueue.async { [weak self] in
            guard let self else { return }
            let ocrText = Self.runVisionOCR(on: sendable.buffer)
            let jpeg = Self.encodeJPEG(from: sendable.buffer, maxWidth: 960, quality: 0.65)
            Task { [weak self] in
                guard let self else { return }
                let decision = await aiAnalyzer(jpeg, ocrText, aiCfg)
                self.finishAIAnalysis(
                    decision: decision,
                    buffer: sendable.buffer,
                    ocrText: ocrText,
                    pinTitle: titleSnapshot,
                    emitEvenIfQuiet: true
                )
            }
        }
    }

    private func syncIdleTimer() {
        lock.withLock {
            let needsIdleTimer = !isStopped && (
                config.idleCompletionEnabled ||
                pendingSettleOCRBuffer != nil ||
                (config.aiVision.isEnabled && (config.aiVision.triggerPolicy == .onChangeSettled || config.aiVision.triggerPolicy == .intervalWhenChanged))
            )
            if !needsIdleTimer {
                idleTimer?.cancel()
                idleTimer = nil
                return
            }
            guard idleTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: watchQueue)
            timer.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(250))
            timer.setEventHandler { [weak self] in
                self?.checkTimerDrivenRulesTick()
            }
            timer.resume()
            idleTimer = timer
        }
    }

    private func checkTimerDrivenRulesTick() {
        let now = Date()
        let state = lock.withLock {
            () -> (
                idleAlert: WatchAlertEvent?,
                shouldTriggerAI: Bool,
                aiSource: AIVisionTriggerSource,
                aiConfig: AIVisionWatchConfig,
                aiBuffer: SendablePixelBuffer?,
                aiLuma: [UInt8]?,
                aiOCR: String,
                title: String,
                settleOCRBuffer: SendablePixelBuffer?,
                settleRedRatio: Double,
                fullConfig: WatchRuleConfig
            ) in
            guard !isStopped, now >= alertSuppressedUntil else {
                return (nil, false, .changeSettled, config.aiVision, nil, nil, "", pinTitle, nil, 0, config)
            }

            var idleAlert: WatchAlertEvent? = nil
            if config.idleCompletionEnabled, engine.checkIdleCompletion(timestamp: now, config: config) {
                idleAlert = engine.makeIdleCompletionAlert(pinID: pinID, pinTitle: pinTitle, at: now)
            }

            var triggerAI = false
            var aiSource: AIVisionTriggerSource = .changeSettled
            if config.aiVision.isEnabled,
               !isRunningAIAnalysis,
               aiAnalyzer != nil,
               latestBufferForAI != nil {
                if config.aiVision.triggerPolicy == .onChangeSettled,
                   motionActiveForAI,
                   now.timeIntervalSince(lastMotionAtForAI) >= 2.5 {
                    let gate = aiGovernor.evaluateGate(
                        config: config.aiVision,
                        triggerSource: .changeSettled,
                        currentLuma: latestLumaForAI,
                        now: now
                    )
                    switch gate {
                    case .allow:
                        motionActiveForAI = false
                        isRunningAIAnalysis = true
                        aiGovernor.recordCall(at: now, luma: latestLumaForAI)
                        triggerAI = true
                        aiSource = .changeSettled
                    case .skippedUnchangedFrame:
                        motionActiveForAI = false
                    default:
                        break
                    }
                } else if config.aiVision.triggerPolicy == .intervalWhenChanged {
                    let gate = aiGovernor.evaluateGate(
                        config: config.aiVision,
                        triggerSource: .periodicTick,
                        currentLuma: latestLumaForAI,
                        now: now
                    )
                    if case .allow = gate {
                        isRunningAIAnalysis = true
                        aiGovernor.recordCall(at: now, luma: latestLumaForAI)
                        triggerAI = true
                        aiSource = .periodicTick
                    }
                }
            }

            var settleOCRBuffer: SendablePixelBuffer? = nil
            var settleRedRatio: Double = 0
            if let pending = pendingSettleOCRBuffer,
               now.timeIntervalSince(lastMotionForOCRAt) >= 0.5,
               now.timeIntervalSince(lastOCRRunAt) >= 1.5 {
                lastOCRRunAt = now
                settleOCRBuffer = pending
                pendingSettleOCRBuffer = nil
                settleRedRatio = latestRedRatio
            }

            let isStaleOCR = latestOCRSequenceForAI != latestBufferSequenceForAI
            return (idleAlert, triggerAI, aiSource, config.aiVision, latestBufferForAI, latestLumaForAI, isStaleOCR ? "" : latestOCRForAI, pinTitle, settleOCRBuffer, settleRedRatio, config)
        }

        if let idleAlert = state.idleAlert {
            DispatchQueue.main.async { [weak self] in
                self?.onAlert?(idleAlert, nil)
            }
        }

        if let settleBuf = state.settleOCRBuffer {
            executeOCRAndEvaluate(
                buffer: settleBuf.buffer,
                redRatio: state.settleRedRatio,
                luma: state.aiLuma,
                timestamp: now,
                snapshotCfg: state.fullConfig,
                title: state.title
            )
            syncIdleTimer()
        }

        if state.shouldTriggerAI, let buf = state.aiBuffer {
            launchAIVisionTask(
                buffer: buf.buffer,
                existingOCR: state.aiOCR,
                aiConfig: state.aiConfig,
                pinTitle: state.title
            )
        }
    }

    private func processFrame(_ buffer: CVPixelBuffer, timestamp: Date) {
        defer {
            lock.withLock {
                isEvaluating = false
            }
        }

        let snapshot = lock.withLock {
            (stopped: isStopped, title: pinTitle, cfg: config, kpi: kpiEnabled, prev: previousLuma)
        }
        guard !snapshot.stopped else { return }
        guard snapshot.cfg.hasAnyActiveRule || snapshot.kpi else { return }

        guard let grid = FramePixelMetrics.extractL1Grid(from: buffer, gridSize: 64) else {
            return
        }

        let globalMAD = snapshot.prev.map { FramePixelMetrics.computeMAD(previous: $0, current: grid.luma) } ?? 1.0
        let blockMAD = snapshot.prev.map { FramePixelMetrics.computeMaxBlockMAD(previous: $0, current: grid.luma) } ?? 1.0
        let mad = max(globalMAD, blockMAD * 0.22)

        let decision = lock.withLock { () -> (eval: L1EvaluationDecision, idleAlert: WatchAlertEvent?, allowOCRNow: Bool) in
            previousLuma = grid.luma
            latestRedRatio = grid.redAlertPixelRatio
            latestBufferSequenceForAI &+= 1
            if snapshot.cfg.aiVision.isEnabled {
                latestLumaForAI = grid.luma
                latestBufferForAI = SendablePixelBuffer(buffer: buffer)
                if mad >= WatchRuleEngine.l1ChangeThreshold {
                    motionActiveForAI = true
                    lastMotionAtForAI = timestamp
                }
            }
            let eval = engine.evaluateL1(
                mad: mad,
                redRatio: grid.redAlertPixelRatio,
                timestamp: timestamp,
                config: snapshot.cfg,
                kpiEnabled: snapshot.kpi
            )
            let idleEvent = eval.idleCompletionFired
                ? engine.makeIdleCompletionAlert(pinID: pinID, pinTitle: snapshot.title, at: timestamp)
                : nil

            var allowOCRNow = false
            if eval.shouldRunL2OCR {
                let redSpike = snapshot.cfg.errorAnomalyEnabled && grid.redAlertPixelRatio >= snapshot.cfg.redPixelThreshold
                let elapsedOCR = timestamp.timeIntervalSince(lastOCRRunAt)
                if lastOCRRunAt == .distantPast || redSpike || elapsedOCR >= 1.5 {
                    lastOCRRunAt = timestamp
                    pendingSettleOCRBuffer = nil
                    allowOCRNow = true
                } else {
                    lastMotionForOCRAt = timestamp
                    pendingSettleOCRBuffer = SendablePixelBuffer(buffer: buffer)
                }
            }
            return (eval, idleEvent, allowOCRNow)
        }

        if decision.eval.shouldRunL2OCR && !decision.allowOCRNow {
            syncIdleTimer()
        }

        if let idleAlert = decision.idleAlert {
            let entry = snapStore.saveSnapshot(for: pinID, pixelBuffer: buffer, alert: idleAlert)
            var enriched = idleAlert
            enriched.snapshotID = entry?.id
            DispatchQueue.main.async { [weak self] in
                self?.onAlert?(enriched, entry)
            }
        }

        guard decision.allowOCRNow else { return }

        let ocrSeq = lock.withLock { latestBufferSequenceForAI }
        executeOCRAndEvaluate(buffer: buffer, redRatio: grid.redAlertPixelRatio, luma: grid.luma, timestamp: timestamp, snapshotCfg: snapshot.cfg, title: snapshot.title, bufferSequence: ocrSeq)
    }

    private func executeOCRAndEvaluate(
        buffer: CVPixelBuffer,
        redRatio: Double,
        luma: [UInt8]?,
        timestamp: Date,
        snapshotCfg: WatchRuleConfig,
        title: String,
        bufferSequence: UInt64? = nil
    ) {
        let recognizedText = Self.runVisionOCR(on: buffer)
        let outcome = lock.withLock { () -> WatchEvaluationOutcome in
            guard snapshotCfg == config, !isStopped else { return WatchEvaluationOutcome(alerts: [], kpiReading: nil) }
            if snapshotCfg.aiVision.isEnabled && !recognizedText.isEmpty {
                latestOCRForAI = recognizedText
                latestOCRSequenceForAI = bufferSequence ?? latestBufferSequenceForAI
            }
            return engine.evaluateL2(
                ocrText: recognizedText,
                redRatio: redRatio,
                pinID: pinID,
                pinTitle: title,
                timestamp: timestamp,
                config: snapshotCfg
            )
        }

        if let reading = outcome.kpiReading {
            DispatchQueue.main.async { [weak self] in
                self?.onKPIUpdated?(reading)
            }
        }

        for var alert in outcome.alerts {
            let entry = snapStore.saveSnapshot(for: pinID, pixelBuffer: buffer, alert: alert)
            alert.snapshotID = entry?.id
            DispatchQueue.main.async { [weak self] in
                self?.onAlert?(alert, entry)
            }
        }

        // L3 AI trigger when configured as "仅本地报错/告警触发"
        if !outcome.alerts.isEmpty, snapshotCfg.aiVision.isEnabled, snapshotCfg.aiVision.triggerPolicy == .onRuleOrErrorOnly {
            let lumaForAI = luma ?? FramePixelMetrics.extractL1Grid(from: buffer, gridSize: 64)?.luma ?? []
            let allowed = lock.withLock { () -> Bool in
                guard !isRunningAIAnalysis, aiAnalyzer != nil else { return false }
                let gate = aiGovernor.evaluateGate(
                    config: snapshotCfg.aiVision,
                    triggerSource: .localRuleAlert,
                    currentLuma: lumaForAI,
                    now: timestamp
                )
                if case .allow = gate {
                    isRunningAIAnalysis = true
                    aiGovernor.recordCall(at: timestamp, luma: lumaForAI)
                    return true
                }
                return false
            }
            if allowed {
                launchAIVisionTask(
                    buffer: buffer,
                    existingOCR: recognizedText,
                    aiConfig: snapshotCfg.aiVision,
                    pinTitle: title
                )
            }
        }
    }

    private func launchAIVisionTask(
        buffer: CVPixelBuffer,
        existingOCR: String,
        aiConfig: AIVisionWatchConfig,
        pinTitle: String
    ) {
        guard let aiAnalyzer else {
            lock.withLock { isRunningAIAnalysis = false }
            return
        }
        let sendable = SendablePixelBuffer(buffer: buffer)
        DispatchQueue.main.async { [weak self] in
            self?.onAIAnalysisStateChanged?(true)
        }

        watchQueue.async { [weak self] in
            guard let self else { return }
            let ocrText = existingOCR.isEmpty ? Self.runVisionOCR(on: sendable.buffer) : existingOCR
            let jpeg = Self.encodeJPEG(from: sendable.buffer, maxWidth: 960, quality: 0.65)
            Task { [weak self] in
                guard let self else { return }
                let decision = await aiAnalyzer(jpeg, ocrText, aiConfig)
                self.finishAIAnalysis(
                    decision: decision,
                    buffer: sendable.buffer,
                    ocrText: ocrText,
                    pinTitle: pinTitle,
                    emitEvenIfQuiet: false
                )
            }
        }
    }

    private func finishAIAnalysis(
        decision: AIVisionWatchDecision?,
        buffer: CVPixelBuffer,
        ocrText: String,
        pinTitle: String,
        emitEvenIfQuiet: Bool
    ) {
        lock.withLock {
            isRunningAIAnalysis = false
        }
        DispatchQueue.main.async { [weak self] in
            self?.onAIAnalysisStateChanged?(false)
        }

        guard let decision else { return }
        guard decision.shouldAlert || emitEvenIfQuiet else { return }

        let cleanedExcerpt = WatchRuleEngine.cleanExcerpt(from: ocrText)
        var alert = WatchAlertEvent(
            pinID: pinID,
            pinTitle: pinTitle,
            ruleKind: .aiVision,
            severity: decision.shouldAlert ? decision.severity : .info,
            headline: decision.headline,
            ocrExcerpt: cleanedExcerpt,
            detectedValue: nil,
            triggeredAt: Date(),
            snapshotID: nil,
            aiSummary: decision.summary,
            complexity: decision.complexity,
            needsQuickInput: decision.needsQuickInput,
            aiSuggestedActions: decision.suggestedActions
        )
        let entry = snapStore.saveSnapshot(for: pinID, pixelBuffer: buffer, alert: alert)
        alert.snapshotID = entry?.id

        DispatchQueue.main.async { [weak self] in
            self?.onAlert?(alert, entry)
        }
    }

    public static func encodeJPEG(
        from pixelBuffer: CVPixelBuffer,
        maxWidth: CGFloat = 960,
        quality: CGFloat = 0.65
    ) -> Data? {
        autoreleasepool {
            var image = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = image.extent
            guard extent.width > 0, extent.height > 0 else { return nil }
            if extent.width > maxWidth {
                let scale = maxWidth / extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            guard let cgImage = SharedCIContext.shared.createCGImage(image, from: image.extent) else {
                return nil
            }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                data,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
            CGImageDestinationAddImage(dest, cgImage, options)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return data as Data
        }
    }

    private static func runVisionOCR(on pixelBuffer: CVPixelBuffer) -> String {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false

            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let maxEdge = max(width, height)
            let handler: VNImageRequestHandler
            if maxEdge > 1280 {
                let scale = 1280.0 / CGFloat(maxEdge)
                let scaled = CIImage(cvPixelBuffer: pixelBuffer).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                if let cgImage = SharedCIContext.shared.createCGImage(scaled, from: scaled.extent) {
                    handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
                } else {
                    handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
                }
            } else {
                handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            }

            do {
                try handler.perform([request])
                return request.results?
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n") ?? ""
            } catch {
                return ""
            }
        }
    }
}
