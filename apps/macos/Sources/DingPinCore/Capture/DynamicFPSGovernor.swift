import CoreVideo
import Foundation

/// Throttles capture stream rate between active FPS (30fps) and idle FPS (5fps)
/// when sampled frame difference remains below threshold for `idleDelaySeconds`.
public struct DynamicFPSGovernor: Sendable, Equatable {
    public let activeFPS: Int
    public let idleFPS: Int
    public let idleDelaySeconds: TimeInterval
    public let madThreshold: Double

    public private(set) var currentFPS: Int
    private var lastActiveTimestamp: TimeInterval?

    public init(
        activeFPS: Int = 30,
        idleFPS: Int = 5,
        idleDelaySeconds: TimeInterval = 3.0,
        madThreshold: Double = 0.005
    ) {
        self.activeFPS = max(5, activeFPS)
        self.idleFPS = max(1, min(idleFPS, self.activeFPS))
        self.idleDelaySeconds = max(0.5, idleDelaySeconds)
        self.madThreshold = max(0.0005, madThreshold)
        self.currentFPS = self.activeFPS
    }

    public mutating func evaluateFrame(mad: Double, timestamp: TimeInterval) -> (targetFPS: Int, changed: Bool) {
        if lastActiveTimestamp == nil {
            lastActiveTimestamp = timestamp
        }

        let desiredFPS: Int
        if mad >= madThreshold {
            lastActiveTimestamp = timestamp
            desiredFPS = activeFPS
        } else if let lastActive = lastActiveTimestamp,
                  timestamp - lastActive >= idleDelaySeconds {
            desiredFPS = idleFPS
        } else {
            desiredFPS = currentFPS
        }

        let changed = desiredFPS != currentFPS
        currentFPS = desiredFPS
        return (desiredFPS, changed)
    }
}

public enum FrameChangeDetector {
    /// Computes normalized Mean Absolute Difference `[0.0, 1.0]` between two equal-length luma grids.
    public static func computeSampledMAD(previous: [UInt8], current: [UInt8]) -> Double {
        guard !previous.isEmpty, previous.count == current.count else { return 1.0 }
        var totalDiff: Int = 0
        for i in 0..<previous.count {
            totalDiff += abs(Int(previous[i]) - Int(current[i]))
        }
        return Double(totalDiff) / (Double(previous.count) * 255.0)
    }

    /// Samples a `gridSize x gridSize` luma buffer from a `32BGRA` `CVPixelBuffer` without allocating full images.
    public static func extractDownsampledLuma(from pixelBuffer: CVPixelBuffer, gridSize: Int = 32) -> [UInt8]? {
        var buffer = [UInt8]()
        guard extractDownsampledLuma(from: pixelBuffer, gridSize: gridSize, into: &buffer) else {
            return nil
        }
        return buffer
    }

    /// Reuses a preallocated caller-owned `[UInt8]` scratch buffer when sampling luma at 30fps.
    public static func extractDownsampledLuma(
        from pixelBuffer: CVPixelBuffer,
        gridSize: Int = 32,
        into output: inout [UInt8]
    ) -> Bool {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width >= gridSize, height >= gridSize, gridSize > 0 else { return false }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return false }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let neededCount = gridSize * gridSize
        if output.count != neededCount {
            output = [UInt8](repeating: 0, count: neededCount)
        }
        for gy in 0..<gridSize {
            let py = (gy * height) / gridSize
            let rowPtr = ptr + py * bytesPerRow
            for gx in 0..<gridSize {
                let px = (gx * width) / gridSize
                let offset = px * 4
                let b = Int(rowPtr[offset])
                let g = Int(rowPtr[offset + 1])
                let r = Int(rowPtr[offset + 2])
                // ITU-R BT.601 integer luma approximation
                let luma = (77 * r + 150 * g + 29 * b) >> 8
                output[gy * gridSize + gx] = UInt8(clamping: luma)
            }
        }
        return true
    }
}
