import CoreGraphics
import Foundation

/// Immutable zoom & pan transform state for optical in-canvas magnification (`1.0x ... 5.0x`)
/// applied directly on `AVSampleBufferDisplayLayer` without altering the floating window frame.
public struct CanvasZoomState: Sendable, Equatable {
    public var scale: CGFloat
    public var offsetX: CGFloat
    public var offsetY: CGFloat

    public static let identity = CanvasZoomState(scale: 1.0, offsetX: 0.0, offsetY: 0.0)

    public init(scale: CGFloat = 1.0, offsetX: CGFloat = 0.0, offsetY: CGFloat = 0.0) {
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    public var isZoomed: Bool {
        scale > 1.01
    }

    public func clamped(in bounds: CGRect, minScale: CGFloat = 1.0, maxScale: CGFloat = 5.0) -> CanvasZoomState {
        let clampedScale = min(max(scale, minScale), maxScale)
        if clampedScale <= 1.005 || bounds.width <= 0 || bounds.height <= 0 {
            return CanvasZoomState(scale: clampedScale <= 1.005 ? 1.0 : clampedScale, offsetX: 0, offsetY: 0)
        }
        let maxTx = max(0, (clampedScale - 1.0) * bounds.width * 0.5)
        let maxTy = max(0, (clampedScale - 1.0) * bounds.height * 0.5)
        return CanvasZoomState(
            scale: clampedScale,
            offsetX: min(max(offsetX, -maxTx), maxTx),
            offsetY: min(max(offsetY, -maxTy), maxTy)
        )
    }

    public func zoomed(
        byMagnification delta: CGFloat,
        anchorInBounds anchor: CGPoint,
        bounds: CGRect,
        minScale: CGFloat = 1.0,
        maxScale: CGFloat = 5.0
    ) -> CanvasZoomState {
        let factor = max(0.2, 1.0 + delta)
        return zoomed(
            toScale: scale * factor,
            anchorInBounds: anchor,
            bounds: bounds,
            minScale: minScale,
            maxScale: maxScale
        )
    }

    public func zoomed(
        toScale targetScale: CGFloat,
        anchorInBounds anchor: CGPoint,
        bounds: CGRect,
        minScale: CGFloat = 1.0,
        maxScale: CGFloat = 5.0
    ) -> CanvasZoomState {
        let safeCurrent = max(1.0, scale)
        let sNew = min(max(targetScale, minScale), maxScale)
        if sNew < safeCurrent && sNew <= 1.06 {
            return .identity
        }
        guard bounds.width > 0, bounds.height > 0 else {
            return CanvasZoomState(scale: sNew, offsetX: 0, offsetY: 0)
        }
        let ax = anchor.x - bounds.midX
        let ay = anchor.y - bounds.midY
        let ratio = sNew / safeCurrent
        let tx = ax - ratio * (ax - offsetX)
        let ty = ay - ratio * (ay - offsetY)
        return CanvasZoomState(scale: sNew, offsetX: tx, offsetY: ty)
            .clamped(in: bounds, minScale: minScale, maxScale: maxScale)
    }

    public func zoomed(
        byScrollDeltaY deltaY: CGFloat,
        isPrecise: Bool,
        isDirectionInvertedFromDevice: Bool,
        anchorInBounds anchor: CGPoint,
        bounds: CGRect,
        minScale: CGFloat = 1.0,
        maxScale: CGFloat = 5.0
    ) -> CanvasZoomState {
        let physicalUpDelta = isDirectionInvertedFromDevice ? -deltaY : deltaY
        let sensitivity: CGFloat = isPrecise
            ? (physicalUpDelta < 0 ? 0.020 : 0.015)
            : (physicalUpDelta < 0 ? 0.14 : 0.12)
        let magDelta = min(max(physicalUpDelta * sensitivity, -0.45), 0.45)
        guard abs(magDelta) > 0.0005 else { return self }
        return zoomed(
            byMagnification: magDelta,
            anchorInBounds: anchor,
            bounds: bounds,
            minScale: minScale,
            maxScale: maxScale
        )
    }

    public func panned(dx: CGFloat, dy: CGFloat, bounds: CGRect) -> CanvasZoomState {
        guard isZoomed else { return .identity }
        return CanvasZoomState(
            scale: scale,
            offsetX: offsetX + dx,
            offsetY: offsetY + dy
        )
        .clamped(in: bounds)
    }
}

/// Maps selection rectangles and scroll pointer positions inside a pin canvas
/// cleanly between AppKit bottom-left view coordinates, Vision ROI, and CG top-left screen coordinates.
public enum PinInteractionGeometry {
    /// Converts a bottom-left AppKit view rectangle into normalized `[0...1]` Vision `regionOfInterest`
    /// (also bottom-left origin). Returns `nil` when selection is smaller than `minSidePoints`.
    public static func appKitViewRectToVisionROI(
        _ rectInView: CGRect,
        viewBounds: CGRect,
        minSidePoints: CGFloat = 8.0
    ) -> CGRect? {
        guard viewBounds.width > 0, viewBounds.height > 0 else { return nil }
        let clipped = rectInView.standardized.intersection(viewBounds)
        guard !clipped.isNull,
              clipped.width >= minSidePoints,
              clipped.height >= minSidePoints
        else {
            return nil
        }
        let x = min(max(clipped.origin.x / viewBounds.width, 0.0), 1.0)
        let y = min(max(clipped.origin.y / viewBounds.height, 0.0), 1.0)
        let w = min(max(clipped.width / viewBounds.width, 0.01), 1.0 - x)
        let h = min(max(clipped.height / viewBounds.height, 0.01), 1.0 - y)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Computes the centered `.resizeAspect` rectangle matching `AVSampleBufferDisplayLayer`.
    public static func aspectFitRect(contentAspectRatio: CGFloat, inside bounds: CGRect) -> CGRect {
        guard contentAspectRatio > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let boundsAspect = bounds.width / bounds.height
        if abs(boundsAspect - contentAspectRatio) < 0.0001 {
            return bounds
        }
        if contentAspectRatio > boundsAspect {
            // Letterboxed vertically (bars on top and bottom)
            let fittedH = bounds.width / contentAspectRatio
            let y = bounds.minY + (bounds.height - fittedH) * 0.5
            return CGRect(x: bounds.minX, y: y, width: bounds.width, height: fittedH)
        } else {
            // Pillarboxed horizontally (bars on left and right)
            let fittedW = bounds.height * contentAspectRatio
            let x = bounds.minX + (bounds.width - fittedW) * 0.5
            return CGRect(x: x, y: bounds.minY, width: fittedW, height: bounds.height)
        }
    }

    /// Projects a pointer position inside `VideoCanvasView` (AppKit bottom-left Y)
    /// into global CoreGraphics top-left coordinates on the captured window/display.
    public static func pinCanvasPointToSourceCGPoint(
        pointInCanvasAppKit: CGPoint,
        canvasBounds: CGRect,
        sourceFrameCG: CGRect,
        normalizedCrop: NormalizedRect
    ) -> CGPoint {
        guard canvasBounds.width > 0, canvasBounds.height > 0 else {
            return CGPoint(x: sourceFrameCG.midX, y: sourceFrameCG.midY)
        }
        let safeCrop = normalizedCrop.clamped(minExtent: 0.01)
        let cropW = sourceFrameCG.width * CGFloat(safeCrop.width)
        let cropH = sourceFrameCG.height * CGFloat(safeCrop.height)
        let fitted: CGRect
        if cropW > 0, cropH > 0 {
            fitted = aspectFitRect(contentAspectRatio: cropW / cropH, inside: canvasBounds)
        } else {
            fitted = canvasBounds
        }

        let u = min(max((pointInCanvasAppKit.x - fitted.minX) / fitted.width, 0.0), 1.0)
        let appKitV = min(max((pointInCanvasAppKit.y - fitted.minY) / fitted.height, 0.0), 1.0)
        let topLeftV = 1.0 - appKitV

        let srcFracX = safeCrop.x + Double(u) * safeCrop.width
        let srcFracY = safeCrop.y + Double(topLeftV) * safeCrop.height

        return CGPoint(
            x: sourceFrameCG.origin.x + CGFloat(srcFracX) * sourceFrameCG.width,
            y: sourceFrameCG.origin.y + CGFloat(srcFracY) * sourceFrameCG.height
        )
    }

    /// Projects normalized top-left Web coordinates `(nx, ny)` in `[0.0, 1.0]` directly into
    /// CoreGraphics global top-left coordinates on the captured window/display, respecting `normalizedCrop`.
    public static func normalizedTopLeftPointToSourceCGPoint(
        nx: Double,
        ny: Double,
        sourceFrameCG: CGRect,
        normalizedCrop: NormalizedRect
    ) -> CGPoint {
        let u = min(max(nx, 0.0), 1.0)
        let v = min(max(ny, 0.0), 1.0)
        let safeCrop = normalizedCrop.clamped(minExtent: 0.01)
        let srcFracX = safeCrop.x + u * safeCrop.width
        let srcFracY = safeCrop.y + v * safeCrop.height
        return CGPoint(
            x: sourceFrameCG.origin.x + CGFloat(srcFracX) * sourceFrameCG.width,
            y: sourceFrameCG.origin.y + CGFloat(srcFracY) * sourceFrameCG.height
        )
    }

    /// Verifies that a target CG point lies strictly within the pinned window's frame fence.
    public static func isPointWithinWindowFence(
        _ point: CGPoint,
        windowFrameCG: CGRect,
        inset: CGFloat = 1.0
    ) -> Bool {
        guard windowFrameCG.width > inset * 2, windowFrameCG.height > inset * 2 else {
            return windowFrameCG.contains(point)
        }
        return windowFrameCG.insetBy(dx: inset, dy: inset).contains(point)
    }
}
