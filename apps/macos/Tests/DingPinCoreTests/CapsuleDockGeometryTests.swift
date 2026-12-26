import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Floating Capsule Multi-Edge Magnetic Docking & Popover Geometry")
struct CapsuleDockGeometryTests {
    private let mainVisible = CGRect(x: 0, y: 74, width: 1512, height: 870)

    @Test("Top snap engages center detent within 32pt and preserves off-center horizontal ratio")
    func topSnapAndCenterDetent() {
        let nearCenter = CGRect(x: 740, y: mainVisible.maxY - 24, width: 64, height: 24)
        let centeredAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: nearCenter,
            pointer: CGPoint(x: nearCenter.midX, y: nearCenter.midY),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: false
        )
        #expect(centeredAnchor.edge == .top)
        #expect(centeredAnchor.ratio == 0.5)
        #expect(centeredAnchor.displayID == 1)

        let offCenter = CGRect(x: 240, y: mainVisible.maxY - 26, width: 64, height: 24)
        let leftSideTopAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: offCenter,
            pointer: CGPoint(x: offCenter.midX, y: offCenter.midY),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: false
        )
        #expect(leftSideTopAnchor.edge == .top)
        #expect(leftSideTopAnchor.ratio > 0.15 && leftSideTopAnchor.ratio < 0.25)

        let extremeLeft = CGRect(x: 2, y: mainVisible.maxY - 24, width: 64, height: 24)
        let clampedAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: extremeLeft,
            pointer: CGPoint(x: 10, y: mainVisible.maxY - 12),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: false
        )
        #expect(clampedAnchor.edge == .top)
        #expect(clampedAnchor.ratio >= 0.06)
    }

    @Test("Side drags snap to left/right near corners and within 36pt threshold even with free float enabled")
    func sideCornerPriorityAndFreeFloatThreshold() {
        // Upper-left where side is strictly closer than top
        let upperLeftCloserSide = CGRect(x: mainVisible.minX + 6, y: mainVisible.maxY - 96, width: 64, height: 24)
        let leftCornerAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: upperLeftCloserSide,
            pointer: CGPoint(x: mainVisible.minX + 18, y: mainVisible.maxY - 82),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: true
        )
        #expect(leftCornerAnchor.edge == .left)

        // Upper-right where side is strictly closer than top
        let upperRightCloserSide = CGRect(x: mainVisible.maxX - 72, y: mainVisible.maxY - 96, width: 64, height: 24)
        let rightCornerAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: upperRightCloserSide,
            pointer: CGPoint(x: mainVisible.maxX - 18, y: mainVisible.maxY - 82),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: true
        )
        #expect(rightCornerAnchor.edge == .right)

        // Within 36pt side snap threshold with allowFreeFloat: true
        let withinLeftThreshold = CGRect(x: mainVisible.minX + 20, y: mainVisible.midY, width: 64, height: 24)
        let leftFreeAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: withinLeftThreshold,
            pointer: CGPoint(x: mainVisible.minX + 32, y: mainVisible.midY),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: true
        )
        #expect(leftFreeAnchor.edge == .left)

        let withinRightThreshold = CGRect(x: mainVisible.maxX - 44, y: mainVisible.midY, width: 64, height: 24)
        let rightFreeAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: withinRightThreshold,
            pointer: CGPoint(x: mainVisible.maxX - 28, y: mainVisible.midY),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: true
        )
        #expect(rightFreeAnchor.edge == .right)

        // 60pt from the edge should stay free-floating with the tighter 36pt magnet.
        let beyondThreshold = CGRect(x: mainVisible.minX + 60, y: mainVisible.midY, width: 64, height: 24)
        let beyondAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: beyondThreshold,
            pointer: CGPoint(x: beyondThreshold.midX, y: beyondThreshold.midY),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: true
        )
        #expect(beyondAnchor.edge == .floating)
    }

    @Test("Left and right edges snap magnetically and map vertical ratio top-to-bottom")
    func leftAndRightSideSnapping() {
        let nearLeftUpper = CGRect(x: 18, y: mainVisible.maxY - 180, width: 28, height: 56)
        let leftAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: nearLeftUpper,
            pointer: CGPoint(x: nearLeftUpper.midX, y: nearLeftUpper.midY),
            visibleFrame: mainVisible,
            displayID: 2,
            allowFreeFloat: false
        )
        #expect(leftAnchor.edge == .left)
        #expect(leftAnchor.ratio < 0.30)

        let nearRightLower = CGRect(x: mainVisible.maxX - 42, y: mainVisible.minY + 120, width: 28, height: 56)
        let rightAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: nearRightLower,
            pointer: CGPoint(x: nearRightLower.midX, y: nearRightLower.midY),
            visibleFrame: mainVisible,
            displayID: 2,
            allowFreeFloat: false
        )
        #expect(rightAnchor.edge == .right)
        #expect(rightAnchor.ratio > 0.70)
    }

    @Test("Mid-screen release snaps to nearest edge when free float is off, or floats when enabled")
    func forcedDockVsFreeFloat() {
        let midScreen = CGRect(x: 420, y: 500, width: 64, height: 24)
        let forced = CapsuleDockGeometry.resolveSnap(
            dragFrame: midScreen,
            pointer: CGPoint(x: midScreen.midX, y: midScreen.midY),
            visibleFrame: mainVisible,
            displayID: nil,
            allowFreeFloat: false
        )
        #expect(forced.edge != .floating)

        let free = CapsuleDockGeometry.resolveSnap(
            dragFrame: midScreen,
            pointer: CGPoint(x: midScreen.midX, y: midScreen.midY),
            visibleFrame: mainVisible,
            displayID: nil,
            allowFreeFloat: true
        )
        #expect(free.edge == .floating)
        #expect(free.freeNormalizedX != nil)
        #expect(free.freeNormalizedY != nil)
    }

    @Test("Docked capsule frames sit flush against top, left, and right screen edges across displays")
    func flushFramesAcrossMultipleDisplays() {
        let secondaryLeft = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let secondaryRight = CGRect(x: 1512, y: 25, width: 2560, height: 1415)

        for visible in [mainVisible, secondaryLeft, secondaryRight] {
            let topSize = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .compact, state: .resting, unreadCount: 0)
            let topFrame = CapsuleDockGeometry.computeCapsuleFrame(
                anchor: CapsuleDockAnchor(edge: .top, ratio: 0.5),
                capsuleSize: topSize,
                visibleFrame: visible
            )
            #expect(abs(topFrame.maxY - visible.maxY) <= 1)
            #expect(abs(topFrame.midX - visible.midX) <= 1)

            let sideSize = CapsuleDockGeometry.capsuleSize(edge: .left, sizePreset: .compact, state: .tucked, unreadCount: 0)
            let leftFrame = CapsuleDockGeometry.computeCapsuleFrame(
                anchor: CapsuleDockAnchor(edge: .left, ratio: 0.35),
                capsuleSize: sideSize,
                visibleFrame: visible
            )
            #expect(abs(leftFrame.minX - visible.minX) <= 1)
            #expect(leftFrame.minY >= visible.minY && leftFrame.maxY <= visible.maxY)

            let rightFrame = CapsuleDockGeometry.computeCapsuleFrame(
                anchor: CapsuleDockAnchor(edge: .right, ratio: 0.22),
                capsuleSize: sideSize,
                visibleFrame: visible
            )
            #expect(abs(rightFrame.maxX - visible.maxX) <= 1)
            #expect(rightFrame.minY >= visible.minY && rightFrame.maxY <= visible.maxY)
        }
    }

    @Test("Container layout expands alert cards inward without displacing docked capsule edge")
    func containerLayoutAndDirectionalPopovers() {
        let peekSize = CGSize(width: 276, height: 70)

        // Top-right corner: alert card must clamp inside visibleFrame while capsule stays put
        let topCap = CapsuleDockGeometry.computeCapsuleFrame(
            anchor: CapsuleDockAnchor(edge: .top, ratio: 0.94),
            capsuleSize: CGSize(width: 88, height: 24),
            visibleFrame: mainVisible
        )
        let topContainer = CapsuleDockGeometry.computeContainerLayout(
            capsuleFrame: topCap,
            edge: .top,
            accessorySize: peekSize,
            visibleFrame: mainVisible
        )
        #expect(mainVisible.contains(topContainer.panelFrame))
        #expect(topContainer.capsuleScreenFrame == topCap)
        if let acc = topContainer.accessoryScreenFrame {
            #expect(mainVisible.contains(acc))
            #expect(acc.maxY <= topCap.minY)
        } else {
            Issue.record("Expected accessoryScreenFrame for top edge")
        }

        // Left edge: expands strictly rightward
        let leftCap = CapsuleDockGeometry.computeCapsuleFrame(
            anchor: CapsuleDockAnchor(edge: .left, ratio: 0.25),
            capsuleSize: CGSize(width: 32, height: 62),
            visibleFrame: mainVisible
        )
        let leftContainer = CapsuleDockGeometry.computeContainerLayout(
            capsuleFrame: leftCap,
            edge: .left,
            accessorySize: peekSize,
            visibleFrame: mainVisible
        )
        #expect(abs(leftContainer.panelFrame.minX - mainVisible.minX) <= 1)
        #expect(mainVisible.contains(leftContainer.panelFrame))
        #expect((leftContainer.accessoryScreenFrame?.minX ?? 0) >= leftCap.maxX)

        // Right edge: expands strictly leftward
        let rightCap = CapsuleDockGeometry.computeCapsuleFrame(
            anchor: CapsuleDockAnchor(edge: .right, ratio: 0.22),
            capsuleSize: CGSize(width: 32, height: 62),
            visibleFrame: mainVisible
        )
        let rightContainer = CapsuleDockGeometry.computeContainerLayout(
            capsuleFrame: rightCap,
            edge: .right,
            accessorySize: peekSize,
            visibleFrame: mainVisible
        )
        #expect(abs(rightContainer.panelFrame.maxX - mainVisible.maxX) <= 1)
        #expect(mainVisible.contains(rightContainer.panelFrame))
        #expect((rightContainer.accessoryScreenFrame?.maxX ?? .greatestFiniteMagnitude) <= rightCap.minX)

        // Directional BotCompactList popovers
        let popoverSize = CGSize(width: 374, height: 264)
        let leftPopover = CapsuleDockGeometry.computePopoverFrame(
            anchorFrame: leftCap,
            edge: .left,
            popoverSize: popoverSize,
            visibleFrame: mainVisible
        )
        #expect(leftPopover.minX >= leftCap.maxX)
        #expect(mainVisible.contains(leftPopover))

        let rightPopover = CapsuleDockGeometry.computePopoverFrame(
            anchorFrame: rightCap,
            edge: .right,
            popoverSize: popoverSize,
            visibleFrame: mainVisible
        )
        #expect(rightPopover.maxX <= rightCap.minX)
        #expect(mainVisible.contains(rightPopover))
    }

    @Test("Size presets scale downward cleanly and right-edge avoidance offsets above mid-band")
    func sizePresetsAndOverlapAvoidance() {
        let mini = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .mini, state: .resting, unreadCount: 0)
        let compact = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .compact, state: .resting, unreadCount: 0)
        let cozy = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .cozy, state: .resting, unreadCount: 0)
        #expect(mini.width < compact.width && compact.width < cozy.width)
        #expect(mini.height < compact.height && compact.height < cozy.height)
        #expect(compact.width == 52 && compact.height == 22)

        let tuckedSide = CapsuleDockGeometry.capsuleSize(edge: .right, sizePreset: .compact, state: .tucked, unreadCount: 0)
        #expect(tuckedSide.width == 11 && tuckedSide.height == 44)

        #expect(CapsuleDockGeometry.defaultSideRatioAvoidingOverlap(occupiedRightMidBand: true) <
                CapsuleDockGeometry.defaultSideRatioAvoidingOverlap(occupiedRightMidBand: false))
    }

    @Test("Mini preset matches the slim Precision Utility capsule design sizes")
    func miniPresetDesignSizes() {
        let topResting = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .mini, state: .resting, unreadCount: 0)
        #expect(topResting == CGSize(width: 44, height: 18))

        let topActive = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .mini, state: .active, unreadCount: 1)
        #expect(topActive == CGSize(width: 56, height: 18))

        let topUnread = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .mini, state: .unread, unreadCount: 1)
        #expect(topUnread == CGSize(width: 64, height: 20))

        let topTucked = CapsuleDockGeometry.capsuleSize(edge: .top, sizePreset: .mini, state: .tucked, unreadCount: 0)
        #expect(topTucked == CGSize(width: 40, height: 8))

        let sideResting = CapsuleDockGeometry.capsuleSize(edge: .left, sizePreset: .mini, state: .resting, unreadCount: 0)
        #expect(sideResting == CGSize(width: 18, height: 40))

        let sideActive = CapsuleDockGeometry.capsuleSize(edge: .left, sizePreset: .mini, state: .active, unreadCount: 1)
        #expect(sideActive == CGSize(width: 18, height: 46))

        let sideUnread = CapsuleDockGeometry.capsuleSize(edge: .right, sizePreset: .mini, state: .unread, unreadCount: 1)
        #expect(sideUnread == CGSize(width: 20, height: 50))

        let sideTucked = CapsuleDockGeometry.capsuleSize(edge: .right, sizePreset: .mini, state: .tucked, unreadCount: 0)
        #expect(sideTucked == CGSize(width: 10, height: 40))
    }

    @Test("Side-edge drag right up to bezel keeps tucked and resting handles visible and flush")
    func sideBezelDragAndTuckVisibility() {
        let rightBezelFrame = CGRect(x: mainVisible.maxX - 44, y: mainVisible.midY, width: 44, height: 18)
        let anchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: rightBezelFrame,
            pointer: CGPoint(x: mainVisible.maxX, y: mainVisible.midY),
            visibleFrame: mainVisible,
            displayID: 1,
            allowFreeFloat: true
        )
        #expect(anchor.edge == .right)

        for state in [CapsulePresentationState.resting, .tucked] {
            let size = CapsuleDockGeometry.capsuleSize(edge: .right, sizePreset: .mini, state: state, unreadCount: 0)
            #expect(size.width >= 10 && size.height >= 40)
            let capFrame = CapsuleDockGeometry.computeCapsuleFrame(anchor: anchor, capsuleSize: size, visibleFrame: mainVisible)
            let layout = CapsuleDockGeometry.computeContainerLayout(capsuleFrame: capFrame, edge: .right, accessorySize: nil, visibleFrame: mainVisible)
            #expect(mainVisible.contains(layout.panelFrame))
            #expect(abs(capFrame.maxX - mainVisible.maxX) <= 1)
        }
    }

    @Test("Compact capsule count badges cap at 99+ and hide zero or negative values")
    func compactCountBadgeCap() {
        #expect(CapsuleDockGeometry.compactCountBadge(-3) == "")
        #expect(CapsuleDockGeometry.compactCountBadge(0) == "")
        #expect(CapsuleDockGeometry.compactCountBadge(1) == "1")
        #expect(CapsuleDockGeometry.compactCountBadge(99) == "99")
        #expect(CapsuleDockGeometry.compactCountBadge(100) == "99+")
        #expect(CapsuleDockGeometry.compactCountBadge(512) == "99+")
    }

    @Test("Capsule alert wake policy respects manual hide unless wakeOnAlertWhenHidden is enabled")
    func alertWakePolicyRespectsManualHide() {
        // Fresh user manually hides capsule (studioCapsuleVisible=false, studioWakeOnAlertWhenHidden=false)
        #expect(!CapsuleDockGeometry.shouldWakeCapsuleForAlert(
            isCurrentlyVisible: false,
            userVisiblePreference: false,
            wakeOnAlertWhenHidden: false
        ))

        // Legacy or opt-in user wants alerts to wake a hidden capsule
        #expect(CapsuleDockGeometry.shouldWakeCapsuleForAlert(
            isCurrentlyVisible: false,
            userVisiblePreference: false,
            wakeOnAlertWhenHidden: true
        ))

        // User wants capsule visible even if not yet created at launch
        #expect(CapsuleDockGeometry.shouldWakeCapsuleForAlert(
            isCurrentlyVisible: false,
            userVisiblePreference: true,
            wakeOnAlertWhenHidden: false
        ))

        // Already visible capsule always stays surfaced for incoming alerts
        #expect(CapsuleDockGeometry.shouldWakeCapsuleForAlert(
            isCurrentlyVisible: true,
            userVisiblePreference: false,
            wakeOnAlertWhenHidden: false
        ))
    }

    @Test("Initial setup completion unlocks for non-cloud builds while respecting gates and shutdown")
    func initialSetupCompletionPolicy() {
        #expect(CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: false,
            isShuttingDown: false,
            canUseMainFeatures: true,
            hasPendingLaunchUpdate: false,
            requiresLoginGate: false,
            hasPlayedLaunchIntro: true
        ))

        #expect(!CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: true,
            isShuttingDown: false,
            canUseMainFeatures: true,
            hasPendingLaunchUpdate: false,
            requiresLoginGate: false,
            hasPlayedLaunchIntro: true
        ))

        #expect(!CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: false,
            isShuttingDown: true,
            canUseMainFeatures: true,
            hasPendingLaunchUpdate: false,
            requiresLoginGate: false,
            hasPlayedLaunchIntro: true
        ))

        #expect(!CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: false,
            isShuttingDown: false,
            canUseMainFeatures: true,
            hasPendingLaunchUpdate: false,
            requiresLoginGate: true,
            hasPlayedLaunchIntro: true
        ))

        #expect(!CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: false,
            isShuttingDown: false,
            canUseMainFeatures: false,
            hasPendingLaunchUpdate: false,
            requiresLoginGate: false,
            hasPlayedLaunchIntro: true
        ))

        #expect(!CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: false,
            isShuttingDown: false,
            canUseMainFeatures: true,
            hasPendingLaunchUpdate: true,
            requiresLoginGate: false,
            hasPlayedLaunchIntro: true
        ))

        #expect(!CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: false,
            isShuttingDown: false,
            canUseMainFeatures: true,
            hasPendingLaunchUpdate: false,
            requiresLoginGate: false,
            hasPlayedLaunchIntro: false
        ))
    }
}
