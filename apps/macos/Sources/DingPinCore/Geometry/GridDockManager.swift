import CoreGraphics
import Foundation

/// Pure window layout & 12px magnetic snap engine for floating pin panels.
public enum GridDockManager {
    public static let snapThreshold: CGFloat = 12.0

    /// Magnetically snaps `candidate` edges to `visibleScreenFrame` margins
    /// and nearby `siblingFrames` (flush alignment or adjacent with `gap`).
    public static func snapFrame(
        _ candidate: CGRect,
        visibleScreenFrame: CGRect,
        siblingFrames: [CGRect],
        gap: CGFloat = 12.0,
        margin: CGFloat = 12.0,
        threshold: CGFloat = snapThreshold
    ) -> CGRect {
        var result = candidate

        var xTargets: [CGFloat] = [
            visibleScreenFrame.minX + margin,
            visibleScreenFrame.maxX - margin - candidate.width
        ]
        var yTargets: [CGFloat] = [
            visibleScreenFrame.minY + margin,
            visibleScreenFrame.maxY - margin - candidate.height
        ]

        for sibling in siblingFrames {
            // Horizontal targets (candidate.origin.x)
            xTargets.append(sibling.minX)                          // Left edge flush
            xTargets.append(sibling.maxX - candidate.width)        // Right edge flush
            xTargets.append(sibling.maxX + gap)                    // Snap to right of sibling
            xTargets.append(sibling.minX - gap - candidate.width)  // Snap to left of sibling

            // Vertical targets (candidate.origin.y)
            yTargets.append(sibling.maxY - candidate.height)       // Top edge flush
            yTargets.append(sibling.minY)                          // Bottom edge flush
            yTargets.append(sibling.minY - gap - candidate.height) // Snap below sibling
            yTargets.append(sibling.maxY + gap)                    // Snap above sibling
        }

        if let bestX = closestSnap(current: candidate.origin.x, targets: xTargets, threshold: threshold) {
            result.origin.x = bestX
        }
        if let bestY = closestSnap(current: candidate.origin.y, targets: yTargets, threshold: threshold) {
            result.origin.y = bestY
        }

        return clampFrame(result, inside: visibleScreenFrame)
    }

    /// Arranges all active pin frames cleanly into a right-docked multi-column grid
    /// preserving each pin's aspect ratio without overlaps.
    public static func arrangeGrid(
        frames: [CGRect],
        in visibleScreenFrame: CGRect,
        gap: CGFloat = 12.0,
        margin: CGFloat = 16.0
    ) -> [CGRect] {
        guard !frames.isEmpty else { return [] }

        let safeTop = visibleScreenFrame.maxY - margin
        let safeBottom = visibleScreenFrame.minY + margin
        let safeRight = visibleScreenFrame.maxX - margin
        let safeLeft = visibleScreenFrame.minX + margin
        let maxAvailHeight = max(120, safeTop - safeBottom)

        var arranged = Array(repeating: CGRect.zero, count: frames.count)
        var columnRight = safeRight
        var currentY = safeTop
        var currentColumnMaxWidth: CGFloat = 0

        for (index, original) in frames.enumerated() {
            var size = original.size
            if size.height > maxAvailHeight {
                let scale = maxAvailHeight / max(1, size.height)
                size = CGSize(width: size.width * scale, height: size.height * scale)
            }
            if currentY - size.height < safeBottom, currentColumnMaxWidth > 0 {
                columnRight -= currentColumnMaxWidth + gap
                currentY = safeTop
                currentColumnMaxWidth = 0
            }

            let originX = max(safeLeft, columnRight - size.width)
            let originY = max(safeBottom, currentY - size.height)
            arranged[index] = CGRect(x: originX, y: originY, width: size.width, height: size.height)

            currentY = originY - gap
            currentColumnMaxWidth = max(currentColumnMaxWidth, size.width)
        }

        return arranged
    }

    /// Computes a compact, readable initial thumbnail size (~180..240pt wide) preserving `aspectRatio`
    /// while fitting comfortably within `visibleScreenFrame`.
    public static func compactInitialPinSize(
        aspectRatio: CGFloat,
        visibleScreenFrame: CGRect,
        targetWidth: CGFloat = 220.0,
        chromePadding: CGFloat = 16.0
    ) -> CGSize {
        let safeRatio = max(0.45, min(2.6, aspectRatio))
        let maxAvailW = max(180.0, min(240.0, visibleScreenFrame.width - 40.0))
        let width = min(maxAvailW, max(180.0, targetWidth)).rounded()
        let innerW = max(64.0, width - chromePadding)
        let rawH = (innerW / safeRatio + chromePadding).rounded()
        let maxAvailH = max(120.0, min(280.0, visibleScreenFrame.height - 60.0))
        let height = min(maxAvailH, max(120.0, rawH))
        return CGSize(width: width, height: height)
    }

    /// Finds the next non-overlapping right-aligned vertical stack slot inside `visibleScreenFrame`
    /// (top-to-bottom along the right edge, wrapping left to additional columns when full).
    public static func nextRightAlignedSlot(
        size: CGSize,
        existingFrames: [CGRect],
        in visibleScreenFrame: CGRect,
        gap: CGFloat = 12.0,
        margin: CGFloat = 16.0
    ) -> CGRect {
        let safeTop = visibleScreenFrame.maxY - margin
        let safeBottom = visibleScreenFrame.minY + margin
        let safeRight = visibleScreenFrame.maxX - margin
        let safeLeft = visibleScreenFrame.minX + margin

        let clampedSize = CGSize(
            width: min(size.width, max(120.0, safeRight - safeLeft)),
            height: min(size.height, max(100.0, safeTop - safeBottom))
        )

        var columnRight = safeRight
        var safetyIterations = 0
        while columnRight - clampedSize.width >= safeLeft - 0.5 && safetyIterations < 16 {
            safetyIterations += 1
            let candidateX = max(safeLeft, columnRight - clampedSize.width)
            var candidateY = safeTop - clampedSize.height
            var widestBlockingWidth = clampedSize.width

            while candidateY >= safeBottom - 0.5 {
                let candidate = CGRect(x: candidateX, y: candidateY, width: clampedSize.width, height: clampedSize.height)
                let paddedCandidate = candidate.insetBy(dx: -gap * 0.5, dy: -gap * 0.5)
                if let blocker = existingFrames
                    .filter({ $0.intersects(paddedCandidate) })
                    .min(by: { $0.minY < $1.minY }) {
                    widestBlockingWidth = max(widestBlockingWidth, blocker.width)
                    candidateY = blocker.minY - gap - clampedSize.height
                } else {
                    return clampFrame(candidate, inside: visibleScreenFrame)
                }
            }

            columnRight -= widestBlockingWidth + gap
        }

        let fallbackOrigin = CGPoint(
            x: max(safeLeft, safeRight - clampedSize.width),
            y: max(safeBottom, safeTop - clampedSize.height - CGFloat((existingFrames.count % 5) * 18))
        )
        return clampFrame(CGRect(origin: fallbackOrigin, size: clampedSize), inside: visibleScreenFrame)
    }

    private static func closestSnap(current: CGFloat, targets: [CGFloat], threshold: CGFloat) -> CGFloat? {
        var bestTarget: CGFloat?
        var bestDistance = threshold + 0.001
        for target in targets {
            let distance = abs(target - current)
            if distance < bestDistance {
                bestDistance = distance
                bestTarget = target
            }
        }
        return bestTarget
    }

    public static func clampFrame(_ frame: CGRect, inside bounds: CGRect) -> CGRect {
        var f = frame
        f.size.width = min(f.size.width, bounds.width)
        f.size.height = min(f.size.height, bounds.height)
        f.origin.x = min(max(f.origin.x, bounds.minX), bounds.maxX - f.width)
        f.origin.y = min(max(f.origin.y, bounds.minY), bounds.maxY - f.height)
        return f
    }

    /// Computes an updated floating panel frame preserving top-left anchor while matching `targetAspectRatio`,
    /// clamped cleanly within `minSize`, `maxSize`, and `visibleBounds`.
    public static func resizedFramePreservingTopAnchor(
        currentFrame: CGRect,
        targetAspectRatio: CGFloat,
        minSize: CGSize,
        maxSize: CGSize,
        visibleBounds: CGRect,
        chromePadding: CGFloat = 0
    ) -> CGRect {
        let ratio = max(0.25, min(4.0, targetAspectRatio))
        let padding = max(0, chromePadding)
        let safeMinW = max(120.0, minSize.width)
        let safeMinH = max(80.0, minSize.height)
        let availableWidth = min(visibleBounds.width, max(safeMinW, maxSize.width))
        let availableHeight = min(visibleBounds.height, max(safeMinH, maxSize.height))
        let minimumContentHeight = max(1, safeMinH - padding, (safeMinW - padding) / ratio)
        let maximumContentHeight = max(1, min(availableHeight - padding, (availableWidth - padding) / ratio))
        let contentHeight = min(maximumContentHeight, max(minimumContentHeight, currentFrame.height - padding))
        let newWidth = (contentHeight * ratio + padding).rounded()
        let newHeight = (contentHeight + padding).rounded()

        let topY = currentFrame.maxY
        let candidate = CGRect(
            x: currentFrame.minX,
            y: topY - newHeight,
            width: newWidth,
            height: newHeight
        )
        return clampFrame(candidate, inside: visibleBounds)
    }
}

/// Preserves inner video viewport aspect ratio cleanly inside concentric `20pt -> 8pt -> 12pt` glass chrome.
public enum AspectRatioResizer {
    /// Returns outer `NSPanel` size such that `(width - chromePadding) / (height - chromePadding) == aspectRatio`.
    public static func resizeKeepingAspect(
        currentFrame: CGRect,
        proposedSize: CGSize,
        aspectRatio: CGFloat,
        chromePadding: CGFloat = 16.0,
        minWidth: CGFloat = 180.0,
        maxWidth: CGFloat = 1600.0
    ) -> CGSize {
        let safeRatio = max(0.2, min(6.0, aspectRatio))
        let deltaW = abs(proposedSize.width - currentFrame.width)
        let deltaH = abs(proposedSize.height - currentFrame.height)

        var targetOuterW: CGFloat
        if deltaH > deltaW * 1.15 && proposedSize.height > chromePadding + 32 {
            let innerH = proposedSize.height - chromePadding
            targetOuterW = innerH * safeRatio + chromePadding
        } else {
            targetOuterW = proposedSize.width
        }

        let clampedOuterW = min(max(targetOuterW, minWidth), maxWidth)
        let innerW = max(64.0, clampedOuterW - chromePadding)
        let innerH = innerW / safeRatio
        return CGSize(width: (innerW + chromePadding).rounded(), height: (innerH + chromePadding).rounded())
    }

    /// Computes a temporary `1.8x` center-anchored zoom frame while clamping cleanly inside `visibleScreenFrame`,
    /// preserving optional vertical headroom (`topMargin` / `bottomMargin`) for external floating toolbars.
    public static func hoverZoomFrame(
        restingFrame: CGRect,
        zoomFactor: CGFloat = 1.8,
        visibleScreenFrame: CGRect,
        margin: CGFloat = 8.0,
        topMargin: CGFloat? = nil,
        bottomMargin: CGFloat? = nil
    ) -> CGRect {
        let effectiveTop = max(margin, topMargin ?? margin)
        let effectiveBottom = max(margin, bottomMargin ?? margin)
        let safeW = max(180.0, visibleScreenFrame.width - margin * 2.0)
        let safeH = max(120.0, visibleScreenFrame.height - effectiveTop - effectiveBottom)
        let safeBounds = CGRect(
            x: visibleScreenFrame.minX + margin,
            y: visibleScreenFrame.minY + effectiveBottom,
            width: safeW,
            height: safeH
        )
        var targetW = restingFrame.width * zoomFactor
        var targetH = restingFrame.height * zoomFactor

        if targetW > safeBounds.width && safeBounds.width > 0 {
            let scale = safeBounds.width / targetW
            targetW *= scale
            targetH *= scale
        }
        if targetH > safeBounds.height && safeBounds.height > 0 {
            let scale = safeBounds.height / targetH
            targetW *= scale
            targetH *= scale
        }

        let originX = restingFrame.midX - targetW / 2.0
        let originY = restingFrame.midY - targetH / 2.0
        let raw = CGRect(x: originX, y: originY, width: targetW, height: targetH)
        return GridDockManager.clampFrame(raw, inside: safeBounds)
    }
}
