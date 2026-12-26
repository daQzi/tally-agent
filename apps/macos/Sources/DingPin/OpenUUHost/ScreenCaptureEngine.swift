import DingPinCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import VideoToolbox

enum StreamNetworkTier: String, Sendable {
    case lan = "lan"
    case tailscale = "tailscale"
    case wanDirect = "wan_direct"
    case wanRelay = "wan_relay"

    var prefersHEVC: Bool {
        self != .lan
    }

    var label: String {
        switch self {
        case .lan: return OpenUUL10n.t("tier.lan")
        case .tailscale: return OpenUUL10n.t("tier.tailscale")
        case .wanDirect: return OpenUUL10n.t("tier.wan_direct")
        case .wanRelay: return OpenUUL10n.t("tier.wan_relay")
        }
    }
}

struct ClientStreamQualityConfig: Sendable, Equatable {
    var mode: StreamQualityMode = .auto
    var maxLongEdge: Int = 0
    var maxFPS: Int = 0
    var maxBitrateKbps: Int = 0
    var preferHEVC: Bool = false
    var hevcUnsupported: Bool = false

    var targetFPS: Int { mode.targetFPS(requestedFPS: maxFPS) }

    static let `default` = ClientStreamQualityConfig()
}

/// Captures a single macOS window via ScreenCaptureKit and hardware-encodes frames via VideoToolbox (H.264 / HEVC Annex-B).
final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct SendableSampleBuffer: @unchecked Sendable {
        let value: CMSampleBuffer
    }
    // Engines are owned by one remote target. Once retired, even an encoder
    // callback already in flight must not publish an old frame to a new session.
    private static let encoderPrewarmLock = OSAllocatedUnfairLock(initialState: false)
    private let lifecycleLock = NSLock()

    /// Spawns Apple's `VTEncoderXPCService` once in the background when the remote host starts,
    /// so its cold start (and, for an app run from a TCC-protected folder with a changed code
    /// signature, the one-time macOS folder-access prompt) happens at launch instead of
    /// stalling the first remote session.
    static func prewarmVideoEncoderIfNeeded() {
        let shouldRun = encoderPrewarmLock.withLock { started -> Bool in
            if started { return false }
            started = true
            return true
        }
        guard shouldRun else { return }
        DispatchQueue.global(qos: .utility).async {
            var session: VTCompressionSession?
            let lowLatencySpec: [CFString: Any] = [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
                kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
            ]
            var status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: 320,
                height: 240,
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: lowLatencySpec as CFDictionary,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &session
            )
            if status != noErr || session == nil {
                let hardwareSpec: [CFString: Any] = [
                    kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
                ]
                status = VTCompressionSessionCreate(
                    allocator: kCFAllocatorDefault,
                    width: 320,
                    height: 240,
                    codecType: kCMVideoCodecType_H264,
                    encoderSpecification: hardwareSpec as CFDictionary,
                    imageBufferAttributes: nil,
                    compressedDataAllocator: nil,
                    outputCallback: nil,
                    refcon: nil,
                    compressionSessionOut: &session
                )
            }
            if status == noErr, let session {
                VTCompressionSessionPrepareToEncodeFrames(session)
                VTCompressionSessionInvalidate(session)
            }
        }
    }
    private var lifecycle = RemoteCaptureState()
    var onInterrupted: (@Sendable () -> Void)?
    var onFirstFrame: (@Sendable () -> Void)?
    var canPublish: Bool { lifecycleLock.withLock { lifecycle.canPublish } }

    @discardableResult
    func activate() -> Bool { lifecycleLock.withLock { lifecycle.activate() } }

    func retire() { lifecycleLock.withLock { lifecycle.retire() } }

    private func captureInterrupted(_ error: Error) {
        let notify = lifecycleLock.withLock { lifecycle.interrupt() }
        guard notify else { return }
        OpenUULogger.shared.warn("CAPTURE", "stream stopped: \(error.localizedDescription)")
        onInterrupted?()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        captureInterrupted(error)
    }

    private var stream: SCStream?
    private var sharedStreamToken: SharedWindowStreamToken?
    private var sharedInbox: RemoteCaptureInbox<SendableSampleBuffer>?
    private var compressionSession: VTCompressionSession?
    private var encoderCache: [String: VTCompressionSession] = [:]
    private var activeEncoderWidth: Int32 = 0
    private var activeEncoderHeight: Int32 = 0
    private var annexBScratch = Data()
    private var annexBScratchCapacity: Int = 0
    private let annexBLock = NSLock()
    private let captureQueue = DispatchQueue(label: "app.tally.remote.capture", qos: .userInteractive)
    private var targetWindowID: UInt32 = 0
    /// Always reports the 2x Retina logical-equivalent dimensions in packet headers so the Client window
    /// never resizes or shifts mouse coordinates when internal capture resolution scales down during video motion.
    private var encodedWidth: UInt16 = 0
    private var encodedHeight: UInt16 = 0
    private var forceNextKeyframe = true
    private var currentFilter: SCContentFilter?
    private var currentConfig: SCStreamConfiguration?
    private var currentFPS: Int { clientQuality.targetFPS }
    private var lastTrackedSize: CGSize = .zero
    private var isFloatingPopover: Bool = false
    private var remoteEncodingPaused = false
    private var pausedMirror = false
    private var activeEncoderGenerationMirror: UInt64 = 0
    private var latestPausedSample: CMSampleBuffer?
    typealias BudgetProvider = @Sendable (UInt32) -> (shouldDefer: Bool, maxKbps: Int)
    typealias EncodedFrameHandler = @Sendable (
        _ codec: UInt8,
        _ flags: UInt8,
        _ windowID: UInt32,
        _ ptsUS: UInt64,
        _ width: UInt16,
        _ height: UInt16,
        _ data: Data
    ) -> Bool
    var videoEncodeBudget: BudgetProvider?
    private var pathMaxKbps = 0
    private var deferredSample: CMSampleBuffer?
    private var deferredFlush: DispatchWorkItem?
    private var relayProfile = RelayRTTProfile.resolve(0)
    private var entitlementRelayCap: EntitlementRelayCap?
    private var highFPSAllowed: Bool = true
    private var directRTT: DirectRTTProfile?
    private var directProfile: DirectRTTProfile { directRTT ?? .resolve(linkRTTMs) }
    private var rateControl = CaptureRateControl(isRelay: false)
    private var congestionLevel: Int { rateControl.level }
    private var rateUpdate: DispatchWorkItem?
    private var keyframePolicy = WANKeyframePolicy()
    private var pendingKeyframe: DispatchWorkItem?
    private var encoderGeneration: UInt64 = 0
    private var activeEncoderRequestedHEVC: Bool = false
    private var effectiveUnlimitedDirect: Bool {
        clientQuality.mode == .unlimited && networkTier != .wanRelay && !isFloatingPopover
    }
    private var wantsHEVC: Bool {
        if clientQuality.hevcUnsupported || isFloatingPopover { return false }
        // H.264 High Profile Level 5.2 caps frame dimensions at 4096px; auto-upgrade to HEVC
        // for 5K/6K native Retina captures in Unlimited Direct mode.
        if max(expectedCaptureWidth, expectedCaptureHeight) > 4096 {
            return true
        }
        switch networkTier {
        case .lan:
            // Prefer H.264 Low-Latency on LAN unless user explicitly picked bandwidth-saving low/smooth mode.
            return clientQuality.mode == .smooth || clientQuality.mode == .low
        case .tailscale, .wanDirect:
            if linkRTTMs > 0 && linkRTTMs < 40 && clientQuality.mode != .smooth && clientQuality.mode != .low {
                return false
            }
            return true
        case .wanRelay:
            return true
        }
    }
    private var coalesceKeyframes: Bool {
        networkTier == .wanRelay || ((networkTier == .wanDirect || networkTier == .tailscale) && !isFloatingPopover)
    }
    private var isNativeMenuPopover: Bool = false
    private var hasDetectedAlphaTrim: Bool = false
    private var captureScaleFactor: CGFloat = 2.0
    var dynamicResolutionEnabled: Bool = true
    var networkTier: StreamNetworkTier = .lan
    var linkRTTMs: UInt32 = 0
    var clientQuality: ClientStreamQualityConfig = .default
    private var activeEncoderUsingHEVC: Bool = false
    private var pixelCropRect: (x: Int, y: Int, w: Int, h: Int)?
    private var compositeCroppedPopoverBackdrop: Bool = false
    private var croppedPixelBuffer: CVPixelBuffer?
    private var lastEncodedPixelBuffer: CVPixelBuffer?
    private var lastEncodedPTS: CMTime = .invalid
    private var encodedFrameCount: UInt64 = 0
    // Sample active motion on captureQueue. A quiet screen is not a missed frame.
    private struct MotionStats {
        var start: TimeInterval = 0
        var lastSample: TimeInterval = 0
        var submitted = 0
        var deferred = 0
    }
    private var motion = MotionStats()
    private var lanBudget = LANStreamBudget()
    private var nextBudgetUpdate: TimeInterval = 0
    // Only the capture queue mutates motion. VT completion counters are shared.
    private var acceptedFrames = 0
    private var publishedFrame: (sequence: UInt64, size: CGSize) = (0, .zero)
    var layoutFrame: (sequence: UInt64, size: CGSize) { lifecycleLock.withLock { publishedFrame } }
    private var metricsStart = ProcessInfo.processInfo.systemUptime
    private var captured = 0
    private var encoded = 0
    private var encoderRebuilds = 0
    private var keyframesSent = 0
    private var encodingSeconds: TimeInterval = 0

    func takeMetrics() -> (captureFPS: Int, encodedFPS: Int, encodeMs: Int, encoderRebuilds: Int, keyframesSent: Int) {
        lifecycleLock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0.25, now - metricsStart)
            let snapshot = (
                Int((Double(captured) / elapsed).rounded()),
                Int((Double(encoded) / elapsed).rounded()),
                Int((encodingSeconds * 1000 / Double(max(1, encoded))).rounded()),
                encoderRebuilds,
                keyframesSent
            )
            metricsStart = now
            captured = 0
            encoded = 0
            encoderRebuilds = 0
            keyframesSent = 0
            encodingSeconds = 0
            return snapshot
        }
    }
    private var resizeDropBudget: Int = 0
    private var expectedCaptureWidth: Int = 0
    private var expectedCaptureHeight: Int = 0
    private var idleRefineWorkItem: DispatchWorkItem?
    private var stillRefiner = StillFrameRefiner()
    private var inputWakeupWorkItem: DispatchWorkItem?
    private var inputWakeupGeneration: UInt64 = 0

    var onEncodedFrame: EncodedFrameHandler?
    var onContentInsetDetected: (@Sendable (_ windowID: UInt32, _ insetOrigin: CGPoint, _ croppedLogicalSize: CGSize) -> Void)?

    /// Ensures small floating popovers/context menus meet hardware H.264/HEVC encoder & decoder minimum dimensions.
    private static func ensureMinimumEncodeDimensions(width: Int, height: Int, isPopover: Bool) -> (w: Int, h: Int) {
        var w = max(2, width & ~1)
        var h = max(2, height & ~1)
        if isPopover && (w < 128 || h < 128) {
            let scale = max(128.0 / CGFloat(w), 128.0 / CGFloat(h))
            w = max(128, Int(ceil(CGFloat(w) * scale)) & ~1)
            h = max(128, Int(ceil(CGFloat(h) * scale)) & ~1)
        }
        return (w, h)
    }

    /// Computes steady, non-oscillating pixel dimensions for capture & H.264/HEVC encoding.
    /// Preserves native 2x Retina / 1x physical backing resolution up to clean tier & client-quality budgets.
    private func effectiveEncodeDimensions(for logicalSize: CGSize) -> (w: Int, h: Int) {
        let baseScale = max(1.0, captureScaleFactor)
        let nativeW = max(2.0, logicalSize.width * baseScale)
        let nativeH = max(2.0, logicalSize.height * baseScale)

        let rawW: Int
        let rawH: Int
        if isFloatingPopover {
            rawW = max(2, Int(nativeW.rounded()) & ~1)
            rawH = max(2, Int(nativeH.rounded()) & ~1)
        } else {
            var targetMaxPx: CGFloat
            if dynamicResolutionEnabled {
                switch networkTier {
                case .lan:
                    targetMaxPx = 2560.0
                case .tailscale, .wanDirect:
                    // Bitrate-first smooth backpressure: only drop resolution on sustained congestion (>= 2)
                    // to avoid rebuilding VTCompressionSession on transient single-packet jitter.
                    let congestionCap = congestionLevel >= 2 ? 1280 : 2560
                    targetMaxPx = CGFloat(min(directProfile.maxLongEdge, congestionCap))
                case .wanRelay:
                    // Bitrate-first stability: lock 1080p across transient congestion (level 1-2) so
                    // VTCompressionSession + SCStream are not destroyed/rebuilt on relay jitter.
                    // Only step down spatial resolution under severe sustained congestion (level >= 3).
                    let congestionCap = congestionLevel >= 3 ? 1600 : 1920
                    targetMaxPx = CGFloat(min(relayProfile.maxLongEdge, congestionCap))
                }
            } else {
                targetMaxPx = switch networkTier {
                case .wanRelay: 2560.0
                case .lan, .tailscale, .wanDirect: 3840.0
                }
            }

            switch clientQuality.mode {
            case .auto:
                if networkTier == .wanRelay {
                    if congestionLevel >= 3 {
                        targetMaxPx = min(targetMaxPx, 1600.0)
                    }
                } else if congestionLevel >= 2 {
                    targetMaxPx = min(targetMaxPx, 1280.0)
                } else if congestionLevel == 1 {
                    targetMaxPx = min(targetMaxPx, 1600.0)
                }
            case .high:
                targetMaxPx = min(targetMaxPx, 2560.0)
            case .locked:
                // Fix spatial resolution across path, RTT and congestion changes.
                targetMaxPx = 2560.0
            case .unlimited:
                // Unlimited Direct (mode 99): preserve 1:1 native pixels on LAN/Direct/Tailscale;
                // automatically fall back to Locked Original cap when routed through WAN Relay.
                targetMaxPx = networkTier == .wanRelay ? 2560.0 : 7680.0
            case .stable:
                // Fix spatial resolution for mobile stability so RTT/congestion adapts bitrate without encoder rebuilds.
                targetMaxPx = CGFloat(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: clientQuality.maxLongEdge))
            case .balanced:
                targetMaxPx = min(targetMaxPx, 1920.0)
            case .smooth:
                targetMaxPx = min(targetMaxPx, 1280.0)
            case .low:
                targetMaxPx = min(targetMaxPx, 960.0)
            }

            if clientQuality.maxLongEdge > 0 {
                let minimum = clientQuality.mode == .locked ? 2 : 640
                targetMaxPx = min(targetMaxPx, CGFloat(max(minimum, clientQuality.maxLongEdge)))
            }

            let maxNativeEdge = max(1.0, max(nativeW, nativeH))
            if maxNativeEdge > targetMaxPx {
                let scale = targetMaxPx / maxNativeEdge
                rawW = max(2, Int((nativeW * scale).rounded()) & ~1)
                rawH = max(2, Int((nativeH * scale).rounded()) & ~1)
            } else {
                rawW = max(2, Int(nativeW.rounded()) & ~1)
                rawH = max(2, Int(nativeH.rounded()) & ~1)
            }
        }
        return Self.ensureMinimumEncodeDimensions(width: rawW, height: rawH, isPopover: isFloatingPopover)
    }

    private func effectiveTargetFPS(baseFPS: Int, encodedPixels: Int) -> Int {
        var tierCap: Int
        switch networkTier {
        case .lan:
            tierCap = min(baseFPS, lanBudget.level.fps, congestionLevel > 0 || pathMaxKbps > 0 ? 60 : 120)
        case .tailscale, .wanDirect:
            let highRefreshAllowed = linkRTTMs > 0 && linkRTTMs < 20 && congestionLevel == 0 && baseFPS > 60
            let directCap = highRefreshAllowed ? min(baseFPS, 90) : directProfile.maxFPS
            let cap = congestionLevel >= 2 ? min(directCap, 30) : (congestionLevel == 1 ? min(directCap, 45) : directCap)
            tierCap = min(cap, baseFPS)
        case .wanRelay:
            let congestionCap = congestionLevel >= 2
                ? min(relayProfile.maxFPS, 20)
                : (congestionLevel == 1 ? min(relayProfile.maxFPS, 30) : relayProfile.maxFPS)
            tierCap = min(relayProfile.maxFPS, congestionCap, baseFPS)
        }

        if clientQuality.mode == .stable {
            // Respect network/entitlement ceilings on WAN/Relay while allowing full 60-120fps on LAN/fast P2P.
            let target = max(15, tierCap)
            return highFPSAllowed ? target : min(target, 30)
        }

        if clientQuality.mode == .auto, congestionLevel >= 2 {
            tierCap = min(tierCap, 24)
        }

        if effectiveUnlimitedDirect {
            let target = max(15, min(120, baseFPS))
            return highFPSAllowed ? target : min(target, 30)
        }

        if clientQuality.mode == .locked || (clientQuality.mode == .unlimited && networkTier == .wanRelay) {
            if !isFloatingPopover && networkTier != .lan && encodedPixels > 0 {
                // Compute detail cadence from available bitrate without feeding reduced FPS back into bitrate.
                let bps = targetBitrate(pixels: encodedPixels, fps: tierCap)
                tierCap = RemoteStreamPolicy.lockedOriginalFPS(
                    baseFPS: tierCap,
                    bitrateBps: bps,
                    encodedPixels: encodedPixels
                )
            }
            let target = max(1, tierCap)
            return highFPSAllowed ? target : min(target, 30)
        }

        return highFPSAllowed ? tierCap : min(tierCap, 30)
    }

    func startCapture(
        window: SCWindow,
        scaleFactor: CGFloat = 2.0,
        treatAsFloatingPopover: Bool? = nil
    ) async throws {
        await stopCapture()
        // Build filter first so we can read the window's true backing `pointPixelScale` (1.0 on 1x Mac mini
        // external monitors, 2.0 on Retina displays) instead of assuming 2.0 and mismatching buffer dimensions!
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let filterScale = CGFloat(max(1.0, filter.pointPixelScale))

        self.targetWindowID = window.windowID
        let fps = currentFPS
        self.isFloatingPopover = treatAsFloatingPopover ?? (window.windowLayer > 0)
        // Native macOS context/popup menus (`NSMenu`, `kCGPopUpMenuWindowLevel` == 101) use `NSVisualEffectView`
        // (`CABackdropLayer`) without custom outer transparent shadow margins. Capturing them with
        // `shouldBeOpaque = true` ensures ScreenCaptureKit renders an opaque system menu material in both
        // Light Mode and Dark Mode instead of leaving the backdrop transparent black!
        self.isNativeMenuPopover = self.isFloatingPopover && (window.windowLayer >= 100)
        self.hasDetectedAlphaTrim = false
        self.pixelCropRect = nil
        self.compositeCroppedPopoverBackdrop = false
        self.croppedPixelBuffer = nil
        self.lastEncodedPixelBuffer = nil
        self.latestPausedSample = nil
        self.lastEncodedPTS = .invalid
        self.encodedFrameCount = 0
        self.resizeDropBudget = 0
        self.captureScaleFactor = min(scaleFactor, max(1.0, filterScale))
        self.lastTrackedSize = window.frame.size

        // Wire headers always carry 2x Retina-equivalent logical dimensions so Clients compute `logical = header / 2`.
        let reportedW = max(2, Int(window.frame.width * 2.0) & ~1)
        let reportedH = max(2, Int(window.frame.height * 2.0) & ~1)
        self.encodedWidth = UInt16(reportedW)
        self.encodedHeight = UInt16(reportedH)
        self.forceNextKeyframe = true

        resetRateControl()
        let (encW, encH) = effectiveEncodeDimensions(for: window.frame.size)
        self.expectedCaptureWidth = encW
        self.expectedCaptureHeight = encH
        try activateEncoder(width: Int32(encW), height: Int32(encH), fps: fps)

        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: encW * encH)
        let useBGRA = isFloatingPopover
        let config = SCStreamConfiguration()
        config.width = encW
        config.height = encH
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        // Capture all floating popovers (both custom layer < 100 and native macOS NSMenu >= 100) as BGRA first
        // so macOS 15+ NSMenu outer shadow padding (~60-80pt) is trimmed before H.264/HEVC encoding.
        config.pixelFormat = useBGRA
            ? kCVPixelFormatType_32BGRA
            : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        Self.applyCanonicalSRGBStreamConfig(config, isBGRA: useBGRA)
        config.showsCursor = false
        config.queueDepth = 3
        config.scalesToFit = true
        if #available(macOS 14.0, *) {
            // Always force `.best` so ScreenCaptureKit samples from the crisp 2x Retina backing store instead of
            // dropping to 1x nominal resolution!
            config.captureResolution = .best
            config.ignoreShadowsDisplay = true
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipDisplay = true
            config.ignoreGlobalClipSingleWindow = true
            // Keep opaque backing for normal windows and native `NSMenu` context menus; keep transparent
            // only for custom app popovers (`0 < windowLayer < 100`) until shadow-trim check completes.
            config.shouldBeOpaque = !useBGRA
            config.presenterOverlayPrivacyAlertSetting = .never
        }
        if #available(macOS 14.2, *) {
            // Each child window / Mini Program / floating popover is captured as its own independent stream by
            // `MultiWindowCaptureManager`, so never composite child windows into the parent window's backing frame.
            config.includeChildWindows = false
        }

        self.currentFilter = filter
        self.currentConfig = config

        if !isFloatingPopover && window.windowID != 0 {
            let demand = SharedWindowStreamDemand(
                width: encW,
                height: encH,
                fps: effFPS,
                showsCursor: false,
                useDisplayP3: false,
                prefersBGRA: false,
                ignoreShadows: true,
                includeChildWindows: false
            )
            let inbox = RemoteCaptureInbox<SendableSampleBuffer>()
            sharedInbox = inbox
            let token = try await SharedWindowStreamHub.shared.subscribe(
                windowID: window.windowID,
                filter: filter,
                demand: demand,
                onSample: { [weak self] sampleBuffer in
                    guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
                    let wrapped = SendableSampleBuffer(value: sampleBuffer)
                    guard inbox.offer(wrapped, isIdle: Self.isIdleSample(sampleBuffer)) else { return }
                    self?.captureQueue.async { [weak self] in
                        guard let latest = inbox.take() else { return }
                        self?.encodeCapturedSampleBuffer(latest.value, ignoreIdleStatus: false)
                    }
                },
                onError: { [weak self] error in self?.captureInterrupted(error) }
            )
            self.sharedStreamToken = token
            scheduleInitialScreenshotFallbacks(scStream: nil, sharedToken: token, filter: filter, config: config)
        } else {
            let scStream = SCStream(filter: filter, configuration: config, delegate: self)
            try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
            try await scStream.startCapture()
            self.stream = scStream

            scheduleInitialScreenshotFallbacks(scStream: scStream, sharedToken: nil, filter: filter, config: config)
        }
    }

    private struct SendableFallbackBox: @unchecked Sendable {
        let scStream: SCStream?
        let sharedToken: SharedWindowStreamToken?
        let filter: SCContentFilter
        let config: SCStreamConfiguration
    }

    private func scheduleInitialScreenshotFallbacks(
        scStream: SCStream?,
        sharedToken: SharedWindowStreamToken?,
        filter: SCContentFilter,
        config: SCStreamConfiguration
    ) {
        // Guarantee an immediate IDR keyframe even when a newly opened window is completely static
        // (e.g. WeChat Image Viewer showing a still photo) or resides on another macOS Space where
        // SCStream may not push an initial damage frame until interacted with. Retry at 450ms in case
        // the window backing store was still initializing at 140ms.
        let box = SendableFallbackBox(
            scStream: scStream,
            sharedToken: sharedToken,
            filter: filter,
            config: config
        )
        Task { [weak self] in
            for delayMs in [140, 450] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self else { return }
                let needsInitialFallback: Bool = self.captureQueue.sync {
                    let isActiveStream = (box.scStream != nil && self.stream === box.scStream) ||
                        (box.sharedToken != nil && self.sharedStreamToken == box.sharedToken)
                    return isActiveStream && self.encodedFrameCount == 0
                }
                guard needsInitialFallback else { return }
                if let shotBuffer = try? await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: box.filter,
                    configuration: box.config
                ) {
                    let wrapped = SendableSampleBuffer(value: shotBuffer)
                    self.captureQueue.async { [weak self] in
                        guard let self, self.encodedFrameCount == 0 else { return }
                        let isActiveStream = (box.scStream != nil && self.stream === box.scStream) ||
                            (box.sharedToken != nil && self.sharedStreamToken == box.sharedToken)
                        guard isActiveStream else { return }
                        self.forceNextKeyframe = true
                        self.encodeCapturedSampleBuffer(wrapped.value, ignoreIdleStatus: true)
                    }
                }
            }
        }
    }

    /// Captures an entire macOS display (Full Remote Desktop mode) using `SCContentFilter(display:excludingWindows:)`.
    func startDesktopCapture(
        display: SCDisplay,
        windowID: UInt32,
        scaleFactor: CGFloat = 2.0,
        excludeInputHUDs: Bool = true
    ) async throws {
        await stopCapture()
        var excludedWindows: [SCWindow] = []
        if excludeInputHUDs,
           let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
            excludedWindows = content.windows.filter { win in
                let bid = (win.owningApplication?.bundleIdentifier ?? "").lowercased()
                return bid.contains("cursoruiviewservice") ||
                    bid == "com.apple.textinputswitcher" ||
                    bid == "com.apple.textinputmenuagent" ||
                    bid.contains(".inputmethod.")
            }
        }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        let filterScale = CGFloat(max(1.0, filter.pointPixelScale))

        self.targetWindowID = windowID
        let fps = currentFPS
        self.isFloatingPopover = false
        self.isNativeMenuPopover = false
        self.hasDetectedAlphaTrim = false
        self.pixelCropRect = nil
        self.croppedPixelBuffer = nil
        self.lastEncodedPixelBuffer = nil
        self.latestPausedSample = nil
        self.lastEncodedPTS = .invalid
        self.encodedFrameCount = 0
        self.resizeDropBudget = 0
        self.captureScaleFactor = min(scaleFactor, filterScale)
        let logicalSize = CGSize(width: CGFloat(display.width), height: CGFloat(display.height))
        self.lastTrackedSize = logicalSize

        let reportedW = max(2, Int(logicalSize.width * 2.0) & ~1)
        let reportedH = max(2, Int(logicalSize.height * 2.0) & ~1)
        self.encodedWidth = UInt16(reportedW)
        self.encodedHeight = UInt16(reportedH)
        self.forceNextKeyframe = true

        resetRateControl()
        let (encW, encH) = effectiveEncodeDimensions(for: logicalSize)
        self.expectedCaptureWidth = encW
        self.expectedCaptureHeight = encH
        try activateEncoder(width: Int32(encW), height: Int32(encH), fps: fps)

        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: encW * encH)
        let config = SCStreamConfiguration()
        config.width = encW
        config.height = encH
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        Self.applyCanonicalSRGBStreamConfig(config, isBGRA: false)
        config.showsCursor = false
        config.queueDepth = 3
        config.scalesToFit = true
        if #available(macOS 14.0, *) {
            config.captureResolution = .best
            config.shouldBeOpaque = true
            config.presenterOverlayPrivacyAlertSetting = .never
        }

        self.currentFilter = filter
        self.currentConfig = config

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await scStream.startCapture()
        self.stream = scStream

        scheduleInitialScreenshotFallbacks(scStream: scStream, sharedToken: nil, filter: filter, config: config)
    }

    func checkWindowSizeNow() {
        captureQueue.async { [weak self] in
            guard let self, self.targetWindowID != 0, !self.isFloatingPopover else { return }
            self.checkWindowSizeOnQueue(windowID: self.targetWindowID, fps: self.currentFPS)
        }
    }

    func updateWindowLogicalSize(_ logicalSize: CGSize, backingScaleHint: CGFloat? = nil) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            var scaleChanged = false
            if let backingScaleHint {
                let clamped = min(2.0, max(1.0, backingScaleHint))
                if abs(clamped - self.captureScaleFactor) > 0.05 {
                    self.captureScaleFactor = clamped
                    scaleChanged = true
                }
            } else if let filterScale = self.currentFilter?.pointPixelScale {
                let clamped = min(2.0, max(1.0, CGFloat(filterScale)))
                if abs(clamped - self.captureScaleFactor) > 0.05 {
                    self.captureScaleFactor = clamped
                    scaleChanged = true
                }
            }
            self.handleDetectedWindowLogicalSize(logicalSize, fps: self.currentFPS, forceReconfigure: scaleChanged)
        }
    }

    private func checkWindowSizeOnQueue(windowID: UInt32, fps: Int) {
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = infoList.first,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict),
              rect.width >= 60, rect.height >= 60 else {
            return
        }
        handleDetectedWindowLogicalSize(rect.size, fps: fps)
    }

    private func applyStreamReconfigurationOnQueue(_ cfg: SCStreamConfiguration, effFPS: Int) {
        if let token = self.sharedStreamToken {
            let demand = SharedWindowStreamDemand(
                width: cfg.width,
                height: cfg.height,
                fps: effFPS,
                showsCursor: false,
                useDisplayP3: false,
                prefersBGRA: false,
                ignoreShadows: true,
                includeChildWindows: false
            )
            SharedWindowStreamHub.shared.updateDemand(demand, for: token)
        } else if let stream = self.stream {
            Task {
                try? await stream.updateConfiguration(cfg)
            }
        }
    }

    private func handleDetectedWindowLogicalSize(_ newLogicalSize: CGSize, fps: Int, forceReconfigure: Bool = false) {
        let minW: CGFloat = isFloatingPopover ? 40 : 60
        let minH: CGFloat = isFloatingPopover ? 22 : 60
        guard newLogicalSize.width >= minW,
              newLogicalSize.height >= minH,
              (self.stream != nil || self.sharedStreamToken != nil),
              let cfg = self.currentConfig else {
            return
        }
        let sizeChanged = abs(newLogicalSize.width - self.lastTrackedSize.width) > 2 ||
                          abs(newLogicalSize.height - self.lastTrackedSize.height) > 2
        guard sizeChanged || forceReconfigure else { return }
        self.lastTrackedSize = newLogicalSize
        let reportedW = max(2, Int(newLogicalSize.width * 2.0) & ~1)
        let reportedH = max(2, Int(newLogicalSize.height * 2.0) & ~1)
        self.encodedWidth = UInt16(reportedW)
        self.encodedHeight = UInt16(reportedH)

        let (encW, encH) = effectiveEncodeDimensions(for: newLogicalSize)
        guard encW != Int(self.activeEncoderWidth) || encH != Int(self.activeEncoderHeight) ||
              encW != self.expectedCaptureWidth || encH != self.expectedCaptureHeight || forceReconfigure else { return }

        let resized = encW != expectedCaptureWidth || encH != expectedCaptureHeight
        if resized {
            lastEncodedPixelBuffer = nil
            cancelStillRefinement()
        }
        if isFloatingPopover {
            self.pixelCropRect = nil
            self.croppedPixelBuffer = nil
            self.hasDetectedAlphaTrim = isNativeMenuPopover
            self.resizeDropBudget = sizeChanged ? 6 : 0
        } else {
            self.resizeDropBudget = sizeChanged ? 4 : 0
        }
        self.expectedCaptureWidth = encW
        self.expectedCaptureHeight = encH
        self.forceNextKeyframe = true
        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: encW * encH)
        cfg.width = encW
        cfg.height = encH
        if clientQuality.mode == .locked || clientQuality.mode == .stable {
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        }
        self.invalidateAllEncoders()
        try? self.activateEncoder(width: Int32(encW), height: Int32(encH), fps: fps)
        applyStreamReconfigurationOnQueue(cfg, effFPS: effFPS)
    }

    func setRemoteEncodingPaused(_ paused: Bool) {
        captureQueue.async { [weak self] in
            guard let self, self.remoteEncodingPaused != paused else { return }
            self.remoteEncodingPaused = paused
            self.lifecycleLock.withLock { self.pausedMirror = paused }
            if paused {
                self.cancelStillRefinement()
                self.latestPausedSample = self.takeDeferredSample()
                return
            }
            if let sample = self.latestPausedSample {
                self.latestPausedSample = nil
                self.forceNextKeyframe = true
                self.encodeCapturedSampleBuffer(sample, ignoreIdleStatus: true)
                if self.forceNextKeyframe { self.requestKeyframeOnQueue() }
            } else {
                self.requestKeyframeOnQueue()
            }
        }
    }

    private func resetRateControl() {
        relayProfile = RelayRTTProfile.resolve(linkRTTMs).applying(cap: entitlementRelayCap)
        if (networkTier == .wanDirect || networkTier == .tailscale) && directRTT == nil {
            directRTT = DirectRTTProfile.resolve(linkRTTMs)
        }
        rateControl = CaptureRateControl(isRelay: networkTier == .wanRelay && !isFloatingPopover)
        scheduleRateUpdate()
    }

    func setEntitlementRelayCap(_ cap: EntitlementRelayCap?) {
        captureQueue.async { [weak self] in
            guard let self, self.entitlementRelayCap != cap else { return }
            self.entitlementRelayCap = cap
            if self.networkTier == .wanRelay {
                self.relayProfile = RelayRTTProfile.resolve(self.linkRTTMs, previous: self.relayProfile).applying(cap: cap)
                self.reconcileLiveStreamParameters()
            }
        }
    }

    func setHighFPSAllowed(_ allowed: Bool) {
        captureQueue.async { [weak self] in
            guard let self, self.highFPSAllowed != allowed else { return }
            self.highFPSAllowed = allowed
            self.reconcileLiveStreamParameters()
        }
    }

    private func scheduleRateUpdate() {
        rateUpdate?.cancel()
        rateUpdate = nil
        guard let delay = rateControl.nextDelayMs else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rateUpdate = nil
            self.rateControl.advance()
            self.reconcileLiveStreamParameters()
            self.scheduleRateUpdate()
        }
        rateUpdate = item
        captureQueue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: item)
    }

    private func clearWANTimers() {
        pendingKeyframe?.cancel()
        pendingKeyframe = nil
        keyframePolicy = WANKeyframePolicy()
    }

    func setDynamicResolutionEnabled(_ enabled: Bool) {
        captureQueue.async { [weak self] in
            guard let self, self.dynamicResolutionEnabled != enabled else { return }
            self.dynamicResolutionEnabled = enabled
            self.handleDetectedWindowLogicalSize(self.lastTrackedSize, fps: self.currentFPS, forceReconfigure: true)
        }
    }

    func setNetworkTier(_ tier: StreamNetworkTier, rttMs: UInt32 = 0) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            let previousTier = self.networkTier
            let previousProfile = self.directProfile
            self.networkTier = tier
            self.linkRTTMs = rttMs

            if previousTier != tier {
                self.lanBudget = LANStreamBudget()
                self.nextBudgetUpdate = 0
                let needsKeyframe = self.pendingKeyframe != nil
                self.clearWANTimers()
                self.directRTT = nil
                self.resetRateControl()
                self.reconcileLiveStreamParameters()
                if needsKeyframe { self.requestKeyframeOnQueue() }
                return
            }

            if tier == .wanRelay {
                let profile = RelayRTTProfile.resolve(rttMs, previous: self.relayProfile).applying(cap: self.entitlementRelayCap)
                guard profile != self.relayProfile else { return }
                self.relayProfile = profile
            } else if tier == .wanDirect || tier == .tailscale {
                let profile = DirectRTTProfile.resolve(rttMs, previous: previousProfile)
                self.directRTT = profile
                guard profile != previousProfile else { return }
            } else {
                guard self.updateLANBudget(now: ProcessInfo.processInfo.systemUptime) else { return }
            }
            self.reconcileLiveStreamParameters()
        }
    }

    func setClientQuality(_ quality: ClientStreamQualityConfig) {
        captureQueue.async { [weak self] in
            guard let self, self.clientQuality != quality else { return }
            self.clientQuality = quality
            self.motion = MotionStats()
            self.reconcileLiveStreamParameters()
        }
    }

    func handleCongestion() {
        captureQueue.async { [weak self] in
            guard let self else { return }
            guard !self.remoteEncodingPaused else { return }
            if !self.isFloatingPopover {
                let previousLevel = self.congestionLevel
                self.rateControl.recordCongestion()
                if self.congestionLevel != previousLevel {
                    self.reconcileLiveStreamParameters()
                }
                self.scheduleRateUpdate()
            }
            // On WAN Relay, avoid stacking a redundant IDR on top of congestion_hint;
            // transport already sends RequestKeyframe if a stream reset actually broke the GOP.
            if self.networkTier != .wanRelay {
                self.requestKeyframeOnQueue(urgent: self.networkTier == .wanDirect || self.networkTier == .tailscale)
            }
        }
    }

    private func updateLANBudget(now: TimeInterval) -> Bool {
        guard networkTier == .lan else { return false }
        nextBudgetUpdate = now + 0.25
        return lanBudget.update(rttMs: linkRTTMs, congested: congestionLevel > 0 || pathMaxKbps > 0, now: now)
    }

    private func reconcileLiveStreamParameters() {
        // A quality request can arrive while ScreenCaptureKit is still subscribing.
        // Keep the original configuration intact until we can apply the change.
        guard stream != nil || sharedStreamToken != nil else { return }
        let (encW, encH) = effectiveEncodeDimensions(for: lastTrackedSize)
        let effFPS = effectiveTargetFPS(baseFPS: currentFPS, encodedPixels: encW * encH)
        let interval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        let fpsChanged = currentConfig?.minimumFrameInterval != interval
        if let cfg = currentConfig {
            cfg.minimumFrameInterval = interval
        }
        let dimsOrCodecChanged =
            compressionSession == nil ||
            encW != expectedCaptureWidth ||
            encH != expectedCaptureHeight ||
            wantsHEVC != activeEncoderRequestedHEVC

        if dimsOrCodecChanged {
            handleDetectedWindowLogicalSize(lastTrackedSize, fps: currentFPS, forceReconfigure: true)
        } else {
            if let session = compressionSession, activeEncoderWidth > 0, activeEncoderHeight > 0 {
                applyDynamicBitrateProperties(
                    session: session,
                    width: activeEncoderWidth,
                    height: activeEncoderHeight,
                    fps: effFPS
                )
            }
            if fpsChanged, let cfg = currentConfig {
                applyStreamReconfigurationOnQueue(cfg, effFPS: effFPS)
            }
        }
    }

    private func applyDynamicBitrateProperties(session: VTCompressionSession, width: Int32, height: Int32, fps: Int) {
        let targetBitrate = computeTargetBitrate(width: width, height: height, fps: fps)
        // Tighten burst window on WAN Relay (0.5s window at 1.15x) so IDRs and scroll bursts
        // do not bloat relay socket buffers or trigger write-timeout stalls.
        let dataRateLimits: CFArray
        if networkTier == .wanRelay {
            let halfSecPeakBytes = max(40_000, Int(Double(targetBitrate) / 16.0 * 1.15))
            dataRateLimits = [halfSecPeakBytes as CFNumber, 0.5 as CFNumber] as CFArray
        } else {
            let peakBytesPerSec = max(60_000, Int(Double(targetBitrate) / 8.0 * 1.5))
            dataRateLimits = [peakBytesPerSec as CFNumber, 1 as CFNumber] as CFArray
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: max(600, fps * 3600) as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: targetBitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits)
    }

    private func computeTargetBitrate(width: Int32, height: Int32, fps: Int) -> Int {
        targetBitrate(pixels: Int(width) * Int(height), fps: fps)
    }

    private func targetBitrate(pixels: Int, fps: Int) -> Int {
        // Keep full per-frame budget under Locked Original even when cadence drops toward 1 fps.
        let tierFPSCap = networkTier == .wanRelay ? relayProfile.maxFPS : directProfile.maxFPS
        let bitrateFPS = (clientQuality.mode == .locked && !isFloatingPopover && networkTier != .lan)
            ? max(fps, min(currentFPS, tierFPSCap))
            : fps
        let clampedFPS = Double(max(20, min(120, bitrateFPS)))
        let fpsFactor = clampedFPS <= 60.0
            ? (0.25 + 0.75 * (clampedFPS / 60.0))
            : (1.0 + 0.35 * ((clampedFPS - 60.0) / 60.0))
        var bps: Int
        switch networkTier {
        case .lan:
            let base60 = min(24_000_000, max(8_000_000, Int(Double(pixels) * 4.8)))
            bps = max(6_000_000, min(32_000_000, Int(Double(base60) * fpsFactor)))
        case .tailscale, .wanDirect:
            let base45 = min(9_500_000, max(2_800_000, Int(Double(pixels) * 2.9)))
            bps = max(1_800_000, min(12_000_000, Int(Double(base45) * fpsFactor)))
        case .wanRelay:
            let relayCeiling = max(1_200_000, relayProfile.maxAutoBitrate)
            let baseRelay = min(relayCeiling, max(1_400_000, Int(Double(pixels) * 1.9 * min(1.0, fpsFactor))))
            bps = max(1_200_000, min(relayCeiling, baseRelay))
        }

        if effectiveUnlimitedDirect {
            var unlimitedBps = max(16_000_000, min(80_000_000, Int(Double(pixels) * 6.0 * fpsFactor)))
            if clientQuality.maxBitrateKbps > 0 {
                unlimitedBps = min(unlimitedBps, max(350_000, clientQuality.maxBitrateKbps * 1_000))
            }
            return unlimitedBps
        }

        switch clientQuality.mode {
        case .auto:
            if networkTier == .wanRelay {
                bps = min(bps, relayProfile.maxAutoBitrate)
            } else if (networkTier == .wanDirect || networkTier == .tailscale) && directProfile == .reducedBitrate {
                bps = min(bps, 1_800_000)
            } else if linkRTTMs >= 160 {
                bps = min(bps, 1_800_000)
            }
        case .high, .locked, .unlimited:
            // Only opt-in high/locked quality can exceed the normal relay cap, after
            // measuring a short round trip. Ramp and client limits still apply.
            if networkTier == .wanRelay, (1..<65).contains(linkRTTMs), congestionLevel == 0 {
                bps = max(bps, min(5_000_000, Int(Double(pixels) * 2.4)))
            }
            bps = min(bps, 10_000_000)
        case .stable:
            if networkTier == .wanRelay {
                bps = min(bps, max(relayProfile.maxAutoBitrate, 2_400_000))
            } else if (networkTier == .wanDirect || networkTier == .tailscale) && (directProfile == .reducedBitrate || linkRTTMs >= 160) {
                bps = min(bps, 2_200_000)
            }
        case .balanced:
            let bal = max(1_200_000, Int(Double(pixels) * 1.85 * fpsFactor))
            bps = min(bps, min(3_600_000, bal))
        case .smooth:
            let sm = max(750_000, Int(Double(pixels) * 1.25 * fpsFactor))
            bps = min(bps, min(1_750_000, sm))
        case .low:
            let lo = max(450_000, Int(Double(pixels) * 0.90 * fpsFactor))
            bps = min(bps, min(920_000, lo))
        }

        if congestionLevel == 1 {
            bps = Int(Double(bps) * 0.78)
        } else if congestionLevel == 2 {
            bps = Int(Double(bps) * 0.58)
        } else if congestionLevel >= 3 {
            bps = Int(Double(bps) * 0.40)
        }
        if let ramp = rateControl.ramp, networkTier == .wanRelay {
            bps = min(bps, ramp.rawValue)
        }

        if clientQuality.maxBitrateKbps > 0 {
            bps = min(bps, max(350_000, clientQuality.maxBitrateKbps * 1_000))
        }
        if networkTier == .lan { bps = min(bps, lanBudget.level.bitrateCeiling) }
        if pathMaxKbps > 0 { bps = min(bps, pathMaxKbps * 1_000) }
        return max(350_000, bps)
    }

    deinit {
        invalidateAllEncoders()
    }

    private func cancelStillRefinement() {
        idleRefineWorkItem?.cancel()
        idleRefineWorkItem = nil
        stillRefiner.cancel()
    }

    private func scheduleStillRefinementRound(generation: UInt64, delayMs: Int) {
        idleRefineWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleRefineWorkItem = nil
            guard self.canPublish,
                  self.stillRefiner.beginRound(
                      generation: generation,
                      congested: self.congestionLevel > 0,
                      paused: self.remoteEncodingPaused
                  ),
                  let session = self.compressionSession,
                  let buf = self.lastEncodedPixelBuffer else { return }
            let baseSec = (self.lastEncodedPTS.isValid && self.lastEncodedPTS.timescale > 0)
                ? self.lastEncodedPTS.seconds
                : CFAbsoluteTimeGetCurrent()
            let stepSec = max(0.016, Double(delayMs) / 1000.0)
            let nextPTS = CMTime(seconds: baseSec + stepSec, preferredTimescale: 1_000_000)
            self.lastEncodedPTS = nextPTS
            self.encodeFrame(
                session: session,
                imageBuffer: buf,
                presentationTimeStamp: nextPTS,
                frameProperties: nil,
                stillRefineGeneration: generation
            )
        }
        idleRefineWorkItem = item
        captureQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
    }

    private func invalidateAllEncoders() {
        encoderGeneration &+= 1
        let nextGen = encoderGeneration
        lifecycleLock.withLock { activeEncoderGenerationMirror = nextGen }
        _ = takeDeferredSample()
        cancelStillRefinement()
        for session in encoderCache.values {
            VTCompressionSessionInvalidate(session)
        }
        encoderCache.removeAll()
        compressionSession = nil
        activeEncoderWidth = 0
        activeEncoderHeight = 0
    }

    @discardableResult
    private func encodeFrame(
        session: VTCompressionSession,
        imageBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        frameProperties: CFDictionary?,
        stillRefineGeneration: UInt64? = nil
    ) -> OSStatus {
        let generation = encoderGeneration
        let winID = targetWindowID
        let outW = encodedWidth
        let outH = encodedHeight
        let submittedAt = ProcessInfo.processInfo.systemUptime
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: imageBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: .invalid,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            let allowed = self.lifecycleLock.withLock {
                guard self.activeEncoderGenerationMirror == generation, !self.pausedMirror, self.lifecycle.canPublish else { return false }
                self.encoded += 1
                self.encodingSeconds += ProcessInfo.processInfo.systemUptime - submittedAt
                return true
            }
            guard allowed else { return }
            // Emit directly from VideoToolbox's high-priority callback thread (zero extra captureQueue hop).
            self.handleEncodedSampleBuffer(
                sampleBuffer,
                windowID: winID,
                width: outW,
                height: outH,
                stillRefineGeneration: stillRefineGeneration
            )
        }
        if status == noErr, frameProperties != nil, coalesceKeyframes {
            keyframePolicy.submitted(at: ProcessInfo.processInfo.systemUptime)
            pendingKeyframe?.cancel()
            pendingKeyframe = nil
        }
        return status
    }

    func beginStreamBudget() {
        captureQueue.async { [weak self] in
            guard let self else { return }
            if self.networkTier == .wanRelay { self.resetRateControl() }
            self.reconcileLiveStreamParameters()
        }
    }

    func requestKeyframe() {
        captureQueue.async { [weak self] in
            self?.requestKeyframeOnQueue()
        }
    }

    private func requestKeyframeOnQueue(urgent: Bool = false) {
        guard canPublish, !remoteEncodingPaused, (stream != nil || sharedStreamToken != nil) else { return }
        if coalesceKeyframes && !urgent && !((networkTier == .wanDirect || networkTier == .tailscale) && forceNextKeyframe) {
            let wait = keyframePolicy.wait(at: ProcessInfo.processInfo.systemUptime, rttMs: linkRTTMs)
            if wait > 0 {
                guard pendingKeyframe == nil else { return }
                let item = DispatchWorkItem { [weak self] in
                    self?.pendingKeyframe = nil
                    self?.requestKeyframeOnQueue()
                }
                pendingKeyframe = item
                captureQueue.asyncAfter(deadline: .now() + wait, execute: item)
                return
            }
        }
        self.forceNextKeyframe = true
        if let sample = takeDeferredSample() {
            encodeCapturedSampleBuffer(sample, ignoreIdleStatus: true)
            return
        }
        // Static windows and right-click context menus stop emitting SCStream frames once painted (.idle).
        // Immediately re-encode the latest captured buffer as an IDR keyframe so newly attached client surfaces
        // render static menus and dialogs instantaneously without waiting for screen damage!
        if let session = self.compressionSession, let buf = self.lastEncodedPixelBuffer {
            self.forceNextKeyframe = false
            let baseSec = (self.lastEncodedPTS.isValid && self.lastEncodedPTS.timescale > 0)
                ? self.lastEncodedPTS.seconds
                : CFAbsoluteTimeGetCurrent()
            let nextPTS = CMTime(seconds: baseSec + 0.002, preferredTimescale: 1_000_000)
            self.lastEncodedPTS = nextPTS
            let props = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            self.encodeFrame(
                session: session,
                imageBuffer: buf,
                presentationTimeStamp: nextPTS,
                frameProperties: props
            )
        } else if (self.stream != nil || self.sharedStreamToken != nil),
                  let filter = self.currentFilter,
                  let cfg = self.currentConfig {
            let activeStream = self.stream
            let activeToken = self.sharedStreamToken
            // No frame has been delivered by SCStream yet (e.g. completely static Image Viewer): capture on demand!
            Task { [weak self] in
                guard let self,
                      let shotBuffer = try? await SCScreenshotManager.captureSampleBuffer(
                          contentFilter: filter,
                          configuration: cfg
                      ) else { return }
                let wrapped = SendableSampleBuffer(value: shotBuffer)
                self.captureQueue.async { [weak self] in
                    guard let self, self.lastEncodedPixelBuffer == nil else { return }
                    let isActive = (activeStream != nil && self.stream === activeStream) ||
                        (activeToken != nil && self.sharedStreamToken == activeToken)
                    guard isActive else { return }
                    self.forceNextKeyframe = true
                    self.encodeCapturedSampleBuffer(wrapped.value, ignoreIdleStatus: true)
                }
            }
        }
    }

    func scheduleInputWakeupProbe() {
        captureQueue.async { [weak self] in
            guard let self, self.canPublish, !self.remoteEncodingPaused,
                  (self.stream != nil || self.sharedStreamToken != nil),
                  let filter = self.currentFilter,
                  let cfg = self.currentConfig else { return }
            self.inputWakeupWorkItem?.cancel()
            self.inputWakeupGeneration &+= 1
            let token = self.inputWakeupGeneration
            let box = SendableFallbackBox(
                scStream: self.stream,
                sharedToken: self.sharedStreamToken,
                filter: filter,
                config: cfg
            )
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.inputWakeupGeneration == token, self.canPublish, !self.remoteEncodingPaused else { return }
                self.inputWakeupWorkItem = nil
                Task { [weak self] in
                    guard let self,
                          let shot = try? await SCScreenshotManager.captureSampleBuffer(
                              contentFilter: box.filter,
                              configuration: box.config
                          ) else { return }
                    let wrapped = SendableSampleBuffer(value: shot)
                    self.captureQueue.async { [weak self] in
                        guard let self, self.inputWakeupGeneration == token, self.canPublish, !self.remoteEncodingPaused else { return }
                        let isActive = (box.scStream != nil && self.stream === box.scStream) ||
                            (box.sharedToken != nil && self.sharedStreamToken == box.sharedToken)
                        guard isActive else { return }
                        if let shotBuf = CMSampleBufferGetImageBuffer(wrapped.value),
                           let prevBuf = self.lastEncodedPixelBuffer,
                           self.pixelCropRect == nil,
                           Self.pixelBuffersEqual(shotBuf, prevBuf) {
                            return
                        }
                        self.encodeCapturedSampleBuffer(wrapped.value, ignoreIdleStatus: true)
                    }
                }
            }
            self.inputWakeupWorkItem = work
            self.captureQueue.asyncAfter(deadline: .now() + .milliseconds(90), execute: work)
        }
    }

    private static func pixelBuffersEqual(_ lhs: CVPixelBuffer, _ rhs: CVPixelBuffer) -> Bool {
        let fmt = CVPixelBufferGetPixelFormatType(lhs)
        guard fmt == CVPixelBufferGetPixelFormatType(rhs),
              CVPixelBufferGetWidth(lhs) == CVPixelBufferGetWidth(rhs),
              CVPixelBufferGetHeight(lhs) == CVPixelBufferGetHeight(rhs) else {
            return false
        }
        CVPixelBufferLockBaseAddress(lhs, .readOnly)
        CVPixelBufferLockBaseAddress(rhs, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(rhs, .readOnly)
            CVPixelBufferUnlockBaseAddress(lhs, .readOnly)
        }
        let planeCount = CVPixelBufferGetPlaneCount(lhs)
        if planeCount > 0 {
            guard planeCount == CVPixelBufferGetPlaneCount(rhs) else { return false }
            for plane in 0..<planeCount {
                guard let a = CVPixelBufferGetBaseAddressOfPlane(lhs, plane),
                      let b = CVPixelBufferGetBaseAddressOfPlane(rhs, plane) else { return false }
                let h = CVPixelBufferGetHeightOfPlane(lhs, plane)
                let w = CVPixelBufferGetWidthOfPlane(lhs, plane)
                let bprA = CVPixelBufferGetBytesPerRowOfPlane(lhs, plane)
                let bprB = CVPixelBufferGetBytesPerRowOfPlane(rhs, plane)
                let rowBytes = min(bprA, bprB, plane == 0 ? w : w * 2)
                if bprA == bprB && bprA == rowBytes {
                    if memcmp(a, b, rowBytes * h) != 0 { return false }
                } else {
                    for row in 0..<h {
                        if memcmp(a.advanced(by: row * bprA), b.advanced(by: row * bprB), rowBytes) != 0 {
                            return false
                        }
                    }
                }
            }
            return true
        }
        guard let a = CVPixelBufferGetBaseAddress(lhs),
              let b = CVPixelBufferGetBaseAddress(rhs) else { return false }
        let w = CVPixelBufferGetWidth(lhs)
        let h = CVPixelBufferGetHeight(lhs)
        let bprA = CVPixelBufferGetBytesPerRow(lhs)
        let bprB = CVPixelBufferGetBytesPerRow(rhs)
        if fmt == kCVPixelFormatType_32BGRA {
            for row in 0..<h {
                let pa = a.advanced(by: row * bprA).assumingMemoryBound(to: UInt32.self)
                let pb = b.advanced(by: row * bprB).assumingMemoryBound(to: UInt32.self)
                for col in 0..<w {
                    if (pa[col] & 0x00FF_FFFF) != (pb[col] & 0x00FF_FFFF) {
                        return false
                    }
                }
            }
            return true
        }
        let rowBytes = min(bprA, bprB)
        for row in 0..<h {
            if memcmp(a.advanced(by: row * bprA), b.advanced(by: row * bprB), rowBytes) != 0 {
                return false
            }
        }
        return true
    }

    func stopCapture() async {
        sharedInbox?.close()
        sharedInbox = nil
        currentFilter = nil
        currentConfig = nil
        if let token = sharedStreamToken {
            sharedStreamToken = nil
            await SharedWindowStreamHub.shared.unsubscribe(token)
        }
        if let stream {
            self.stream = nil
            try? await stream.stopCapture()
        }
        let state = lifecycleLock.withLock { lifecycle }
        state.finishEncoding(on: captureQueue) {
            self.clearWANTimers()
            self.rateUpdate?.cancel()
            self.rateUpdate = nil
            self.rateControl = CaptureRateControl(isRelay: false)
            self.motion = MotionStats()
            self.directRTT = nil
            self.relayProfile = RelayRTTProfile.resolve(0)
            self.cancelStillRefinement()
            self.inputWakeupWorkItem?.cancel()
            self.inputWakeupWorkItem = nil
            self.inputWakeupGeneration &+= 1
            self.lastEncodedPixelBuffer = nil
            self.latestPausedSample = nil
            self.croppedPixelBuffer = nil
            self.invalidateAllEncoders()
        }
    }

    private func activateEncoder(width: Int32, height: Int32, fps: Int, forceH264: Bool = false) throws {
        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: Int(width) * Int(height))
        let requestedHEVC = wantsHEVC
        // Always prefer universally-compatible H.264 for compact floating popovers/context menus so small
        // menu dimensions never hit hardware HEVC minimum-dimension quirks on Apple Silicon or mobile decoders.
        let wantHEVC = !forceH264 && requestedHEVC
        let codecTag = wantHEVC ? "hevc" : "h264"
        let key = "\(codecTag)-\(width)x\(height)"
        if let cached = encoderCache[key] {
            self.compressionSession = cached
            self.activeEncoderWidth = width
            self.activeEncoderHeight = height
            self.activeEncoderUsingHEVC = wantHEVC
            self.activeEncoderRequestedHEVC = requestedHEVC
            applyDynamicBitrateProperties(session: cached, width: width, height: height, fps: effFPS)
            return
        }

        var session: VTCompressionSession?
        let lowLatencySpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]
        let hardwareSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
        ]
        let preferredCodec: CMVideoCodecType = wantHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var usingHEVC = wantHEVC

        var status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: preferredCodec,
            encoderSpecification: lowLatencySpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        if status != noErr || session == nil {
            // Retry with hardware-only spec if LowLatencyRateControl is unsupported on this GPU/macOS build.
            status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: width,
                height: height,
                codecType: preferredCodec,
                encoderSpecification: hardwareSpec as CFDictionary,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &session
            )
        }
        if status != noErr || session == nil {
            // Graceful fallback to H.264 if HEVC or hardware encoder is unavailable
            usingHEVC = false
            status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: width,
                height: height,
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: nil,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &session
            )
        }
        guard status == noErr, let session else {
            throw NSError(domain: "DingPinEncoder", code: Int(status))
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: 0.78 as CFNumber)
        // Explicitly signal canonical sRGB / ITU-R BT.709 colorimetry in H.264/HEVC SPS VUI so client decoders
        // never guess Rec.709 1.96-gamma or BT.601 on desktop UI content.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        if usingHEVC {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 86400.0 as CFNumber)
        applyDynamicBitrateProperties(session: session, width: width, height: height, fps: effFPS)
        VTCompressionSessionPrepareToEncodeFrames(session)
        let actualKey = "\(usingHEVC ? "hevc" : "h264")-\(width)x\(height)"
        encoderCache[actualKey] = session
        self.compressionSession = session
        self.activeEncoderWidth = width
        self.activeEncoderHeight = height
        self.activeEncoderUsingHEVC = usingHEVC
        self.activeEncoderRequestedHEVC = requestedHEVC
        if encodedFrameCount > 0 {
            lifecycleLock.withLock { encoderRebuilds += 1 }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        encodeCapturedSampleBuffer(sampleBuffer, ignoreIdleStatus: false)
    }

    private func takeDeferredSample() -> CMSampleBuffer? {
        deferredFlush?.cancel()
        deferredFlush = nil
        defer { deferredSample = nil }
        return deferredSample
    }

    private static func isIdleSample(_ sampleBuffer: CMSampleBuffer) -> Bool {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        guard let status = attachments?.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: status) == .idle
    }

    private func recordMotionSample() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - motion.lastSample > 1 || motion.start == 0 {
            motion = MotionStats(start: now)
            lifecycleLock.withLock { acceptedFrames = 0 }
        }
        motion.lastSample = now
        let elapsed = now - motion.start
        guard elapsed >= 5 else { return }
        let pixels = Int(activeEncoderWidth) * Int(activeEncoderHeight)
        let target = effectiveTargetFPS(baseFPS: currentFPS, encodedPixels: pixels)
        let submitted = Int((Double(motion.submitted) / elapsed).rounded())
        let acceptedCount = lifecycleLock.withLock { () -> Int in
            let v = acceptedFrames
            acceptedFrames = 0
            return v
        }
        let accepted = Int((Double(acceptedCount) / elapsed).rounded())
        OpenUULogger.shared.info("CAPTURE", "motion win=\(targetWindowID) mode=\(clientQuality.mode) link=\(networkTier.rawValue) rttMs=\(linkRTTMs) targetFPS=\(target) submitFPS=\(submitted) bridgeFPS=\(accepted) deferred=\(motion.deferred)")
        motion = MotionStats(start: now, lastSample: now)
    }

    private func encodeCapturedSampleBuffer(_ sampleBuffer: CMSampleBuffer, ignoreIdleStatus: Bool) {
        guard !lifecycleLock.withLock({ lifecycle.retired }) else { return }
        if remoteEncodingPaused {
            if CMSampleBufferGetImageBuffer(sampleBuffer) != nil { latestPausedSample = sampleBuffer }
            return
        }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              compressionSession != nil else {
            return
        }
        // Skip idle/unchanged frames (unless a keyframe was explicitly requested) to save CPU & LAN bandwidth.
        if !ignoreIdleStatus, !forceNextKeyframe, Self.isIdleSample(sampleBuffer) {
            return
        }
        // Any real non-idle frame cancels a pending input wakeup probe (zero CPU when SCStream is live).
        if !ignoreIdleStatus, inputWakeupWorkItem != nil {
            inputWakeupWorkItem?.cancel()
            inputWakeupWorkItem = nil
            inputWakeupGeneration &+= 1
        }

        if !isFloatingPopover {
            if !ignoreIdleStatus { lifecycleLock.withLock { captured += 1 } }
            let now = ProcessInfo.processInfo.systemUptime
            if networkTier == .lan, now >= nextBudgetUpdate, updateLANBudget(now: now) {
                reconcileLiveStreamParameters()
            }
            recordMotionSample()
        }
        if !isFloatingPopover, let budget = videoEncodeBudget?(targetWindowID) {
            if budget.maxKbps != pathMaxKbps, let session = compressionSession {
                pathMaxKbps = budget.maxKbps
                if networkTier == .lan, updateLANBudget(now: ProcessInfo.processInfo.systemUptime) {
                    reconcileLiveStreamParameters()
                }
                applyDynamicBitrateProperties(
                    session: session,
                    width: activeEncoderWidth,
                    height: activeEncoderHeight,
                    fps: effectiveTargetFPS(baseFPS: currentFPS, encodedPixels: max(1, Int(activeEncoderWidth) * Int(activeEncoderHeight)))
                )
            }
            _ = takeDeferredSample()
            if budget.shouldDefer, !ignoreIdleStatus, !forceNextKeyframe, encodedFrameCount > 0 {
                motion.deferred += 1
                // ScreenCaptureKit may stop after the last change. Keep just that sample,
                // and flush it even if no further non-idle callback arrives.
                cancelStillRefinement()
                deferredSample = sampleBuffer
                let flush = DispatchWorkItem { [weak self] in
                    guard let self, self.canPublish, let latest = self.takeDeferredSample() else { return }
                    self.encodeCapturedSampleBuffer(latest, ignoreIdleStatus: true)
                }
                deferredFlush = flush
                let delayMs = self.networkTier == .lan ? max(8, 1000 / max(60, self.currentFPS)) : 45
                captureQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: flush)
                return
            }
        }

        // Briefly skip pre-resize frames right after a dynamic resize (`resizeDropBudget > 0`):
        // exact pixel check for floating popovers, scale-invariant aspect ratio check for main windows
        // so 1x external monitors never stall while stale pre-resize letterbox frames are dropped.
        if resizeDropBudget > 0 && expectedCaptureWidth > 0 && expectedCaptureHeight > 0 {
            let bufW = CVPixelBufferGetWidth(imageBuffer)
            let bufH = CVPixelBufferGetHeight(imageBuffer)
            if isFloatingPopover {
                if abs(bufW - expectedCaptureWidth) > 2 || abs(bufH - expectedCaptureHeight) > 2 {
                    resizeDropBudget -= 1
                    return
                }
                resizeDropBudget = 0
            } else if bufW > 0 && bufH > 0 {
                let bufAspect = Double(bufW) / Double(bufH)
                let expAspect = Double(expectedCaptureWidth) / Double(expectedCaptureHeight)
                if abs(bufAspect - expAspect) / max(0.01, expAspect) > 0.04 {
                    resizeDropBudget -= 1
                    return
                }
                resizeDropBudget = 0
            }
        }

        // Skip 100% transparent empty popover shells (e.g. WeChat's idle `layer = 3` placeholder overlay whose
        // `kCGWindowAlpha` is 1.0 in WindowServer metadata while every BGRA pixel has `alpha == 0`), preventing
        // a blank `50×50` floating proxy window from spawning on the Client and intercepting clicks!
        if isFloatingPopover && !isNativeMenuPopover && !Self.hasVisibleBGRAPixels(imageBuffer) {
            return
        }

        // On the first visible frame of a floating popover or native NSMenu, auto-detect transparent outer
        // shadow padding via the BGRA alpha channel and crop tightly around the menu card.
        if isFloatingPopover && !hasDetectedAlphaTrim {
            if Self.hasVisibleBGRAPixels(imageBuffer) {
                hasDetectedAlphaTrim = true
                detectAndTrimTransparentShadowMargin(imageBuffer)
            }
        }

        let bufferToEncode: CVPixelBuffer
        if let crop = pixelCropRect, let cropped = cropBGRAPixelBuffer(imageBuffer, crop: crop) {
            bufferToEncode = cropped
        } else {
            bufferToEncode = imageBuffer
        }
        Self.tagBufferWithCanonicalSRGB(bufferToEncode)

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        self.lastEncodedPixelBuffer = bufferToEncode
        self.lastEncodedPTS = pts
        let wasFirstFrame = (self.encodedFrameCount == 0)
        self.encodedFrameCount += 1
        motion.submitted += 1

        guard var activeSession = compressionSession else { return }
        let wasForcedKeyframe = forceNextKeyframe
        var frameProps: CFDictionary?
        if forceNextKeyframe {
            forceNextKeyframe = false
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        }
        let encodeStatus = encodeFrame(
            session: activeSession,
            imageBuffer: bufferToEncode,
            presentationTimeStamp: pts,
            frameProperties: frameProps
        )
        if encodeStatus != noErr {
            invalidateAllEncoders()
            let fallbackW = max(128, activeEncoderWidth > 0 ? activeEncoderWidth : Int32(CVPixelBufferGetWidth(bufferToEncode) & ~1))
            let fallbackH = max(128, activeEncoderHeight > 0 ? activeEncoderHeight : Int32(CVPixelBufferGetHeight(bufferToEncode) & ~1))
            if (try? activateEncoder(width: fallbackW, height: fallbackH, fps: currentFPS, forceH264: true)) != nil,
               let retrySession = compressionSession {
                activeSession = retrySession
                let retryProps = (wasForcedKeyframe || wasFirstFrame)
                    ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary)
                    : nil
                encodeFrame(
                    session: activeSession,
                    imageBuffer: bufferToEncode,
                    presentationTimeStamp: pts,
                    frameProperties: retryProps
                )
            }
        }

        // For static floating popovers/context menus, proactively echo a second frame shortly after Frame #1
        // so mobile decoders with 1-frame DPB latency or async Surface creation always render immediately.
        if isFloatingPopover && wasFirstFrame {
            captureQueue.asyncAfter(deadline: .now() + .milliseconds(75)) { [weak self] in
                guard let self, self.encodedFrameCount == 1 else { return }
                self.requestKeyframe()
            }
        }

        // Progressive post-motion P-frame refinement (up to 6 rounds, stopping early once residual < 512 B)
        // sharpens text after scrolling/dragging without triggering forced-IDR spikes.
        if !isFloatingPopover {
            idleRefineWorkItem?.cancel()
            let refineGen = stillRefiner.onMotionFrame()
            scheduleStillRefinementRound(generation: refineGen, delayMs: StillFrameRefiner.initialDelayMs)
        } else {
            cancelStillRefinement()
        }
    }

    private static func hasVisibleBGRAPixels(_ pixelBuffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return true
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return true }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard w > 0, h > 0 else { return false }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, w / 16)
        let stepY = max(1, h / 12)
        var y = stepY / 2
        while y < h {
            let row = y * bpr
            var x = stepX / 2
            while x < w {
                if ptr[row + x * 4 + 3] >= 16 {
                    return true
                }
                x += stepX
            }
            y += stepY
        }
        return false
    }

    private func detectAndTrimTransparentShadowMargin(_ pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard w > 40, h > 28 else { return }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        // Use alphaThreshold = 64 so transparent/soft-shadow outer margins (`alpha == 0..60`) are cleanly trimmed,
        // while semi-transparent vibrancy menus (`alpha ~ 170..230`) are never falsely cropped!
        let alphaThreshold: UInt8 = 64
        let midY = h / 2
        let midX = w / 2

        func alphaAt(_ x: Int, _ y: Int) -> UInt8 {
            ptr[y * bpr + x * 4 + 3]
        }

        let maxScanX = (w * 45) / 100
        let maxScanY = (h * 45) / 100

        var leftPx = 0
        while leftPx < maxScanX && alphaAt(leftPx, midY) < alphaThreshold { leftPx += 1 }
        var rightPx = 0
        while rightPx < maxScanX && alphaAt(w - 1 - rightPx, midY) < alphaThreshold { rightPx += 1 }
        var topPx = 0
        while topPx < maxScanY && alphaAt(midX, topPx) < alphaThreshold { topPx += 1 }
        var bottomPx = 0
        while bottomPx < maxScanY && alphaAt(midX, h - 1 - bottomPx) < alphaThreshold { bottomPx += 1 }

        // If there is NO custom outer shadow margin (`< 4px`) AND the interior is translucent (`alpha < 245`),
        // this popover uses macOS `CABackdropLayer` / `NSVisualEffectView` vibrancy — switch `shouldBeOpaque = true`
        // so ScreenCaptureKit composites an opaque system material backdrop!
        if max(leftPx, rightPx, topPx, bottomPx) < 4 {
            if alphaAt(midX, midY) < 245, let stream = self.stream, let cfg = self.currentConfig {
                if #available(macOS 14.0, *), !cfg.shouldBeOpaque {
                    cfg.shouldBeOpaque = true
                    self.forceNextKeyframe = true
                    Task {
                        try? await stream.updateConfiguration(cfg)
                    }
                }
            }
            return
        }

        let cropW = (w - leftPx - rightPx) & ~1
        let cropH = (h - topPx - bottomPx) & ~1
        guard cropW >= 40, cropH >= 24 else { return }

        // Compute true buffer-to-logical ratio directly from `w x h` vs `lastTrackedSize` so 1x and 2x monitors both match!
        let scaleX = lastTrackedSize.width > 1 ? (CGFloat(w) / lastTrackedSize.width) : max(1.0, captureScaleFactor)
        let scaleY = lastTrackedSize.height > 1 ? (CGFloat(h) / lastTrackedSize.height) : max(1.0, captureScaleFactor)
        let croppedLogicalW = CGFloat(cropW) / max(1.0, scaleX)
        let croppedLogicalH = CGFloat(cropH) / max(1.0, scaleY)

        self.compositeCroppedPopoverBackdrop = self.isNativeMenuPopover || alphaAt(midX, midY) < 245
        self.pixelCropRect = (x: leftPx, y: topPx, w: cropW, h: cropH)
        self.encodedWidth = UInt16(max(2, Int(croppedLogicalW * 2.0) & ~1))
        self.encodedHeight = UInt16(max(2, Int(croppedLogicalH * 2.0) & ~1))
        self.forceNextKeyframe = true

        onContentInsetDetected?(
            targetWindowID,
            CGPoint(x: CGFloat(leftPx) / max(1.0, scaleX), y: CGFloat(topPx) / max(1.0, scaleY)),
            CGSize(width: croppedLogicalW, height: croppedLogicalH)
        )

        let (encW, encH) = Self.ensureMinimumEncodeDimensions(width: cropW, height: cropH, isPopover: true)
        invalidateAllEncoders()
        try? activateEncoder(width: Int32(encW), height: Int32(encH), fps: currentFPS)
    }

    private func cropBGRAPixelBuffer(_ src: CVPixelBuffer, crop: (x: Int, y: Int, w: Int, h: Int)) -> CVPixelBuffer? {
        guard CVPixelBufferGetPixelFormatType(src) == kCVPixelFormatType_32BGRA else { return nil }
        let srcW = CVPixelBufferGetWidth(src)
        let srcH = CVPixelBufferGetHeight(src)
        guard crop.x + crop.w <= srcW, crop.y + crop.h <= srcH else { return nil }

        if croppedPixelBuffer == nil ||
            CVPixelBufferGetWidth(croppedPixelBuffer!) != crop.w ||
            CVPixelBufferGetHeight(croppedPixelBuffer!) != crop.h {
            var newBuf: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                crop.w,
                crop.h,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &newBuf
            )
            croppedPixelBuffer = newBuf
        }
        guard let dst = croppedPixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(src),
              let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }

        let srcBPR = CVPixelBufferGetBytesPerRow(src)
        let dstBPR = CVPixelBufferGetBytesPerRow(dst)
        if !compositeCroppedPopoverBackdrop {
            let rowBytes = crop.w * 4
            for row in 0..<crop.h {
                let srcPtr = srcBase.advanced(by: (crop.y + row) * srcBPR + crop.x * 4)
                let dstPtr = dstBase.advanced(by: row * dstBPR)
                memcpy(dstPtr, srcPtr, rowBytes)
            }
        } else {
            // Premultiplied composite onto opaque system menu backdrop so translucent vibrancy/rounded corners
            // never turn black inside H.264/HEVC after trimming outer transparent shadow padding.
            let isDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
            let bgB = isDark ? 42 : 246
            let bgG = isDark ? 38 : 245
            let bgR = isDark ? 38 : 245
            for row in 0..<crop.h {
                let srcPtr = srcBase.advanced(by: (crop.y + row) * srcBPR + crop.x * 4).assumingMemoryBound(to: UInt8.self)
                let dstPtr = dstBase.advanced(by: row * dstBPR).assumingMemoryBound(to: UInt8.self)
                for col in 0..<crop.w {
                    let i = col * 4
                    let b = srcPtr[i]
                    let g = srcPtr[i + 1]
                    let r = srcPtr[i + 2]
                    let a = srcPtr[i + 3]
                    if a == 255 {
                        dstPtr[i] = b
                        dstPtr[i + 1] = g
                        dstPtr[i + 2] = r
                        dstPtr[i + 3] = 255
                    } else {
                        let invA = 255 - Int(a)
                        dstPtr[i] = UInt8(min(255, Int(b) + (bgB * invA + 127) / 255))
                        dstPtr[i + 1] = UInt8(min(255, Int(g) + (bgG * invA + 127) / 255))
                        dstPtr[i + 2] = UInt8(min(255, Int(r) + (bgR * invA + 127) / 255))
                        dstPtr[i + 3] = 255
                    }
                }
            }
        }
        CVBufferPropagateAttachments(src, dst)
        return dst
    }

    private static let sRGBColorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB)

    private static func applyCanonicalSRGBStreamConfig(_ config: SCStreamConfiguration, isBGRA: Bool) {
        config.colorSpaceName = CGColorSpace.sRGB
        if !isBGRA {
            config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }
    }

    private static func tagBufferWithCanonicalSRGB(_ pixelBuffer: CVPixelBuffer) {
        let isBGRA = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB,
            .shouldPropagate
        )
        if isBGRA {
            if let cs = sRGBColorSpace {
                CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey, cs, .shouldPropagate)
            }
        } else {
            CVBufferSetAttachment(
                pixelBuffer,
                kCVImageBufferYCbCrMatrixKey,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                .shouldPropagate
            )
        }
    }

    private func handleEncodedSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        windowID: UInt32,
        width: UInt16,
        height: UInt16,
        stillRefineGeneration: UInt64? = nil
    ) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var isKeyframe = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
        let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer)
        let isHEVC = formatDesc.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC } ?? false

        // Convert AVCC/HVCC length-prefixed NALUs into Annex-B stream using reusable scratch storage.
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr, let dataPointer else { return }

        let payload: Data = annexBLock.withLock {
            annexBScratch.removeAll(keepingCapacity: true)
            let needed = totalLength + 128
            if annexBScratchCapacity < needed {
                annexBScratch.reserveCapacity(needed)
                annexBScratchCapacity = needed
            }

            // Prepend VPS/SPS/PPS (HEVC) or SPS/PPS (H.264) on keyframes so any freshly connected client can decode immediately.
            if isKeyframe, let formatDesc {
                var paramCount: Int = 0
                if isHEVC {
                    CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: 0,
                        parameterSetPointerOut: nil,
                        parameterSetSizeOut: nil,
                        parameterSetCountOut: &paramCount,
                        nalUnitHeaderLengthOut: nil
                    )
                    for idx in 0..<paramCount {
                        var ptr: UnsafePointer<UInt8>?
                        var size: Int = 0
                        if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                            formatDesc,
                            parameterSetIndex: idx,
                            parameterSetPointerOut: &ptr,
                            parameterSetSizeOut: &size,
                            parameterSetCountOut: nil,
                            nalUnitHeaderLengthOut: nil
                        ) == noErr, let ptr {
                            annexBScratch.append(contentsOf: startCode)
                            annexBScratch.append(ptr, count: size)
                        }
                    }
                } else {
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: 0,
                        parameterSetPointerOut: nil,
                        parameterSetSizeOut: nil,
                        parameterSetCountOut: &paramCount,
                        nalUnitHeaderLengthOut: nil
                    )
                    for idx in 0..<paramCount {
                        var ptr: UnsafePointer<UInt8>?
                        var size: Int = 0
                        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                            formatDesc,
                            parameterSetIndex: idx,
                            parameterSetPointerOut: &ptr,
                            parameterSetSizeOut: &size,
                            parameterSetCountOut: nil,
                            nalUnitHeaderLengthOut: nil
                        ) == noErr, let ptr {
                            annexBScratch.append(contentsOf: startCode)
                            annexBScratch.append(ptr, count: size)
                        }
                    }
                }
            }

            var offset = 0
            while offset + 4 <= totalLength {
                var naluLenBE: UInt32 = 0
                memcpy(&naluLenBE, dataPointer.advanced(by: offset), 4)
                let naluLen = Int(UInt32(bigEndian: naluLenBE))
                offset += 4
                guard naluLen > 0, offset + naluLen <= totalLength else { break }
                annexBScratch.append(contentsOf: startCode)
                dataPointer.advanced(by: offset).withMemoryRebound(to: UInt8.self, capacity: naluLen) { u8Ptr in
                    annexBScratch.append(u8Ptr, count: naluLen)
                }
                offset += naluLen
            }
            return annexBScratch
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsUS = pts.isValid && pts.timescale > 0 ? UInt64(max(0, pts.seconds * 1_000_000)) : 0
        let flags: UInt8 = isKeyframe ? 0x01 : 0x00
        let wireCodec: UInt8 = isHEVC ? 2 : 1
        let (first, accepted) = lifecycleLock.withLock {
            guard lifecycle.canPublish,
                  onEncodedFrame?(wireCodec, flags, windowID, ptsUS, width, height, payload) == true
            else { return (false, false) }
            acceptedFrames += 1
            publishedFrame = (publishedFrame.sequence &+ 1, CGSize(width: CGFloat(width) / 2, height: CGFloat(height) / 2))
            if isKeyframe { keyframesSent += 1 }
            return (lifecycle.markSent(), true)
        }
        if first { onFirstFrame?() }
        if accepted, let refineGen = stillRefineGeneration {
            let encodedBytes = payload.count
            captureQueue.async { [weak self] in
                guard let self, self.canPublish, !self.remoteEncodingPaused else { return }
                if let delayMs = self.stillRefiner.nextDelayAfterEncoded(
                    generation: refineGen,
                    payloadBytes: encodedBytes,
                    fps: self.currentFPS
                ) {
                    self.scheduleStillRefinementRound(generation: refineGen, delayMs: delayMs)
                }
            }
        }
    }
}
