import CoreVideo
import Foundation

public struct L1FrameGrid: Sendable, Equatable {
    public let luma: [UInt8]
    public let redAlertPixelRatio: Double

    public init(luma: [UInt8], redAlertPixelRatio: Double) {
        self.luma = luma
        self.redAlertPixelRatio = redAlertPixelRatio
    }
}

/// Fast strided L1 `64x64` pixel inspector computing grayscale MAD frame difference
/// and saturated-red anomaly ratio in < 0.2ms with zero image allocations.
public enum FramePixelMetrics {
    public static func extractL1Grid(from pixelBuffer: CVPixelBuffer, gridSize: Int = 64) -> L1FrameGrid? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width >= gridSize, height >= gridSize, gridSize > 0 else { return nil }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let totalSamples = gridSize * gridSize
        var luma = [UInt8](repeating: 0, count: totalSamples)
        var redCount = 0

        for gy in 0..<gridSize {
            let py = (gy * height) / gridSize
            let rowPtr = ptr + py * bytesPerRow
            for gx in 0..<gridSize {
                let px = (gx * width) / gridSize
                let offset = px * 4
                let b = Int(rowPtr[offset])
                let g = Int(rowPtr[offset + 1])
                let r = Int(rowPtr[offset + 2])

                luma[gy * gridSize + gx] = UInt8(clamping: (77 * r + 150 * g + 29 * b) >> 8)
                if r >= 175 && Double(r) > Double(max(1, g)) * 1.55 && Double(r) > Double(max(1, b)) * 1.55 {
                    redCount += 1
                }
            }
        }

        return L1FrameGrid(
            luma: luma,
            redAlertPixelRatio: Double(redCount) / Double(totalSamples)
        )
    }

    public static func computeMAD(previous: [UInt8], current: [UInt8]) -> Double {
        FrameChangeDetector.computeSampledMAD(previous: previous, current: current)
    }

    /// Computes maximum local block MAD across `blockSize × blockSize` sub-regions so
    /// small single-line updates in large windows are not diluted by full-screen averaging.
    public static func computeMaxBlockMAD(
        previous: [UInt8],
        current: [UInt8],
        gridSize: Int = 64,
        blockSize: Int = 8
    ) -> Double {
        guard gridSize > 0, blockSize > 0, gridSize % blockSize == 0,
              previous.count == gridSize * gridSize,
              current.count == previous.count else {
            return computeMAD(previous: previous, current: current)
        }
        let blocksPerRow = gridSize / blockSize
        let blockArea = Double(blockSize * blockSize) * 255.0
        var maxBlock = 0.0
        for by in 0..<blocksPerRow {
            for bx in 0..<blocksPerRow {
                var sum = 0
                let startY = by * blockSize
                let startX = bx * blockSize
                for dy in 0..<blockSize {
                    let rowBase = (startY + dy) * gridSize + startX
                    for dx in 0..<blockSize {
                        let idx = rowBase + dx
                        sum += abs(Int(previous[idx]) - Int(current[idx]))
                    }
                }
                let blockMAD = Double(sum) / blockArea
                if blockMAD > maxBlock {
                    maxBlock = blockMAD
                }
            }
        }
        return maxBlock
    }
}
