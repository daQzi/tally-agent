import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Clean-room Apple `VideoToolbox` low-latency H.264 encoder emitting Annex-B frames with zero B-frame reordering.
public final class VideoToolboxH264Encoder: @unchecked Sendable {
    public typealias EncodedPacketHandler = @Sendable (
        _ isKeyframe: Bool,
        _ ptsUs: UInt64,
        _ annexBData: Data,
        _ configData: Data?
    ) -> Void

    private let encodeQueue = DispatchQueue(label: "app.tally.remote.h264.encoder", qos: .userInteractive)
    private let stateLock = NSLock()

    private var session: VTCompressionSession?
    private var currentWidth: Int32 = 0
    private var currentHeight: Int32 = 0
    private var targetBitrateBps: Int
    private var targetFPS: Int
    private var forceKeyframePending = true
    private var isInvalidated = false
    private var packetHandler: EncodedPacketHandler?
    private var lastConfigAnnexB: Data?
    private var avccScratch: [UInt8] = []
    private var annexBScratch = Data()
    private var annexBScratchCapacity: Int = 0
    private let scratchLock = NSLock()

    public init(targetBitrateBps: Int = 3_500_000, targetFPS: Int = 60) {
        self.targetBitrateBps = max(350_000, targetBitrateBps)
        self.targetFPS = max(1, min(120, targetFPS))
    }

    deinit {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
            session = nil
        }
    }

    public func setEncodedPacketHandler(_ handler: EncodedPacketHandler?) {
        stateLock.withLock {
            packetHandler = handler
        }
    }

    public func forceNextKeyframe() {
        stateLock.withLock {
            forceKeyframePending = true
        }
    }

    public func updateBitrate(_ bps: Int, fps: Int? = nil) {
        let clampedBps = max(350_000, bps)
        let clampedFPS = fps.map { max(1, min(120, $0)) }
        encodeQueue.async { [weak self] in
            guard let self else { return }
            let invalid = self.stateLock.withLock { () -> Bool in
                if self.isInvalidated { return true }
                self.targetBitrateBps = clampedBps
                if let clampedFPS {
                    self.targetFPS = clampedFPS
                }
                return false
            }
            guard !invalid, let s = self.session else { return }
            self.applyRateProperties(to: s)
        }
    }

    public func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) {
        let wrapped = RetainedPixelBuffer(pixelBuffer)
        encodeQueue.async { [weak self] in
            guard let self else { return }
            let invalid = self.stateLock.withLock { self.isInvalidated }
            guard !invalid else { return }

            let srcW = CVPixelBufferGetWidth(wrapped.buffer)
            let srcH = CVPixelBufferGetHeight(wrapped.buffer)
            guard srcW >= 32, srcH >= 32 else { return }

            let outputSize = Self.computeEncodedDimensions(sourceWidth: srcW, sourceHeight: srcH, maxEdge: 1920)
            if self.session == nil || self.currentWidth != outputSize.width || self.currentHeight != outputSize.height {
                self.rebuildSessionOnQueue(width: outputSize.width, height: outputSize.height)
            }
            guard let activeSession = self.session else { return }

            let shouldForceKey = self.stateLock.withLock { () -> Bool in
                let flag = self.forceKeyframePending
                self.forceKeyframePending = false
                return flag
            }

            var frameProps: CFDictionary?
            if shouldForceKey {
                frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            }

            let pts = presentationTimeStamp.isValid
                ? presentationTimeStamp
                : CMTime(value: Int64(ProcessInfo.processInfo.systemUptime * 1_000_000), timescale: 1_000_000)

            var infoFlags = VTEncodeInfoFlags()
            let status = VTCompressionSessionEncodeFrame(
                activeSession,
                imageBuffer: wrapped.buffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: frameProps,
                sourceFrameRefcon: nil,
                infoFlagsOut: &infoFlags
            )
            if status != noErr {
                DiagnosticLogger.capture.warning("VTCompressionSessionEncodeFrame failed with status \(status)")
                if status == kVTInvalidSessionErr {
                    self.teardownSessionOnQueue()
                }
            }
        }
    }

    public func invalidate() {
        let alreadyInvalid = stateLock.withLock { () -> Bool in
            if isInvalidated { return true }
            isInvalidated = true
            packetHandler = nil
            return false
        }
        guard !alreadyInvalid else { return }
        encodeQueue.sync {
            teardownSessionOnQueue()
        }
    }

    private func rebuildSessionOnQueue(width: Int32, height: Int32) {
        teardownSessionOnQueue()

        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue as Any,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue as Any
        ]

        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: Self.compressionOutputCallback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &newSession
        )

        guard status == noErr, let created = newSession else {
            DiagnosticLogger.capture.error("Failed to create VTCompressionSession (\(width)x\(height)): \(status)")
            return
        }

        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)

        session = created
        currentWidth = width
        currentHeight = height
        applyRateProperties(to: created)
        VTCompressionSessionPrepareToEncodeFrames(created)

        stateLock.withLock {
            forceKeyframePending = true
            lastConfigAnnexB = nil
        }
    }

    private func applyRateProperties(to targetSession: VTCompressionSession) {
        let (bitrate, fps) = stateLock.withLock { (targetBitrateBps, targetFPS) }
        VTSessionSetProperty(targetSession, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(targetSession, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (fps * 2) as CFNumber)
        VTSessionSetProperty(targetSession, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 2.0 as CFNumber)
        VTSessionSetProperty(targetSession, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        let bytesPerSecondLimit = max(120_000, Int(Double(bitrate) * 1.5 / 8.0))
        let limits = [bytesPerSecondLimit as CFNumber, 1 as CFNumber] as CFArray
        VTSessionSetProperty(targetSession, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
    }

    private func teardownSessionOnQueue() {
        guard let active = session else { return }
        VTCompressionSessionCompleteFrames(active, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(active)
        session = nil
        currentWidth = 0
        currentHeight = 0
    }

    private static let compressionOutputCallback: VTCompressionOutputCallback = { refcon, _, status, _, sampleBuffer in
        guard let refcon else { return }
        let encoder = Unmanaged<VideoToolboxH264Encoder>.fromOpaque(refcon).takeUnretainedValue()
        encoder.handleEncodedSampleBuffer(status: status, sampleBuffer: sampleBuffer)
    }

    private func handleEncodedSampleBuffer(status: OSStatus, sampleBuffer: CMSampleBuffer?) {
        guard status == noErr,
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer)
        else {
            return
        }

        let handler = stateLock.withLock { isInvalidated ? nil : packetHandler }
        guard let handler else { return }

        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        var nalHeaderLength: Int32 = 4
        var emittedConfigData: Data?
        if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if let extracted = Self.extractH264ParameterSets(from: formatDesc, nalHeaderLengthOut: &nalHeaderLength) {
                emittedConfigData = extracted
            }
        }

        let storedConfig = stateLock.withLock { () -> Data? in
            if let cfg = emittedConfigData, !cfg.isEmpty {
                let changed = (lastConfigAnnexB != cfg)
                lastConfigAnnexB = cfg
                return (changed || isKeyframe) ? cfg : nil
            }
            return isKeyframe ? lastConfigAnnexB : nil
        }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let totalLength = CMBlockBufferGetDataLength(blockBuffer)
        guard totalLength > 0 else { return }

        let headerLen = max(1, min(4, Int(nalHeaderLength)))
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

        let frameData: Data? = scratchLock.withLock {
            if avccScratch.count < totalLength {
                avccScratch = [UInt8](repeating: 0, count: totalLength)
            }
            let copyStatus = CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: totalLength,
                destination: &avccScratch
            )
            guard copyStatus == kCMBlockBufferNoErr else { return nil }

            annexBScratch.removeAll(keepingCapacity: true)
            let needed = totalLength + (storedConfig?.count ?? 0) + 16
            if annexBScratchCapacity < needed {
                annexBScratch.reserveCapacity(needed)
                annexBScratchCapacity = needed
            }
            if isKeyframe, let cfg = storedConfig ?? emittedConfigData {
                annexBScratch.append(cfg)
            }

            var offset = 0
            var nalCount = 0
            while offset + headerLen <= totalLength {
                var naluLength = 0
                for i in 0..<headerLen {
                    naluLength = (naluLength << 8) | Int(avccScratch[offset + i])
                }
                offset += headerLen
                guard naluLength > 0, offset + naluLength <= totalLength else { break }

                annexBScratch.append(contentsOf: startCode)
                annexBScratch.append(contentsOf: avccScratch[offset..<(offset + naluLength)])
                offset += naluLength
                nalCount += 1
            }

            guard nalCount > 0, !annexBScratch.isEmpty else { return nil }
            return annexBScratch
        }

        guard let frameData else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsSeconds = pts.isValid ? max(0, CMTimeGetSeconds(pts)) : ProcessInfo.processInfo.systemUptime
        let ptsUs = UInt64((ptsSeconds * 1_000_000.0).rounded())

        let configPacketToEmit: Data? = isKeyframe ? (storedConfig ?? emittedConfigData) : nil
        handler(isKeyframe, ptsUs, frameData, configPacketToEmit)
    }

    private static func extractH264ParameterSets(
        from formatDescription: CMFormatDescription,
        nalHeaderLengthOut: inout Int32
    ) -> Data? {
        var paramCount = 0
        var nalLen: Int32 = 4
        let countStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &paramCount,
            nalUnitHeaderLengthOut: &nalLen
        )
        guard countStatus == noErr, paramCount > 0 else { return nil }
        nalHeaderLengthOut = nalLen

        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
        var annexB = Data()
        for idx in 0..<paramCount {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDescription,
                parameterSetIndex: idx,
                parameterSetPointerOut: &ptr,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, let ptr, size > 0 else { continue }
            annexB.append(contentsOf: startCode)
            annexB.append(ptr, count: size)
        }
        return annexB.isEmpty ? nil : annexB
    }

    public static func computeEncodedDimensions(
        sourceWidth: Int,
        sourceHeight: Int,
        maxEdge: Int = 1920
    ) -> (width: Int32, height: Int32) {
        var w = Double(max(64, sourceWidth))
        var h = Double(max(64, sourceHeight))
        let maxD = Double(max(64, maxEdge))
        if w > maxD || h > maxD {
            let scale = maxD / max(w, h)
            w *= scale
            h *= scale
        }
        let evenW = max(64, ((Int(w.rounded()) + 1) / 2) * 2)
        let evenH = max(64, ((Int(h.rounded()) + 1) / 2) * 2)
        return (Int32(evenW), Int32(evenH))
    }

    private final class RetainedPixelBuffer: @unchecked Sendable {
        let buffer: CVPixelBuffer
        init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
    }
}
