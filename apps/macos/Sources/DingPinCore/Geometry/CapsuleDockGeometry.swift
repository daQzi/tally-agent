import CoreGraphics
import Foundation

public enum CapsuleDockEdge: String, Codable, Sendable, CaseIterable, Identifiable {
    case top
    case left
    case right
    case floating

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .top: return "顶部"
        case .left: return "左侧"
        case .right: return "右侧"
        case .floating: return "自由悬浮"
        }
    }

    public var isVerticalSide: Bool {
        self == .left || self == .right
    }
}

public struct CapsuleDockAnchor: Codable, Sendable, Equatable {
    public var edge: CapsuleDockEdge
    /// Normalized position along the docked edge (`0.06...0.94`).
    /// For `.top`, `0` = left and `1` = right. For `.left`/`.right`, `0` = top and `1` = bottom.
    public var ratio: Double
    public var freeNormalizedX: Double?
    public var freeNormalizedY: Double?
    public var displayID: UInt32?

    public static let defaultTopCenter = CapsuleDockAnchor(edge: .top, ratio: 0.5)

    public init(
        edge: CapsuleDockEdge = .top,
        ratio: Double = 0.5,
        freeNormalizedX: Double? = nil,
        freeNormalizedY: Double? = nil,
        displayID: UInt32? = nil
    ) {
        self.edge = edge
        self.ratio = Self.clampRatio(ratio)
        self.freeNormalizedX = freeNormalizedX.map { min(max($0, 0.0), 1.0) }
        self.freeNormalizedY = freeNormalizedY.map { min(max($0, 0.0), 1.0) }
        self.displayID = displayID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        edge = try c.decodeIfPresent(CapsuleDockEdge.self, forKey: .edge) ?? .top
        let rawRatio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? 0.5
        ratio = Self.clampRatio(rawRatio)
        freeNormalizedX = try c.decodeIfPresent(Double.self, forKey: .freeNormalizedX).map { min(max($0, 0.0), 1.0) }
        freeNormalizedY = try c.decodeIfPresent(Double.self, forKey: .freeNormalizedY).map { min(max($0, 0.0), 1.0) }
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
    }

    public static func clampRatio(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, 0.06), 0.94)
    }
}

public struct CapsuleSizeMetrics: Sendable, Equatable {
    public let topHeight: CGFloat
    public let topIdleWidth: CGFloat
    public let topActiveWidth: CGFloat
    public let topUnreadWidth: CGFloat
    public let topUnreadHeight: CGFloat
    public let topTuckedWidth: CGFloat
    public let topTuckedHeight: CGFloat
    public let sideWidth: CGFloat
    public let sideTuckedWidth: CGFloat
    public let sideHeight: CGFloat
    public let sideActiveHeight: CGFloat
    public let sideUnreadWidth: CGFloat
    public let sideUnreadHeight: CGFloat
    public let sideTuckedHeight: CGFloat
    public let alertCardWidth: CGFloat
    public let alertCardHeight: CGFloat
}

public enum StudioCapsuleSizePreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case mini
    case compact
    case cozy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mini: return "超小"
        case .compact: return "标准"
        case .cozy: return "舒适"
        }
    }

    public var metrics: CapsuleSizeMetrics {
        switch self {
        case .mini:
            return CapsuleSizeMetrics(
                topHeight: 18,
                topIdleWidth: 44,
                topActiveWidth: 56,
                topUnreadWidth: 64,
                topUnreadHeight: 20,
                topTuckedWidth: 40,
                topTuckedHeight: 8,
                sideWidth: 18,
                sideTuckedWidth: 10,
                sideHeight: 40,
                sideActiveHeight: 46,
                sideUnreadWidth: 20,
                sideUnreadHeight: 50,
                sideTuckedHeight: 40,
                alertCardWidth: 228,
                alertCardHeight: 34
            )
        case .compact:
            return CapsuleSizeMetrics(
                topHeight: 22,
                topIdleWidth: 52,
                topActiveWidth: 64,
                topUnreadWidth: 72,
                topUnreadHeight: 24,
                topTuckedWidth: 44,
                topTuckedHeight: 9,
                sideWidth: 22,
                sideTuckedWidth: 11,
                sideHeight: 44,
                sideActiveHeight: 50,
                sideUnreadWidth: 24,
                sideUnreadHeight: 54,
                sideTuckedHeight: 44,
                alertCardWidth: 240,
                alertCardHeight: 36
            )
        case .cozy:
            return CapsuleSizeMetrics(
                topHeight: 26,
                topIdleWidth: 60,
                topActiveWidth: 74,
                topUnreadWidth: 82,
                topUnreadHeight: 28,
                topTuckedWidth: 50,
                topTuckedHeight: 10,
                sideWidth: 26,
                sideTuckedWidth: 12,
                sideHeight: 50,
                sideActiveHeight: 58,
                sideUnreadWidth: 28,
                sideUnreadHeight: 62,
                sideTuckedHeight: 48,
                alertCardWidth: 256,
                alertCardHeight: 38
            )
        }
    }
}

public enum CapsulePresentationState: Sendable, Equatable {
    case tucked
    case resting
    case active
    case unread
    case alertPeek
}

public struct CapsuleContainerLayout: Sendable, Equatable {
    public let panelFrame: CGRect
    public let capsuleScreenFrame: CGRect
    /// SwiftUI top-left local rect of the capsule inside `panelFrame`.
    public let capsuleLocalRect: CGRect
    /// SwiftUI top-left local rect of the accessory card/summary inside `panelFrame`, if present.
    public let accessoryLocalRect: CGRect?

    public var accessoryScreenFrame: CGRect? {
        accessoryLocalRect.map { local in
            CGRect(
                x: panelFrame.minX + local.minX,
                y: panelFrame.maxY - local.maxY,
                width: local.width,
                height: local.height
            )
        }
    }
}

/// Pure AppKit-coordinate geometry engine for multi-edge magnetic docking,
/// auto-tuck slim handles, inward accessory expansion, and directional popovers.
public enum CapsuleDockGeometry {
    public static func capsuleSize(
        edge: CapsuleDockEdge,
        sizePreset: StudioCapsuleSizePreset,
        state: CapsulePresentationState,
        unreadCount: Int
    ) -> CGSize {
        let m = sizePreset.metrics
        if edge.isVerticalSide {
            switch state {
            case .tucked:
                return CGSize(width: m.sideTuckedWidth, height: m.sideTuckedHeight)
            case .resting:
                return CGSize(width: m.sideWidth, height: m.sideHeight)
            case .active:
                return CGSize(width: m.sideWidth, height: m.sideActiveHeight)
            case .unread, .alertPeek:
                return CGSize(width: m.sideUnreadWidth, height: m.sideUnreadHeight)
            }
        } else {
            switch state {
            case .tucked:
                return CGSize(width: m.topTuckedWidth, height: m.topTuckedHeight)
            case .resting:
                return CGSize(width: m.topIdleWidth, height: m.topHeight)
            case .active:
                return CGSize(width: m.topActiveWidth, height: m.topHeight)
            case .unread, .alertPeek:
                let badgeExtra: CGFloat = unreadCount > 9 ? 8 : 0
                return CGSize(width: m.topUnreadWidth + badgeExtra, height: m.topUnreadHeight)
            }
        }
    }

    public static func resolveSnap(
        dragFrame: CGRect,
        pointer: CGPoint,
        visibleFrame: CGRect,
        displayID: UInt32?,
        allowFreeFloat: Bool,
        snapThreshold: CGFloat = 36,
        topCenterDetent: CGFloat = 24
    ) -> CapsuleDockAnchor {
        let distTop = min(max(0, visibleFrame.maxY - dragFrame.maxY), max(0, visibleFrame.maxY - pointer.y))
        let distLeft = min(max(0, dragFrame.minX - visibleFrame.minX), max(0, pointer.x - visibleFrame.minX))
        let distRight = min(max(0, visibleFrame.maxX - dragFrame.maxX), max(0, visibleFrame.maxX - pointer.x))

        let chosenEdge: CapsuleDockEdge
        if distTop <= snapThreshold && distTop <= min(distLeft, distRight) {
            chosenEdge = .top
        } else if distLeft <= snapThreshold && distLeft <= distRight {
            chosenEdge = .left
        } else if distRight <= snapThreshold {
            chosenEdge = .right
        } else if !allowFreeFloat {
            if distTop <= min(distLeft, distRight) {
                chosenEdge = .top
            } else if distLeft <= distRight {
                chosenEdge = .left
            } else {
                chosenEdge = .right
            }
        } else {
            chosenEdge = .floating
        }

        switch chosenEdge {
        case .top:
            let ratio: Double
            if abs(dragFrame.midX - visibleFrame.midX) <= topCenterDetent {
                ratio = 0.5
            } else {
                ratio = Double((dragFrame.midX - visibleFrame.minX) / max(1, visibleFrame.width))
            }
            return CapsuleDockAnchor(edge: .top, ratio: ratio, displayID: displayID)

        case .left, .right:
            let ratio = Double((visibleFrame.maxY - dragFrame.midY) / max(1, visibleFrame.height))
            return CapsuleDockAnchor(edge: chosenEdge, ratio: ratio, displayID: displayID)

        case .floating:
            let safe = visibleFrame.insetBy(dx: 8, dy: 8)
            let availW = max(1, safe.width - dragFrame.width)
            let availH = max(1, safe.height - dragFrame.height)
            let nx = Double(min(max((dragFrame.minX - safe.minX) / availW, 0), 1))
            let ny = Double(min(max((dragFrame.minY - safe.minY) / availH, 0), 1))
            return CapsuleDockAnchor(
                edge: .floating,
                ratio: 0.5,
                freeNormalizedX: nx,
                freeNormalizedY: ny,
                displayID: displayID
            )
        }
    }

    public static func computeCapsuleFrame(
        anchor: CapsuleDockAnchor,
        capsuleSize: CGSize,
        visibleFrame: CGRect
    ) -> CGRect {
        let w = min(capsuleSize.width, max(10, visibleFrame.width - 16)).rounded()
        let h = min(capsuleSize.height, max(16, visibleFrame.height - 16)).rounded()

        switch anchor.edge {
        case .top:
            let inset = min(12, max(0, (visibleFrame.width - w) * 0.5))
            let minX = visibleFrame.minX + inset
            let maxX = max(minX, visibleFrame.maxX - inset - w)
            let rawX = visibleFrame.minX + CGFloat(anchor.ratio) * visibleFrame.width - w * 0.5
            let x = min(max(rawX, minX), maxX).rounded()
            let y = (visibleFrame.maxY - h).rounded()
            return CGRect(x: x, y: y, width: w, height: h)

        case .left:
            let margin: CGFloat = 12
            let availH = max(0, visibleFrame.height - h - margin * 2)
            let t = CGFloat(min(max(anchor.ratio, 0), 1))
            let y = ((visibleFrame.maxY - margin - h) - t * availH).rounded()
            let clampedY = min(max(y, visibleFrame.minY + margin), visibleFrame.maxY - margin - h)
            return CGRect(x: visibleFrame.minX.rounded(), y: clampedY.rounded(), width: w, height: h)

        case .right:
            let margin: CGFloat = 12
            let availH = max(0, visibleFrame.height - h - margin * 2)
            let t = CGFloat(min(max(anchor.ratio, 0), 1))
            let y = ((visibleFrame.maxY - margin - h) - t * availH).rounded()
            let clampedY = min(max(y, visibleFrame.minY + margin), visibleFrame.maxY - margin - h)
            return CGRect(x: (visibleFrame.maxX - w).rounded(), y: clampedY.rounded(), width: w, height: h)

        case .floating:
            let safe = visibleFrame.insetBy(dx: 8, dy: 8)
            let nx = CGFloat(anchor.freeNormalizedX ?? 0.5)
            let ny = CGFloat(anchor.freeNormalizedY ?? 0.85)
            let rawX = safe.minX + nx * max(0, safe.width - w)
            let rawY = safe.minY + ny * max(0, safe.height - h)
            let raw = CGRect(x: rawX.rounded(), y: rawY.rounded(), width: w, height: h)
            return GridDockManager.clampFrame(raw, inside: safe)
        }
    }

    public static func computePanelContainerFrame(
        capsuleFrame: CGRect,
        edge: CapsuleDockEdge,
        accessorySize: CGSize?,
        spacing: CGFloat = 6,
        visibleFrame: CGRect
    ) -> CGRect {
        computeContainerLayout(
            capsuleFrame: capsuleFrame,
            edge: edge,
            accessorySize: accessorySize,
            spacing: spacing,
            visibleFrame: visibleFrame
        ).panelFrame
    }

    public static func computeContainerLayout(
        capsuleFrame: CGRect,
        edge: CapsuleDockEdge,
        accessorySize: CGSize?,
        spacing: CGFloat = 6,
        visibleFrame: CGRect
    ) -> CapsuleContainerLayout {
        let shadowPad: CGFloat = 8
        let acc = accessorySize.map {
            CGSize(
                width: min($0.width, max(120, visibleFrame.width - 24)),
                height: min($0.height, max(28, visibleFrame.height - 24))
            )
        }

        let panelFrame: CGRect
        var accScreenFrame: CGRect?

        switch edge {
        case .top, .floating:
            let topPad: CGFloat = edge == .floating ? shadowPad : 0
            let bottomPad: CGFloat = shadowPad
            let contentW = max(capsuleFrame.width + shadowPad * 2, (acc?.width ?? 0) + shadowPad * 2)
            let panelW = min(visibleFrame.width, contentW)
            let panelH = min(
                visibleFrame.height,
                topPad + capsuleFrame.height + (acc.map { spacing + $0.height } ?? 0) + bottomPad
            )
            let rawX = capsuleFrame.midX - panelW * 0.5
            let clampedX = min(max(rawX, visibleFrame.minX), visibleFrame.maxX - panelW).rounded()
            let maxY = min(visibleFrame.maxY, capsuleFrame.maxY + topPad).rounded()
            let clampedY = max(visibleFrame.minY, maxY - panelH).rounded()
            panelFrame = CGRect(x: clampedX, y: clampedY, width: panelW.rounded(), height: panelH.rounded())

            if let acc {
                let rawAccX = capsuleFrame.midX - acc.width * 0.5
                let accX = min(max(rawAccX, panelFrame.minX + shadowPad), panelFrame.maxX - shadowPad - acc.width).rounded()
                let accY = (capsuleFrame.minY - spacing - acc.height).rounded()
                accScreenFrame = CGRect(x: accX, y: max(panelFrame.minY + bottomPad, accY), width: acc.width.rounded(), height: acc.height.rounded())
            }

        case .left:
            let inwardW = acc.map { spacing + $0.width } ?? 0
            let panelW = min(visibleFrame.width, capsuleFrame.width + inwardW + shadowPad)
            let contentH = max(capsuleFrame.height, acc?.height ?? 0) + shadowPad * 2
            let panelH = min(visibleFrame.height, contentH)
            let x = visibleFrame.minX.rounded()
            let rawY = capsuleFrame.maxY + shadowPad - panelH
            let clampedY = min(max(rawY, visibleFrame.minY), visibleFrame.maxY - panelH).rounded()
            panelFrame = CGRect(x: x, y: clampedY, width: panelW.rounded(), height: panelH.rounded())

            if let acc {
                let accX = (capsuleFrame.maxX + spacing).rounded()
                let rawAccY = capsuleFrame.maxY - acc.height
                let accY = min(max(rawAccY, panelFrame.minY + shadowPad), panelFrame.maxY - shadowPad - acc.height).rounded()
                accScreenFrame = CGRect(x: accX, y: accY, width: acc.width.rounded(), height: acc.height.rounded())
            }

        case .right:
            let inwardW = acc.map { spacing + $0.width } ?? 0
            let panelW = min(visibleFrame.width, capsuleFrame.width + inwardW + shadowPad)
            let contentH = max(capsuleFrame.height, acc?.height ?? 0) + shadowPad * 2
            let panelH = min(visibleFrame.height, contentH)
            let x = (visibleFrame.maxX - panelW).rounded()
            let rawY = capsuleFrame.maxY + shadowPad - panelH
            let clampedY = min(max(rawY, visibleFrame.minY), visibleFrame.maxY - panelH).rounded()
            panelFrame = CGRect(x: x, y: clampedY, width: panelW.rounded(), height: panelH.rounded())

            if let acc {
                let accX = (capsuleFrame.minX - spacing - acc.width).rounded()
                let rawAccY = capsuleFrame.maxY - acc.height
                let accY = min(max(rawAccY, panelFrame.minY + shadowPad), panelFrame.maxY - shadowPad - acc.height).rounded()
                accScreenFrame = CGRect(x: max(panelFrame.minX + shadowPad, accX), y: accY, width: acc.width.rounded(), height: acc.height.rounded())
            }
        }

        func toLocalTopLeft(_ screenRect: CGRect) -> CGRect {
            CGRect(
                x: (screenRect.minX - panelFrame.minX).rounded(),
                y: (panelFrame.maxY - screenRect.maxY).rounded(),
                width: screenRect.width.rounded(),
                height: screenRect.height.rounded()
            )
        }

        return CapsuleContainerLayout(
            panelFrame: panelFrame,
            capsuleScreenFrame: capsuleFrame,
            capsuleLocalRect: toLocalTopLeft(capsuleFrame),
            accessoryLocalRect: accScreenFrame.map(toLocalTopLeft)
        )
    }

    public static func computePopoverFrame(
        anchorFrame: CGRect,
        edge: CapsuleDockEdge,
        popoverSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat = 8
    ) -> CGRect {
        let w = min(popoverSize.width, max(200, visibleFrame.width - 16)).rounded()
        let h = min(popoverSize.height, max(160, visibleFrame.height - 16)).rounded()
        let raw: CGRect
        switch edge {
        case .top, .floating:
            raw = CGRect(
                x: (anchorFrame.midX - w * 0.5).rounded(),
                y: (anchorFrame.minY - gap - h).rounded(),
                width: w,
                height: h
            )
        case .left:
            raw = CGRect(
                x: (anchorFrame.maxX + gap).rounded(),
                y: (anchorFrame.maxY - h).rounded(),
                width: w,
                height: h
            )
        case .right:
            raw = CGRect(
                x: (anchorFrame.minX - gap - w).rounded(),
                y: (anchorFrame.maxY - h).rounded(),
                width: w,
                height: h
            )
        }
        return GridDockManager.clampFrame(raw, inside: visibleFrame)
    }

    public static func defaultSideRatioAvoidingOverlap(occupiedRightMidBand: Bool) -> Double {
        occupiedRightMidBand ? 0.22 : 0.36
    }

    /// Formats compact capsule numeric badges with a `99+` cap matching Windows.
    public static func compactCountBadge(_ count: Int) -> String {
        guard count > 0 else { return "" }
        return count > 99 ? "99+" : "\(count)"
    }

    /// Decides whether an incoming Agent alert should surface the floating capsule.
    /// Manual hide (`userVisiblePreference == false`) is respected unless `wakeOnAlertWhenHidden` is enabled.
    public static func shouldWakeCapsuleForAlert(
        isCurrentlyVisible: Bool,
        userVisiblePreference: Bool,
        wakeOnAlertWhenHidden: Bool
    ) -> Bool {
        if isCurrentlyVisible {
            return true
        }
        return userVisiblePreference || wakeOnAlertWhenHidden
    }

    /// Decides whether closing the companion card or completing setup may persist initial onboarding completion,
    /// ensuring open-source / self-hosted builds (without Cloud login) don't reopen the card on every launch.
    public static func shouldMarkInitialSetupCompleted(
        alreadyCompleted: Bool,
        isShuttingDown: Bool,
        canUseMainFeatures: Bool,
        hasPendingLaunchUpdate: Bool,
        requiresLoginGate: Bool,
        hasPlayedLaunchIntro: Bool
    ) -> Bool {
        !alreadyCompleted
            && !isShuttingDown
            && canUseMainFeatures
            && !hasPendingLaunchUpdate
            && !requiresLoginGate
            && hasPlayedLaunchIntro
    }
}
