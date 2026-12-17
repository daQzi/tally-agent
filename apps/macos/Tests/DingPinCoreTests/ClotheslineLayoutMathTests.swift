import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Tendedero Clothesline Layout Math & V0.9.5 Defaults")
struct ClotheslineLayoutMathTests {
    @Test("A pointer moves between unique card targets and empty space as the rail expands")
    func cardHitRegionsDuringExpansion() {
        let visible = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let capsule = CGRect(x: -798, y: 852, width: 156, height: 48)
        for width: CGFloat in [0, 88, 176] {
            let layout = ClotheslineLayoutMath.computeCapsuleLayout(
                visibleFrame: visible, capsuleFrame: capsule, itemCount: 2, additionalCenterWidth: width)
            let rects = layout.slots.map {
                ClotheslineLayoutMath.cardInteractionRect(for: $0, rackHeight: layout.rackFrame.height)
            }
            let first = CGPoint(x: rects[0].midX, y: rects[0].midY)
            let second = CGPoint(x: rects[1].midX, y: rects[1].midY)
            let gap = CGPoint(x: layout.rackFrame.width * 0.5, y: first.y)
            #expect([first, second, first, gap].map { point in rects.firstIndex { $0.contains(point) } } ==
                    [0, 1, 0, nil])
            #expect(!rects[0].intersects(rects[1]))
        }
    }

    @Test("Opening the capsule clears its center without changing visible membership or custom order")
    func quickPanelClearance() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let anchor = CGRect(x: -798, y: 852, width: 156, height: 48)
        let order: [Double?] = [0.82, nil, 0.12, nil]
        let compact = ClotheslineLayoutMath.computeCapsuleLayout(
            visibleFrame: screen, capsuleFrame: anchor, itemCount: order.count, customTs: order)
        let open = ClotheslineLayoutMath.extendingCapsuleLayout(compact, by: 176, in: screen)
        #expect(open.rackFrame.width == compact.rackFrame.width + 176)
        #expect(open.slots.sorted { $0.clipCenterX < $1.clipCenterX }.map(\.index) ==
                compact.slots.sorted { $0.clipCenterX < $1.clipCenterX }.map(\.index))
        let popup = CGRect(x: anchor.midX - 160, y: anchor.minY - 160, width: 320, height: 156)
        for slot in open.slots {
            let x = open.rackFrame.minX + slot.clipCenterX
            #expect(x + slot.cardSize.width / 2 <= popup.minX || x - slot.cardSize.width / 2 >= popup.maxX)
        }
    }

    @Test("Capsule rack follows its anchor on either display and keeps cards clear of the capsule", arguments: [0.0, -1440.0])
    func capsuleAnchorGeometry(screenOriginX: Double) {
        let visible = CGRect(x: screenOriginX, y: 80, width: 1440, height: 820)
        let anchor = CGRect(x: visible.midX - 78, y: 620, width: 156, height: 48)
        let layout = ClotheslineLayoutMath.computeCapsuleLayout(visibleFrame: visible, capsuleFrame: anchor, itemCount: 6)
        #expect(layout.rackFrame.midX == anchor.midX)
        #expect(layout.rackFrame.maxY == anchor.maxY)
        #expect(layout.rackFrame.minX >= visible.minX)
        #expect(layout.rackFrame.maxX <= visible.maxX)
        #expect(layout.slots.count == 6)
        let ordered = layout.slots.sorted { $0.clipCenterX < $1.clipCenterX }
        for (index, slot) in ordered.enumerated() {
            let left = layout.rackFrame.minX + slot.clipCenterX - slot.cardSize.width * 0.5
            let right = left + slot.cardSize.width
            #expect(right <= anchor.minX - 8 || left >= anchor.maxX + 8)
            if index > 0 {
                #expect(slot.clipCenterX - ordered[index - 1].clipCenterX >= slot.cardSize.width + 11)
            }
        }
        let movedAnchor = anchor.offsetBy(dx: 52, dy: -120)
        let moved = ClotheslineLayoutMath.computeCapsuleLayout(visibleFrame: visible, capsuleFrame: movedAnchor, itemCount: 6)
        #expect(moved.rackFrame == layout.rackFrame.offsetBy(dx: 52, dy: -120))
        #expect(moved.slots == layout.slots)
    }

    @Test("A drop keeps the visual order when saved positions differ from the slots")
    func dropUsesVisibleOrder() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let anchor = CGRect(x: -798, y: 852, width: 156, height: 48)
        let stored: [Double?] = [0.31, 0.33, 0.34, 0.36]
        let compact = ClotheslineLayoutMath.computeCapsuleLayout(
            visibleFrame: screen, capsuleFrame: anchor, itemCount: stored.count, customTs: stored
        )
        let expanded = ClotheslineLayoutMath.extendingCapsuleLayout(compact, by: 176, in: screen)
        let slots = expanded.slots.sorted { $0.clipCenterX < $1.clipCenterX }
        let first = slots[0], next = slots[1]
        let midpoint = (first.clipCenterX + next.clipCenterX) * 0.5
        #expect(ClotheslineLayoutMath.reorderedCapsulePositions(in: expanded, moving: first.index, toLocalX: midpoint - 1).isEmpty)
        let positions = ClotheslineLayoutMath.reorderedCapsulePositions(in: expanded, moving: first.index, toLocalX: midpoint + 1)
        let reordered = ClotheslineLayoutMath.computeCapsuleLayout(
            visibleFrame: screen, capsuleFrame: anchor, itemCount: stored.count,
            customTs: stored.indices.map { positions[$0] ?? stored[$0] }
        )
        #expect(reordered.slots.sorted { $0.clipCenterX < $1.clipCenterX }.map(\.index) == [1, 0, 2, 3])
    }

    @Test("Dragging previews a swap without changing card identity")
    func dragPreviewMovesNeighborAside() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let anchor = CGRect(x: -798, y: 852, width: 156, height: 48)
        let layout = ClotheslineLayoutMath.computeCapsuleLayout(
            visibleFrame: screen, capsuleFrame: anchor, itemCount: 2
        )
        let open = ClotheslineLayoutMath.extendingCapsuleLayout(layout, by: 176, in: screen)
        let ordered = open.slots.sorted { $0.clipCenterX < $1.clipCenterX }
        let left = ordered[0], right = ordered[1]
        let midpoint = (left.clipCenterX + right.clipCenterX) * 0.5
        let crossed = ClotheslineLayoutMath.dragPreviewLayout(open, moving: right.index, toLocalX: midpoint - 1)
        #expect(crossed.first { $0.index == left.index }?.clipCenterX == right.clipCenterX)
        #expect(crossed.first { $0.index == right.index }?.clipCenterX == left.clipCenterX)
        let reversed = ClotheslineLayoutMath.dragPreviewLayout(open, moving: right.index, toLocalX: midpoint + 1)
        #expect(reversed == open.slots)
        for slot in open.slots {
            let previous = layout.slots[slot.index]
            let delta = open.rackFrame.minX + slot.clipCenterX - layout.rackFrame.minX - previous.clipCenterX
            #expect(delta == (slot.index == left.index ? -88 : 88))
        }
    }

    @Test("Expanding a rail near a secondary-display edge keeps its cards on that display")
    func expansionClampsAtDisplayEdge() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let centered = CGRect(x: -798, y: 852, width: 156, height: 48)
        let layout = ClotheslineLayoutMath.computeCapsuleLayout(visibleFrame: screen, capsuleFrame: centered, itemCount: 2)
        let anchor = centered.offsetBy(dx: screen.minX + 30 - layout.rackFrame.minX, dy: 0)
        let base = ClotheslineLayoutMath.computeCapsuleLayout(visibleFrame: screen, capsuleFrame: anchor, itemCount: 2)
        let open = ClotheslineLayoutMath.extendingCapsuleLayout(base, by: 176, in: screen)
        #expect(open.rackFrame.minX == screen.minX + 8)
        #expect(open.rackFrame.midX == anchor.midX)
        #expect(open.slots.map(\.index) == base.slots.map(\.index))
    }

    @Test("Capsule rack bounds overflow on a narrow display and preserves custom order")
    func capsuleCapacityAndReorder() {
        let visible = CGRect(x: 0, y: 0, width: 800, height: 600)
        let anchor = CGRect(x: 322, y: 552, width: 156, height: 48)
        let layout = ClotheslineLayoutMath.computeCapsuleLayout(
            visibleFrame: visible, capsuleFrame: anchor, itemCount: 14,
            customTs: [0.9, 0.1]
        )
        #expect(layout.slots.count + layout.overflowCount == 14)
        #expect(layout.slots.count < ClotheslineLayoutMath.maxVisibleCards)
        #expect(layout.slots[0].clipCenterX > layout.slots[1].clipCenterX)
        #expect(layout.rackFrame.width <= visible.width)
        for slot in layout.slots {
            #expect(slot.clipCenterX - slot.cardSize.width * 0.5 >= 0)
            #expect(slot.clipCenterX + slot.cardSize.width * 0.5 <= layout.rackFrame.width)
        }
        let empty = ClotheslineLayoutMath.computeCapsuleLayout(visibleFrame: visible, capsuleFrame: anchor, itemCount: 0)
        #expect(empty.slots.isEmpty)
        #expect(empty.spans.count == 1)
    }

    @Test("Builds a centered Ruyi staff span without center split")
    func singleContinuousSpanLayout() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let studio = CGRect(x: 686, y: 912, width: 140, height: 28)

        let layout = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 180,
            studioExclusionFrame: studio,
            itemCount: 4
        )

        #expect(layout.spans.count == 1)
        #expect(layout.slots.count == 4)
        #expect(layout.cardSize == CGSize(width: 118, height: 90))
        #expect(!layout.requiresHorizontalScroll)
        #expect(layout.spans[0].isRuyiStaff)
        #expect(layout.spans[0].startX > visible.minX)
        #expect(layout.spans[0].endX < visible.maxX)

        // Adjacent slots stay separated horizontally without overlapping cards or Studio exclusion.
        let studioInRackMinX = studio.minX - layout.rackFrame.minX - 10
        let studioInRackMaxX = studio.maxX - layout.rackFrame.minX + 10
        for slot in layout.slots {
            let cardLeft = slot.clipCenterX - layout.cardSize.width * 0.5
            let cardRight = slot.clipCenterX + layout.cardSize.width * 0.5
            #expect(cardRight <= studioInRackMinX || cardLeft >= studioInRackMaxX)
        }
        let sortedCenters = layout.slots.map(\.clipCenterX).sorted()
        for idx in 1..<sortedCenters.count {
            #expect(sortedCenters[idx] - sortedCenters[idx - 1] >= layout.cardSize.width - 1)
        }
    }

    @Test("Collapsed knots shrink Ruyi staff cleanly and remain non-overlapping")
    func collapsedKnotsLayout() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let studio = CGRect(x: 686, y: 912, width: 140, height: 28)

        let expanded = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: studio,
            itemCount: 4,
            collapsedFlags: [false, false, false, false]
        )
        let mixed = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: studio,
            itemCount: 4,
            collapsedFlags: [false, true, false, true]
        )
        let allCollapsed = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: studio,
            itemCount: 4,
            collapsedFlags: [true, true, true, true]
        )

        #expect(allCollapsed.spans[0].width < mixed.spans[0].width)
        #expect(mixed.spans[0].width < expanded.spans[0].width)

        let collapsedCenters = allCollapsed.slots.map(\.clipCenterX).sorted()
        for idx in 1..<collapsedCenters.count {
            #expect(collapsedCenters[idx] - collapsedCenters[idx - 1] >= 36)
        }

        let studioInRackMinX = studio.minX - allCollapsed.rackFrame.minX - 10
        let studioInRackMaxX = studio.maxX - allCollapsed.rackFrame.minX + 10
        for slot in allCollapsed.slots {
            let knotLeft = slot.clipCenterX - 18
            let knotRight = slot.clipCenterX + 18
            #expect(knotRight <= studioInRackMinX || knotLeft >= studioInRackMaxX)
        }
    }

    @Test("Parabolic sag peaks in center of span and tapers symmetrically")
    func parabolicSagSymmetry() {
        let span = ClotheslineSpan(startX: 20, endX: 420, anchorY: 12, sagDepth: 16)
        #expect(abs(span.ropeOffsetY(atNormalizedX: 0.0) - 0) < 0.01)
        #expect(abs(span.ropeOffsetY(atNormalizedX: 0.5) - 16) < 0.01)
        #expect(abs(span.ropeOffsetY(atNormalizedX: 1.0) - 0) < 0.01)
        #expect(abs(span.ropeOffsetY(atNormalizedX: 0.25) - span.ropeOffsetY(atNormalizedX: 0.75)) < 0.01)
        #expect(abs(span.tiltDegrees(atNormalizedX: 0.25) + span.tiltDegrees(atNormalizedX: 0.75)) < 0.01)
    }

    @Test("Scales compact capsule cards down smoothly as pin count rises")
    func dynamicSizingAndScrollFallback() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let visible = CGRect(x: 0, y: 0, width: 1280, height: 775)

        let compact = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: nil,
            itemCount: 3
        )
        #expect(compact.cardSize == CGSize(width: 118, height: 90))
        #expect(!compact.requiresHorizontalScroll)

        let medium = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: nil,
            itemCount: 7
        )
        #expect(medium.cardSize == CGSize(width: 106, height: 82))

        let dense = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: nil,
            itemCount: 14
        )
        #expect(dense.cardSize == CGSize(width: 96, height: 74))
        #expect(dense.slots.count == ClotheslineLayoutMath.maxVisibleCards)
        #expect(dense.overflowCount == 4)
        #expect(!dense.requiresHorizontalScroll)
    }

    @Test("Custom normalized slide positions honor horizontal X order and avoid overlap")
    func customSlidePositionsSeparation() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)

        let leftT = ClotheslineLayoutMath.normalizedT(forScreenX: 180, visibleFrame: visible)
        let rightT = ClotheslineLayoutMath.normalizedT(forScreenX: 1260, visibleFrame: visible)
        #expect(leftT < rightT)

        let layout = ClotheslineLayoutMath.computeLayout(
            visibleFrame: visible,
            screenFrame: screen,
            notchWidth: 0,
            studioExclusionFrame: nil,
            itemCount: 2,
            customTs: [rightT, leftT]
        )
        #expect(layout.slots.count == 2)
        // Original index 0 requested rightT, original index 1 requested leftT
        #expect(layout.slots[0].clipCenterX > layout.slots[1].clipCenterX)
        #expect(abs(layout.slots[0].clipCenterX - layout.slots[1].clipCenterX) >= layout.cardSize.width - 1)
    }

    @Test("Top hang drop zone triggers in top band, menu bar, and via dragged window top edge")
    func hangDropZoneExclusion() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let studio = CGRect(x: 650, y: 842, width: 140, height: 30)

        // Inside top band
        #expect(ClotheslineLayoutMath.isPointInHangDropZone(
            pointerScreenLocation: CGPoint(x: 240, y: 850),
            visibleFrame: visible,
            studioExclusionFrame: studio,
            screenFrame: screen
        ))
        // Inside menu bar above visibleFrame.maxY
        #expect(ClotheslineLayoutMath.isPointInHangDropZone(
            pointerScreenLocation: CGPoint(x: 720, y: 890),
            visibleFrame: visible,
            studioExclusionFrame: studio,
            screenFrame: screen
        ))
        // Dragging middle of a window when its top edge reaches top zone
        #expect(ClotheslineLayoutMath.isPointInHangDropZone(
            pointerScreenLocation: CGPoint(x: 320, y: 760),
            visibleFrame: visible,
            studioExclusionFrame: nil,
            draggedWindowFrame: CGRect(x: 200, y: 690, width: 280, height: 175),
            screenFrame: screen
        ))
        // Far below without top-edge reach
        #expect(!ClotheslineLayoutMath.isPointInHangDropZone(
            pointerScreenLocation: CGPoint(x: 240, y: 740),
            visibleFrame: visible,
            studioExclusionFrame: studio,
            draggedWindowFrame: CGRect(x: 100, y: 600, width: 280, height: 180),
            screenFrame: screen
        ))
    }

    @Test("Legacy stowed pins return to their sidebar positions without a separate storage state")
    func restoresStowedPinsToSidebar() throws {
        let legacy = Data(#"""
        {"savedPins":[{
            "id":"00000000-0000-0000-0000-000000000001",
            "source":{"kind":"window","bundleID":"x","appName":"X","windowTitle":"X"},
            "panelFrame":[[0,0],[320,200]],"displayMode":"clothesline",
            "clotheslinePositionT":0.72,"clotheslineCollapsed":true
        }]}
        """#.utf8)
        let restored = try JSONDecoder().decode(PersistedAppState.self, from: legacy)
        let pin = try #require(restored.savedPins.first)
        #expect(pin.displayMode == .clothesline)
        #expect(pin.clotheslinePositionT == 0.72)
        let saved = try JSONEncoder().encode(pin)
        #expect(!String(decoding: saved, as: UTF8.self).contains("clotheslineCollapsed"))
    }

    @Test("PersistedAppState v0.9.5 defaults and viewport forceRestore behavior")
    func v095DefaultsAndRestoreGuards() throws {
        let defaults = PersistedAppState()
        #expect(defaults.windowPickerMode == .visualGrid)
        #expect(defaults.clotheslineAlwaysVisible == true)
        #expect(defaults.migratedDefaultVisualPickerV095 == true)
        #expect(defaults.defaultNewPinTarget == .clothesline)
        #expect(defaults.migratedDefaultClotheslineTargetV096 == true)

        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: #"{}"#.data(using: .utf8)!)
        #expect(decodedLegacy.migratedDefaultVisualPickerV095 == false)
        #expect(decodedLegacy.defaultNewPinTarget == .floating)
        #expect(decodedLegacy.migratedDefaultClotheslineTargetV096 == false)

        // Forced restore restores even if userOverridden was flagged, unless fullscreen.
        #expect(SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: true,
            userOverridden: true,
            wasFullScreen: false,
            isCurrentlyFullScreen: false
        ))
        #expect(!SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: true,
            userOverridden: false,
            wasFullScreen: false,
            isCurrentlyFullScreen: true
        ))
        #expect(!SnugViewportGeometry.isTrueHostManualResize(
            liveSize: CGSize(width: 900, height: 700),
            placedWidth: 420,
            placedHeight: 820,
            onVirtualDisplay: true
        ))
    }
}
