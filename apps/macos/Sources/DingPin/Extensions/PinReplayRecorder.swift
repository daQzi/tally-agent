import CoreImage
import CoreVideo
import DingPinCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 单窗 60 秒内存环形时光录屏器（默认 `1fps` + 720p 有损 JPEG 压缩，零写盘、总上限 6 MB）
public final class PinReplayRecorder: @unchecked Sendable {
    private let ringBuffer = FrameReplayRingBuffer(
        maxFrames: 60,
        maxTotalBytes: 6 * 1024 * 1024,
        minSampleInterval: 1.0
    )
    private let encodeQueue = DispatchQueue(label: "app.tally.replay-encode", qos: .utility)
    private let gateLock = NSLock()
    private var generation: UInt64 = 0
    private var isEnabled: Bool
    private var isEncoding: Bool = false
    private var hasEncodedInitialFrame: Bool = false
    private var lastAttemptAt: Date = .distantPast

    public init(enabled: Bool = true) {
        self.isEnabled = enabled
    }

    public func setEnabled(_ enabled: Bool) {
        gateLock.withLock {
            isEnabled = enabled
            if !enabled { resetLocked() }
        }
    }

    public func setByteLimit(_ bytes: Int) {
        gateLock.withLock {
            ringBuffer.setByteLimit(bytes)
            if ringBuffer.frameCount() == 0 { hasEncodedInitialFrame = false }
        }
    }

    public func ingestPixelBuffer(_ wrapped: SendablePixelBuffer, hasVisualChange: Bool = true) {
        let now = Date()
        let ticket = gateLock.withLock { () -> UInt64? in
            guard isEnabled, !isEncoding else { return nil }
            guard hasVisualChange || !hasEncodedInitialFrame else { return nil }
            guard now.timeIntervalSince(lastAttemptAt) >= ringBuffer.minSampleInterval else { return nil }
            guard ringBuffer.shouldSample(at: now) else { return nil }
            isEncoding = true
            lastAttemptAt = now
            return generation
        }
        guard let ticket else { return }

        encodeQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.gateLock.withLock {
                    self.isEncoding = false
                }
            }
            let stillEnabled = self.gateLock.withLock { self.isEnabled && self.generation == ticket }
            guard stillEnabled else { return }
            guard let entry = self.encodeJPEGFrame(from: wrapped.buffer, capturedAt: now) else { return }
            self.gateLock.withLock {
                guard self.isEnabled, self.generation == ticket else { return }
                if self.ringBuffer.append(entry) { self.hasEncodedInitialFrame = true }
            }
        }
    }

    public func snapshotFrames() -> [ReplayFrameEntry] {
        ringBuffer.snapshotFrames()
    }

    public func frameCount() -> Int {
        ringBuffer.frameCount()
    }

    public func totalBytes() -> Int {
        ringBuffer.totalBytes()
    }

    public func clear() {
        gateLock.withLock { resetLocked() }
    }

    private func resetLocked() {
        generation &+= 1
        hasEncodedInitialFrame = false
        lastAttemptAt = .distantPast
        ringBuffer.clear()
    }

    private func encodeJPEGFrame(from pixelBuffer: CVPixelBuffer, capturedAt: Date) -> ReplayFrameEntry? {
        autoreleasepool {
            var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = ciImage.extent
            guard extent.width > 1, extent.height > 1 else { return nil }

            let maxWidth: CGFloat = 1280
            if extent.width > maxWidth {
                let scale = maxWidth / extent.width
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            let targetExtent = ciImage.extent
            guard let cgImage = SharedCIContext.shared.createCGImage(ciImage, from: targetExtent) else {
                return nil
            }

            let mutableData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                mutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }

            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.68]
            CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                return nil
            }

            return ReplayFrameEntry(
                capturedAt: capturedAt,
                jpegData: mutableData as Data,
                width: cgImage.width,
                height: cgImage.height
            )
        }
    }
}
