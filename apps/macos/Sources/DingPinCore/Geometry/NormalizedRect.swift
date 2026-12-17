import CoreGraphics
import Foundation

/// Normalized rectangle in top-left origin coordinates (`0.0...1.0`),
/// used for resolution- and DPI-independent cropping across Spaces and displays.
public struct NormalizedRect: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = NormalizedRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isFull: Bool {
        abs(x) < 0.001 && abs(y) < 0.001 && abs(width - 1.0) < 0.001 && abs(height - 1.0) < 0.001
    }

    public var aspectRatio: Double {
        guard height > 0 else { return 16.0 / 9.0 }
        return max(0.1, width / height)
    }

    /// Clamps origin and extent to `[0.0, 1.0]` while preserving a minimum non-zero extent.
    public func clamped(minExtent: Double = 0.02) -> NormalizedRect {
        let clampedMin = min(max(minExtent, 0.001), 1.0)
        let w = min(max(width, clampedMin), 1.0)
        let h = min(max(height, clampedMin), 1.0)
        let clampedX = min(max(x, 0.0), 1.0 - w)
        let clampedY = min(max(y, 0.0), 1.0 - h)
        return NormalizedRect(x: clampedX, y: clampedY, width: w, height: h)
    }

    /// Projects this normalized rectangle into points inside a source bounds size (top-left origin).
    public func toPointsRect(inSize size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let safe = clamped(minExtent: 0.01)
        return CGRect(
            x: safe.x * size.width,
            y: safe.y * size.height,
            width: safe.width * size.width,
            height: safe.height * size.height
        )
    }

    /// Converts a point-space sub-rectangle inside `size` (top-left origin) to normalized coordinates.
    public static func from(pointsRect: CGRect, inSize size: CGSize) -> NormalizedRect {
        guard size.width > 0, size.height > 0 else { return .full }
        return NormalizedRect(
            x: pointsRect.origin.x / size.width,
            y: pointsRect.origin.y / size.height,
            width: pointsRect.size.width / size.width,
            height: pointsRect.size.height / size.height
        ).clamped()
    }
}

/// Pure coordinate transformations between AppKit (bottom-left global origin),
/// CoreGraphics / ScreenCaptureKit (top-left global origin), and normalized crops.
public enum CoordinateTransform {
    /// Converts a CoreGraphics global rect (origin at top-left of primary display)
    /// into AppKit global coordinates (origin at bottom-left of primary display).
    public static func cgTopLeftRectToAppKit(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.size.height,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Converts an AppKit global rect (origin at bottom-left of primary display)
    /// into CoreGraphics / ScreenCaptureKit top-left coordinates.
    public static func appKitRectToCGTopLeft(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.size.height,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Computes normalized crop coordinates inside a target window (both in top-left global CG coordinates).
    /// Returns `nil` if the intersection is smaller than `minSidePoints`.
    public static func normalizedWindowCrop(
        selectionCG: CGRect,
        windowFrameCG: CGRect,
        minSidePoints: CGFloat = 16.0
    ) -> NormalizedRect? {
        guard windowFrameCG.width > 0, windowFrameCG.height > 0 else { return nil }
        let overlap = selectionCG.standardized.intersection(windowFrameCG.standardized)
        guard !overlap.isNull,
              overlap.width >= minSidePoints,
              overlap.height >= minSidePoints
        else {
            return nil
        }
        let localRect = CGRect(
            x: overlap.origin.x - windowFrameCG.origin.x,
            y: overlap.origin.y - windowFrameCG.origin.y,
            width: overlap.width,
            height: overlap.height
        )
        return NormalizedRect.from(pointsRect: localRect, inSize: windowFrameCG.size)
    }

    /// Computes normalized crop coordinates inside a display (both in top-left global CG coordinates).
    /// Returns `nil` if the intersection is smaller than `minSidePoints`.
    public static func normalizedDisplayCrop(
        selectionCG: CGRect,
        displayFrameCG: CGRect,
        minSidePoints: CGFloat = 16.0
    ) -> NormalizedRect? {
        normalizedWindowCrop(
            selectionCG: selectionCG,
            windowFrameCG: displayFrameCG,
            minSidePoints: minSidePoints
        )
    }

    /// Computes clean even pixel dimensions for `SCStreamConfiguration`, clamped to `maxDimension`
    /// while preserving aspect ratio.
    public static func pixelDimensions(
        for sourceRectPoints: CGRect,
        scaleFactor: CGFloat,
        maxDimension: Int = 3840
    ) -> (width: Int, height: Int) {
        let safeScale = max(1.0, scaleFactor)
        var w = max(16.0, sourceRectPoints.width * safeScale)
        var h = max(16.0, sourceRectPoints.height * safeScale)
        let cap = CGFloat(max(64, maxDimension))
        let maxSide = max(w, h)
        if maxSide > cap {
            let downscale = cap / maxSide
            w *= downscale
            h *= downscale
        }
        let evenW = max(16, (Int(w.rounded()) / 2) * 2)
        let evenH = max(16, (Int(h.rounded()) / 2) * 2)
        return (evenW, evenH)
    }
}
