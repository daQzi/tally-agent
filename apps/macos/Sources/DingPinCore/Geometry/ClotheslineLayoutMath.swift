import CoreGraphics
import Foundation

public struct ClotheslineSpan: Sendable, Equatable {
    public let startX: CGFloat
    public let endX: CGFloat
    public let anchorY: CGFloat
    public let sagDepth: CGFloat
    public let isRuyiStaff: Bool

    public var width: CGFloat { max(0, endX - startX) }

    public init(
        startX: CGFloat,
        endX: CGFloat,
        anchorY: CGFloat,
        sagDepth: CGFloat,
        isRuyiStaff: Bool = false
    ) {
        self.startX = startX
        self.endX = endX
        self.anchorY = anchorY
        self.sagDepth = sagDepth
        self.isRuyiStaff = isRuyiStaff
    }

    /// Parabolic catenary approximation (`y` increases upward in AppKit global coordinates or downward inside view).
    public func ropeOffsetY(atNormalizedX t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0.0), 1.0)
        return 4.0 * sagDepth * clamped * (1.0 - clamped)
    }

    public func tiltDegrees(atNormalizedX t: CGFloat, maxDegrees: CGFloat = 2.6) -> Double {
        let clamped = min(max(t, 0.0), 1.0)
        // Derivative of 4*t*(1-t) is 4*(1 - 2t): positive slope on left leans right, right side leans left.
        let normalizedSlope = (1.0 - 2.0 * clamped)
        return Double(normalizedSlope * maxDegrees)
    }
}

public struct ClotheslineSlotLayout: Sendable, Equatable {
    public let index: Int
    public let spanIndex: Int
    public let normalizedT: CGFloat
    public let clipCenterX: CGFloat
    public let ropeYOffsetDown: CGFloat
    public let cardSize: CGSize
    public let tiltDegrees: Double

    public init(
        index: Int,
        spanIndex: Int,
        normalizedT: CGFloat = 0.5,
        clipCenterX: CGFloat,
        ropeYOffsetDown: CGFloat,
        cardSize: CGSize,
        tiltDegrees: Double
    ) {
        self.index = index
        self.spanIndex = spanIndex
        self.normalizedT = normalizedT
        self.clipCenterX = clipCenterX
        self.ropeYOffsetDown = ropeYOffsetDown
        self.cardSize = cardSize
        self.tiltDegrees = tiltDegrees
    }
}

public struct ClotheslineRackLayout: Sendable, Equatable {
    public let rackFrame: CGRect
    public let spans: [ClotheslineSpan]
    public let slots: [ClotheslineSlotLayout]
    public let cardSize: CGSize
    public let requiresHorizontalScroll: Bool
    public let revealStripLeftRect: CGRect?
    public let revealStripRightRect: CGRect?
    public let staffSpan: ClotheslineSpan?
    public let overflowCount: Int

    public init(
        rackFrame: CGRect,
        spans: [ClotheslineSpan],
        slots: [ClotheslineSlotLayout],
        cardSize: CGSize,
        requiresHorizontalScroll: Bool,
        revealStripLeftRect: CGRect?,
        revealStripRightRect: CGRect?,
        staffSpan: ClotheslineSpan? = nil,
        overflowCount: Int = 0
    ) {
        self.rackFrame = rackFrame
        self.spans = spans
        self.slots = slots
        self.cardSize = cardSize
        self.requiresHorizontalScroll = requiresHorizontalScroll
        self.revealStripLeftRect = revealStripLeftRect
        self.revealStripRightRect = revealStripRightRect
        self.staffSpan = staffSpan
        self.overflowCount = overflowCount
    }
}

/// Pure geometric layout engine for the Tendedero-inspired top clothesline rack.
/// Draws a single continuous edge-to-edge braided steel catenary wire right under the menu bar
/// and places compact hanging pin cards/capsules with collision avoidance & custom horizontal slide positions.
public enum ClotheslineLayoutMath {
    public static func computeCapsuleLayout(
        visibleFrame: CGRect,
        capsuleFrame: CGRect,
        itemCount: Int,
        customTs: [Double?] = [],
        additionalCenterWidth: CGFloat = 0
    ) -> ClotheslineRackLayout {
        let size = cardSize(forItemCount: max(1, itemCount))
        let gap: CGFloat = 12
        let centerGap = capsuleFrame.width + 16
        let sideCapacity = max(0, Int((visibleFrame.width - centerGap - 40) / (2 * (size.width + gap))))
        let capacity = max(1, min(maxVisibleCards, sideCapacity * 2))
        let count = min(max(0, itemCount), capacity)
        let sideCount = (count + 1) / 2
        let width = min(visibleFrame.width - 16, max(180, centerGap + CGFloat(sideCount) * (size.width + gap) * 2 + 24))
        let height = size.height + (sideCapacity == 0 ? 80 : 56)
        let rackFrame = CGRect(
            x: capsuleFrame.midX - width * 0.5,
            y: capsuleFrame.maxY - height,
            width: width,
            height: height
        )
        let staff = ClotheslineSpan(startX: 12, endX: width - 12, anchorY: 24, sagDepth: 0, isRuyiStaff: true)
        let centerX = width * 0.5
        let leftLimit = centerX - centerGap * 0.5 - size.width * 0.5
        let rightLimit = centerX + centerGap * 0.5 + size.width * 0.5
        let availableCenters = (0..<count).map { index -> CGFloat in
            if sideCapacity == 0 { return centerX }
            if index < sideCount {
                return leftLimit - CGFloat(sideCount - index - 1) * (size.width + gap)
            }
            return rightLimit + CGFloat(index - sideCount) * (size.width + gap)
        }
        let orderedIndices = (0..<count).sorted { left, right in
            let leftT = left < customTs.count ? customTs[left] : nil
            let rightT = right < customTs.count ? customTs[right] : nil
            let leftX = leftT.map { 12 + CGFloat($0) * staff.width } ?? availableCenters[left]
            let rightX = rightT.map { 12 + CGFloat($0) * staff.width } ?? availableCenters[right]
            return leftX == rightX ? left < right : leftX < rightX
        }
        let centersByIndex = Dictionary(uniqueKeysWithValues: zip(orderedIndices, availableCenters))
        let slots = (0..<count).map { index in
            let center = centersByIndex[index] ?? centerX
            return ClotheslineSlotLayout(
                index: index,
                spanIndex: 0,
                normalizedT: (center - staff.startX) / max(1, staff.width),
                clipCenterX: center,
                ropeYOffsetDown: sideCapacity == 0 ? 48 : staff.anchorY,
                cardSize: size,
                tiltDegrees: 0
            )
        }
        let compact = ClotheslineRackLayout(
            rackFrame: rackFrame,
            spans: [staff],
            slots: slots,
            cardSize: size,
            requiresHorizontalScroll: false,
            revealStripLeftRect: nil,
            revealStripRightRect: nil,
            staffSpan: staff,
            overflowCount: max(0, itemCount - count)
        )
        return extendingCapsuleLayout(compact, by: additionalCenterWidth, in: visibleFrame)
    }

    /// Move the two sides outward without sorting the cards again during animation.
    public static func extendingCapsuleLayout(
        _ layout: ClotheslineRackLayout, by additionalWidth: CGFloat, in visibleFrame: CGRect
    ) -> ClotheslineRackLayout {
        guard let staff = layout.staffSpan,
              layout.slots.allSatisfy({ $0.ropeYOffsetDown == staff.anchorY }) else { return layout }

        // The rack origin itself moves left by half the added width. In rack coordinates
        // the left cards stay put and the right cards move by the entire added width.
        let margin = min(layout.rackFrame.minX - visibleFrame.minX, visibleFrame.maxX - layout.rackFrame.maxX)
        let extra = min(max(0, additionalWidth), 2 * max(0, margin - 8))
        guard extra > 0 else { return layout }

        let widenedStaff = ClotheslineSpan(startX: staff.startX, endX: staff.endX + extra,
                                          anchorY: staff.anchorY, sagDepth: staff.sagDepth, isRuyiStaff: staff.isRuyiStaff)
        let slots = layout.slots.map { slot in
            let x = slot.clipCenterX < layout.rackFrame.width * 0.5 ? slot.clipCenterX : slot.clipCenterX + extra
            return ClotheslineSlotLayout(index: slot.index, spanIndex: slot.spanIndex,
                normalizedT: (x - widenedStaff.startX) / max(1, widenedStaff.width), clipCenterX: x,
                ropeYOffsetDown: slot.ropeYOffsetDown, cardSize: slot.cardSize, tiltDegrees: slot.tiltDegrees)
        }
        return ClotheslineRackLayout(rackFrame: CGRect(
            x: layout.rackFrame.minX - extra * 0.5, y: layout.rackFrame.minY,
            width: layout.rackFrame.width + extra, height: layout.rackFrame.height),
            spans: [widenedStaff], slots: slots, cardSize: layout.cardSize,
            requiresHorizontalScroll: layout.requiresHorizontalScroll, revealStripLeftRect: layout.revealStripLeftRect,
            revealStripRightRect: layout.revealStripRightRect, staffSpan: widenedStaff, overflowCount: layout.overflowCount)
    }

    /// Slot centers stay fixed during a drag. Only neighbors change slots; the moving
    /// card keeps its offset from the pointer, even when the gesture reverses.
    public static func dragPreviewLayout(
        _ layout: ClotheslineRackLayout, moving index: Int, toLocalX x: CGFloat
    ) -> [ClotheslineSlotLayout] {
        let ordered = layout.slots.sorted { $0.clipCenterX < $1.clipCenterX }
        guard let order = reorderedIndices(ordered, moving: index, toLocalX: x) else { return layout.slots }
        let destinationByIndex = Dictionary(uniqueKeysWithValues: zip(order, ordered))
        return layout.slots.map { slot in
            guard let destination = destinationByIndex[slot.index] else { return slot }
            return ClotheslineSlotLayout(index: slot.index, spanIndex: destination.spanIndex,
                normalizedT: destination.normalizedT, clipCenterX: destination.clipCenterX,
                ropeYOffsetDown: destination.ropeYOffsetDown, cardSize: slot.cardSize, tiltDegrees: destination.tiltDegrees)
        }
    }

    private static func reorderedIndices(
        _ ordered: [ClotheslineSlotLayout], moving index: Int, toLocalX x: CGFloat
    ) -> [Int]? {
        guard let source = ordered.firstIndex(where: { $0.index == index }),
              let target = ordered.indices.min(by: {
                  abs(ordered[$0].clipCenterX - x) < abs(ordered[$1].clipCenterX - x)
              }), target != source else { return nil }
        var indices = ordered.map(\.index)
        indices.remove(at: source)
        indices.insert(index, at: target)
        return indices
    }

    /// Rack-local AppKit coordinates, shared by pointer highlighting and the panel hit region.
    public static func cardInteractionRect(for slot: ClotheslineSlotLayout, rackHeight: CGFloat) -> CGRect {
        let height = slot.cardSize.height + 16
        return CGRect(x: slot.clipCenterX - slot.cardSize.width * 0.5,
                      y: rackHeight - (slot.ropeYOffsetDown - 6 + height),
                      width: slot.cardSize.width, height: height)
    }

    /// Persist the order the user sees. Stored positions can differ from the centers assigned to those cards.
    public static func reorderedCapsulePositions(
        in layout: ClotheslineRackLayout, moving index: Int, toLocalX x: CGFloat
    ) -> [Int: Double] {
        let ordered = layout.slots.sorted { $0.clipCenterX < $1.clipCenterX }
        guard let indices = reorderedIndices(ordered, moving: index, toLocalX: x) else { return [:] }
        let count = Double(indices.count + 1)
        return Dictionary(uniqueKeysWithValues: indices.enumerated().map { (rank, index) in
            (index, Double(rank + 1) / count)
        })
    }

    public static func cardSize(forItemCount count: Int) -> CGSize {
        if count <= 5 {
            return CGSize(width: 118, height: 90)
        } else if count <= 8 {
            return CGSize(width: 106, height: 82)
        } else {
            return CGSize(width: 96, height: 74)
        }
    }

    public static func normalizedT(
        forScreenX screenX: CGFloat,
        visibleFrame: CGRect
    ) -> Double {
        let sideMargin: CGFloat = 14
        let usableWidth = max(120, visibleFrame.width - sideMargin * 2 - 28)
        let startX = visibleFrame.minX + sideMargin + 14
        let t = (screenX - startX) / usableWidth
        return Double(min(max(t, 0.06), 0.94))
    }

    public static func computeLayout(
        visibleFrame: CGRect,
        screenFrame: CGRect,
        notchWidth: CGFloat,
        studioExclusionFrame: CGRect?,
        itemCount: Int,
        customTs: [Double?] = [],
        collapsedFlags: [Bool] = []
    ) -> ClotheslineRackLayout {
        _ = notchWidth // MacBook notch resides in the menu bar strictly above visibleFrame.maxY
        let sideMargin: CGFloat = 10
        let rackWidth = max(320, visibleFrame.width - sideMargin * 2)
        let rackMinX = visibleFrame.minX + sideMargin
        let rackMaxX = rackMinX + rackWidth

        let size = cardSize(forItemCount: max(1, itemCount))
        let sagDepth: CGFloat = 2
        let clipHeight: CGFloat = 18
        let rackHeight = ceil(12 + sagDepth + clipHeight + size.height + 16)

        let rackTopY = visibleFrame.maxY - 2
        let rackCenterX = rackWidth * 0.5
        let rackFrame = CGRect(
            x: rackMinX,
            y: rackTopY - rackHeight,
            width: rackWidth,
            height: rackHeight
        )

        // Optional thin top-edge reveal strip when auto-hide is enabled (splits only around top-center collapsed pill if present).
        var centerExclusionInRack: (minX: CGFloat, maxX: CGFloat)?
        if let studio = studioExclusionFrame,
           studio.width > 16,
           studio.height <= 64,
           studio.maxY >= rackTopY - 46 {
            centerExclusionInRack = (
                max(0, studio.minX - rackMinX - 10),
                min(rackWidth, studio.maxX - rackMinX + 10)
            )
        }

        let stripHeight: CGFloat = 4
        let stripY = visibleFrame.maxY - stripHeight
        var stripLeft: CGRect?
        var stripRight: CGRect?
        if let studio = studioExclusionFrame, studio.width > 16, studio.maxY >= rackTopY - 46 {
            let leftW = max(0, (studio.minX - 10) - rackMinX)
            let rightW = max(0, rackMaxX - (studio.maxX + 10))
            if leftW >= 80 {
                stripLeft = CGRect(x: rackMinX, y: stripY, width: leftW, height: stripHeight)
            }
            if rightW >= 80 {
                stripRight = CGRect(x: studio.maxX + 10, y: stripY, width: rightW, height: stripHeight)
            }
        } else {
            stripLeft = CGRect(x: rackMinX, y: stripY, width: rackWidth, height: stripHeight)
        }

        let visibleCount = min(max(itemCount, 0), ClotheslineLayoutMath.maxVisibleCards)
        let overflowCount = max(0, itemCount - visibleCount)
        let visibleCollapsed: [Bool] = (0..<visibleCount).map {
            $0 < collapsedFlags.count ? collapsedFlags[$0] : false
        }
        let collapsedKnotWidth: CGFloat = 36
        let gap: CGFloat = 12
        func itemWidth(_ idx: Int) -> CGFloat {
            (idx >= 0 && idx < visibleCollapsed.count && visibleCollapsed[idx]) ? collapsedKnotWidth : size.width
        }

        // The Studio capsule is the core. The Ruyi staff grows outward from its center,
        // never edge-to-edge unless enough hung items genuinely need the space.
        let minimumStaffHalfWidth: CGFloat = 90
        let totalItemsWidth: CGFloat = (0..<visibleCount).reduce(CGFloat(0)) { partial, idx in
            partial + itemWidth(idx)
        } + CGFloat(max(0, visibleCount - 1)) * gap
        let exclusionWidth = centerExclusionInRack.map { max(0, $0.maxX - $0.minX) + gap } ?? 0
        let exclusionMinHalf: CGFloat = {
            guard let ex = centerExclusionInRack, visibleCount > 0 else { return 0 }
            let exHalf = max(abs(rackCenterX - ex.minX), abs(ex.maxX - rackCenterX))
            let hasExplicitCustom = (0..<visibleCount).contains { $0 < customTs.count && customTs[$0] != nil }
            let sideItemsWidth: CGFloat
            if hasExplicitCustom {
                let heaviestSideCount = max(1, (visibleCount + 1) / 2)
                let sortedDescWidths = (0..<visibleCount).map(itemWidth).sorted(by: >)
                sideItemsWidth = sortedDescWidths.prefix(heaviestSideCount).reduce(CGFloat(0), +)
                    + CGFloat(max(0, heaviestSideCount - 1)) * gap
            } else {
                let leftCount = visibleCount == 1 ? 1 : (visibleCount + 1) / 2
                let rightCount = visibleCount - leftCount
                let leftW = (0..<leftCount).reduce(CGFloat(0)) { $0 + itemWidth($1) }
                    + CGFloat(max(0, leftCount - 1)) * gap
                let rightW = rightCount > 0
                    ? ((leftCount..<visibleCount).reduce(CGFloat(0)) { $0 + itemWidth($1) }
                        + CGFloat(max(0, rightCount - 1)) * gap)
                    : 0
                sideItemsWidth = max(leftW, rightW)
            }
            return exHalf + 6 + sideItemsWidth + 16
        }()
        let neededSpanWidth: CGFloat = visibleCount == 0
            ? minimumStaffHalfWidth * 2
            : (totalItemsWidth + exclusionWidth + 32)
        let desiredHalfWidth = max(
            minimumStaffHalfWidth,
            max(exclusionMinHalf, ceil(neededSpanWidth * 0.5))
        )
        let maxHalfWidth = max(minimumStaffHalfWidth, rackWidth * 0.5 - 14)
        let staffHalfWidth = min(maxHalfWidth, desiredHalfWidth)
        var primarySpan = ClotheslineSpan(
            startX: rackCenterX - staffHalfWidth,
            endX: rackCenterX + staffHalfWidth,
            anchorY: 10,
            sagDepth: sagDepth,
            isRuyiStaff: true
        )

        guard visibleCount > 0 else {
            return ClotheslineRackLayout(
                rackFrame: rackFrame,
                spans: [primarySpan],
                slots: [],
                cardSize: size,
                requiresHorizontalScroll: false,
                revealStripLeftRect: stripLeft,
                revealStripRightRect: stripRight,
                staffSpan: primarySpan,
                overflowCount: 0
            )
        }

        let requiresScroll = false
        let allCollapsed = visibleCollapsed.allSatisfy { $0 }
        let edgeHalf = allCollapsed ? (collapsedKnotWidth * 0.5) : (size.width * 0.5)
        let usableStart = primarySpan.startX + edgeHalf
        let usableEnd = max(usableStart, primarySpan.endX - edgeHalf)
        let effectiveWidth = max(1, usableEnd - usableStart)

        // Compute desired X centers from custom normalized rope positions (or center-clustered defaults).
        var itemsWithTargetX: [(originalIndex: Int, targetX: CGFloat, normT: CGFloat)] = []
        itemsWithTargetX.reserveCapacity(visibleCount)

        let autoIndices = (0..<visibleCount).filter { idx in
            !(idx < customTs.count && customTs[idx] != nil)
        }
        let autoLeftCount = (autoIndices.count + 1) / 2
        var autoRankByIndex: [Int: Int] = [:]
        for (rank, origIdx) in autoIndices.enumerated() {
            autoRankByIndex[origIdx] = rank
        }

        for idx in 0..<visibleCount {
            let rawCustom = idx < customTs.count ? customTs[idx] : nil
            let halfW = itemWidth(idx) * 0.5
            let t: CGFloat
            var x: CGFloat
            if let explicit = rawCustom {
                t = min(max(CGFloat(explicit), 0.06), 0.94)
                x = usableStart + effectiveWidth * t
            } else if let ex = centerExclusionInRack, !autoIndices.isEmpty {
                let rank = autoRankByIndex[idx] ?? 0
                if autoIndices.count == 1 {
                    t = 0.50
                    x = usableStart + effectiveWidth * t
                    let cardLeft = x - halfW
                    let cardRight = x + halfW
                    if cardRight > ex.minX && cardLeft < ex.maxX {
                        let pushLeft = ex.minX - halfW - 6
                        let pushRight = ex.maxX + halfW + 6
                        x = (abs(x - pushLeft) <= abs(pushRight - x) && pushLeft >= usableStart)
                            ? pushLeft
                            : min(usableEnd, pushRight)
                    }
                } else if rank < autoLeftCount {
                    let leftLimit = max(usableStart, ex.minX - halfW - 6)
                    let leftSpan = max(0, leftLimit - usableStart)
                    let frac = autoLeftCount <= 1 ? 1.0 : CGFloat(rank) / CGFloat(autoLeftCount - 1)
                    x = usableStart + leftSpan * frac
                    t = effectiveWidth > 1 ? (x - usableStart) / effectiveWidth : 0.5
                } else {
                    let rightCount = autoIndices.count - autoLeftCount
                    let rightIdx = rank - autoLeftCount
                    let rightStart = min(usableEnd, ex.maxX + halfW + 6)
                    let rightSpan = max(0, usableEnd - rightStart)
                    let frac = rightCount <= 1 ? 0.5 : CGFloat(rightIdx) / CGFloat(rightCount - 1)
                    x = rightStart + rightSpan * frac
                    t = effectiveWidth > 1 ? (x - usableStart) / effectiveWidth : 0.5
                }
            } else {
                // Default symmetrical distribution along the snug Ruyi staff.
                if visibleCount == 1 {
                    t = 0.50
                } else {
                    t = CGFloat(idx) / CGFloat(max(1, visibleCount - 1))
                }
                x = usableStart + effectiveWidth * t
            }
            itemsWithTargetX.append((idx, x, t))
        }

        // Preserve relative slide order while enforcing non-overlapping minimum spacing per item width.
        var sorted = itemsWithTargetX.sorted { lhs, rhs in
            if abs(lhs.targetX - rhs.targetX) > 0.5 { return lhs.targetX < rhs.targetX }
            return lhs.originalIndex < rhs.originalIndex
        }
        for i in 1..<sorted.count {
            let minSpacing = (itemWidth(sorted[i - 1].originalIndex) + itemWidth(sorted[i].originalIndex)) * 0.5 + gap
            let minAllowed = sorted[i - 1].targetX + minSpacing
            if sorted[i].targetX < minAllowed {
                sorted[i].targetX = minAllowed
            }
        }
        if let lastX = sorted.last?.targetX, lastX > usableEnd {
            let overshoot = lastX - usableEnd
            sorted[sorted.count - 1].targetX -= overshoot
            for i in stride(from: sorted.count - 2, through: 0, by: -1) {
                let minSpacing = (itemWidth(sorted[i].originalIndex) + itemWidth(sorted[i + 1].originalIndex)) * 0.5 + gap
                let maxAllowed = sorted[i + 1].targetX - minSpacing
                if sorted[i].targetX > maxAllowed {
                    sorted[i].targetX = maxAllowed
                }
            }
            if let firstX = sorted.first?.targetX, firstX < usableStart {
                let shift = usableStart - firstX
                for i in 0..<sorted.count {
                    sorted[i].targetX = min(usableEnd, sorted[i].targetX + shift)
                }
            }
        }

        var slotsByOriginalIndex = Array<ClotheslineSlotLayout?>(repeating: nil, count: visibleCount)
        let extraSagForLoad = min(6, CGFloat(visibleCount) * 0.9)
        for entry in sorted {
            let x = min(max(entry.targetX, usableStart), usableEnd)
            let normOnRope = primarySpan.width > 1 ? min(max((x - primarySpan.startX) / primarySpan.width, 0), 1) : 0.5
            let sagY = primarySpan.anchorY + primarySpan.ropeOffsetY(atNormalizedX: normOnRope) + (extraSagForLoad * 4.0 * normOnRope * (1.0 - normOnRope))
            let tilt = primarySpan.tiltDegrees(atNormalizedX: normOnRope, maxDegrees: 2.6)
            slotsByOriginalIndex[entry.originalIndex] = ClotheslineSlotLayout(
                index: entry.originalIndex,
                spanIndex: 0,
                normalizedT: normOnRope,
                clipCenterX: x.rounded(),
                ropeYOffsetDown: sagY.rounded(),
                cardSize: size,
                tiltDegrees: tilt
            )
        }
        let slots = slotsByOriginalIndex.compactMap { $0 }
        guard !slots.isEmpty else {
            return ClotheslineRackLayout(
                rackFrame: rackFrame,
                spans: [primarySpan],
                slots: [],
                cardSize: size,
                requiresHorizontalScroll: false,
                revealStripLeftRect: stripLeft,
                revealStripRightRect: stripRight,
                staffSpan: primarySpan,
                overflowCount: 0
            )
        }

        // A dragged custom position may sit beyond the initial auto span; grow the staff around it
        // while staying inside the rack. Collapsed knots remain at their original hang points.
        if let furthest = slots.map({ abs($0.clipCenterX - rackCenterX) + itemWidth($0.index) * 0.5 + 8 }).max() {
            let grownHalfWidth = min(maxHalfWidth, max(staffHalfWidth, furthest))
            if grownHalfWidth > staffHalfWidth + 0.5 {
                primarySpan = ClotheslineSpan(
                    startX: rackCenterX - grownHalfWidth,
                    endX: rackCenterX + grownHalfWidth,
                    anchorY: 10,
                    sagDepth: sagDepth,
                    isRuyiStaff: true
                )
                var grownSlots: [ClotheslineSlotLayout] = []
                grownSlots.reserveCapacity(slots.count)
                for slot in slots {
                    let normOnRope = min(max((slot.clipCenterX - primarySpan.startX) / max(1, primarySpan.width), 0), 1)
                    let sagY = primarySpan.anchorY + primarySpan.ropeOffsetY(atNormalizedX: normOnRope)
                        + (extraSagForLoad * 4.0 * normOnRope * (1.0 - normOnRope))
                    grownSlots.append(ClotheslineSlotLayout(
                        index: slot.index,
                        spanIndex: 0,
                        normalizedT: normOnRope,
                        clipCenterX: slot.clipCenterX,
                        ropeYOffsetDown: sagY.rounded(),
                        cardSize: slot.cardSize,
                        tiltDegrees: primarySpan.tiltDegrees(atNormalizedX: normOnRope, maxDegrees: 2.6)
                    ))
                }
                return ClotheslineRackLayout(
                    rackFrame: rackFrame,
                    spans: [primarySpan],
                    slots: grownSlots,
                    cardSize: size,
                    requiresHorizontalScroll: requiresScroll,
                    revealStripLeftRect: stripLeft,
                    revealStripRightRect: stripRight,
                    staffSpan: primarySpan,
                    overflowCount: overflowCount
                )
            }
        }
        return ClotheslineRackLayout(
            rackFrame: rackFrame,
            spans: [primarySpan],
            slots: slots,
            cardSize: size,
            requiresHorizontalScroll: requiresScroll,
            revealStripLeftRect: stripLeft,
            revealStripRightRect: stripRight,
            staffSpan: primarySpan,
            overflowCount: overflowCount
        )
    }

    public static let maxVisibleCards = 10

    /// Returns true when dragging a floating pin reaches the top clothesline drop band:
    /// - Pointer enters the top 56pt of `visibleFrame` OR rises up into the macOS menu bar (`> visibleFrame.maxY`), OR
    /// - The top edge of the dragged floating pin window reaches within 28pt of `visibleFrame.maxY`
    ///   (so dragging from the middle of a tall pin still cleanly snaps onto the clothesline).
    public static func isPointInHangDropZone(
        pointerScreenLocation: CGPoint,
        visibleFrame: CGRect,
        studioExclusionFrame: CGRect?,
        draggedWindowFrame: CGRect? = nil,
        screenFrame: CGRect? = nil
    ) -> Bool {
        _ = studioExclusionFrame // Continuous wire accepts top-center drops naturally
        let outer = screenFrame ?? CGRect(
            x: visibleFrame.minX,
            y: visibleFrame.minY,
            width: visibleFrame.width,
            height: visibleFrame.height + 64
        )
        let withinX = pointerScreenLocation.x >= (outer.minX - 24) && pointerScreenLocation.x <= (outer.maxX + 24)
        let withinOuterY = pointerScreenLocation.y >= (visibleFrame.minY - 40) && pointerScreenLocation.y <= (outer.maxY + 24)
        guard withinX && withinOuterY else { return false }

        let pointerNearTop = pointerScreenLocation.y >= (visibleFrame.maxY - 56)
        let windowTopNearTop = (draggedWindowFrame?.maxY ?? -.infinity) >= (visibleFrame.maxY - 28)
        return pointerNearTop || windowTopNearTop
    }
}
