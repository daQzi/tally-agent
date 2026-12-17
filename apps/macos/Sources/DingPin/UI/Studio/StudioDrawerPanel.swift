import AppKit
import DingPinCore
import SwiftUI

/// The floating capsule docks cleanly along Top / Left / Right edges,
/// auto-tucks when idle, peeks new alerts inline, and expands only to disambiguate multiple reminders.
@MainActor
public final class StudioDrawerPanel: NSPanel {
    public let state: StudioDrawerState
    private let appState: AppState
    private var trackingArea: NSTrackingArea?
    private var capsuleView: NSView!
    private var workspaceView: NSView!
    private var transitionTask: Task<Void, Never>?
    private var returnFrame: CGRect?
    private let pointerMonitor = DesktopPointerMonitor()
    private var dragStartCapsuleCenter: CGPoint?
    private var dragStartPanelOrigin: CGPoint?
    private var dragCapsuleLocalRect: CGRect?
    private var isDraggingWindow: Bool = false
    private var snapTask: Task<Void, Never>?
    private var autoTuckTask: Task<Void, Never>?
    private var hoverSummaryTask: Task<Void, Never>?
    private var alertDismissTask: Task<Void, Never>?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    private let contextMenuHandler = CapsuleContextMenuHandler()

    public var onCapsuleGeometryChanged: ((CGRect) -> Void)?
    public var onDockAnchorChanged: ((CapsuleDockAnchor) -> Void)?
    public var constrainCapsuleFrame: ((CGRect) -> CGRect)?
    public var onWormClick: (() -> Void)?
    public var onStopSnakeGame: (() -> Void)?
    public var onToggleWormPatrol: (() -> Void)?
    public var onTriggerWormEatRound: (() -> Void)?
    public var onToggleSnakeGame: (() -> Void)?
    public var onWormInteractionInterrupt: (() -> Void)?
    public var onNewAlertArrived: ((UUID?) -> Void)?

    private var capsuleAnchorFrame: CGRect {
        state.containerLayout?.capsuleScreenFrame ?? frame
    }

    private func publishCapsuleGeometry() {
        onCapsuleGeometryChanged?(capsuleAnchorFrame)
        if state.isVisible && state.isMinimized && transitionTask == nil {
            pointerMonitor.start { [weak self] in self?.updateCapsuleHover() }
            updateCapsuleHover()
        }
    }

    public init(
        appState: AppState,
        state: StudioDrawerState,
        stealthEnabled: Bool
    ) {
        self.appState = appState
        self.state = state

        let initialRect = NSRect(origin: .zero, size: CGSize(width: 80, height: 32))
        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        setStealthEnabled(stealthEnabled)

        contextMenuHandler.owner = self

        let rootView = StudioDrawerRootView(
            appState: appState,
            state: state,
            onToggleMinimize: { [weak self] in self?.setMinimized(true) },
            onHeaderDragChanged: { [weak self] translation in self?.handleHeaderDragChanged(translation) },
            onHeaderDragEnded: { [weak self] in self?.handleHeaderDragEnded() },
            onRelayoutCollapsed: { [weak self] in self?.relayoutCollapsedFrame(animated: false) },
            onToggleWorkspace: { [weak self] in
                guard let self else { return }
                if self.state.previewSampleEvent != nil && self.appState.totalUnreadCapsuleCount == 0 {
                    self.dismissAlertPeek()
                    return
                }
                guard self.appState.totalUnreadCapsuleCount > 0 else {
                    self.appState.openMainHome()
                    return
                }
                if self.state.isMinimized && self.appState.visitSingleCapsuleAlert() {
                    self.dismissAlertPeek()
                    return
                }
                self.setMinimized(!self.state.isMinimized)
            },
            onVisitAlert: { [weak self] event in self?.visitAlert(event) },
            onMarkAlertRead: { [weak self] event in self?.markAlertRead(event) },
            onAlertHoverChanged: { [weak self] hovering in self?.handleAlertHoverChanged(hovering) },
            onWormClick: { [weak self] in self?.onWormClick?() },
            onStopSnakeGame: { [weak self] in self?.onStopSnakeGame?() },
            onBuildContextMenu: { [weak self] in self?.buildContextMenu() ?? NSMenu() }
        )
        var capsuleRoot = rootView
        capsuleRoot.surface = .capsule
        capsuleView = FirstMouseHostingView(rootView: capsuleRoot)
        workspaceView = FirstMouseHostingView(rootView: rootView)
        workspaceView.wantsLayer = true
        contentView = capsuleView
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false

        installTrackingBoundsOnce()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.relayoutCollapsedFrame(animated: false)
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    public override var canBecomeKey: Bool { !state.isMinimized }
    public override var canBecomeMain: Bool { false }

    public var isMinimized: Bool { state.isMinimized }

    public override func resignKey() {
        super.resignKey()
        if !state.isMinimized && transitionTask == nil && appState.persisted.studioClickOutsideCollapse {
            setMinimized(true)
        }
    }

    public func setStealthEnabled(_ stealth: Bool) {
        sharingType = stealth ? .none : .readOnly
    }

    public override func close() {
        snapTask?.cancel()
        autoTuckTask?.cancel()
        hoverSummaryTask?.cancel()
        alertDismissTask?.cancel()
        transitionTask?.cancel()
        transitionTask = nil
        workspaceView.layer?.mask = nil
        state.isMinimized = true
        contentView = capsuleView
        hasShadow = false
        pointerMonitor.stop()
        state.isCapsuleHovered = false
        state.showsHoverSummary = false
        state.isAlertPeeking = false
        state.previewSampleEvent = nil
        state.wormRenderFrame = nil
        state.isWormActive = false
        state.isSnakeGameActive = false
        state.isVisible = false
        super.close()
    }

    public override func cancelOperation(_ sender: Any?) {
        if appState.persisted.studioEscCollapseEnabled { setMinimized(true) }
    }

    public func setMinimized(_ minimized: Bool) {
        guard minimized != state.isMinimized else { return }
        if !minimized {
            onWormInteractionInterrupt?()
        }
        snapTask?.cancel()
        autoTuckTask?.cancel()
        hoverSummaryTask?.cancel()
        transitionTask?.cancel()
        transitionTask = nil
        pointerMonitor.stop()
        state.isCapsuleHovered = false
        state.showsHoverSummary = false
        state.isAlertPeeking = false
        state.isAlertCardHovered = false
        ignoresMouseEvents = false
        state.isMinimized = minimized
        let visible = targetScreen()?.visibleFrame ?? frame
        if minimized {
            makeFirstResponder(nil)
            if isKeyWindow { resignKey() }
        } else {
            if contentView === capsuleView {
                let anchor = state.containerLayout?.capsuleScreenFrame ?? frame
                returnFrame = anchor
                minSize = .zero
                maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                let rows = min(5, max(2, appState.totalUnreadCapsuleCount))
                let target = workspaceFrame(size: CGSize(width: 374, height: 116 + CGFloat(rows) * 74), in: visible)
                setFrame(target, display: false)
                contentView = workspaceView
                minSize = NSSize(width: min(320, visible.width), height: min(202, visible.height))
            }
            super.makeKeyAndOrderFront(nil)
        }
        animateDisclosure(minimized: minimized)
    }

    private func workspaceFrame(size: CGSize, in visible: CGRect) -> CGRect {
        let anchor = returnFrame ?? state.containerLayout?.capsuleScreenFrame ?? frame
        return CapsuleDockGeometry.computePopoverFrame(
            anchorFrame: anchor,
            edge: state.dockAnchor.edge,
            popoverSize: size,
            visibleFrame: visible
        )
    }

    // Reveal a full-size layout from the pill. Resizing the SwiftUI tree on each frame
    // would reflow the chat, move the insertion point and jump the scroll position.
    private func animateDisclosure(minimized: Bool) {
        guard !ThemeManager.shouldReduceMotion, let layer = workspaceView.layer, isVisible else {
            finishDisclosure()
            return
        }
        workspaceView.layoutSubtreeIfNeeded()
        let bounds = workspaceView.bounds
        let anchor = returnFrame ?? frame
        let pillWidth = min(bounds.width, anchor.width)
        let pillHeight = min(bounds.height, anchor.height)
        let x = min(max(0, anchor.minX - frame.minX), max(0, bounds.width - pillWidth))
        let rawY = workspaceView.isFlipped ? (frame.maxY - anchor.maxY) : (anchor.minY - frame.minY)
        let y = min(max(0, rawY), max(0, bounds.height - pillHeight))
        let small = CGRect(x: x, y: y, width: pillWidth, height: pillHeight)
        let pill = CGPath(roundedRect: small, cornerWidth: pillHeight / 2, cornerHeight: pillHeight / 2, transform: nil)
        let radius = BrushedReelTokens.panelRadius
        let full = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.path = minimized ? pill : full
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = (layer.mask as? CAShapeLayer)?.presentation()?.path ?? (minimized ? full : pill)
        animation.toValue = mask.path
        animation.duration = minimized ? 0.18 : 0.24
        animation.timingFunction = CAMediaTimingFunction(name: minimized ? .easeInEaseOut : .easeOut)
        hasShadow = false
        layer.mask = mask
        mask.add(animation, forKey: "disclosure")
        transitionTask = Task { @MainActor [weak self, duration = animation.duration] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            self?.finishDisclosure()
        }
    }

    private func finishDisclosure() {
        transitionTask = nil
        if state.isMinimized {
            hasShadow = false
            minSize = .zero
            contentView = capsuleView
            relayoutCollapsedFrame(animated: false)
            scheduleAutoTuckIfNeeded()
        } else {
            publishCapsuleGeometry()
        }
        workspaceView.layer?.mask = nil
        hasShadow = !state.isMinimized
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) }
        else { super.keyDown(with: event) }
    }

    public func anchorBeside(_ targetFrame: CGRect) {
        anchorBelowNotchTopCenter(on: NSScreen.screens.first(where: { $0.frame.intersects(targetFrame) }))
    }

    public func anchorTopCenter() {
        anchorBelowNotchTopCenter()
    }

    public func anchorBelowNotchTopCenter(on explicitScreen: NSScreen? = nil, animated: Bool = false) {
        let screen = explicitScreen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
        let anchor = CapsuleDockAnchor(edge: .top, ratio: 0.5, displayID: displayID(for: screen))
        state.dockAnchor = anchor
        relayoutCollapsedFrame(on: screen, animated: animated)
    }

    public func applyDockAnchor(_ anchor: CapsuleDockAnchor, animated: Bool = true) {
        state.dockAnchor = anchor
        state.isTucked = false
        onDockAnchorChanged?(anchor)
        relayoutCollapsedFrame(animated: animated)
        scheduleAutoTuckIfNeeded(restart: true)
    }

    public func applyWormSettledAnchor(_ anchor: CapsuleDockAnchor) {
        state.dockAnchor = anchor
        state.isTucked = false
        onDockAnchorChanged?(anchor)
    }

    public func applyWormRenderFrame(_ wormFrame: CapsuleWormRenderFrame?) {
        guard !isDraggingWindow, state.isMinimized, transitionTask == nil else { return }
        if let wormFrame, wormFrame.isActive {
            state.wormRenderFrame = wormFrame
            state.isWormActive = true
            state.isSnakeGameActive = wormFrame.isSnakeGame
            state.isTucked = false
            state.showsHoverSummary = false
            autoTuckTask?.cancel()
            hoverSummaryTask?.cancel()

            let target = wormFrame.panelScreenFrame
            minSize = NSSize(width: min(10, target.width), height: min(16, target.height))
            maxSize = NSSize(width: max(560, target.width), height: max(560, target.height))
            if abs(frame.origin.x - target.origin.x) >= 0.5
                || abs(frame.origin.y - target.origin.y) >= 0.5
                || abs(frame.size.width - target.size.width) >= 0.5
                || abs(frame.size.height - target.size.height) >= 0.5 {
                setFrame(target, display: true)
            }
            pointerMonitor.start { [weak self] in self?.updateCapsuleHover() }
            updateCapsuleHover()
        } else {
            let wasWorm = state.isWormActive
            state.wormRenderFrame = nil
            state.isWormActive = false
            state.isSnakeGameActive = false
            if wasWorm {
                relayoutCollapsedFrame(animated: false)
                scheduleAutoTuckIfNeeded(restart: true)
            }
        }
    }

    public func syncAlertsAndLayout() {
        let unread = appState.totalUnreadCapsuleAlerts
        let unreadIDs = Set(unread.map(\.id))

        if !state.hasSeededInitialAlerts {
            state.seenAlertEventIDs = unreadIDs
            state.hasSeededInitialAlerts = true
        } else {
            let newEvents = unread.filter { !state.seenAlertEventIDs.contains($0.id) }
            if let newest = newEvents.first {
                state.seenAlertEventIDs.formUnion(newEvents.map(\.id))
                state.previewSampleEvent = nil
                state.activePeekEventID = newest.id
                state.isAlertPeeking = true
                state.isTucked = false
                state.showsHoverSummary = false
                autoTuckTask?.cancel()
                autoTuckTask = nil
                hoverSummaryTask?.cancel()
                scheduleAlertAutoDismiss()
                onNewAlertArrived?(newest.pinID)
            }
        }

        if let activeID = state.activePeekEventID, !unreadIDs.contains(activeID) {
            state.activePeekEventID = unread.first?.id
            if unread.isEmpty {
                state.isAlertPeeking = false
                state.isAlertCardHovered = false
            }
        }

        if state.isVisible && state.isMinimized {
            relayoutCollapsedFrame(animated: state.isAlertPeeking)
            scheduleAutoTuckIfNeeded(restart: false)
        }
    }

    public func triggerSimulatedAlertPreview() {
        if !state.isVisible {
            appState.showStudioCapsuleCollapsed()
        }
        state.previewSampleEvent = ObservationEvent(
            source: "Codex",
            text: "会话已完成，等待确认合并 PR #142",
            handled: false
        )
        state.isAlertPeeking = true
        state.isTucked = false
        state.showsHoverSummary = false
        autoTuckTask?.cancel()
        hoverSummaryTask?.cancel()
        relayoutCollapsedFrame(animated: true)
        scheduleAlertAutoDismiss(minimumSeconds: 5)
        onNewAlertArrived?(nil)
    }

    public func relayoutCollapsedFrame(on explicitScreen: NSScreen? = nil, animated: Bool) {
        guard !isDraggingWindow, state.isMinimized, !state.isWormActive, transitionTask == nil else { return }
        let screen = explicitScreen ?? targetScreen()
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let layout = computeCollapsedContainerLayout(in: visible)
        state.containerLayout = layout

        let target = layout.panelFrame
        minSize = NSSize(width: min(10, target.width), height: min(16, target.height))
        maxSize = NSSize(width: max(480, target.width), height: max(260, target.height))

        let oldFrame = frame
        if abs(oldFrame.origin.x - target.origin.x) >= 1 ||
           abs(oldFrame.origin.y - target.origin.y) >= 1 ||
           abs(oldFrame.size.width - target.size.width) >= 1 ||
           abs(oldFrame.size.height - target.size.height) >= 1 {
            snapTask?.cancel()
            setFrame(target, display: false)
        }
        publishCapsuleGeometry()
    }

    private func computeCollapsedContainerLayout(in visible: CGRect) -> CapsuleContainerLayout {
        let unread = appState.totalUnreadCapsuleAlerts
        let effectiveUnreadCount = max(unread.count, state.previewSampleEvent != nil ? 1 : 0)
        let activeEvent: ObservationEvent? = state.previewSampleEvent ?? (
            state.isAlertPeeking
                ? (unread.first(where: { $0.id == state.activePeekEventID }) ?? unread.first)
                : nil
        )
        let isWatching = appState.bots.runs.contains { !$0.paused }

        let presState: CapsulePresentationState
        if activeEvent != nil {
            presState = .alertPeek
        } else if effectiveUnreadCount > 0 {
            presState = .unread
        } else if state.isTucked && appState.persisted.studioCapsuleAutoTuck && !state.isCapsuleHovered {
            presState = .tucked
        } else if isWatching {
            presState = .active
        } else {
            presState = .resting
        }

        let sizePreset = appState.persisted.studioCapsuleSizePreset
        let capSize = CapsuleDockGeometry.capsuleSize(
            edge: state.dockAnchor.edge,
            sizePreset: sizePreset,
            state: presState,
            unreadCount: effectiveUnreadCount
        )
        let capFrame = CapsuleDockGeometry.computeCapsuleFrame(
            anchor: state.dockAnchor,
            capsuleSize: capSize,
            visibleFrame: visible
        )

        let accessorySize: CGSize?
        if activeEvent != nil {
            let m = sizePreset.metrics
            accessorySize = CGSize(width: m.alertCardWidth, height: m.alertCardHeight + 12)
        } else if state.showsHoverSummary && state.isCapsuleHovered {
            accessorySize = CGSize(width: 176, height: 28)
        } else {
            accessorySize = nil
        }

        return CapsuleDockGeometry.computeContainerLayout(
            capsuleFrame: capFrame,
            edge: state.dockAnchor.edge,
            accessorySize: accessorySize,
            spacing: 6,
            visibleFrame: visible
        )
    }

    // MARK: - Alert & Auto-Tuck Timers

    private func scheduleAlertAutoDismiss(minimumSeconds: Int = 0) {
        alertDismissTask?.cancel()
        let configured = appState.persisted.studioCapsuleAlertPeekSeconds
        guard configured > 0 else { return }
        let delay = max(minimumSeconds, configured)
        alertDismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled, !self.state.isAlertCardHovered else { return }
            self.dismissAlertPeek()
        }
    }

    private func dismissAlertPeek() {
        alertDismissTask?.cancel()
        state.isAlertPeeking = false
        state.isAlertCardHovered = false
        state.previewSampleEvent = nil
        relayoutCollapsedFrame(animated: true)
        scheduleAutoTuckIfNeeded()
    }

    private func visitAlert(_ event: ObservationEvent) {
        alertDismissTask?.cancel()
        state.isAlertPeeking = false
        state.isAlertCardHovered = false
        state.activePeekEventID = nil
        if event.id == state.previewSampleEvent?.id {
            state.previewSampleEvent = nil
            relayoutCollapsedFrame(animated: true)
            return
        }
        state.previewSampleEvent = nil
        appState.visitCapsuleAlert(event)
        relayoutCollapsedFrame(animated: true)
    }

    private func markAlertRead(_ event: ObservationEvent) {
        alertDismissTask?.cancel()
        state.isAlertPeeking = false
        state.isAlertCardHovered = false
        state.activePeekEventID = nil
        if event.id == state.previewSampleEvent?.id {
            state.previewSampleEvent = nil
            relayoutCollapsedFrame(animated: true)
            scheduleAutoTuckIfNeeded()
            return
        }
        appState.markCapsuleAlertRead(event)
    }

    private func handleAlertHoverChanged(_ hovering: Bool) {
        state.isAlertCardHovered = hovering
        if hovering {
            alertDismissTask?.cancel()
        } else if state.isAlertPeeking || state.previewSampleEvent != nil {
            scheduleAlertAutoDismiss(minimumSeconds: 2)
        }
    }

    private func scheduleAutoTuckIfNeeded(restart: Bool = true) {
        if restart {
            autoTuckTask?.cancel()
            autoTuckTask = nil
        } else if autoTuckTask != nil {
            return
        }
        guard appState.persisted.studioCapsuleAutoTuck,
              state.isMinimized,
              !state.isTucked,
              !state.isDragging,
              !state.isCapsuleHovered,
              !state.isAlertPeeking,
              state.previewSampleEvent == nil,
              appState.totalUnreadCapsuleCount == 0 else {
            return
        }
        autoTuckTask = Task { @MainActor [weak self] in
            defer { self?.autoTuckTask = nil }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self,
                  !Task.isCancelled,
                  self.appState.persisted.studioCapsuleAutoTuck,
                  self.state.isMinimized,
                  !self.state.isDragging,
                  !self.state.isCapsuleHovered,
                  !self.state.isAlertPeeking,
                  self.state.previewSampleEvent == nil,
                  self.appState.totalUnreadCapsuleCount == 0 else { return }
            self.state.isTucked = true
            self.relayoutCollapsedFrame(animated: true)
        }
    }

    // MARK: - Drag & Magnetic Edge Snap

    private func handleHeaderDragChanged(_ translation: CGSize) {
        guard transitionTask == nil else { return }
        let pointer = NSEvent.mouseLocation
        let targetDisplay = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? targetScreen()
        let visible = targetDisplay?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        if dragStartCapsuleCenter == nil {
            let preDragWormRect = state.wormRenderFrame?.wormHitRect
            onWormInteractionInterrupt?()
            snapTask?.cancel()
            autoTuckTask?.cancel()
            hoverSummaryTask?.cancel()
            alertDismissTask?.cancel()
            isDraggingWindow = true
            state.isDragging = true
            state.isTucked = false
            state.isAlertPeeking = false
            state.previewSampleEvent = nil
            state.showsHoverSummary = false
            ignoresMouseEvents = false

            if state.isMinimized {
                let prevCap = preDragWormRect ?? state.containerLayout?.capsuleScreenFrame ?? frame
                let unreadCount = appState.totalUnreadCapsuleCount
                let dragCapSize = CapsuleDockGeometry.capsuleSize(
                    edge: .floating,
                    sizePreset: appState.persisted.studioCapsuleSizePreset,
                    state: unreadCount > 0 ? .unread : .resting,
                    unreadCount: unreadCount
                )
                let startCap = GridDockManager.clampFrame(
                    CGRect(
                        x: (prevCap.midX - dragCapSize.width * 0.5).rounded(),
                        y: (prevCap.midY - dragCapSize.height * 0.5).rounded(),
                        width: dragCapSize.width,
                        height: dragCapSize.height
                    ),
                    inside: visible
                )
                let startLayout = CapsuleDockGeometry.computeContainerLayout(
                    capsuleFrame: startCap,
                    edge: .floating,
                    accessorySize: nil,
                    visibleFrame: visible
                )
                state.containerLayout = startLayout
                setFrame(startLayout.panelFrame, display: false)
                dragStartCapsuleCenter = CGPoint(x: startLayout.capsuleScreenFrame.midX, y: startLayout.capsuleScreenFrame.midY)
                dragStartPanelOrigin = startLayout.panelFrame.origin
                dragCapsuleLocalRect = startLayout.capsuleLocalRect
            } else {
                dragStartCapsuleCenter = CGPoint(x: frame.midX, y: frame.midY)
                dragStartPanelOrigin = frame.origin
                dragCapsuleLocalRect = nil
            }
        }

        guard let startCenter = dragStartCapsuleCenter else { return }
        let rawCenter = CGPoint(x: startCenter.x + translation.width, y: startCenter.y + translation.height)
        if state.isMinimized {
            let localRect = dragCapsuleLocalRect ?? CGRect(origin: .zero, size: frame.size)
            let capSize = localRect.size
            let capRect = GridDockManager.clampFrame(
                CGRect(
                    x: (rawCenter.x - capSize.width * 0.5).rounded(),
                    y: (rawCenter.y - capSize.height * 0.5).rounded(),
                    width: capSize.width,
                    height: capSize.height
                ),
                inside: visible
            )
            let panelOriginX = (capRect.minX - localRect.minX).rounded()
            let panelOriginY = (capRect.minY - (frame.height - localRect.maxY)).rounded()
            setFrameOrigin(CGPoint(x: panelOriginX, y: panelOriginY))

            let previewAnchor = CapsuleDockGeometry.resolveSnap(
                dragFrame: capRect,
                pointer: pointer,
                visibleFrame: visible,
                displayID: displayID(for: targetDisplay),
                allowFreeFloat: appState.persisted.studioCapsuleAllowFreeFloat
            )
            if state.dragPreviewEdge != previewAnchor.edge {
                state.dragPreviewEdge = previewAnchor.edge
            }
        } else {
            let proposed = CGRect(
                x: rawCenter.x - frame.width * 0.5,
                y: rawCenter.y - frame.height * 0.5,
                width: frame.width,
                height: frame.height
            )
            setFrameOrigin(GridDockManager.clampFrame(proposed, inside: visible).origin)
        }
    }

    private func handleHeaderDragEnded() {
        guard isDraggingWindow else { return }
        let localRect = dragCapsuleLocalRect
        let currentCap: CGRect
        if let localRect {
            currentCap = CGRect(
                x: (frame.minX + localRect.minX).rounded(),
                y: (frame.maxY - localRect.maxY).rounded(),
                width: localRect.width,
                height: localRect.height
            )
        } else {
            currentCap = state.containerLayout?.capsuleScreenFrame ?? frame
        }

        dragStartCapsuleCenter = nil
        dragStartPanelOrigin = nil
        dragCapsuleLocalRect = nil
        isDraggingWindow = false
        state.isDragging = false
        state.dragPreviewEdge = nil

        guard state.isMinimized else {
            publishCapsuleGeometry()
            return
        }

        let pointer = NSEvent.mouseLocation
        let targetDisplay = NSScreen.screens.first(where: { $0.frame.contains(pointer) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) })
            ?? NSScreen.main
        let visible = targetDisplay?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let resolvedAnchor = CapsuleDockGeometry.resolveSnap(
            dragFrame: currentCap,
            pointer: pointer,
            visibleFrame: visible,
            displayID: displayID(for: targetDisplay),
            allowFreeFloat: appState.persisted.studioCapsuleAllowFreeFloat
        )
        state.dockAnchor = resolvedAnchor
        onDockAnchorChanged?(resolvedAnchor)

        let targetLayout = computeCollapsedContainerLayout(in: visible)
        let targetPanelFrame = targetLayout.panelFrame
        state.containerLayout = targetLayout

        snapTask?.cancel()
        if ThemeManager.shouldReduceMotion {
            setFrame(targetPanelFrame, display: false)
            publishCapsuleGeometry()
            scheduleAutoTuckIfNeeded()
        } else {
            let startOrigin = CGPoint(
                x: (currentCap.midX - targetPanelFrame.width * 0.5).rounded(),
                y: (currentCap.midY - targetPanelFrame.height * 0.5).rounded()
            )
            setFrame(CGRect(origin: startOrigin, size: targetPanelFrame.size), display: false)
            let targetOrigin = targetPanelFrame.origin
            snapTask = Task { @MainActor [weak self] in
                for step in 1...8 {
                    try? await Task.sleep(for: .milliseconds(12))
                    guard let self, !Task.isCancelled else { return }
                    let progress = Double(step) / 8.0
                    let eased = 1.0 - pow(1.0 - progress, 3.0)
                    let x = (startOrigin.x + (targetOrigin.x - startOrigin.x) * eased).rounded()
                    let y = (startOrigin.y + (targetOrigin.y - startOrigin.y) * eased).rounded()
                    self.setFrameOrigin(CGPoint(x: x, y: y))
                }
                guard let self, !Task.isCancelled else { return }
                self.setFrameOrigin(targetOrigin)
                self.publishCapsuleGeometry()
                self.scheduleAutoTuckIfNeeded()
            }
        }
    }

    // MARK: - Context Menu

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let currentEdge = state.dockAnchor.edge

        let edgeHeader = NSMenuItem(title: "停靠边缘", action: nil, keyEquivalent: "")
        edgeHeader.isEnabled = false
        menu.addItem(edgeHeader)

        let edges: [CapsuleDockEdge] = appState.persisted.studioCapsuleAllowFreeFloat
            ? [.top, .left, .right, .floating]
            : [.top, .left, .right]
        for edge in edges {
            let item = NSMenuItem(
                title: "  " + edge.displayName,
                action: #selector(CapsuleContextMenuHandler.selectEdge(_:)),
                keyEquivalent: ""
            )
            item.target = contextMenuHandler
            item.representedObject = edge.rawValue
            item.state = currentEdge == edge ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let personaMenu = NSMenu()
        for persona in StudioCapsulePersona.allCases {
            let item = NSMenuItem(
                title: persona.displayName,
                action: #selector(CapsuleContextMenuHandler.selectPersona(_:)),
                keyEquivalent: ""
            )
            item.target = contextMenuHandler
            item.representedObject = persona.rawValue
            item.state = appState.persisted.studioCapsulePersona == persona ? .on : .off
            personaMenu.addItem(item)
        }
        let personaItem = NSMenuItem(title: "切换伙伴形象", action: nil, keyEquivalent: "")
        personaItem.submenu = personaMenu
        menu.addItem(personaItem)

        let materialMenu = NSMenu()
        for material in StudioCapsuleMaterial.allCases {
            let item = NSMenuItem(
                title: material.displayName,
                action: #selector(CapsuleContextMenuHandler.selectMaterial(_:)),
                keyEquivalent: ""
            )
            item.target = contextMenuHandler
            item.representedObject = material.rawValue
            item.state = appState.persisted.studioCapsuleMaterial == material ? .on : .off
            materialMenu.addItem(item)
        }
        let materialItem = NSMenuItem(title: "胶囊材质", action: nil, keyEquivalent: "")
        materialItem.submenu = materialMenu
        menu.addItem(materialItem)

        menu.addItem(.separator())

        let autoTuckItem = NSMenuItem(
            title: "闲置自动半藏",
            action: #selector(CapsuleContextMenuHandler.toggleAutoTuck(_:)),
            keyEquivalent: ""
        )
        autoTuckItem.target = contextMenuHandler
        autoTuckItem.state = appState.persisted.studioCapsuleAutoTuck ? .on : .off
        menu.addItem(autoTuckItem)

        let tuckNowItem = NSMenuItem(
            title: state.isTucked ? "展开胶囊" : "立即半藏",
            action: #selector(CapsuleContextMenuHandler.toggleTuckNow(_:)),
            keyEquivalent: ""
        )
        tuckNowItem.target = contextMenuHandler
        menu.addItem(tuckNowItem)

        let simItem = NSMenuItem(
            title: "模拟新消息提醒",
            action: #selector(CapsuleContextMenuHandler.simulateAlert(_:)),
            keyEquivalent: ""
        )
        simItem.target = contextMenuHandler
        menu.addItem(simItem)

        menu.addItem(.separator())

        let patrolEnabled = appState.persisted.studioCapsuleWormConfig.patrolPace != .off
        let wormPatrolItem = NSMenuItem(
            title: "猫猫虫边缘巡游",
            action: #selector(CapsuleContextMenuHandler.toggleWormPatrol(_:)),
            keyEquivalent: ""
        )
        wormPatrolItem.target = contextMenuHandler
        wormPatrolItem.state = patrolEnabled ? .on : .off
        menu.addItem(wormPatrolItem)

        let eatNowItem = NSMenuItem(
            title: "立刻去吃一圈",
            action: #selector(CapsuleContextMenuHandler.triggerWormEatRound(_:)),
            keyEquivalent: ""
        )
        eatNowItem.target = contextMenuHandler
        menu.addItem(eatNowItem)

        let snakeGameItem = NSMenuItem(
            title: state.isSnakeGameActive ? "结束边缘贪吃蛇" : "开始边缘贪吃蛇",
            action: #selector(CapsuleContextMenuHandler.toggleSnakeGame(_:)),
            keyEquivalent: ""
        )
        snakeGameItem.target = contextMenuHandler
        snakeGameItem.state = state.isSnakeGameActive ? .on : .off
        menu.addItem(snakeGameItem)

        menu.addItem(.separator())

        let homeItem = NSMenuItem(
            title: "打开 Tally 工作台",
            action: #selector(CapsuleContextMenuHandler.openWorkspace(_:)),
            keyEquivalent: ""
        )
        homeItem.target = contextMenuHandler
        menu.addItem(homeItem)

        let settingsItem = NSMenuItem(
            title: "外观与桌宠设置…",
            action: #selector(CapsuleContextMenuHandler.openCapsuleSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = contextMenuHandler
        menu.addItem(settingsItem)

        return menu
    }

    fileprivate func handleContextMenuEdge(_ edge: CapsuleDockEdge) {
        let ratio: Double
        switch edge {
        case .top, .floating:
            ratio = 0.5
        case .left:
            ratio = 0.36
        case .right:
            let occupiedRight = appState.clotheslineController.isShown
            ratio = CapsuleDockGeometry.defaultSideRatioAvoidingOverlap(occupiedRightMidBand: occupiedRight)
        }
        applyDockAnchor(CapsuleDockAnchor(edge: edge, ratio: ratio, displayID: state.dockAnchor.displayID), animated: true)
    }

    fileprivate func handleContextMenuPersona(_ persona: StudioCapsulePersona) {
        appState.persisted.studioCapsulePersona = persona
        appState.schedulePersist()
        state.isTucked = false
        relayoutCollapsedFrame(animated: true)
        scheduleAutoTuckIfNeeded()
    }

    fileprivate func handleContextMenuMaterial(_ material: StudioCapsuleMaterial) {
        appState.persisted.studioCapsuleMaterial = material
        appState.schedulePersist()
        relayoutCollapsedFrame(animated: false)
    }

    fileprivate func handleContextMenuToggleAutoTuck() {
        appState.persisted.studioCapsuleAutoTuck.toggle()
        if !appState.persisted.studioCapsuleAutoTuck {
            state.isTucked = false
        }
        appState.schedulePersist()
        relayoutCollapsedFrame(animated: true)
        scheduleAutoTuckIfNeeded()
    }

    fileprivate func handleContextMenuToggleTuckNow() {
        state.isTucked.toggle()
        relayoutCollapsedFrame(animated: true)
        if !state.isTucked { scheduleAutoTuckIfNeeded() }
    }

    fileprivate func handleContextMenuToggleWormPatrol() {
        onToggleWormPatrol?()
    }

    fileprivate func handleContextMenuTriggerWormEatRound() {
        onTriggerWormEatRound?()
    }

    fileprivate func handleContextMenuToggleSnakeGame() {
        onToggleSnakeGame?()
    }

    fileprivate func handleContextMenuOpenWorkspace() {
        appState.openMainHome(section: .bots)
    }

    fileprivate func handleContextMenuOpenSettings() {
        appState.openMainHome(section: .settings, settingsSection: .watchAndListen)
    }

    // MARK: - Hover Peek, Click-Through & Gaze Tracking

    private func installTrackingBoundsOnce() {
        guard let view = contentView, trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        view.addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        updateCapsuleHover()
    }

    public override func mouseExited(with event: NSEvent) {
        updateCapsuleHover()
    }

    private func updateCapsuleHover() {
        guard state.isVisible, state.isMinimized, transitionTask == nil, !isDraggingWindow else { return }
        let mouse = NSEvent.mouseLocation
        if state.isWormActive, let wormFrame = state.wormRenderFrame {
            let overWorm = wormFrame.wormHitRect.insetBy(dx: -6, dy: -6).contains(mouse)
            let overHUD = wormFrame.miniGame?.hudScreenFrame.insetBy(dx: -4, dy: -4).contains(mouse) ?? false
            let interactive = overWorm || overHUD
            if ignoresMouseEvents == interactive {
                ignoresMouseEvents = !interactive
            }
            if state.isCapsuleHovered != overWorm {
                state.isCapsuleHovered = overWorm
            }
            return
        }
        let capScreen = state.containerLayout?.capsuleScreenFrame ?? frame
        let accScreen = state.containerLayout?.accessoryScreenFrame

        let overCapsule = capScreen.insetBy(dx: -4, dy: -4).contains(mouse)
        let overAccessory = accScreen?.insetBy(dx: -4, dy: -6).contains(mouse) ?? false
        let interactive = overCapsule || overAccessory

        if ignoresMouseEvents == interactive {
            ignoresMouseEvents = !interactive
        }

        let wasHovered = state.isCapsuleHovered
        if wasHovered != overCapsule {
            state.isCapsuleHovered = overCapsule
            if overCapsule {
                autoTuckTask?.cancel()
                if state.isTucked {
                    state.isTucked = false
                    relayoutCollapsedFrame(animated: true)
                }
                if appState.totalUnreadCapsuleCount > 0 && !state.isAlertPeeking {
                    state.activePeekEventID = appState.totalUnreadCapsuleAlerts.first?.id
                    state.isAlertPeeking = true
                    relayoutCollapsedFrame(animated: true)
                } else {
                    scheduleHoverSummaryIfNeeded()
                }
            } else {
                hoverSummaryTask?.cancel()
                if state.showsHoverSummary {
                    state.showsHoverSummary = false
                    relayoutCollapsedFrame(animated: true)
                }
                if !interactive {
                    scheduleAutoTuckIfNeeded()
                }
            }
        }

        if appState.persisted.studioCapsulePersona == .sentryEyes,
           appState.persisted.studioCapsuleMotionLevel == .lively,
           !ThemeManager.shouldReduceMotion,
           !state.isTucked {
            let dx = mouse.x - capScreen.midX
            let dy = mouse.y - capScreen.midY
            let dist = hypot(dx, dy)
            let nextGaze = dist <= 160 ? CGSize(width: dx / 160, height: dy / 160) : .zero
            if abs(nextGaze.width - state.gazeOffset.width) > 0.06
                || abs(nextGaze.height - state.gazeOffset.height) > 0.06
                || (nextGaze == .zero && state.gazeOffset != .zero) {
                state.gazeOffset = nextGaze
            }
        } else if state.gazeOffset != .zero {
            state.gazeOffset = .zero
        }
    }

    private func scheduleHoverSummaryIfNeeded() {
        hoverSummaryTask?.cancel()
        guard appState.persisted.studioHoverPeekEnabled,
              !state.isAlertPeeking,
              state.previewSampleEvent == nil else {
            return
        }
        let delayMs = appState.persisted.studioHoverPeekDelayMs
        hoverSummaryTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
            }
            guard let self,
                  !Task.isCancelled,
                  self.state.isCapsuleHovered,
                  !self.state.isAlertPeeking,
                  self.state.previewSampleEvent == nil else { return }
            self.state.showsHoverSummary = true
            self.relayoutCollapsedFrame(animated: true)
        }
    }

    // MARK: - Screen Helpers

    private func targetScreen() -> NSScreen? {
        if let storedID = state.dockAnchor.displayID,
           let matched = NSScreen.screens.first(where: { displayID(for: $0) == storedID }) {
            return matched
        }
        if let intersecting = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) {
            return intersecting
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func displayID(for screen: NSScreen?) -> UInt32? {
        guard let screen else { return nil }
        return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
private final class CapsuleContextMenuHandler: NSObject {
    weak var owner: StudioDrawerPanel?

    @objc func selectEdge(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let edge = CapsuleDockEdge(rawValue: raw) else { return }
        owner?.handleContextMenuEdge(edge)
    }

    @objc func selectPersona(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let persona = StudioCapsulePersona(rawValue: raw) else { return }
        owner?.handleContextMenuPersona(persona)
    }

    @objc func selectMaterial(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let material = StudioCapsuleMaterial(rawValue: raw) else { return }
        owner?.handleContextMenuMaterial(material)
    }

    @objc func toggleAutoTuck(_ sender: NSMenuItem) {
        owner?.handleContextMenuToggleAutoTuck()
    }

    @objc func toggleTuckNow(_ sender: NSMenuItem) {
        owner?.handleContextMenuToggleTuckNow()
    }

    @objc func simulateAlert(_ sender: NSMenuItem) {
        owner?.triggerSimulatedAlertPreview()
    }

    @objc func toggleWormPatrol(_ sender: NSMenuItem) {
        owner?.handleContextMenuToggleWormPatrol()
    }

    @objc func triggerWormEatRound(_ sender: NSMenuItem) {
        owner?.handleContextMenuTriggerWormEatRound()
    }

    @objc func toggleSnakeGame(_ sender: NSMenuItem) {
        owner?.handleContextMenuToggleSnakeGame()
    }

    @objc func openWorkspace(_ sender: NSMenuItem) {
        owner?.handleContextMenuOpenWorkspace()
    }

    @objc func openCapsuleSettings(_ sender: NSMenuItem) {
        owner?.handleContextMenuOpenSettings()
    }
}

struct StudioDrawerRootView: View {
    @Bindable var appState: AppState
    @Bindable var state: StudioDrawerState
    var onToggleMinimize: () -> Void
    var onHeaderDragChanged: (CGSize) -> Void
    var onHeaderDragEnded: () -> Void
    var onRelayoutCollapsed: () -> Void
    var onToggleWorkspace: () -> Void
    var onVisitAlert: (ObservationEvent) -> Void
    var onMarkAlertRead: (ObservationEvent) -> Void
    var onAlertHoverChanged: (Bool) -> Void
    var onWormClick: () -> Void
    var onStopSnakeGame: () -> Void
    var onBuildContextMenu: @MainActor @Sendable () -> NSMenu
    enum Surface { case capsule, workspace }
    var surface: Surface = .workspace

    private var isDark: Bool { ThemeManager.shared.effectiveAppKitIsDark }
    private var paper: BrushedReelTokens.Palette { isDark ? BrushedReelTokens.dark : BrushedReelTokens.light }

    var body: some View {
        Group {
            if surface == .capsule {
                StudioTopPillView(
                    appState: appState,
                    state: state,
                    onHeaderDragChanged: onHeaderDragChanged,
                    onHeaderDragEnded: onHeaderDragEnded,
                    onToggleWorkspace: onToggleWorkspace,
                    onVisitAlert: onVisitAlert,
                    onMarkAlertRead: onMarkAlertRead,
                    onAlertHoverChanged: onAlertHoverChanged,
                    onWormClick: onWormClick,
                    onStopSnakeGame: onStopSnakeGame,
                    onBuildContextMenu: onBuildContextMenu
                )
                .onChange(of: appState.totalUnreadCapsuleCount) { onRelayoutCollapsed() }
            } else {
                BotCompactList(host: appState, collapse: onToggleMinimize)
                    .background(BrushedReelBackdrop(isDark: isDark))
                    .clipShape(RoundedRectangle(cornerRadius: BrushedReelTokens.panelRadius))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(paper.ink)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
    }
}
