import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct SendablePixelBuffer: @unchecked Sendable {
    public let buffer: CVPixelBuffer

    public init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

public struct MeetingFrameSnapshot: Sendable {
    public let frame: SendablePixelBuffer
    public let sequence: UInt64

    public init(frame: SendablePixelBuffer, sequence: UInt64) {
        self.frame = frame
        self.sequence = sequence
    }
}

public enum MeetingJPEGCodec {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func encodeJPEG(from pixelBuffer: CVPixelBuffer, maxWidth: Int = 960, quality: CGFloat = 0.68) -> Data? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        if width > maxWidth {
            let scale = CGFloat(maxWidth) / CGFloat(width)
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func extractDownsampledLuma(from pixelBuffer: CVPixelBuffer, gridSize: Int = 64) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let cols = max(4, min(gridSize, width))
        let rows = max(4, min(gridSize, height))
        var out = [UInt8](repeating: 0, count: cols * rows)
        for y in 0..<rows {
            let srcY = (y * height) / rows
            let rowPtr = ptr + srcY * bytesPerRow
            for x in 0..<cols {
                let srcX = (x * width) / cols
                let px = rowPtr + srcX * 4
                let b = Int(px[0]), g = Int(px[1]), r = Int(px[2])
                out[y * cols + x] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
            }
        }
        return out
    }
}
