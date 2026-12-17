import AppKit
@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import DingPinCore
import Foundation
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

public struct EncodedPinFrame: Sendable {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let frameHash: String

    public init(jpegData: Data, width: Int, height: Int, frameHash: String) {
        self.jpegData = jpegData
        self.width = width
        self.height = height
        self.frameHash = frameHash
    }
}

/// Thread-safe audio sample buffer wrapper for forwarding ScreenCaptureKit audio frames.
public struct SendableAudioSample: @unchecked Sendable {
    public let sampleBuffer: CMSampleBuffer
    public let rms: Float

    public init(sampleBuffer: CMSampleBuffer, rms: Float) {
        self.sampleBuffer = sampleBuffer
        self.rms = rms
    }
}

private struct SendableSCStream: @unchecked Sendable {
    let stream: SCStream
    init(_ stream: SCStream) { self.stream = stream }
}

private struct SendableStreamConfig: @unchecked Sendable {
    let config: SCStreamConfiguration
    init(_ config: SCStreamConfiguration) { self.config = config }
}

public enum CaptureVisibilityMode: Equatable, Sendable {
    case activeCanvas(targetSizePoints: CGSize, opticalZoom: CGFloat)
    case dockedThumbnail
    case backgroundWatchOnly

    fileprivate var rendersCanvas: Bool {
        if case .activeCanvas = self { return true }
        return false
    }

    fileprivate static func needsReconfigure(from old: CaptureVisibilityMode, to new: CaptureVisibilityMode) -> Bool {
        switch (old, new) {
        case (.backgroundWatchOnly, .backgroundWatchOnly), (.dockedThumbnail, .dockedThumbnail):
            return false
        case let (.activeCanvas(sa, za), .activeCanvas(sb, zb)):
            let maxA = max(sa.width, sa.height) * max(1.0, za)
            let maxB = max(sb.width, sb.height) * max(1.0, zb)
            if maxA <= 1 && maxB <= 1 { return false }
            if (maxA <= 1) != (maxB <= 1) { return true }
            return abs(maxA - maxB) > max(48.0, maxA * 0.12)
        default:
            return true
        }
    }
}

/// Manages one live `SCStream`, ColorSync P3 calibration, 32x32 luma MAD dynamic FPS throttling,
/// 5-state resilience/self-healing, serialized reconfiguration, and zero-copy GPU `IOSurface` rendering.
private struct SendableHubSampleBuffer: @unchecked Sendable {
    let value: CMSampleBuffer
}

public final class CaptureStreamController: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let pinID: UUID

    private let captureQueue: DispatchQueue
    private let audioQueue: DispatchQueue
    private let stateLock = NSLock()

    private var onRenderFrame: (@MainActor @Sendable (SendablePixelBuffer) -> Void)?
    private var extraRenderConsumers: [UUID: @MainActor @Sendable (SendablePixelBuffer) -> Void] = [:]
    private var visibilityMode: CaptureVisibilityMode = .activeCanvas(targetSizePoints: .zero, opticalZoom: 1.0)
    private var frameSequence: UInt64 = 0
    private var botResolution = 0

    // A docked preview alone is too small to preserve unread dots and sidebar labels.
    func setBotResolution(_ dimension: Int) {
        let mode = stateLock.withLock { () -> CaptureVisibilityMode? in
            guard dimension != botResolution else { return nil }
            botResolution = dimension
            return visibilityMode
        }
        if let mode { setVisibilityMode(mode, force: true) }
    }

    var hasWindowSource: Bool { stateLock.withLock { stageDisplayOverride == nil && activeSpec.kind == .window } }
    private var stream: SCStream?
    private var sharedStreamToken: SharedWindowStreamToken?
    private var activeSpec: PinSourceSpec
    private var useDisplayP3: Bool
    private var dynamicFPSEnabled: Bool
    private var showsCursor: Bool
    private var keepRendering: Bool

    private var lifecycle = CaptureLifecycleMachine(maxReconnectAttempts: 3)
    private var fpsGovernor = DynamicFPSGovernor(activeFPS: 30, idleFPS: 5, idleDelaySeconds: 3.0, madThreshold: 0.005)
    private var previousLuma: [UInt8]?
    private var lumaScratch: [UInt8] = []
    private var lastReportedFPS: Int = 30
    private var isPausedForSleep = false
    private var isStopped = false
    private var currentScaleFactor: CGFloat = 2.0
    private var targetProcessID: Int32?
    private var latestSourceFrameCG: CGRect?
    private var latestPixelBuffer: SendablePixelBuffer?
    private var pendingRenderFrame: SendablePixelBuffer?
    private var isRenderDispatchScheduled = false
    private var isUpdatingConfiguration = false
    private var pendingConfiguration: SCStreamConfiguration?
    private var capturesAudioEnabled = false
    private var capturesMicrophoneEnabled = false
    private var hasAttachedAudioOutput = false
    private var hasAttachedMicOutput = false
    private var isFrozen = false
    private var frameRateMode: PinFrameRateMode = .smartDynamic
    private var initialContentFilter: SCContentFilter?
    private var stageDisplayOverride: (displayID: CGDirectDisplayID, includeOnlyPID: Int32)?
    private var stageDisplaySizePoints: CGSize?
    private var companionFrameObserver: (@Sendable () -> Void)?
    private var onVideoFrame: (@Sendable (SendablePixelBuffer, CMTime) -> Void)?
    private var lastLiveBoundsCheckUptime: TimeInterval = 0
    private var lastCheckedContentRect: CGRect = .zero
    private var trailingResizeCheckTask: Task<Void, Never>?

    public var onStateChanged: (@Sendable (CaptureState, PinSourceSpec) -> Void)?
    public var onWatchFrame: (@Sendable (SendablePixelBuffer) -> Void)?
    private var replayFrameHandler: (@Sendable (SendablePixelBuffer, Bool) -> Void)?
    public var onReplayFrame: (@Sendable (SendablePixelBuffer, Bool) -> Void)? {
        get { stateLock.withLock { replayFrameHandler } }
        set { stateLock.withLock { replayFrameHandler = newValue } }
    }
    public var onAudioSample: (@Sendable (SendableAudioSample) -> Void)?
    public var onMicrophoneSample: (@Sendable (SendableAudioSample) -> Void)?

    public init(
        pinID: UUID,
        spec: PinSourceSpec,
        onRenderFrame: @escaping @MainActor @Sendable (SendablePixelBuffer) -> Void,
        useDisplayP3: Bool,
        dynamicFPSEnabled: Bool,
        showsCursor: Bool,
        keepRendering: Bool,
        frameRateMode: PinFrameRateMode = .smartDynamic,
        initialContentFilter: SCContentFilter? = nil
    ) {
        self.pinID = pinID
        self.activeSpec = spec
        self.onRenderFrame = onRenderFrame
        self.useDisplayP3 = useDisplayP3
        self.dynamicFPSEnabled = dynamicFPSEnabled
        self.showsCursor = showsCursor
        self.keepRendering = keepRendering
        self.frameRateMode = frameRateMode
        self.initialContentFilter = initialContentFilter
        self.captureQueue = DispatchQueue(
            label: "app.tally.capture.\(pinID.uuidString)",
            qos: .userInteractive
        )
        self.audioQueue = DispatchQueue(
            label: "app.tally.audio.\(pinID.uuidString)",
            qos: .userInteractive
        )
        super.init()
    }

    public func currentSpec() -> PinSourceSpec {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeSpec
    }

    public func currentTargetPID() -> Int32? {
        stateLock.withLock { targetProcessID }
    }

    public func currentSourceFrameCG() -> CGRect? {
        stateLock.withLock { latestSourceFrameCG }
    }

    public func snapshotLatestPixelBuffer() -> SendablePixelBuffer? {
        stateLock.withLock { latestPixelBuffer }
    }

    public func latestFrameSnapshot() -> (frame: SendablePixelBuffer, sequence: UInt64)? {
        stateLock.withLock { latestPixelBuffer.map { ($0, frameSequence) } }
    }

    public func currentFrameSequence() -> UInt64 {
        stateLock.withLock { frameSequence }
    }

    public func setRenderConsumer(id: UUID, handler: (@MainActor @Sendable (SendablePixelBuffer) -> Void)?) {
        let latestToDeliver: SendablePixelBuffer? = stateLock.withLock {
            if let handler {
                extraRenderConsumers[id] = handler
                return latestPixelBuffer
            } else {
                extraRenderConsumers.removeValue(forKey: id)
                return nil
            }
        }
        if let handler, let latestToDeliver {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    handler(latestToDeliver)
                }
            }
        }
    }

    public func removeRenderConsumer(id: UUID) {
        stateLock.withLock {
            _ = extraRenderConsumers.removeValue(forKey: id)
        }
    }

    private func applyConfigOrSharedDemand(
        stream activeStream: SCStream?,
        token: SharedWindowStreamToken?,
        spec: PinSourceSpec,
        fps: Int,
        scale: CGFloat,
        useDisplayP3: Bool,
        showsCursor: Bool,
        capturesAudio: Bool,
        captureMicrophone: Bool,
        visibility: CaptureVisibilityMode? = nil,
        hasRemoteConsumer: Bool? = nil
    ) {
        let config = buildConfiguration(
            for: spec,
            targetFPS: fps,
            scaleFactor: scale,
            useDisplayP3: useDisplayP3,
            showsCursor: showsCursor,
            capturesAudio: capturesAudio,
            captureMicrophone: captureMicrophone,
            visibility: visibility,
            hasRemoteConsumer: hasRemoteConsumer
        )
        if let activeStream {
            scheduleStreamConfigurationUpdate(config, on: activeStream)
        } else if let token {
            let demand = SharedWindowStreamDemand(
                width: config.width,
                height: config.height,
                fps: fps,
                showsCursor: showsCursor,
                useDisplayP3: useDisplayP3,
                prefersBGRA: true,
                ignoreShadows: true,
                includeChildWindows: false
            )
            SharedWindowStreamHub.shared.updateDemand(demand, for: token)
        }
    }

    public func setVisibilityMode(_ mode: CaptureVisibilityMode, force: Bool = false) {
        let update = stateLock.withLock { () -> (stream: SCStream?, token: SharedWindowStreamToken?, spec: PinSourceSpec, fps: Int, scale: CGFloat, p3: Bool, cursor: Bool, audio: Bool, mic: Bool, visibility: CaptureVisibilityMode, hasRemote: Bool)? in
            let needsUpdate = CaptureVisibilityMode.needsReconfigure(from: visibilityMode, to: mode)
            visibilityMode = mode
            if !mode.rendersCanvas && extraRenderConsumers.isEmpty { pendingRenderFrame = nil }
            guard force || needsUpdate, !isStopped, !isPausedForSleep, (stream != nil || sharedStreamToken != nil) else { return nil }
            let eff = effectiveConfigurationSpecLocked()
            return (
                stream,
                sharedStreamToken,
                eff.spec,
                resolvedTargetFPSLocked(),
                currentScaleFactor,
                useDisplayP3,
                eff.showsCursor,
                capturesAudioEnabled,
                capturesMicrophoneEnabled,
                mode,
                onVideoFrame != nil
            )
        }
        guard let u = update else { return }
        applyConfigOrSharedDemand(
            stream: u.stream,
            token: u.token,
            spec: u.spec,
            fps: u.fps,
            scale: u.scale,
            useDisplayP3: u.p3,
            showsCursor: u.cursor,
            capturesAudio: u.audio,
            captureMicrophone: u.mic,
            visibility: u.visibility,
            hasRemoteConsumer: u.hasRemote
        )
    }

    public func setCompanionFrameObserver(_ observer: (@Sendable () -> Void)?) {
        stateLock.withLock {
            companionFrameObserver = observer
        }
    }

    public func setVideoFrameHandler(_ handler: (@Sendable (SendablePixelBuffer, CMTime) -> Void)?) {
        let update = stateLock.withLock { () -> (stream: SCStream?, token: SharedWindowStreamToken?, spec: PinSourceSpec, fps: Int, scale: CGFloat, p3: Bool, cursor: Bool, audio: Bool, mic: Bool, visibility: CaptureVisibilityMode, hasRemote: Bool)? in
            let hadHandler = (onVideoFrame != nil)
            let willHaveHandler = (handler != nil)
            onVideoFrame = handler
            guard hadHandler != willHaveHandler, !isStopped, !isPausedForSleep, (stream != nil || sharedStreamToken != nil) else { return nil }
            let eff = effectiveConfigurationSpecLocked()
            return (
                stream,
                sharedStreamToken,
                eff.spec,
                resolvedTargetFPSLocked(),
                currentScaleFactor,
                useDisplayP3,
                eff.showsCursor,
                capturesAudioEnabled,
                capturesMicrophoneEnabled,
                visibilityMode,
                willHaveHandler
            )
        }
        guard let u = update else { return }
        applyConfigOrSharedDemand(
            stream: u.stream,
            token: u.token,
            spec: u.spec,
            fps: u.fps,
            scale: u.scale,
            useDisplayP3: u.p3,
            showsCursor: u.cursor,
            capturesAudio: u.audio,
            captureMicrophone: u.mic,
            visibility: u.visibility,
            hasRemoteConsumer: u.hasRemote
        )
    }

    public func setStageDisplayOverride(displayID: CGDirectDisplayID?, includeOnlyPID: Int32?) {
        let shouldRestart: Bool = stateLock.withLock {
            let newValue: (displayID: CGDirectDisplayID, includeOnlyPID: Int32)?
            if let displayID, displayID != 0, let includeOnlyPID {
                newValue = (displayID, includeOnlyPID)
            } else {
                newValue = nil
            }
            let same = (stageDisplayOverride?.displayID == newValue?.displayID) &&
                       (stageDisplayOverride?.includeOnlyPID == newValue?.includeOnlyPID)
            if same {
                return false
            }
            stageDisplayOverride = newValue
            if newValue == nil {
                stageDisplaySizePoints = nil
            }
            return !isStopped
        }
        guard shouldRestart else { return }
        Task {
            await self.startStreamAsync()
        }
    }

    public func snapshotThumbnailCGImage(maxWidth: CGFloat = 240) -> CGImage? {
        guard let wrapped = snapshotLatestPixelBuffer() else { return nil }
        let pb = wrapped.buffer
        let w = CGFloat(CVPixelBufferGetWidth(pb))
        let h = CGFloat(CVPixelBufferGetHeight(pb))
        guard w > 1, h > 1 else { return nil }
        return autoreleasepool {
            let ci = CIImage(cvPixelBuffer: pb)
            let scale = min(1.0, maxWidth / w)
            let targetW = max(16, (w * scale).rounded())
            let targetH = max(16, (h * scale).rounded())
            let scaled = scale < 0.99 ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ci
            return SharedCIContext.shared.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        }
    }

    public func snapshotThumbnailNSImage(maxWidth: CGFloat = 240) -> NSImage? {
        guard let cg = snapshotThumbnailCGImage(maxWidth: maxWidth) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    public func snapshotJPEGFrame(
        maxWidth: CGFloat = 900,
        quality: CGFloat = 0.65,
        skipIfMatchingHash: String? = nil
    ) -> (frame: EncodedPinFrame?, unchanged: Bool) {
        guard let wrapped = snapshotLatestPixelBuffer() else {
            return (nil, false)
        }
        let pb = wrapped.buffer
        let frameHash = Self.computeQuantizedLumaHash(for: pb)
        if let skipIfMatchingHash, !skipIfMatchingHash.isEmpty, skipIfMatchingHash == frameHash {
            return (nil, true)
        }

        let w = CGFloat(CVPixelBufferGetWidth(pb))
        let h = CGFloat(CVPixelBufferGetHeight(pb))
        guard w > 1, h > 1 else {
            return (nil, false)
        }

        let targetW: Int
        let targetH: Int
        let cgImage: CGImage?
        (targetW, targetH, cgImage) = autoreleasepool {
            let ci = CIImage(cvPixelBuffer: pb)
            let scale = min(1.0, max(120, maxWidth) / w)
            let tw = max(16, Int((w * scale).rounded()))
            let th = max(16, Int((h * scale).rounded()))
            let scaled = scale < 0.99 ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ci
            let rect = CGRect(x: 0, y: 0, width: tw, height: th)
            return (tw, th, SharedCIContext.shared.createCGImage(scaled, from: rect))
        }
        guard let cg = cgImage else {
            return (nil, false)
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return (nil, false)
        }
        let clampedQuality = min(max(quality, 0.2), 0.95)
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: clampedQuality]
        CGImageDestinationAddImage(dest, cg, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return (nil, false)
        }

        let frame = EncodedPinFrame(
            jpegData: outData as Data,
            width: targetW,
            height: targetH,
            frameHash: frameHash
        )
        return (frame, false)
    }

    private static func computeQuantizedLumaHash(for pixelBuffer: CVPixelBuffer) -> String {
        guard let luma = FrameChangeDetector.extractDownsampledLuma(from: pixelBuffer, gridSize: 32) else {
            return UUID().uuidString
        }
        var hash: UInt64 = 14695981039346656037
        for byte in luma {
            let quantized = byte >> 3
            hash ^= UInt64(quantized)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }

    private func effectiveConfigurationSpecLocked() -> (spec: PinSourceSpec, showsCursor: Bool) {
        if stageDisplayOverride != nil, let stageSize = stageDisplaySizePoints {
            var stagedSpec = activeSpec
            stagedSpec.sourceSizePoints = stageSize
            stagedSpec.normalizedCrop = .full
            return (stagedSpec, true)
        }
        return (activeSpec, showsCursor)
    }

    public func setFrozen(_ frozen: Bool) {
        let update = stateLock.withLock { () -> (stream: SCStream?, token: SharedWindowStreamToken?, spec: PinSourceSpec, fps: Int, scale: CGFloat, p3: Bool, cursor: Bool, audio: Bool, mic: Bool)? in
            guard self.isFrozen != frozen else { return nil }
            self.isFrozen = frozen
            guard self.stream != nil || self.sharedStreamToken != nil else { return nil }
            let fps = resolvedTargetFPSLocked()
            let eff = effectiveConfigurationSpecLocked()
            return (self.stream, self.sharedStreamToken, eff.spec, fps, currentScaleFactor, useDisplayP3, eff.showsCursor, capturesAudioEnabled, capturesMicrophoneEnabled)
        }
        guard let u = update else { return }
        applyConfigOrSharedDemand(
            stream: u.stream,
            token: u.token,
            spec: u.spec,
            fps: u.fps,
            scale: u.scale,
            useDisplayP3: u.p3,
            showsCursor: u.cursor,
            capturesAudio: u.audio,
            captureMicrophone: u.mic
        )
    }

    public func setFrameRateMode(_ mode: PinFrameRateMode) {
        let update = stateLock.withLock { () -> (stream: SCStream?, token: SharedWindowStreamToken?, spec: PinSourceSpec, fps: Int, scale: CGFloat, p3: Bool, cursor: Bool, audio: Bool, mic: Bool)? in
            self.frameRateMode = mode
            guard self.stream != nil || self.sharedStreamToken != nil else { return nil }
            let fps = resolvedTargetFPSLocked()
            let eff = effectiveConfigurationSpecLocked()
            return (self.stream, self.sharedStreamToken, eff.spec, fps, currentScaleFactor, useDisplayP3, eff.showsCursor, capturesAudioEnabled, capturesMicrophoneEnabled)
        }
        guard let u = update else { return }
        applyConfigOrSharedDemand(
            stream: u.stream,
            token: u.token,
            spec: u.spec,
            fps: u.fps,
            scale: u.scale,
            useDisplayP3: u.p3,
            showsCursor: u.cursor,
            capturesAudio: u.audio,
            captureMicrophone: u.mic
        )
    }

    public func updateCropRect(_ normalizedCrop: NormalizedRect) {
        let clamped = normalizedCrop.clamped()
        let update = stateLock.withLock { () -> (stream: SCStream?, token: SharedWindowStreamToken?, needsRestartForCrop: Bool, configSpec: PinSourceSpec, emittedSpec: PinSourceSpec, fps: Int, scale: CGFloat, p3: Bool, cursor: Bool, audio: Bool, mic: Bool, state: CaptureState) in
            self.activeSpec.normalizedCrop = clamped
            let fps = resolvedTargetFPSLocked()
            let eff = effectiveConfigurationSpecLocked()
            let needsRestart = !isStopped && !isPausedForSleep && self.sharedStreamToken != nil && !clamped.isFull
            return (stream, sharedStreamToken, needsRestart, eff.spec, activeSpec, fps, currentScaleFactor, useDisplayP3, eff.showsCursor, capturesAudioEnabled, capturesMicrophoneEnabled, lifecycle.state)
        }
        emitState(update.state, spec: update.emittedSpec)
        if update.needsRestartForCrop {
            Task { await self.startStreamAsync() }
            return
        }
        guard update.stream != nil || update.token != nil else { return }
        applyConfigOrSharedDemand(
            stream: update.stream,
            token: update.token,
            spec: update.configSpec,
            fps: update.fps,
            scale: update.scale,
            useDisplayP3: update.p3,
            showsCursor: update.cursor,
            capturesAudio: update.audio,
            captureMicrophone: update.mic
        )
    }

    private func resolvedTargetFPSLocked() -> Int {
        if isFrozen { return 1 }
        let baseFPS: Int
        if let fixed = frameRateMode.targetFPS {
            baseFPS = fixed
        } else {
            baseFPS = dynamicFPSEnabled ? fpsGovernor.currentFPS : 30
        }
        if onVideoFrame == nil {
            switch visibilityMode {
            case .backgroundWatchOnly:
                return 1
            case .dockedThumbnail:
                return min(5, baseFPS)
            case .activeCanvas:
                break
            }
        }
        return baseFPS
    }

    public func start() {
        stateLock.lock()
        isStopped = false
        isPausedForSleep = false
        lifecycle.resetForManualReconnect()
        let specCopy = activeSpec
        stateLock.unlock()

        emitState(.initializing, spec: specCopy)

        Task {
            await self.startStreamAsync()
        }
    }

    public func stop() {
        stateLock.lock()
        isStopped = true
        let streamToStop = stream
        stream = nil
        let tokenToUnsub = sharedStreamToken
        sharedStreamToken = nil
        latestPixelBuffer = nil
        pendingRenderFrame = nil
        isRenderDispatchScheduled = false
        pendingConfiguration = nil
        isUpdatingConfiguration = false
        let resizeTask = trailingResizeCheckTask
        trailingResizeCheckTask = nil
        stateLock.unlock()

        resizeTask?.cancel()

        if let streamToStop {
            Task {
                try? await streamToStop.stopCapture()
            }
        }
        if let tokenToUnsub {
            Task {
                await SharedWindowStreamHub.shared.unsubscribe(tokenToUnsub)
            }
        }
    }

    public func pauseForSleep() {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        let action = lifecycle.handle(.systemSleep)
        let streamToStop = stream
        var tokenToUnsub: SharedWindowStreamToken?
        if action == .pauseStream {
            isPausedForSleep = true
            stream = nil
            tokenToUnsub = sharedStreamToken
            sharedStreamToken = nil
            latestPixelBuffer = nil
            pendingRenderFrame = nil
            isRenderDispatchScheduled = false
            pendingConfiguration = nil
            isUpdatingConfiguration = false
            trailingResizeCheckTask?.cancel()
            trailingResizeCheckTask = nil
        }
        stateLock.unlock()

        if let streamToStop {
            Task {
                try? await streamToStop.stopCapture()
            }
        }
        if let tokenToUnsub {
            Task {
                await SharedWindowStreamHub.shared.unsubscribe(tokenToUnsub)
            }
        }
    }

    public func resumeAfterWake() {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isPausedForSleep = false
        let action = lifecycle.handle(.systemWake)
        let state = lifecycle.state
        let specCopy = activeSpec
        stateLock.unlock()

        emitState(state, spec: specCopy)
        if action == .resumeOrReconnect {
            Task {
                await self.attemptReconnect(attempt: 1)
            }
        }
    }

    public func updateOptions(
        useDisplayP3: Bool,
        dynamicFPSEnabled: Bool,
        showsCursor: Bool,
        keepRendering: Bool
    ) {
        stateLock.lock()
        self.useDisplayP3 = useDisplayP3
        self.dynamicFPSEnabled = dynamicFPSEnabled
        self.showsCursor = showsCursor
        self.keepRendering = keepRendering
        let activeStream = self.stream
        let activeToken = self.sharedStreamToken
        let eff = effectiveConfigurationSpecLocked()
        let scale = self.currentScaleFactor
        let fps = resolvedTargetFPSLocked()
        let audioState = (audio: capturesAudioEnabled, mic: capturesMicrophoneEnabled)
        stateLock.unlock()

        guard activeStream != nil || activeToken != nil else { return }
        applyConfigOrSharedDemand(
            stream: activeStream,
            token: activeToken,
            spec: eff.spec,
            fps: fps,
            scale: scale,
            useDisplayP3: useDisplayP3,
            showsCursor: eff.showsCursor,
            capturesAudio: audioState.audio,
            captureMicrophone: audioState.mic
        )
    }

    /// 按需开关单窗应用音频与可选麦克风双轨采集（不中断画面流）
    public func setAudioCapture(enabled: Bool, includeMicrophone: Bool) {
        let params = stateLock.withLock { () -> (needStreamRestart: Bool, stream: SCStream?, spec: PinSourceSpec, fps: Int, scale: CGFloat, p3: Bool, cursor: Bool, needAddAudio: Bool, needRemoveAudio: Bool, needAddMic: Bool, needRemoveMic: Bool) in
            capturesAudioEnabled = enabled
            capturesMicrophoneEnabled = enabled && includeMicrophone

            let needRestart = enabled && !isStopped && !isPausedForSleep && stream == nil && sharedStreamToken != nil

            let addAudio = enabled && !hasAttachedAudioOutput && stream != nil
            let removeAudio = !enabled && hasAttachedAudioOutput && stream != nil
            let addMic = enabled && includeMicrophone && !hasAttachedMicOutput && stream != nil
            let removeMic = (!enabled || !includeMicrophone) && hasAttachedMicOutput && stream != nil

            if stream != nil {
                if addAudio { hasAttachedAudioOutput = true }
                if removeAudio { hasAttachedAudioOutput = false }
                if addMic { hasAttachedMicOutput = true }
                if removeMic { hasAttachedMicOutput = false }
            }

            let fps = resolvedTargetFPSLocked()
            let eff = effectiveConfigurationSpecLocked()
            return (needRestart, stream, eff.spec, fps, currentScaleFactor, useDisplayP3, eff.showsCursor, addAudio, removeAudio, addMic, removeMic)
        }

        if params.needStreamRestart {
            Task { await self.startStreamAsync() }
            return
        }

        guard let activeStream = params.stream else { return }
        let config = buildConfiguration(
            for: params.spec,
            targetFPS: params.fps,
            scaleFactor: params.scale,
            useDisplayP3: params.p3,
            showsCursor: params.cursor,
            capturesAudio: enabled,
            captureMicrophone: enabled && includeMicrophone
        )

        Task {
            do {
                if params.needAddAudio {
                    try activeStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.audioQueue)
                }
                if params.needAddMic {
                    if #available(macOS 15.0, *) {
                        try activeStream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: self.audioQueue)
                    }
                }
                try await activeStream.updateConfiguration(config)
                if params.needRemoveMic {
                    if #available(macOS 15.0, *) {
                        try? activeStream.removeStreamOutput(self, type: .microphone)
                    }
                }
                if params.needRemoveAudio {
                    try? activeStream.removeStreamOutput(self, type: .audio)
                }
            } catch {
                DiagnosticLogger.capture.warning("setAudioCapture reconfiguration failed for \(self.pinID): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - SCStream Setup & Reconnect

    private func startStreamAsync() async {
        do {
            let (previousStream, previousToken) = stateLock.withLock { () -> (SCStream?, SharedWindowStreamToken?) in
                let old = self.stream
                self.stream = nil
                let oldToken = self.sharedStreamToken
                self.sharedStreamToken = nil
                self.pendingConfiguration = nil
                self.isUpdatingConfiguration = false
                return (old, oldToken)
            }
            if let previousStream {
                try? await previousStream.stopCapture()
            }
            if let previousToken {
                await SharedWindowStreamHub.shared.unsubscribe(previousToken)
            }

            let snapshot = try await WindowDiscovery.fetchShareableTargets(onScreenOnly: false)

            let snapshotState = stateLock.withLock {
                let consumedFilter = self.initialContentFilter
                self.initialContentFilter = nil
                return (
                    stopped: isStopped,
                    spec: activeSpec,
                    p3: useDisplayP3,
                    cursor: showsCursor,
                    initialFilter: consumedFilter,
                    stageOverride: stageDisplayOverride
                )
            }
            guard !snapshotState.stopped else { return }
            var spec = snapshotState.spec
            var configSpec = spec
            let p3 = snapshotState.p3
            var effectiveCursor = snapshotState.cursor

            let filter: SCContentFilter
            let resolvedScaleFactor: CGFloat
            var resolvedPID: Int32?
            var resolvedFrameCG: CGRect?
            var resolvedStageSize: CGSize?

            if let stage = snapshotState.stageOverride,
               let stageDisplay = snapshot.displays.first(where: { $0.displayID == stage.displayID }) {
                if let targetApp = snapshot.applications.first(where: { $0.processID == stage.includeOnlyPID }) {
                    filter = SCContentFilter(display: stageDisplay, including: [targetApp], exceptingWindows: [])
                } else {
                    let excluded = snapshot.ownApplication.map { [$0] } ?? []
                    filter = SCContentFilter(display: stageDisplay, excludingApplications: excluded, exceptingWindows: [])
                }
                resolvedScaleFactor = CGFloat(max(1.0, filter.pointPixelScale))
                let sSize = CGSize(width: CGFloat(stageDisplay.width), height: CGFloat(stageDisplay.height))
                resolvedStageSize = sSize
                configSpec.sourceSizePoints = sSize
                configSpec.normalizedCrop = .full
                resolvedPID = stage.includeOnlyPID
                resolvedFrameCG = stageDisplay.frame
                effectiveCursor = true
            } else {
                switch spec.kind {
                case .window, .windowRegion:
                    if let matched = WindowReconnectMatcher.findBestMatch(target: spec, candidates: snapshot.windows),
                       let scWindow = snapshot.rawWindowsByID[matched.windowID] {
                        spec.windowID = matched.windowID
                        spec.windowTitle = matched.title
                        spec.sourceSizePoints = matched.frame.size
                        configSpec = spec
                        resolvedPID = matched.processID
                        resolvedFrameCG = matched.frame
                        filter = SCContentFilter(desktopIndependentWindow: scWindow)
                        resolvedScaleFactor = CGFloat(max(1.0, filter.pointPixelScale))
                    } else if spec.kind == .window, let preselectedFilter = snapshotState.initialFilter {
                        filter = preselectedFilter
                        resolvedScaleFactor = CGFloat(max(1.0, filter.pointPixelScale))
                        if #available(macOS 15.2, *), let scWin = preselectedFilter.includedWindows.first {
                            spec.windowID = scWin.windowID
                            let trimmed = (scWin.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                spec.windowTitle = trimmed
                            }
                            if scWin.frame.width > 1, scWin.frame.height > 1 {
                                spec.sourceSizePoints = scWin.frame.size
                                resolvedFrameCG = scWin.frame
                            }
                            resolvedPID = scWin.owningApplication?.processID
                            configSpec = spec
                        }
                    } else {
                        handleStartupMissingSource(reason: .windowClosed)
                        return
                    }

                case .display, .spaceRegion:
                    let display = snapshot.displays.first(where: { $0.displayID == spec.displayID }) ?? snapshot.displays.first
                    guard let targetDisplay = display else {
                        handleStartupMissingSource(reason: .displayDisconnected)
                        return
                    }
                    spec.displayID = targetDisplay.displayID
                    spec.sourceSizePoints = CGSize(width: CGFloat(targetDisplay.width), height: CGFloat(targetDisplay.height))
                    configSpec = spec
                    resolvedFrameCG = targetDisplay.frame
                    let excluded = snapshot.ownApplication.map { [$0] } ?? []
                    filter = SCContentFilter(display: targetDisplay, excludingApplications: excluded, exceptingWindows: [])
                    resolvedScaleFactor = CGFloat(max(1.0, filter.pointPixelScale))

                case .pinnedDesktop:
                    let display = snapshot.displays.first(where: { $0.displayID == spec.displayID }) ?? snapshot.displays.first
                    guard let targetDisplay = display else {
                        handleStartupMissingSource(reason: .displayDisconnected)
                        return
                    }
                    spec.displayID = targetDisplay.displayID
                    spec.sourceSizePoints = CGSize(width: CGFloat(targetDisplay.width), height: CGFloat(targetDisplay.height))
                    configSpec = spec
                    resolvedFrameCG = targetDisplay.frame
                    let includedWindows = spec.pinnedWindowIDs.compactMap { snapshot.rawWindowsByID[$0] }
                    if !includedWindows.isEmpty {
                        filter = SCContentFilter(display: targetDisplay, including: includedWindows)
                    } else {
                        let excluded = snapshot.ownApplication.map { [$0] } ?? []
                        filter = SCContentFilter(display: targetDisplay, excludingApplications: excluded, exceptingWindows: [])
                    }
                    resolvedScaleFactor = CGFloat(max(1.0, filter.pointPixelScale))
                }
            }

            let fps = stateLock.withLock { () -> Int in
                activeSpec = spec
                stageDisplaySizePoints = resolvedStageSize
                currentScaleFactor = resolvedScaleFactor
                targetProcessID = resolvedPID
                latestSourceFrameCG = resolvedFrameCG
                let target = resolvedTargetFPSLocked()
                lastReportedFPS = target
                return target
            }

            let audioFlags = stateLock.withLock { (audio: capturesAudioEnabled, mic: capturesMicrophoneEnabled) }
            let config = buildConfiguration(
                for: configSpec,
                targetFPS: fps,
                scaleFactor: resolvedScaleFactor,
                useDisplayP3: p3,
                showsCursor: effectiveCursor,
                capturesAudio: audioFlags.audio,
                captureMicrophone: audioFlags.mic
            )

            let sharedWindowID = configSpec.windowID ?? 0
            let canShareWindow = (snapshotState.stageOverride == nil &&
                configSpec.kind == .window &&
                configSpec.normalizedCrop.isFull &&
                !audioFlags.audio &&
                !audioFlags.mic &&
                sharedWindowID != 0)

            if canShareWindow {
                let demand = SharedWindowStreamDemand(
                    width: config.width,
                    height: config.height,
                    fps: fps,
                    showsCursor: effectiveCursor,
                    useDisplayP3: p3,
                    prefersBGRA: true,
                    ignoreShadows: true,
                    includeChildWindows: false
                )
                let hubToken = try await SharedWindowStreamHub.shared.subscribe(
                    windowID: sharedWindowID,
                    filter: filter,
                    demand: demand,
                    onSample: { [weak self] sampleBuffer in
                        let wrapped = SendableHubSampleBuffer(value: sampleBuffer)
                        self?.captureQueue.async { [weak self] in
                            self?.handleScreenSampleBuffer(wrapped.value)
                        }
                    },
                    onError: { [weak self] error in
                        self?.processLifecycleEvent(.streamError(error.localizedDescription))
                    }
                )

                let startResult: (shouldAbort: Bool, state: CaptureState) = stateLock.withLock {
                    if isStopped || isPausedForSleep || capturesAudioEnabled {
                        return (true, lifecycle.state)
                    }
                    sharedStreamToken = hubToken
                    hasAttachedAudioOutput = false
                    hasAttachedMicOutput = false
                    _ = lifecycle.handle(.reconnectSucceeded(fps: fps))
                    return (false, lifecycle.state)
                }
                if startResult.shouldAbort {
                    await SharedWindowStreamHub.shared.unsubscribe(hubToken)
                    return
                }
                emitState(startResult.state, spec: spec)
            } else {
                let newStream = SCStream(filter: filter, configuration: config, delegate: self)
                try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
                var attachedAudio = false
                var attachedMic = false
                if audioFlags.audio {
                    try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
                    attachedAudio = true
                    if audioFlags.mic {
                        if #available(macOS 15.0, *) {
                            try newStream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: audioQueue)
                            attachedMic = true
                        }
                    }
                }
                try await newStream.startCapture()

                let finalAttachedAudio = attachedAudio
                let finalAttachedMic = attachedMic
                let startResult: (shouldAbort: Bool, state: CaptureState) = stateLock.withLock {
                    if isStopped || isPausedForSleep {
                        return (true, lifecycle.state)
                    }
                    stream = newStream
                    hasAttachedAudioOutput = finalAttachedAudio
                    hasAttachedMicOutput = finalAttachedMic
                    _ = lifecycle.handle(.reconnectSucceeded(fps: fps))
                    return (false, lifecycle.state)
                }
                if startResult.shouldAbort {
                    try? await newStream.stopCapture()
                    return
                }
                let newState = startResult.state

                emitState(newState, spec: spec)
            }
        } catch {
            DiagnosticLogger.capture.error("startStreamAsync failed for \(self.pinID): \(error.localizedDescription)")
            processLifecycleEvent(.streamError(error.localizedDescription))
        }
    }

    private func handleStartupMissingSource(reason: SourceLossReason) {
        stateLock.lock()
        _ = lifecycle.handle(.sourceClosed)
        let state = CaptureState.sourceLost(reason: reason)
        let specCopy = activeSpec
        stream = nil
        sharedStreamToken = nil
        stateLock.unlock()
        emitState(state, spec: specCopy)
    }

    private func buildConfiguration(
        for spec: PinSourceSpec,
        targetFPS: Int,
        scaleFactor: CGFloat,
        useDisplayP3: Bool,
        showsCursor: Bool,
        capturesAudio: Bool = false,
        captureMicrophone: Bool = false,
        visibility: CaptureVisibilityMode? = nil,
        hasRemoteConsumer: Bool? = nil
    ) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let effectivePointsRect: CGRect
        if spec.normalizedCrop.isFull {
            effectivePointsRect = CGRect(origin: .zero, size: spec.sourceSizePoints)
        } else {
            effectivePointsRect = spec.normalizedCrop.toPointsRect(inSize: spec.sourceSizePoints)
            config.sourceRect = effectivePointsRect
        }

        let resolvedMode = visibility ?? stateLock.withLock { visibilityMode }
        let remoteActive = hasRemoteConsumer ?? stateLock.withLock { onVideoFrame != nil }
        let maxDim: Int
        if remoteActive {
            maxDim = 3840
        } else {
            switch resolvedMode {
            case .backgroundWatchOnly:
                maxDim = 960
            case .dockedThumbnail:
                maxDim = 640
            case .activeCanvas(let targetSize, let zoom):
                if targetSize.width > 32 && targetSize.height > 32 {
                    let longestPoints = max(targetSize.width, targetSize.height)
                    let scaled = Int(ceil(longestPoints * scaleFactor * max(1.0, zoom) * 1.15))
                    maxDim = min(3840, max(640, scaled))
                } else {
                    maxDim = 2560
                }
            }
        }

        let dims = CoordinateTransform.pixelDimensions(
            for: effectivePointsRect,
            scaleFactor: scaleFactor,
            maxDimension: max(maxDim, stateLock.withLock { botResolution })
        )
        config.width = dims.width
        config.height = dims.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = useDisplayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.capturesAudio = capturesAudio
        if capturesAudio {
            config.sampleRate = 48_000
            config.channelCount = 1
            config.excludesCurrentProcessAudio = true
            if #available(macOS 15.0, *) {
                config.captureMicrophone = captureMicrophone
            }
        }
        config.showsCursor = showsCursor
        config.queueDepth = 3
        if #available(macOS 14.2, *) {
            config.includeChildWindows = true
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, targetFPS)))
        return config
    }

    private func scheduleStreamConfigurationUpdate(_ config: SCStreamConfiguration, on targetStream: SCStream) {
        let shouldStart = stateLock.withLock { () -> Bool in
            guard !isStopped, stream === targetStream else { return false }
            pendingConfiguration = config
            if isUpdatingConfiguration {
                return false
            }
            isUpdatingConfiguration = true
            return true
        }
        guard shouldStart else { return }

        let boxedStream = SendableSCStream(targetStream)
        Task { [weak self] in
            while let self {
                let nextConfigBox: SendableStreamConfig? = self.stateLock.withLock {
                    guard !self.isStopped, self.stream === boxedStream.stream else {
                        self.pendingConfiguration = nil
                        self.isUpdatingConfiguration = false
                        return nil
                    }
                    guard let queued = self.pendingConfiguration else {
                        self.isUpdatingConfiguration = false
                        return nil
                    }
                    self.pendingConfiguration = nil
                    return SendableStreamConfig(queued)
                }
                guard let nextConfigBox else { break }
                try? await boxedStream.stream.updateConfiguration(nextConfigBox.config)
            }
        }
    }

    private func attemptReconnect(attempt: Int) async {
        let stopped = stateLock.withLock { isStopped || isPausedForSleep }
        guard !stopped else { return }

        DiagnosticLogger.capture.info("Reconnect attempt \(attempt) for pin \(self.pinID)")
        await startStreamAsync()
    }

    private func processLifecycleEvent(_ event: CaptureEvent) {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        let previousState = lifecycle.state
        let action = lifecycle.handle(event)
        let newState = lifecycle.state
        let specCopy = activeSpec
        // stop() needs both handles to unsubscribe shared and dedicated streams.
        stateLock.unlock()

        if newState != previousState { emitState(newState, spec: specCopy) }

        switch action {
        case .scheduleReconnect(let attempt, let delaySeconds):
            let streamToStop: SCStream?
            let tokenToUnsub: SharedWindowStreamToken?
            stateLock.lock()
            streamToStop = stream
            stream = nil
            tokenToUnsub = sharedStreamToken
            sharedStreamToken = nil
            stateLock.unlock()
            Task {
                if let streamToStop {
                    try? await streamToStop.stopCapture()
                }
                if let tokenToUnsub {
                    await SharedWindowStreamHub.shared.unsubscribe(tokenToUnsub)
                }
                try? await Task.sleep(for: .seconds(delaySeconds))
                await self.attemptReconnect(attempt: attempt)
            }
        case .teardownStream:
            stop()
        case .none, .pauseStream, .resumeOrReconnect:
            break
        }
    }

    private func emitState(_ state: CaptureState, spec: PinSourceSpec) {
        let callback = onStateChanged
        DispatchQueue.main.async {
            callback?(state, spec)
        }
    }

    // MARK: - SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            guard sampleBuffer.isValid else { return }
            let callback = stateLock.withLock { capturesAudioEnabled ? onAudioSample : nil }
            if let callback {
                let rms = Self.extractAudioRMS(from: sampleBuffer)
                callback(SendableAudioSample(sampleBuffer: sampleBuffer, rms: rms))
            }
            return
        }
        if #available(macOS 15.0, *), type == .microphone {
            guard sampleBuffer.isValid else { return }
            let callback = stateLock.withLock { capturesMicrophoneEnabled ? onMicrophoneSample : nil }
            if let callback {
                let rms = Self.extractAudioRMS(from: sampleBuffer)
                callback(SendableAudioSample(sampleBuffer: sampleBuffer, rms: rms))
            }
            return
        }
        guard type == .screen else { return }
        handleScreenSampleBuffer(sampleBuffer)
    }

    private func handleScreenSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        let shouldIgnore = stateLock.withLock { isStopped || isPausedForSleep }
        guard !shouldIgnore else { return }

        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let firstAttachment = attachments.first,
              let statusRaw = firstAttachment[SCStreamFrameInfo.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: statusRaw)
        else {
            return
        }

        switch frameStatus {
        case .complete, .started:
            guard sampleBuffer.isValid, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let contentRect = Self.extractContentRect(from: firstAttachment)
            checkAndSyncLiveWindowBoundsIfNeeded(contentRect: contentRect)
            let frozen = stateLock.withLock { isFrozen }
            if !frozen {
                let wrapped = SendablePixelBuffer(buffer: pixelBuffer)
                deliverFrameToCanvas(wrapped)
                evaluateDynamicFPSAndEmitFrame(wrapped)
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let (observer, videoHandler) = stateLock.withLock { (companionFrameObserver, onVideoFrame) }
                videoHandler?(wrapped, pts)
                observer?()
            }

        case .idle:
            checkAndSyncLiveWindowBoundsIfNeeded(contentRect: Self.extractContentRect(from: firstAttachment))
            processLifecycleEvent(.frameIdle)

        case .blank, .suspended:
            processLifecycleEvent(.frameBlankOrSuspended)

        case .stopped:
            processLifecycleEvent(.frameStopped)

        @unknown default:
            break
        }
    }

    private func deliverFrameToCanvas(_ wrapped: SendablePixelBuffer) {
        let shouldSchedule = stateLock.withLock { () -> Bool in
            guard !isStopped, !isPausedForSleep,
                  visibilityMode.rendersCanvas || !extraRenderConsumers.isEmpty else { return false }
            pendingRenderFrame = wrapped
            if isRenderDispatchScheduled {
                return false
            }
            isRenderDispatchScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let payload: (
                frame: SendablePixelBuffer?,
                stopped: Bool,
                handler: (@MainActor @Sendable (SendablePixelBuffer) -> Void)?,
                extras: [@MainActor @Sendable (SendablePixelBuffer) -> Void]
            ) = self.stateLock.withLock {
                self.isRenderDispatchScheduled = false
                let frame = self.pendingRenderFrame
                self.pendingRenderFrame = nil
                let handler = self.visibilityMode.rendersCanvas ? self.onRenderFrame : nil
                return (frame, self.isStopped || self.isPausedForSleep, handler, Array(self.extraRenderConsumers.values))
            }
            guard !payload.stopped, let frame = payload.frame else { return }
            MainActor.assumeIsolated {
                payload.handler?(frame)
                for extra in payload.extras {
                    extra(frame)
                }
            }
        }
    }

    private func evaluateDynamicFPSAndEmitFrame(_ wrappedBuffer: SendablePixelBuffer) {
        let pixelBuffer = wrappedBuffer.buffer
        let nowUptime = ProcessInfo.processInfo.systemUptime

        // Extract luma outside stateLock using a swapped reusable scratch buffer (zero lock hold on pixel reads).
        var (localScratch, needLuma) = stateLock.withLock { () -> ([UInt8], Bool) in
            var s: [UInt8] = []
            swap(&s, &lumaScratch)
            let needsDynamicFPS = dynamicFPSEnabled && (frameRateMode == .smartDynamic) && !isFrozen
                && !(visibilityMode == .backgroundWatchOnly && onVideoFrame == nil)
            let wanted = needsDynamicFPS || (replayFrameHandler != nil)
            return (s, wanted)
        }
        let hasExtractedLuma = needLuma
            ? FrameChangeDetector.extractDownsampledLuma(from: pixelBuffer, gridSize: 32, into: &localScratch)
            : false

        stateLock.lock()
        let dynamicEnabled = dynamicFPSEnabled && (frameRateMode == .smartDynamic) && !isFrozen
        let activeStream = stream
        let activeToken = sharedStreamToken
        let specCopy = activeSpec
        let eff = effectiveConfigurationSpecLocked()
        let p3 = useDisplayP3
        let scale = currentScaleFactor
        let audioOn = capturesAudioEnabled
        let micOn = capturesMicrophoneEnabled
        let watchCallback = onWatchFrame
        let replayCallback = replayFrameHandler

        var currentTargetFPS = resolvedTargetFPSLocked()
        var shouldThrottleUpdate = false
        var hasVisualChange = true

        if hasExtractedLuma {
            let mad: Double
            if let prev = previousLuma, prev.count == localScratch.count {
                mad = FrameChangeDetector.computeSampledMAD(previous: prev, current: localScratch)
                hasVisualChange = mad >= 0.005
                lumaScratch = prev
            } else {
                mad = 1.0
                hasVisualChange = true
            }
            previousLuma = localScratch
            if dynamicEnabled {
                let decision = fpsGovernor.evaluateFrame(mad: mad, timestamp: nowUptime)
                currentTargetFPS = decision.targetFPS
                if onVideoFrame == nil {
                    switch visibilityMode {
                    case .backgroundWatchOnly:
                        currentTargetFPS = 1
                    case .dockedThumbnail:
                        currentTargetFPS = min(5, currentTargetFPS)
                    case .activeCanvas:
                        break
                    }
                }
                shouldThrottleUpdate = (currentTargetFPS != lastReportedFPS)
            }
        } else {
            lumaScratch = localScratch
            if dynamicEnabled {
                currentTargetFPS = resolvedTargetFPSLocked()
            }
        }

        let wasStreamingWithSameFPS: Bool
        if case .streaming(let oldFPS) = lifecycle.state, oldFPS == currentTargetFPS {
            wasStreamingWithSameFPS = true
        } else {
            wasStreamingWithSameFPS = false
        }

        _ = lifecycle.handle(.frameComplete(fps: currentTargetFPS))
        let state = lifecycle.state
        lastReportedFPS = currentTargetFPS
        latestPixelBuffer = wrappedBuffer
        frameSequence &+= 1
        let visMode = visibilityMode
        let hasRemote = (onVideoFrame != nil)
        stateLock.unlock()

        if !wasStreamingWithSameFPS {
            emitState(state, spec: specCopy)
        }

        if let watchCallback {
            watchCallback(wrappedBuffer)
        }

        if let replayCallback {
            replayCallback(wrappedBuffer, hasVisualChange)
        }

        if shouldThrottleUpdate, (activeStream != nil || activeToken != nil) {
            applyConfigOrSharedDemand(
                stream: activeStream,
                token: activeToken,
                spec: eff.spec,
                fps: currentTargetFPS,
                scale: scale,
                useDisplayP3: p3,
                showsCursor: eff.showsCursor,
                capturesAudio: audioOn,
                captureMicrophone: micOn,
                visibility: visMode,
                hasRemoteConsumer: hasRemote
            )
        }
    }

    private static func extractContentRect(from attachment: [SCStreamFrameInfo: Any]) -> CGRect? {
        guard let raw = attachment[SCStreamFrameInfo.contentRect] else { return nil }
        if let rect = raw as? CGRect {
            return rect
        }
        if let nsValue = raw as? NSValue {
            return nsValue.rectValue
        }
        let cfRaw = raw as CFTypeRef
        if CFGetTypeID(cfRaw) == CFDictionaryGetTypeID(),
           let parsed = CGRect(dictionaryRepresentation: (cfRaw as! CFDictionary)) {
            return parsed
        }
        return nil
    }

    private func checkAndSyncLiveWindowBoundsIfNeeded(contentRect: CGRect?) {
        let now = ProcessInfo.processInfo.systemUptime
        let checkAction: (windowID: UInt32, shouldCheckNow: Bool, shouldScheduleTrailing: Bool, taskToCancel: Task<Void, Never>?) = stateLock.withLock {
            guard !isStopped,
                  !isPausedForSleep,
                  stageDisplayOverride == nil,
                  (activeSpec.kind == .window || activeSpec.kind == .windowRegion),
                  let winID = activeSpec.windowID
            else {
                return (0, false, false, nil)
            }

            var rectChanged = false
            if let cr = contentRect, cr.width > 1, cr.height > 1 {
                rectChanged = abs(cr.width - lastCheckedContentRect.width) > 2.0
                    || abs(cr.height - lastCheckedContentRect.height) > 2.0
            }

            let elapsed = now - lastLiveBoundsCheckUptime
            let periodicInterval: TimeInterval = (visibilityMode == .backgroundWatchOnly && onVideoFrame == nil) ? 15.0 : 4.0
            if !rectChanged && elapsed < periodicInterval {
                return (winID, false, false, nil)
            }
            if elapsed < 0.10 {
                return (winID, false, rectChanged && trailingResizeCheckTask == nil, nil)
            }

            lastLiveBoundsCheckUptime = now
            if let contentRect, contentRect.width > 1, contentRect.height > 1 {
                lastCheckedContentRect = contentRect
            }
            let oldTask = trailingResizeCheckTask
            trailingResizeCheckTask = nil
            return (winID, true, false, oldTask)
        }

        checkAction.taskToCancel?.cancel()

        if checkAction.shouldScheduleTrailing {
            let task = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                self?.syncLiveWindowBoundsNow()
            }
            let accepted = stateLock.withLock { () -> Bool in
                guard !isStopped, !isPausedForSleep, trailingResizeCheckTask == nil else {
                    return false
                }
                trailingResizeCheckTask = task
                return true
            }
            if !accepted {
                task.cancel()
            }
            return
        }

        guard checkAction.shouldCheckNow, checkAction.windowID != 0 else { return }
        syncLiveWindowBounds(windowID: checkAction.windowID)
    }

    private func syncLiveWindowBoundsNow() {
        let winID: UInt32? = stateLock.withLock {
            trailingResizeCheckTask = nil
            guard !isStopped,
                  !isPausedForSleep,
                  stageDisplayOverride == nil,
                  (activeSpec.kind == .window || activeSpec.kind == .windowRegion)
            else {
                return nil
            }
            lastLiveBoundsCheckUptime = ProcessInfo.processInfo.systemUptime
            return activeSpec.windowID
        }
        guard let winID else { return }
        syncLiveWindowBounds(windowID: winID)
    }

    private func syncLiveWindowBounds(windowID: UInt32) {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let entry = list.first,
              let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
              let liveBounds = CGRect(dictionaryRepresentation: boundsDict),
              liveBounds.width >= 80,
              liveBounds.height >= 80
        else {
            return
        }

        let update: (
            stream: SCStream?,
            token: SharedWindowStreamToken?,
            effSpec: PinSourceSpec,
            emittedSpec: PinSourceSpec,
            fps: Int,
            scale: CGFloat,
            p3: Bool,
            cursor: Bool,
            audio: Bool,
            mic: Bool,
            state: CaptureState
        )? = stateLock.withLock {
            guard !isStopped,
                  !isPausedForSleep,
                  stageDisplayOverride == nil,
                  activeSpec.windowID == windowID,
                  stream != nil || sharedStreamToken != nil
            else {
                return nil
            }

            let dw = abs(liveBounds.width - activeSpec.sourceSizePoints.width)
            let dh = abs(liveBounds.height - activeSpec.sourceSizePoints.height)
            guard dw > 2.0 || dh > 2.0 else {
                latestSourceFrameCG = liveBounds
                return nil
            }

            activeSpec.sourceSizePoints = liveBounds.size
            latestSourceFrameCG = liveBounds
            let eff = effectiveConfigurationSpecLocked()
            return (
                stream,
                sharedStreamToken,
                eff.spec,
                activeSpec,
                resolvedTargetFPSLocked(),
                currentScaleFactor,
                useDisplayP3,
                eff.showsCursor,
                capturesAudioEnabled,
                capturesMicrophoneEnabled,
                lifecycle.state
            )
        }

        guard let update else { return }
        applyConfigOrSharedDemand(
            stream: update.stream,
            token: update.token,
            spec: update.effSpec,
            fps: update.fps,
            scale: update.scale,
            useDisplayP3: update.p3,
            showsCursor: update.cursor,
            capturesAudio: update.audio,
            captureMicrophone: update.mic
        )
        emitState(update.state, spec: update.emittedSpec)
    }

    private static func extractAudioRMS(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)?.pointee
        else {
            return 0
        }

        var bufferListSizeNeeded = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard bufferListSizeNeeded > 0 else { return 0 }

        let rawStorage = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawStorage.deallocate() }
        let bufferListPtr = rawStorage.assumingMemoryBound(to: AudioBufferList.self)

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: bufferListPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return 0 }

        let abl = UnsafeMutableAudioBufferListPointer(bufferListPtr)
        guard let firstBuffer = abl.first, let dataPtr = firstBuffer.mData, firstBuffer.mDataByteSize > 0 else {
            return 0
        }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        if isFloat && asbd.mBitsPerChannel == 32 {
            let sampleCount = min(512, Int(firstBuffer.mDataByteSize) / MemoryLayout<Float>.size)
            guard sampleCount > 0 else { return 0 }
            let floats = dataPtr.assumingMemoryBound(to: Float.self)
            var sum: Float = 0
            for i in 0..<sampleCount {
                let v = floats[i]
                sum += v * v
            }
            return sqrt(sum / Float(sampleCount))
        } else if asbd.mBitsPerChannel == 16 {
            let sampleCount = min(512, Int(firstBuffer.mDataByteSize) / MemoryLayout<Int16>.size)
            guard sampleCount > 0 else { return 0 }
            let ints = dataPtr.assumingMemoryBound(to: Int16.self)
            var sum: Float = 0
            for i in 0..<sampleCount {
                let v = Float(ints[i]) / Float(Int16.max)
                sum += v * v
            }
            return sqrt(sum / Float(sampleCount))
        }
        return 0
    }

    // MARK: - SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        DiagnosticLogger.capture.warning("SCStream stopped with error for \(self.pinID): \(error.localizedDescription)")
        stateLock.lock()
        let stopped = isStopped || isPausedForSleep
        stateLock.unlock()
        guard !stopped else { return }

        processLifecycleEvent(.streamError(error.localizedDescription))
    }
}
