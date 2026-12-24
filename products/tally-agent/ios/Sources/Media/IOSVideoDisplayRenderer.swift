@preconcurrency import AVFoundation
import CoreMedia
import OSLog
import SwiftUI
import UIKit

/// Hardware-accelerated Annex-B H.264/HEVC video renderer backed by `AVSampleBufferDisplayLayer`.
public final class IOSVideoPipeline: @unchecked Sendable {
    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private let decodeQueue = DispatchQueue(label: "app.tally.ios.video.decode", qos: .userInteractive)

    private let log = Logger(subsystem: "app.dingpin.remote", category: "video")
    private let inputLock = NSLock()
    private var inbox = VideoBacklog<EncodedVideoPacket>(windowID: 0, selection: 0)
    private var maxWaitMs = 0
    private var resyncs = 0
    private var startup = VideoStartupTrace()
    private var pendingKeyframe: EncodedVideoPacket?
    private var displayReadyObserver: NSObjectProtocol?
    private var formatDescription: CMVideoFormatDescription?
    private var cachedSPS: Data?
    private var cachedPPS: Data?
    private var cachedVPS: Data?
    private var lastCodec: UInt8 = 0
    private var hevcFailures = 0
    private var backpressureStreak = 0
    private var lastKeyframeRequestAt: CFAbsoluteTime = 0

    // Telemetry accumulators
    private var windowStartCFAbsolute = CFAbsoluteTimeGetCurrent()
    private var framesInWindow: Int = 0
    private var bytesInWindow: Int = 0
    private var totalDecodedFrames: UInt64 = 0
    private var lastWidth: Int = 0
    private var lastHeight: Int = 0

    var onTelemetryUpdate: ((UInt32, VideoTelemetry, UInt64) -> Void)?
    private var selection: UInt64 = 0
    var onVideoStage: ((UInt32, RemoteVideoStage, UInt64) -> Void)?
    var onPendingWindowVideoArrived: ((EncodedVideoPacket) -> Void)?
    public var onHevcFailure: ((UInt32) -> Void)?
    public var onNeedKeyframe: ((UInt32) -> Void)?

    public init() {}

    deinit { stopMonitoringDisplayReady() }

    private func requestKeyframeThrottled(_ windowID: UInt32) {
        guard windowID != 0 else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastKeyframeRequestAt >= 0.40 {
            lastKeyframeRequestAt = now
            onNeedKeyframe?(windowID)
        }
    }

    @MainActor
    public func attachLayer(_ layer: AVSampleBufferDisplayLayer) {
        var timebase: CMTimebase?
        if CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase
        ) == noErr, let timebase {
            CMTimebaseSetTime(timebase, time: .zero)
            CMTimebaseSetRate(timebase, rate: 1.0)
            layer.controlTimebase = timebase
        }
        decodeQueue.async { [weak self] in
            guard let self else { return }
            if self.displayLayer != nil, self.displayLayer !== layer {
                self.beginStartup(windowID: self.startup.windowID)
            }
            self.displayLayer = layer
            if let keyframe = self.pendingKeyframe {
                self.pendingKeyframe = nil
                self.decodeFrame(keyframe)
            } else if self.startup.needsKeyframe {
                self.requestKeyframeThrottled(self.startup.windowID)
            }
        }
    }

    @MainActor
    public func detachLayer(_ layer: AVSampleBufferDisplayLayer) {
        let layerID = ObjectIdentifier(layer)
        decodeQueue.async { [weak self] in
            guard let self, let attached = self.displayLayer, ObjectIdentifier(attached) == layerID else { return }
            self.displayLayer = nil
            self.beginStartup(windowID: self.startup.windowID)
        }
    }

    public func resetForWindow(_ windowID: UInt32, selection: UInt64 = 0) {
        // Order the reset before any drain submitted by the next selection.
        inputLock.lock()
        defer { inputLock.unlock() }
        inbox = VideoBacklog(windowID: windowID, selection: selection)
        decodeQueue.async { [weak self] in
            guard let self else { return }
            self.selection = selection
            self.maxWaitMs = 0
            self.resyncs = 0
            self.beginStartup(windowID: windowID)
            self.formatDescription = nil
            self.cachedSPS = nil
            self.cachedPPS = nil
            self.cachedVPS = nil
            self.lastCodec = 0
            self.backpressureStreak = 0
            self.framesInWindow = 0
            self.bytesInWindow = 0
            self.totalDecodedFrames = 0
            self.windowStartCFAbsolute = CFAbsoluteTimeGetCurrent()
            self.displayLayer?.flushAndRemoveImage()
        }
    }

    public func flushForForegroundResume() {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            self.beginStartup(windowID: self.startup.windowID)
            self.displayLayer?.flushAndRemoveImage()
            self.requestKeyframeThrottled(self.startup.windowID)
        }
    }

    private func beginStartup(windowID: UInt32) {
        stopMonitoringDisplayReady()
        startup.reset(windowID: windowID, at: DispatchTime.now().uptimeNanoseconds)
        pendingKeyframe = nil
        hevcFailures = 0
        lastKeyframeRequestAt = 0
        guard windowID != 0 else { return }
        let generation = startup.generation
        onVideoStage?(windowID, .waiting, selection)
        decodeQueue.asyncAfter(deadline: .now() + .milliseconds(650)) { [weak self] in
            guard let self, self.displayLayer != nil, self.startup.needsEarlyProbe(generation: generation) else { return }
            self.requestKeyframeThrottled(windowID)
        }
        for delay in [2, 5] {
            decodeQueue.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                guard let self, let layer = self.displayLayer else { return }
                if #available(iOS 17.4, *) {
                    guard self.startup.shouldRetry(generation: generation, observesDisplay: true) else { return }
                    if layer.isReadyForDisplay, self.startup.markReady(generation: generation, at: DispatchTime.now().uptimeNanoseconds) {
                        self.stopMonitoringDisplayReady()
                        self.onVideoStage?(windowID, .ready, self.selection)
                        return
                    }
                } else if !self.startup.shouldRetry(generation: generation, observesDisplay: false) { return }
                self.log.notice("First picture pending window=\(windowID) attempt=\(generation) stage=\(self.startup.lastStage, privacy: .public)")
                self.requestKeyframeThrottled(windowID)
            }
        }
    }

    private func stopMonitoringDisplayReady() {
        if let displayReadyObserver {
            NotificationCenter.default.removeObserver(displayReadyObserver)
            self.displayReadyObserver = nil
        }
    }

    private func monitorDisplayReady(layer: AVSampleBufferDisplayLayer, generation: UInt64) {
        guard #available(iOS 17.4, *) else { return }
        displayReadyObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: layer, queue: nil
        ) { [weak self, weak layer] _ in
            self?.decodeQueue.async { [weak self, weak layer] in
                guard let self, let layer, self.displayLayer === layer, layer.isReadyForDisplay,
                      self.startup.markReady(generation: generation, at: DispatchTime.now().uptimeNanoseconds)
                else { return }
                self.stopMonitoringDisplayReady()
                self.onVideoStage?(self.startup.windowID, .ready, self.selection)
                self.log.info("First picture ready window=\(self.startup.windowID) attempt=\(generation) elapsed_ms=\(self.startup.ready ?? 0)")
            }
        }
    }

    public func consumeFrame(_ packet: EncodedVideoPacket) {
        let shouldPromote: Bool = inputLock.withLock {
            if inbox.windowID == 0, packet.windowID != 0 {
                return true
            }
            guard inbox.push(packet, windowID: packet.windowID, key: packet.flags & 1 != 0,
                             at: DispatchTime.now().uptimeNanoseconds) else { return false }
            scheduleDrain(inbox.selection)
            return false
        }
        if shouldPromote {
            onPendingWindowVideoArrived?(packet)
        }
    }

    private func scheduleDrain(_ selection: UInt64) {
        decodeQueue.async { [weak self] in
            guard let self, self.selection == selection else { return }
            let nowNs = DispatchTime.now().uptimeNanoseconds
            let work = self.inputLock.withLock {
                self.inbox.take(selection: selection, at: nowNs)
            }
            switch work {
            case .frame(let packet, let waitMs):
                self.maxWaitMs = max(self.maxWaitMs, waitMs)
                self.decodeFrame(packet)
            case .resync:
                self.resyncs += 1
                self.pendingKeyframe = nil
                self.backpressureStreak = 0
                self.startup.requireKeyframe()
                self.requestKeyframeThrottled(self.startup.windowID)
            case nil:
                return
            }
            self.scheduleDrain(selection)
        }
    }

    private func decodeFrame(_ packet: EncodedVideoPacket) {
        guard startup.windowID != 0, packet.windowID == startup.windowID else { return }
        let isKeyframe = (packet.flags & 0x01) != 0
        let first = startup.firstPacket == nil
        let usable = startup.receive(
            windowID: packet.windowID, keyframe: isKeyframe, at: DispatchTime.now().uptimeNanoseconds
        )
        if first {
            onVideoStage?(packet.windowID, .decoding, selection)
            log.info("First packet received window=\(packet.windowID) attempt=\(self.startup.generation) elapsed_ms=\(self.startup.firstPacket ?? 0) keyframe=\(isKeyframe)")
        }
        guard usable else {
            requestKeyframeThrottled(packet.windowID)
            return
        }
        guard let layer = displayLayer else {
            if isKeyframe { pendingKeyframe = packet }
            return
        }

        let isHEVC = (packet.codec == 2)
        if self.lastCodec != packet.codec {
            self.formatDescription = nil
            self.cachedSPS = nil
            self.cachedPPS = nil
            self.cachedVPS = nil
            self.startup.requireKeyframe()
            self.lastCodec = packet.codec
        }

        guard isKeyframe || !startup.needsKeyframe else {
            requestKeyframeThrottled(packet.windowID)
            return
        }

        let nalRanges = Self.scanAnnexBNALURanges(packet.data)
        guard !nalRanges.isEmpty else { return }

        let previousSets = (cachedVPS, cachedSPS, cachedPPS)
        var sampleRanges: [Range<Int>] = []
        sampleRanges.reserveCapacity(nalRanges.count)
        packet.data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for range in nalRanges where !range.isEmpty {
                let firstByte = base[range.lowerBound]
                if isHEVC {
                    let nalType = (firstByte >> 1) & 0x3F
                    switch nalType {
                    case 32: self.cachedVPS = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                    case 33: self.cachedSPS = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                    case 34: self.cachedPPS = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                    default: sampleRanges.append(range)
                    }
                } else {
                    let nalType = firstByte & 0x1F
                    switch nalType {
                    case 7: self.cachedSPS = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                    case 8: self.cachedPPS = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                    case 6, 9: break // SEI / AUD
                    default: sampleRanges.append(range)
                    }
                }
            }
        }

        if previousSets != (cachedVPS, cachedSPS, cachedPPS) {
            formatDescription = nil
            startup.requireKeyframe()
            guard isKeyframe else {
                requestKeyframeThrottled(packet.windowID)
                return
            }
        }
        if self.formatDescription == nil {
            if isHEVC {
                if let vps = self.cachedVPS, let sps = self.cachedSPS, let pps = self.cachedPPS {
                    self.formatDescription = Self.makeHEVCFormatDescription(vps: vps, sps: sps, pps: pps)
                }
            } else {
                if let sps = self.cachedSPS, let pps = self.cachedPPS {
                    self.formatDescription = Self.makeH264FormatDescription(sps: sps, pps: pps)
                }
            }
        }

        guard let fmt = self.formatDescription else {
            if isHEVC, cachedVPS != nil, cachedSPS != nil, cachedPPS != nil { recordHevcFailure(packet.windowID) }
            self.startup.requireKeyframe()
            self.requestKeyframeThrottled(packet.windowID)
            return
        }
        guard !sampleRanges.isEmpty else {
            return
        }

        // Assemble 4-byte length-prefixed AVCC directly into CMBlockBuffer in one pass.
        var totalBytes = 0
        for r in sampleRanges { totalBytes += 4 + r.count }

        var blockBuf: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalBytes,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalBytes,
            flags: 0,
            blockBufferOut: &blockBuf
        )
        guard createStatus == kCMBlockBufferNoErr, let readyBlock = blockBuf else { return }

        let copyStatus: OSStatus = packet.data.withUnsafeBytes { raw in
            guard let srcBase = raw.bindMemory(to: UInt8.self).baseAddress else {
                return kCMBlockBufferBadPointerParameterErr
            }
            var dstPtr: UnsafeMutablePointer<CChar>?
            var lengthAtOffset: Int = 0
            var totalLength: Int = 0
            let ptrStatus = CMBlockBufferGetDataPointer(
                readyBlock,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dstPtr
            )
            guard ptrStatus == kCMBlockBufferNoErr, let dstBase = dstPtr, totalLength >= totalBytes else {
                return ptrStatus == kCMBlockBufferNoErr ? kCMBlockBufferBadLengthParameterErr : ptrStatus
            }
            var offset = 0
            for range in sampleRanges {
                var lenBE = UInt32(range.count).bigEndian
                withUnsafeBytes(of: &lenBE) { lenRaw in
                    if let lenBase = lenRaw.baseAddress {
                        memcpy(dstBase.advanced(by: offset), lenBase, 4)
                    }
                }
                offset += 4
                memcpy(dstBase.advanced(by: offset), srcBase.advanced(by: range.lowerBound), range.count)
                offset += range.count
            }
            return kCMBlockBufferNoErr
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        var sampleBuffer: CMSampleBuffer?
        var sizeArray = [totalBytes]
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(packet.timestampUS), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        let sStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: readyBlock,
            formatDescription: fmt,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sizeArray,
            sampleBufferOut: &sampleBuffer
        )
        guard sStatus == noErr, let readySample = sampleBuffer else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(readySample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        if layer.status == .failed {
            if isHEVC { recordHevcFailure(packet.windowID) }
            layer.flush()
            self.startup.requireKeyframe()
            self.requestKeyframeThrottled(packet.windowID)
            return
        }
        guard layer.isReadyForMoreMediaData else {
            backpressureStreak += 1
            if isKeyframe || backpressureStreak >= 3 {
                backpressureStreak = 0
                self.startup.requireKeyframe()
                self.requestKeyframeThrottled(packet.windowID)
            }
            return
        }
        backpressureStreak = 0

        let firstSample = startup.enqueue(keyframe: isKeyframe, at: DispatchTime.now().uptimeNanoseconds)
        if firstSample {
            log.info("First sample enqueued window=\(packet.windowID) attempt=\(self.startup.generation) elapsed_ms=\(self.startup.firstSample ?? 0)")
            monitorDisplayReady(layer: layer, generation: startup.generation)
        }
        if layer.status == .rendering { hevcFailures = 0 }
        layer.enqueue(readySample)
        if #unavailable(iOS 17.4), firstSample { onVideoStage?(packet.windowID, .ready, selection) }

        let resized = Int(packet.width) != lastWidth || Int(packet.height) != lastHeight
        if packet.width > 0 { self.lastWidth = Int(packet.width) }
        if packet.height > 0 { self.lastHeight = Int(packet.height) }
        self.totalDecodedFrames &+= 1
        self.framesInWindow += 1
        self.bytesInWindow += packet.data.count

        let now = CFAbsoluteTimeGetCurrent()
        if self.totalDecodedFrames == 1 { self.windowStartCFAbsolute = now }
        let dt = now - self.windowStartCFAbsolute
        let actual = CMVideoFormatDescriptionGetDimensions(fmt)
        if dt >= 1.0 {
            let fps = Int((Double(self.framesInWindow) / dt).rounded())
            let mbps = (Double(self.bytesInWindow) * 8.0) / (dt * 1_000_000.0)
            let snap = VideoTelemetry(
                queueMs: maxWaitMs, resyncs: resyncs,
                codec: isHEVC ? "HEVC" : "H.264",
                fps: fps,
                bitrateMbps: mbps,
                width: self.lastWidth,
                height: self.lastHeight,
                actualWidth: Int(actual.width),
                actualHeight: Int(actual.height),
                decodedFrames: self.totalDecodedFrames
            )
            self.framesInWindow = 0
            self.bytesInWindow = 0
            self.windowStartCFAbsolute = now
            self.maxWaitMs = 0
            self.onTelemetryUpdate?(packet.windowID, snap, selection)
        } else if self.totalDecodedFrames == 1 || resized {
            let snap = VideoTelemetry(
                queueMs: maxWaitMs, resyncs: resyncs,
                codec: isHEVC ? "HEVC" : "H.264",
                fps: 0,
                bitrateMbps: 0,
                width: self.lastWidth,
                height: self.lastHeight,
                actualWidth: Int(actual.width),
                actualHeight: Int(actual.height),
                decodedFrames: self.totalDecodedFrames
            )
            self.onTelemetryUpdate?(packet.windowID, snap, selection)
        }
    }

    private func recordHevcFailure(_ windowID: UInt32) {
        hevcFailures += 1
        if hevcFailures == 2 { onHevcFailure?(windowID) }
    }

    private static func scanAnnexBNALURanges(_ data: Data) -> [Range<Int>] {
        let count = data.count
        guard count > 3 else { return [] }
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return [] }
            var result: [Range<Int>] = []
            result.reserveCapacity(6)
            var i = 0
            var naluStart = -1

            while i < count {
                var startCodeLen = 0
                if bytes[i] == 0 {
                    if i + 3 < count && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                        startCodeLen = 4
                    } else if i + 2 < count && bytes[i + 1] == 0 && bytes[i + 2] == 1 {
                        startCodeLen = 3
                    }
                }

                if startCodeLen > 0 {
                    if naluStart >= 0 && i > naluStart {
                        result.append(naluStart..<i)
                    }
                    i += startCodeLen
                    naluStart = i
                } else {
                    i += 1
                }
            }
            if naluStart >= 0 && naluStart < count {
                result.append(naluStart..<count)
            }
            return result
        }
    }

    private static func makeH264FormatDescription(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var desc: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress
                else { return OSStatus(-1) }
                var ptrs = [spsPtr, ppsPtr]
                var sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &ptrs,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }
        return status == noErr ? desc : nil
    }

    private static func makeHEVCFormatDescription(vps: Data, sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var desc: CMVideoFormatDescription?
        let status = vps.withUnsafeBytes { vpsRaw in
            sps.withUnsafeBytes { spsRaw in
                pps.withUnsafeBytes { ppsRaw in
                    guard let vpsPtr = vpsRaw.bindMemory(to: UInt8.self).baseAddress,
                          let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                          let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress
                    else { return OSStatus(-1) }
                    var ptrs = [vpsPtr, spsPtr, ppsPtr]
                    var sizes = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: &ptrs,
                        parameterSetSizes: &sizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        return status == noErr ? desc : nil
    }
}

public final class VideoDisplayHostView: UIView {
    public let displayLayer = AVSampleBufferDisplayLayer()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}

public struct IOSVideoDisplayRenderer: UIViewRepresentable {
    public let pipeline: IOSVideoPipeline
    public let fitMode: VideoFitMode

    public init(pipeline: IOSVideoPipeline, fitMode: VideoFitMode) {
        self.pipeline = pipeline
        self.fitMode = fitMode
    }

    public func makeCoordinator() -> IOSVideoPipeline { pipeline }

    public func makeUIView(context: Context) -> VideoDisplayHostView {
        let view = VideoDisplayHostView()
        view.displayLayer.videoGravity = fitMode == .fill ? .resizeAspectFill : .resizeAspect
        pipeline.attachLayer(view.displayLayer)
        return view
    }

    public static func dismantleUIView(_ uiView: VideoDisplayHostView, coordinator: IOSVideoPipeline) {
        coordinator.detachLayer(uiView.displayLayer)
    }

    public func updateUIView(_ uiView: VideoDisplayHostView, context: Context) {
        let desired: AVLayerVideoGravity = fitMode == .fill ? .resizeAspectFill : .resizeAspect
        if uiView.displayLayer.videoGravity != desired {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            uiView.displayLayer.videoGravity = desired
            CATransaction.commit()
        }
    }
}
