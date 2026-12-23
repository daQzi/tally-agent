import CoreGraphics
import Foundation

/// The same centered transform used by the video layer and by touch hit testing.
struct RemoteViewportProjection {
    let center: CGPoint
    let scale: CGFloat
    let offset: CGSize
    let fittedSize: CGSize

    init(container: CGSize, video: CGSize, fill: Bool, scale: CGFloat = 1, offset: CGSize = .zero) {
        let viewport = CGSize(width: max(1, container.width), height: max(1, container.height))
        let video = video.width > 0 && video.height > 0 ? video : viewport
        let widthScale = viewport.width / video.width
        let heightScale = viewport.height / video.height
        let fitScale = fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
        self.center = CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5)
        self.scale = scale
        self.offset = offset
        self.fittedSize = CGSize(width: video.width * fitScale, height: video.height * fitScale)
    }

    func screenPoint(normalized point: CGPoint) -> CGPoint {
        CGPoint(x: center.x + offset.width + (point.x - 0.5) * fittedSize.width * scale,
                y: center.y + offset.height + (point.y - 0.5) * fittedSize.height * scale)
    }

    func normalizedPoint(_ point: CGPoint) -> CGPoint {
        let x = 0.5 + (point.x - center.x - offset.width) / max(0.01, scale * fittedSize.width)
        let y = 0.5 + (point.y - center.y - offset.height) / max(0.01, scale * fittedSize.height)
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    func containsVideo(_ point: CGPoint) -> Bool {
        let start = screenPoint(normalized: .zero)
        let end = screenPoint(normalized: CGPoint(x: 1, y: 1))
        return (start.x...end.x).contains(point.x) && (start.y...end.y).contains(point.y)
    }

    func cursorPanDelta(_ cursor: CGPoint) -> CGSize {
        let point = screenPoint(normalized: cursor)
        func shift(_ value: CGFloat, _ center: CGFloat) -> CGFloat {
            let inset = min(44, center * 0.32)
            return min(center * 2 - inset, max(inset, value)) - value
        }
        return CGSize(width: shift(point.x, center.x), height: shift(point.y, center.y))
    }

    static func floatingKeyboardLift(frame: CGRect, canvas: CGRect, focus: CGPoint) -> CGFloat {
        let covered = canvas.intersection(frame)
        guard !covered.isEmpty, frame.maxY < canvas.maxY else { return 0 }
        let input = CGPoint(x: canvas.minX + focus.x, y: canvas.minY + focus.y)
        guard covered.contains(input) else { return 0 }
        let above = covered.minY - 20 - input.y
        return covered.minY - canvas.minY > 40 ? above : covered.maxY + 20 - input.y
    }

    static func keyboardOverlap(frame: CGRect, canvas: CGRect) -> CGFloat {
        let intersection = canvas.intersection(frame)
        guard !intersection.isEmpty, frame.maxY >= canvas.maxY else { return 0 }
        return intersection.height
    }

    /// Recommends a legible initial zoom when showing a widescreen full desktop on a portrait phone.
    static func fullDesktopSmartZoom(container: CGSize, video: CGSize) -> CGFloat {
        guard container.width > 0, container.height > 0, video.width > 0, video.height > 0 else { return 1 }
        guard container.height > container.width else { return 1 }
        let fitScale = min(container.width / video.width, container.height / video.height)
        guard fitScale > 0 else { return 1 }
        let fillScale = max(container.width / video.width, container.height / video.height)
        let ratio = fillScale / fitScale
        guard ratio > 1.25 else { return 1 }
        return min(2.4, max(1.6, min(ratio, max(1.75, ratio * 0.6))))
    }
}

enum WorkspaceTouchIntent {
    case pending, pointer, drag, scroll, pan, pinch, ignored

    static func decide(fingers: Int, travel: CGFloat, spanChange: CGFloat, held: TimeInterval,
                       trackpad: Bool, panSingle: Bool, zoomed: Bool, canControl: Bool,
                       validStart: Bool, doubleTap: Bool, zoomLocked: Bool = false) -> Self {
        if fingers == 2 {
            if !zoomLocked && spanChange > 8 && spanChange > travel { return .pinch }
            guard travel > 8 else { return .pending }
            if !canControl || (!trackpad && zoomed && !zoomLocked) { return .pan }
            return validStart ? .scroll : .ignored
        }
        guard travel > 6 else { return .pending }
        if fingers == 3 || !canControl { return .pan }
        guard validStart else { return .ignored }
        if held >= 0.30 || doubleTap { return .drag }
        if trackpad { return .pointer }
        return panSingle ? .pan : .scroll
    }
}

enum RemoteCursorShape: Equatable {
    case arrow
    case ibeam
    case pointingHand
    case crosshair
    case resizeLR
    case resizeUD

    static func resolve(_ kind: String) -> Self {
        switch kind.lowercased() {
        case "ibeam", "text":
            return .ibeam
        case "pointing_hand", "hand", "pointer":
            return .pointingHand
        case "crosshair":
            return .crosshair
        case "resize_lr", "resize_left", "resize_right":
            return .resizeLR
        case "resize_ud", "resize_up", "resize_down":
            return .resizeUD
        default:
            return .arrow
        }
    }
}

/// Constant screen-space geometry so zoomed viewports keep crisp cursor size and exact hotspot alignment.
struct RemoteCursorGeometry {
    let shape: RemoteCursorShape
    let canvasSize = CGSize(width: 24, height: 24)

    var hotspotInCanvas: CGPoint {
        switch shape {
        case .arrow:
            // Keep a 2pt margin so the white stroke around the arrow tip is never clipped.
            return CGPoint(x: 2, y: 2)
        case .ibeam, .pointingHand, .crosshair, .resizeLR, .resizeUD:
            return CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
        }
    }

    func centerPosition(for hotspot: CGPoint) -> CGPoint {
        let local = hotspotInCanvas
        return CGPoint(
            x: hotspot.x + (canvasSize.width * 0.5 - local.x),
            y: hotspot.y + (canvasSize.height * 0.5 - local.y)
        )
    }
}
