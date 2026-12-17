import CoreGraphics
import Foundation

public struct NotchHUDLayout: Sendable, Equatable {
    public let hasHardwareNotch: Bool
    public let panelFrame: CGRect
}

/// Computes AppKit global frame coordinates for the Notch Watch HUD on both
/// notched MacBooks (`safeAreaInsets.top > 0`) and external/non-notch displays.
public enum NotchGeometryCalculator {
    public static func computeHUDLayout(
        screenFrame: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat,
        auxTopLeft: CGRect?,
        auxTopRight: CGRect?,
        isExpanded: Bool,
        itemCount: Int
    ) -> NotchHUDLayout {
        let hasNotch = safeAreaTop > 0 && auxTopLeft != nil && auxTopRight != nil
        let clampedItems = max(1, min(6, itemCount))
        let expandedHeight = CGFloat(68 + clampedItems * 48)
        let expandedWidth: CGFloat = 390

        if hasNotch, let left = auxTopLeft, let right = auxTopRight {
            let notchWidth = max(160, right.minX - left.maxX)
            let restingWidth = min(screenFrame.width - 40, notchWidth + 132)
            let restingHeight = max(32, min(42, safeAreaTop))

            let width = isExpanded ? max(expandedWidth, restingWidth) : restingWidth
            let height = isExpanded ? (restingHeight + expandedHeight) : restingHeight
            let x = screenFrame.midX - width / 2.0
            let y = screenFrame.maxY - height
            return NotchHUDLayout(
                hasHardwareNotch: true,
                panelFrame: CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
            )
        } else {
            let restingWidth: CGFloat = 228
            let restingHeight: CGFloat = 30
            let topAnchorY = visibleFrame.maxY - 6
            let width = isExpanded ? expandedWidth : restingWidth
            let height = isExpanded ? expandedHeight : restingHeight
            let x = screenFrame.midX - width / 2.0
            let y = topAnchorY - height
            return NotchHUDLayout(
                hasHardwareNotch: false,
                panelFrame: CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
            )
        }
    }
}
