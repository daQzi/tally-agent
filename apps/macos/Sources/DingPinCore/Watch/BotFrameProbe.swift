import Foundation
import CoreVideo

public enum BotVisualChange: Equatable, Sendable {
    case unchanged
    case minorJitter
    case meaningfulChange
}

/// An inexpensive per-window gate on the ORIGINAL colour pixels, independent of the global MAD gate.
public struct BotFrameProbe: Sendable {
    public let signature: UInt64
    public let dots: [CGPoint]
    public let rect: CGRect
    public let size: CGSize
    public let grid: [UInt8]

    public init?(_ buffer: CVPixelBuffer, area: CGRect, list: Bool) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        size = CGSize(width: width, height: height)
        rect = area.applying(CGAffineTransform(scaleX: CGFloat(width), y: CGFloat(height))).integral.intersection(CGRect(origin: .zero, size: size))
        guard rect.width >= 10, rect.height >= 10 else { return nil }
        let x0 = Int(rect.minX), y0 = Int(rect.minY), x1 = Int(rect.maxX), y1 = Int(rect.maxY)
        var fingerprint: UInt64 = 14695981039346656037
        var values: [UInt8] = []
        values.reserveCapacity(72 * 112)
        for y in 0..<72 {
            let r = pixels + stride * (y0 + y * (y1 - y0) / 72)
            for x in 0..<112 {
                let i = 4 * (x0 + x * (x1 - x0) / 112)
                let v = UInt8((Int(r[i]) + 2 * Int(r[i+1]) + Int(r[i+2])) / 4)
                values.append(v)
                fingerprint = (fingerprint ^ UInt64(v >> 4)) &* 1099511628211
            }
        }
        // The note preview grid can skip a whole line of small status text.
        // Sample more densely for the change gate without changing note thresholds.
        for y in Swift.stride(from: y0, to: y1, by: 7) {
            let row = pixels + stride * y
            for x in Swift.stride(from: x0, to: x1, by: 9) {
                fingerprint = (fingerprint ^ UInt64(row[x * 4 + 1] >> 4)) &* 1099511628211
            }
        }
        grid = values
        var centers: [CGPoint] = []
        if list {
            // Blue disks in the sidebar only. Require solid centre and both axes to reject icons and links.
            let end = min(x1, area.width < 0.95 ? x1 : min(1024, width * 3 / 5))
            func blue(_ x: Int, _ y: Int) -> Bool {
                let p = pixels + y * stride + x * 4
                return Int(p[0]) - Int(p[2]) > 68 && Int(p[0]) - Int(p[1]) > 38 && p[0] > 150
            }
            for y in Swift.stride(from: y0+3, to: y1-3, by: 2) {
                var x = x0 + 4
                while x < end && centers.count < 120 {
                    if !blue(x,y) { x += 3; continue }
                    var left = x
                    while left > x0 && blue(left-1,y) { left -= 1 }
                    while x < end && blue(x,y) { x += 1 }
                    let w = x-left, mid = (left+x)/2
                    guard (5...32).contains(w) else { continue }
                    var top = y, bottom = y
                    while top > y0 && y-top <= 32 && blue(mid,top-1) { top -= 1 }
                    while bottom+1 < y1 && bottom-y <= 32 && blue(mid,bottom+1) { bottom += 1 }
                    let h = bottom-top+1, cy = (bottom+top)/2
                    guard abs(w-h) <= 2, abs(y-cy) < 2, !blue(left,top), !blue(x-1,bottom) else { continue }
                    if centers.contains(where: { abs(Int($0.x)-mid) < 4 && abs(Int($0.y)-cy) < 4 }) { continue }
                    centers.append(CGPoint(x: mid, y: cy))
                    fingerprint = (fingerprint ^ UInt64(mid + cy * width)) &* 1099511628211
                }
            }
        }
        dots = centers; signature = fingerprint
    }

    public static func classifyChange(
        previousSignature: UInt64?,
        previousGrid: [UInt8]?,
        previousDots: [CGPoint]?,
        current: BotFrameProbe,
        strictPixelGate: Bool
    ) -> BotVisualChange {
        if previousSignature == current.signature {
            return .unchanged
        }
        guard previousSignature != nil, !strictPixelGate else {
            return .meaningfulChange
        }
        if dotsChanged(previousDots, current.dots) {
            return .meaningfulChange
        }
        if let prev = previousGrid, prev.count == current.grid.count, prev.count == 72 * 112 {
            let gridCols = 112
            let gridRows = 72
            let blockSize = 8
            let blocksPerRow = gridCols / blockSize
            let blockRows = gridRows / blockSize
            let blockArea = Double(blockSize * blockSize) * 255.0

            var changedCells = 0
            var totalDiff = 0
            var maxBlockMAD = 0.0

            for by in 0..<blockRows {
                let startY = by * blockSize
                for bx in 0..<blocksPerRow {
                    let startX = bx * blockSize
                    var blockSum = 0
                    for dy in 0..<blockSize {
                        let rowBase = (startY + dy) * gridCols + startX
                        for dx in 0..<blockSize {
                            let idx = rowBase + dx
                            let diff = abs(Int(prev[idx]) - Int(current.grid[idx]))
                            if diff >= 16 {
                                changedCells += 1
                            }
                            blockSum += diff
                        }
                    }
                    totalDiff += blockSum
                    let blockMAD = Double(blockSum) / blockArea
                    if blockMAD > maxBlockMAD {
                        maxBlockMAD = blockMAD
                    }
                }
            }

            let globalMAD = Double(totalDiff) / (Double(prev.count) * 255.0)
            if changedCells < 4 && maxBlockMAD < 0.022 && globalMAD < 0.003 {
                return .minorJitter
            }
        }
        return .meaningfulChange
    }

    private static func dotsChanged(_ previous: [CGPoint]?, _ current: [CGPoint]) -> Bool {
        guard let previous else { return !current.isEmpty }
        guard previous.count == current.count else { return true }
        return current.contains { dot in
            !previous.contains { abs($0.x - dot.x) < 4 && abs($0.y - dot.y) < 4 }
        } || previous.contains { dot in
            !current.contains { abs($0.x - dot.x) < 4 && abs($0.y - dot.y) < 4 }
        }
    }
}
