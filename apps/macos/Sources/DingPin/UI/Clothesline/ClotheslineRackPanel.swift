import AppKit
import CoreImage
import CoreVideo
import DingPinCore
import IOSurface
import QuartzCore
import SwiftUI

public enum ClotheslineBotBadge: Equatable, Sendable {
    case none
    case watching
    case listening
    case paused
}

public struct ClotheslinePinItem: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let appName: String
    public let bundleID: String
    public let unreadAlertCount: Int
    public let isFrozen: Bool
    public let isPrivacyMasked: Bool
    public let controller: CaptureStreamController
    public let sourcePID: Int32?
    var activity = ""
    var analyzing = false
    var summary = ""
    public fileprivate(set) var isAlertHighlighted: Bool
    public let customT: Double?
    public let botRunID: UUID?
    public let botBadge: ClotheslineBotBadge
    public let isObservationOnly: Bool

    public init(
        id: UUID,
        title: String,
        appName: String,
        bundleID: String,
        unreadAlertCount: Int,
        isFrozen: Bool,
        isPrivacyMasked: Bool,
        controller: CaptureStreamController,
        sourcePID: Int32?,
        isAlertHighlighted: Bool,
        activity: String = "", analyzing: Bool = false, summary: String = "",
        customT: Double? = nil,
        botRunID: UUID? = nil,
        botBadge: ClotheslineBotBadge = .none,
        isObservationOnly: Bool = false
    ) {
        self.id = id
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
        self.unreadAlertCount = unreadAlertCount
        self.isFrozen = isFrozen
        self.isPrivacyMasked = isPrivacyMasked
        self.controller = controller
        self.sourcePID = sourcePID
        self.isAlertHighlighted = isAlertHighlighted
        self.activity = activity
        self.analyzing = analyzing
        self.summary = summary
        self.customT = customT
        self.botRunID = botRunID
        self.botBadge = botBadge
        self.isObservationOnly = isObservationOnly
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.appName == rhs.appName
            && lhs.bundleID == rhs.bundleID && lhs.unreadAlertCount == rhs.unreadAlertCount
            && lhs.isFrozen == rhs.isFrozen && lhs.isPrivacyMasked == rhs.isPrivacyMasked
            && lhs.controller === rhs.controller && lhs.sourcePID == rhs.sourcePID
            && lhs.isAlertHighlighted == rhs.isAlertHighlighted && lhs.customT == rhs.customT
            && lhs.activity == rhs.activity && lhs.analyzing == rhs.analyzing && lhs.summary == rhs.summary
            && lhs.botRunID == rhs.botRunID && lhs.botBadge == rhs.botBadge
            && lhs.isObservationOnly == rhs.isObservationOnly
    }

    /// Live frames are drawn by IOSurface layers, so only layout-facing state should rebuild cards.
    public func hasSameClotheslinePresentation(as other: ClotheslinePinItem) -> Bool {
        id == other.id && title == other.title && appName == other.appName
            && bundleID == other.bundleID && unreadAlertCount == other.unreadAlertCount
            && isFrozen == other.isFrozen && isPrivacyMasked == other.isPrivacyMasked && controller === other.controller
            && sourcePID == other.sourcePID && isAlertHighlighted == other.isAlertHighlighted
            && activity == other.activity && analyzing == other.analyzing && summary == other.summary
            && customT == other.customT && botRunID == other.botRunID && botBadge == other.botBadge
            && isObservationOnly == other.isObservationOnly
    }
}

private extension Array where Element == ClotheslinePinItem {
    func areVisuallyEquivalent(to other: [ClotheslinePinItem]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { $0.hasSameClotheslinePresentation(as: $1) }
    }
}

@Observable
@MainActor
final class ClotheslineRackModel {
    var items: [ClotheslinePinItem] = []
    var page = 0
    var capacity = 5
    var pointer: CGPoint?
    var pageItems: [ClotheslinePinItem] { Array(items.dropFirst(page * capacity).prefix(capacity)) }
    var rowCount: Int { max(1, pageItems.count + (items.count > capacity ? 1 : 0)) }
    var rowHeight: CGFloat { BrushedReelTokens.touchSize }
    var rowWidth: CGFloat { rowHeight + 8 }
    var rowCenterX: CGFloat { panelFrame.width - rowWidth / 2 }
    var firstRowY: CGFloat { (panelFrame.height - CGFloat(rowCount - 1) * rowHeight) / 2 }
    var panelFrame: CGRect = .zero
    var isVisible: Bool = false
    var isHovered: Bool = false
    var highlightedDropHint: Bool = false
    var hoveredPinID: UUID?
    var gesturePinID: UUID?
    var dragStartCardFrame: CGRect?
    var pullPreviewPinID: UUID?
    var cancelledGestureID: UUID?
    var arrivingPinIDs: Set<UUID> = []
    var studioSelectedPinID: UUID?
    var studioReferencePinIDs: Set<UUID> = []
    var studioHighlightedPinID: UUID?
    var wormReactions: [UUID: WormAppReaction] = [:]
    var wormSuperFruitPinID: UUID?
}

/// The persisted clothesline membership now drives a right-edge window island.
@MainActor
public final class ClotheslineRackController: NSObject {
    let model = ClotheslineRackModel()

    private var rackPanel: ClotheslineFloatingPanel?

    private var alertPeekTask: Task<Void, Never>?

    private var lastItems: [ClotheslinePinItem] = []
    private var capsuleFrame: CGRect?
    private let pointerMonitor = DesktopPointerMonitor()
    private var flights: [UUID: ClotheslineTransfer] = [:]
    private var pendingTransfers: [UUID: Task<Void, Never>] = [:]
    private var pullPreview: ClotheslinePullPreviewPanel?
    private var localDragKeyMonitor: Any?
    private var globalDragKeyMonitor: Any?
    private var stealthEnabled: Bool = false
    private var activeAlertPinIDs: Set<UUID> = []
    private var isManuallyHiddenByUser: Bool = false
    private var visibilityGeneration: UInt64 = 0
    private let maxConcurrentFlights = 4

    public var onTearOffPin: ((UUID, CGPoint, CGRect?) -> Void)?
    public var onLocatePin: ((UUID) -> Void)?
    public var onClosePin: ((UUID) -> Void)?
    public var onReorderPinPositions: (([UUID: Double]) -> Void)?
    public var onVisibilityChanged: ((Bool) -> Void)?
    public var onSelectStudioPin: ((UUID) -> Void)?
    public var onStudioReferenceChanged: ((UUID, Bool) -> Void)?
    public var onAnalyzeStudioPin: ((UUID) -> Void)?
    public var onDropOnStudioComposer: ((UUID, CGPoint) -> Bool)?
    public var onToggleBotPause: ((UUID) -> Void)?
    public var onFinishBot: ((UUID) -> Void)?
    public var onUserInteractedWithRack: (() -> Void)?

    public func wormTargets() -> [WormAppTarget] {
        guard model.isVisible else { return [] }
        return model.pageItems.compactMap { item in
            guard let frame = cardFrame(for: item.id) else { return nil }
            let title = item.title.isEmpty ? item.appName : item.title
            return WormAppTarget(
                id: item.id,
                bundleID: item.bundleID,
                title: title,
                screenRect: frame,
                hasUnreadAlert: item.unreadAlertCount > 0,
                isAnalyzing: item.analyzing
            )
        }
    }

    public func applyWormReactions(_ reactions: [UUID: WormAppReaction], superFruitPinID: UUID? = nil) {
        if model.wormReactions != reactions {
            model.wormReactions = reactions
        }
        if model.wormSuperFruitPinID != superFruitPinID {
            model.wormSuperFruitPinID = superFruitPinID
        }
    }

    public func setStudioSelection(_ pinID: UUID?, references: Set<UUID>) {
        model.studioSelectedPinID = pinID
        model.studioReferencePinIDs = references
    }

    public func setStudioHighlight(_ pinID: UUID?) {
        model.studioHighlightedPinID = pinID
    }

    var hasItems: Bool { !model.items.isEmpty }
    public var isShown: Bool { model.isVisible }
    var toggleTitle: String {
        isShown ? L10n.tr("clothesline.hide", default: "收起侧边栏") : L10n.tr("clothesline.show", default: "展开侧边栏")
    }

    public func updateCapsule(frame: CGRect) {
        capsuleFrame = frame
        relayoutPanelFrames()
    }

    public func constrainedCapsuleFrame(_ proposed: CGRect) -> CGRect {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: proposed.midX, y: proposed.midY)) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let centerX = min(max(proposed.midX, visible.minX + proposed.width * 0.5 + 8), visible.maxX - proposed.width * 0.5 - 8)
        let top = min(max(proposed.maxY, visible.minY + 180), visible.maxY)
        return CGRect(x: centerX - proposed.width * 0.5, y: top - proposed.height, width: proposed.width, height: proposed.height)
    }

    private var screenBounds: CGRect {
        let anchor = capsuleFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    public func hangPosition(forScreenY y: CGFloat) -> Double {
        let frame = model.panelFrame
        return min(0.94, max(0.06, (frame.maxY - y) / max(1, frame.height)))
    }

    public func isIslandDropTarget(_ pointer: CGPoint) -> Bool {
        let bounds = screenBounds
        return bounds.contains(pointer) && pointer.x >= bounds.maxX - 66 && abs(pointer.y - bounds.midY) <= max(160, model.panelFrame.height / 2)
    }

    public func cardFrame(for pinID: UUID) -> CGRect? {
        guard let index = model.pageItems.firstIndex(where: { $0.id == pinID }) else { return nil }
        let y = model.panelFrame.maxY - model.firstRowY - CGFloat(index) * model.rowHeight
        return CGRect(x: model.panelFrame.minX + model.rowCenterX - 22, y: y - 21, width: 44, height: 42)
    }

    public func cancelTransfer(for pinID: UUID) {
        pendingTransfers.removeValue(forKey: pinID)?.cancel()
        flights.removeValue(forKey: pinID)?.close()
        if model.arrivingPinIDs.contains(pinID) { model.arrivingPinIDs.remove(pinID) }
    }

    public func animateTransfer(
        pinID: UUID,
        snapshot: SendablePixelBuffer?,
        from: CGRect?,
        to: CGRect?
    ) {
        let startFrame = flights[pinID]?.currentFrame ?? from
        cancelTransfer(for: pinID)
        guard !ThemeManager.shouldReduceMotion, let startFrame, let destination = to else { return }
        let title = lastItems.first(where: { $0.id == pinID })?.title ?? "Tally"
        model.arrivingPinIDs.insert(pinID)
        pendingTransfers[pinID] = Task { @MainActor [weak self] in
            do {
                guard let self else { return }
                while self.flights.count >= self.maxConcurrentFlights {
                    try await Task.sleep(for: .milliseconds(40))
                }
                try Task.checkCancellation()
                self.pendingTransfers.removeValue(forKey: pinID)
                guard !ThemeManager.shouldReduceMotion,
                      let flight = ClotheslineTransfer(snapshot: snapshot, title: title, from: startFrame, to: destination,
                                                       stealthEnabled: self.stealthEnabled) else {
                    self.model.arrivingPinIDs.remove(pinID)
                    return
                }
                self.flights[pinID] = flight
                flight.start { [weak self, weak flight] in
                    guard let self, let flight, self.flights[pinID] === flight else { return }
                    withAnimation(ThemeManager.shouldReduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
                        self.cancelTransfer(for: pinID)
                    }
                }
            } catch {
                // A newer action owns the destination and its presentation state after cancellation.
            }
        }
    }

    public func configure(stealthEnabled: Bool) {
        self.stealthEnabled = stealthEnabled
        let sharing: NSWindow.SharingType = stealthEnabled ? .none : .readOnly
        rackPanel?.sharingType = sharing
        pullPreview?.sharingType = sharing
        syncVisibilityAndLayout()
    }

    public func setStealthEnabled(_ enabled: Bool) {
        stealthEnabled = enabled
        let sharing: NSWindow.SharingType = enabled ? .none : .readOnly
        rackPanel?.sharingType = sharing
        pullPreview?.sharingType = sharing
        for flight in flights.values { flight.panel.sharingType = sharing }
    }

    public func updateItems(_ items: [ClotheslinePinItem]) {
        guard !items.areVisuallyEquivalent(to: lastItems) else { return }
        if items.count > lastItems.count {
            isManuallyHiddenByUser = false
        }
        lastItems = items
        syncVisibilityAndLayout()
    }

    public func setDragDropZoneHighlight(_ active: Bool) {
        guard model.highlightedDropHint != active else { return }
        model.highlightedDropHint = active
        syncRackVisibility()
    }

    public func toggleManualReveal() {
        guard hasItems else { return }
        isManuallyHiddenByUser = model.isVisible
        syncRackVisibility()
    }

    public func peekForWatchAlert(pinID: UUID, durationSeconds: Double = 4.5) {
        guard !isManuallyHiddenByUser, let index = model.items.firstIndex(where: { $0.id == pinID }) else { return }
        activeAlertPinIDs = [pinID]
        syncVisibilityAndLayout()
        model.page = index / model.capacity
        revealImmediately()
        alertPeekTask?.cancel()
        alertPeekTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
            guard let self, !Task.isCancelled else { return }
            self.activeAlertPinIDs.remove(pinID)
            self.syncVisibilityAndLayout()
        }
    }

    public func clearAlertHighlight(for pinID: UUID) {
        if activeAlertPinIDs.remove(pinID) != nil {
            syncVisibilityAndLayout()
        }
    }

    public func teardown() {
        stopPullPreview()
        removeDragKeyMonitors()
        pointerMonitor.stop()
        flights.values.forEach { $0.close() }
        flights.removeAll()
        pendingTransfers.values.forEach { $0.cancel() }
        pendingTransfers.removeAll()
        model.arrivingPinIDs.removeAll()
        visibilityGeneration &+= 1
        alertPeekTask?.cancel()
        rackPanel?.orderOut(nil)
        rackPanel?.close()
        rackPanel = nil
    }

    // MARK: - Private Reveal & Layout

    private func revealImmediately() {
        visibilityGeneration &+= 1
        ensureRackPanel()
        relayoutPanelFrames()

        let wasAlreadyVisible = model.isVisible && (rackPanel?.isVisible == true) && (rackPanel?.alphaValue ?? 0) > 0.95
        model.isVisible = true
        guard let rackPanel else { return }

        startPointerTracking()
        syncInteractiveHitRects()
        rackPanel.orderFrontRegardless()
        if ThemeManager.shouldReduceMotion || wasAlreadyVisible {
            rackPanel.alphaValue = 1.0
        } else {
            rackPanel.alphaValue = 0.0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                rackPanel.animator().alphaValue = 1.0
            }
        }
    }

    private func hideImmediately() {
        guard model.gesturePinID == nil, rackPanel?.pressedCardID == nil else { return }
        model.isVisible = false
        model.isHovered = false
        model.hoveredPinID = nil
        model.pointer = nil
        pointerMonitor.stop()

        guard let rackPanel else { return }
        guard rackPanel.isVisible else {
            rackPanel.alphaValue = 0.0
            return
        }

        visibilityGeneration &+= 1
        let gen = visibilityGeneration
        if ThemeManager.shouldReduceMotion {
            rackPanel.alphaValue = 0.0
            rackPanel.orderOut(nil)
        } else {
            // Opacity-only fade (never animator().setFrame on click-through borderless NSPanel!)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                rackPanel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.visibilityGeneration == gen,
                          !self.model.isVisible else { return }
                    self.rackPanel?.orderOut(nil)
                }
            })
        }
    }

    private func syncVisibilityAndLayout() {
        let decoratedItems = lastItems.map { item in
            var decorated = item
            decorated.isAlertHighlighted = item.isAlertHighlighted || activeAlertPinIDs.contains(item.id)
            return decorated
        }
        let count = Double(decoratedItems.count)
        let sorted = decoratedItems.enumerated().sorted { a, b in
            let left = a.element.customT ?? (Double(a.offset) + 0.5) / count
            let right = b.element.customT ?? (Double(b.offset) + 0.5) / count
            return left < right
        }.map(\.element)
        if model.items != sorted { model.items = sorted }
        relayoutPanelFrames()
        syncInteractiveHitRects()

        syncRackVisibility()
    }

    private func syncRackVisibility() {
        let visible = model.highlightedDropHint || (hasItems && !isManuallyHiddenByUser)
        guard visible != model.isVisible else { return }
        if visible { revealImmediately() } else { hideImmediately() }
        if model.isVisible == visible { onVisibilityChanged?(visible) }
    }

    private func relayoutPanelFrames() {
        let visible = screenBounds
        model.capacity = min(5, max(1, Int((visible.height - 124) / model.rowHeight) - 1))
        model.page = min(model.page, max(0, model.items.count - 1) / model.capacity)
        let height = min(visible.height, CGFloat(model.rowCount) * model.rowHeight + 124)
        let frame = CGRect(x: visible.maxX - 320, y: visible.midY - height / 2, width: 320, height: height)
        guard frame != model.panelFrame else { return }
        model.panelFrame = frame
        rackPanel?.setFrame(frame, display: false)
        syncInteractiveHitRects()
    }

    private func startPointerTracking() {
        guard model.isVisible else { return }
        pointerMonitor.start { [weak self] in self?.syncPointer() }
    }

    private func syncPointer() {
        guard model.isVisible, let panel = rackPanel else { return }
        let pointer = NSEvent.mouseLocation
        let grabbedCard = model.gesturePinID ?? panel.pressedCardID
        if grabbedCard == nil && !model.isHovered && panel.ignoresMouseEvents && !panel.frame.contains(pointer) { return }
        let cardID = grabbedCard ?? panel.card(at: pointer)
        let hovering = panel.containsInteractiveScreenPoint(pointer)
        let ignoreMouse = grabbedCard == nil && !hovering
        if panel.ignoresMouseEvents != ignoreMouse { panel.ignoresMouseEvents = ignoreMouse }
        let local = hovering ? CGPoint(x: pointer.x - panel.frame.minX, y: panel.frame.maxY - pointer.y) : nil
        if model.pointer != local { model.pointer = local }
        if model.hoveredPinID != cardID {
            model.hoveredPinID = cardID
        }
        if model.isHovered != hovering {
            model.isHovered = hovering
            if hovering {
                onUserInteractedWithRack?()
            } else {
                syncRackVisibility()
            }
        }
    }

    private func setDraggedCard(_ id: UUID?) {
        guard model.gesturePinID != id else { return }
        model.dragStartCardFrame = id.flatMap { cardFrame(for: $0) }
        model.cancelledGestureID = nil
        model.gesturePinID = id
        if id != nil {
            onUserInteractedWithRack?()
            localDragKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                MainActor.assumeIsolated { self?.cancelCardDrag() }
                return nil
            }
            globalDragKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                MainActor.assumeIsolated { self?.cancelCardDrag() }
            }
        } else {
            removeDragKeyMonitors()
            stopPullPreview()
            syncRackVisibility()
        }
        syncPointer()
    }

    private func removeDragKeyMonitors() {
        if let localDragKeyMonitor { NSEvent.removeMonitor(localDragKeyMonitor) }
        if let globalDragKeyMonitor { NSEvent.removeMonitor(globalDragKeyMonitor) }
        localDragKeyMonitor = nil
        globalDragKeyMonitor = nil
    }

    private func cancelCardDrag() {
        model.cancelledGestureID = model.gesturePinID
        stopPullPreview()
    }

    private func stopPullPreview() {
        pullPreview?.close()
        pullPreview = nil
        model.pullPreviewPinID = nil
    }

    private func updateCardDrag(_ pinID: UUID, translation: CGSize, takingOff: Bool) -> Bool {
        guard model.gesturePinID == pinID, model.cancelledGestureID != pinID else { return false }
        guard takingOff, let start = model.dragStartCardFrame else {
            if pullPreview != nil { stopPullPreview() }
            return false
        }

        let frame = start.insetBy(dx: -49, dy: -22).offsetBy(dx: translation.width, dy: -translation.height)
        if let pullPreview {
            pullPreview.setFrameOrigin(frame.origin)
        } else if let item = model.items.first(where: { $0.id == pinID }) {
            let preview = ClotheslinePullPreviewPanel(frame: frame, item: item, stealthEnabled: stealthEnabled)
            preview.orderFrontRegardless()
            pullPreview = preview
            model.pullPreviewPinID = pinID
        }
        return pullPreview != nil
    }

    private func syncInteractiveHitRects() {
        guard let rackPanel else { return }
        let frame = model.panelFrame
        let cards = model.pageItems.compactMap { item -> (UUID, CGRect)? in
            guard let slot = cardFrame(for: item.id) else { return nil }
            return (item.id, CGRect(x: frame.width - model.rowWidth, y: slot.midY - frame.minY - model.rowHeight / 2,
                                    width: model.rowWidth, height: model.rowHeight))
        }
        var rects = cards.map(\.1)
        if model.items.count > model.capacity {
            rects.append(CGRect(x: frame.width - model.rowWidth, y: model.firstRowY - model.rowHeight / 2,
                                width: model.rowWidth, height: model.rowHeight))
        }
        rackPanel.updateInteractiveRects(rects, cards: cards)
        syncPointer()
    }

    private func ensureRackPanel() {
        guard rackPanel == nil else { return }
        let rootView = ClotheslineRackRootView(
            model: model,
            onCardDrag: { [weak self] id in
                self?.setDraggedCard(id)
            },
            onDragChanged: { [weak self] pinID, translation, takingOff in
                self?.updateCardDrag(pinID, translation: translation, takingOff: takingOff) ?? false
            },
            onSlideEnded: { [weak self] id, deltaY in
                guard let self, let index = model.items.firstIndex(where: { $0.id == id }) else { return }
                var list = model.items
                let destination = min(max(0, index + Int((deltaY / model.rowHeight).rounded())), list.count - 1)
                guard destination != index else { return }
                list.insert(list.remove(at: index), at: destination)
                onReorderPinPositions?(Dictionary(uniqueKeysWithValues: list.enumerated().map {
                    ($0.element.id, 0.06 + 0.88 * Double($0.offset) / Double(max(1, list.count - 1)))
                }))
            },
            onTearOffPin: { [weak self] pinID, location, offset in
                guard let self, let card = self.cardFrame(for: pinID) else { return }
                let release = location.map { _ in NSEvent.mouseLocation }
                if let release, self.onDropOnStudioComposer?(pinID, release) == true { return }
                let from = self.pullPreview?.frame ?? card.offsetBy(dx: offset.width, dy: -offset.height)
                self.onTearOffPin?(pinID, release ?? CGPoint(x: card.midX, y: card.midY),
                                   from)
            },
            onLocatePin: { [weak self] pinID in
                self?.onUserInteractedWithRack?()
                self?.onLocatePin?(pinID)
            },
            onClosePin: { [weak self] pinID in
                self?.onClosePin?(pinID)
            },
            onHideSidebar: { [weak self] in self?.toggleManualReveal() },
            onOverflowTapped: { [weak self] in
                guard let self else { return }
                model.page = (model.page + 1) % max(1, (model.items.count + model.capacity - 1) / model.capacity)
                relayoutPanelFrames()
                syncInteractiveHitRects()
            },
            onSelectStudioPin: { [weak self] in self?.onSelectStudioPin?($0) },
            onStudioReferenceChanged: { [weak self] in self?.onStudioReferenceChanged?($0, $1) },
            onAnalyzeStudioPin: { [weak self] in self?.onAnalyzeStudioPin?($0) },
            onToggleBotPause: { [weak self] in self?.onToggleBotPause?($0) },
            onFinishBot: { [weak self] in self?.onFinishBot?($0) }
        )
        let hosting = FirstMouseHostingView(rootView: rootView, sizingOptions: [])
        let panel = ClotheslineFloatingPanel(
            contentRect: model.panelFrame,
            hostingView: hosting,
            stealthEnabled: stealthEnabled
        )
        panel.onPointerMoved = { [weak self] in self?.syncPointer() }
        panel.onCardPressChanged = { [weak self] pressed in
            self?.syncPointer()
            if !pressed { self?.syncRackVisibility() }
        }
        rackPanel = panel
    }
}

// MARK: - Layer-only window transfers

/// Keeps the grabbed card under the pointer beyond the bounds of the rack's panel.
@MainActor
private final class ClotheslinePullPreviewPanel: NSPanel {
    init(frame: CGRect, item: ClotheslinePinItem, stealthEnabled: Bool) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        sharingType = stealthEnabled ? .none : .readOnly
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let bounds = CGRect(origin: .zero, size: frame.size)
        let preview = ClotheslineLiveSurfaceNSView(frame: bounds)
        preview.layer?.cornerRadius = 13
        preview.layer?.borderColor = NSColor.controlAccentColor.cgColor
        preview.layer?.borderWidth = 1.5
        if !item.isPrivacyMasked, let snapshot = item.controller.snapshotLatestPixelBuffer() {
            preview.render(snapshot)
        } else if let icon = AppIconCache.shared.icon(pid: item.sourcePID, bundleID: item.bundleID) {
            let imageView = NSImageView(frame: CGRect(x: bounds.midX - 12, y: bounds.midY - 7, width: 24, height: 24))
            imageView.image = icon
            preview.addSubview(imageView)
        }
        let label = NSTextField(labelWithString: "松手在桌面预览")
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.backgroundColor = NSColor.black.withAlphaComponent(0.72)
        label.drawsBackground = true
        label.alignment = .center
        label.frame = CGRect(x: 1, y: 1, width: bounds.width - 2, height: 17)
        preview.addSubview(label)
        contentView = preview
    }
}

@MainActor
private final class ClotheslineTransfer {
    let panel: NSPanel
    private let layer = CALayer()
    private let snapshot: SendablePixelBuffer?
    private let from: CGRect
    private let to: CGRect

    init?(snapshot: SendablePixelBuffer?, title: String, from: CGRect, to: CGRect, stealthEnabled: Bool) {
        let travelFrame = from.union(to)
        // Separate displays can use different backing scales. Let the real destination appear directly.
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(travelFrame) }) else { return nil }
        self.snapshot = snapshot
        self.from = from
        self.to = to
        let frame = travelFrame.insetBy(dx: -4, dy: -16).intersection(screen.frame)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = stealthEnabled ? .none : .readOnly
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        layer.frame = from.offsetBy(dx: -frame.minX, dy: -frame.minY)
        if let snapshot, let surface = CVPixelBufferGetIOSurface(snapshot.buffer)?.takeUnretainedValue() {
            layer.contents = unsafeBitCast(surface, to: IOSurface.self)
        } else {
            layer.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
            layer.borderColor = NSColor(white: 0.6, alpha: 0.7).cgColor
            layer.borderWidth = 1
            let label = CATextLayer()
            label.string = title
            label.fontSize = 11
            label.foregroundColor = NSColor(white: 0.9, alpha: 1).cgColor
            label.alignmentMode = .center
            label.truncationMode = .end
            label.contentsScale = screen.backingScaleFactor
            label.frame = CGRect(x: 6, y: max(0, from.height * 0.5 - 8), width: max(0, from.width - 12), height: 16)
            layer.addSublayer(label)
        }
        layer.contentsGravity = .resizeAspectFill
        layer.contentsScale = screen.backingScaleFactor
        layer.cornerRadius = 8
        layer.masksToBounds = true
        view.layer?.addSublayer(layer)
    }

    var currentFrame: CGRect {
        (layer.presentation() ?? layer).frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
    }

    func start(completion: @escaping @MainActor () -> Void) {
        let end = to.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        let start = from.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.midX, y: start.midY))
        path.addQuadCurve(to: CGPoint(x: end.midX, y: end.midY),
                          control: CGPoint(x: (start.midX + end.midX) * 0.5, y: (start.midY + end.midY) * 0.5 + 18))
        let position = CAKeyframeAnimation(keyPath: "position")
        position.path = path
        let bounds = CABasicAnimation(keyPath: "bounds")
        bounds.fromValue = CGRect(origin: .zero, size: start.size)
        bounds.toValue = CGRect(origin: .zero, size: end.size)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.68, 1]
        let animation = CAAnimationGroup()
        animation.duration = 0.36
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        for child in [position, bounds, fade] { child.duration = animation.duration }
        animation.animations = [position, bounds, fade]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            Task { @MainActor in completion() }
        }
        layer.frame = end
        layer.opacity = 0
        layer.add(animation, forKey: "clotheslineTransfer")
        panel.orderFrontRegardless()
        CATransaction.commit()
    }

    func close() {
        layer.removeAllAnimations()
        panel.close()
    }
}

// MARK: - AppKit Panels (Safe Lifecycle + Click-Through Empty Space)

@MainActor
private final class ClotheslineClickThroughRootView: NSView {
    var interactiveRects: [CGRect] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hitTarget = interactiveRects.contains { $0.contains(point) }
        guard hitTarget else { return nil }
        return super.hitTest(point)
    }
}

@MainActor
private final class ClotheslineFloatingPanel: NSPanel {
    var onPointerMoved: (() -> Void)?
    var onCardPressChanged: ((Bool) -> Void)?
    private(set) var pressedCardID: UUID?
    private var tracking: NSTrackingArea?
    private var cards: [(UUID, CGRect)] = []
    private let clickThroughRoot: ClotheslineClickThroughRootView

    init<Content: View>(
        contentRect: CGRect,
        hostingView: FirstMouseHostingView<Content>,
        stealthEnabled: Bool
    ) {
        let root = ClotheslineClickThroughRootView(frame: CGRect(origin: .zero, size: contentRect.size))
        root.wantsLayer = true
        self.clickThroughRoot = root
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        sharingType = stealthEnabled ? .none : .readOnly
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: root.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        contentView = root
        installTracking()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            pressedCardID = card(at: convertPoint(toScreen: event.locationInWindow))
            if pressedCardID != nil { onCardPressChanged?(true) }
        }
        super.sendEvent(event)
        if event.type == .leftMouseUp, pressedCardID != nil {
            pressedCardID = nil
            onCardPressChanged?(false)
        }
    }

    func updateInteractiveRects(_ rects: [CGRect], cards: [(UUID, CGRect)]) {
        clickThroughRoot.interactiveRects = rects
        self.cards = cards
    }

    func card(at screenPoint: CGPoint) -> UUID? {
        let local = convertPoint(fromScreen: screenPoint)
        return cards.reversed().first { $0.1.contains(local) }?.0
    }

    func containsInteractiveScreenPoint(_ screenPt: CGPoint) -> Bool {
        let local = CGPoint(x: screenPt.x - frame.minX, y: screenPt.y - frame.minY)
        return clickThroughRoot.interactiveRects.contains { $0.insetBy(dx: -8, dy: -8).contains(local) }
    }

    private func installTracking() {
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        clickThroughRoot.addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerMoved?()
    }

    override func mouseMoved(with event: NSEvent) { onPointerMoved?() }

    override func mouseExited(with event: NSEvent) {
        onPointerMoved?()
    }
}

// MARK: - Zero-Copy Live IOSurface Preview View

@MainActor
final class ClotheslineLiveSurfaceNSView: NSView {
    private let videoLayer = CALayer()
    private let consumerID = UUID()
    private weak var boundController: CaptureStreamController?
    private var retainedBuffer: SendablePixelBuffer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        videoLayer.contentsGravity = .resizeAspectFill
        videoLayer.isOpaque = true
        videoLayer.backgroundColor = NSColor(calibratedRed: 0.067, green: 0.071, blue: 0.082, alpha: 1.0).cgColor
        videoLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "contents": NSNull(),
            "hidden": NSNull()
        ]
        layer?.addSublayer(videoLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let cid = consumerID
        let ctrl = boundController
        DispatchQueue.main.async {
            ctrl?.removeRenderConsumer(id: cid)
        }
    }

    func unbind() {
        boundController?.removeRenderConsumer(id: consumerID)
        boundController = nil
        retainedBuffer = nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    func bind(to controller: CaptureStreamController) {
        guard boundController !== controller else { return }
        boundController?.removeRenderConsumer(id: consumerID)
        boundController = controller
        let cid = consumerID
        controller.setRenderConsumer(id: cid) { [weak self] frame in
            self?.render(frame)
        }
    }

    fileprivate func render(_ wrapped: SendablePixelBuffer) {
        retainedBuffer = wrapped
        let pb = wrapped.buffer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let surfaceRef = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
            videoLayer.contents = unsafeBitCast(surfaceRef, to: IOSurface.self)
        } else {
            let ci = CIImage(cvPixelBuffer: pb)
            if let cg = SharedCIContext.shared.createCGImage(ci, from: ci.extent) {
                videoLayer.contents = cg
            }
        }
        CATransaction.commit()
    }
}

struct ClotheslineLiveSurfaceView: NSViewRepresentable {
    let controller: CaptureStreamController

    func makeNSView(context: Context) -> ClotheslineLiveSurfaceNSView {
        let view = ClotheslineLiveSurfaceNSView(frame: .zero)
        view.bind(to: controller)
        return view
    }

    func updateNSView(_ nsView: ClotheslineLiveSurfaceNSView, context: Context) {
        nsView.bind(to: controller)
    }

    static func dismantleNSView(_ nsView: ClotheslineLiveSurfaceNSView, coordinator: ()) {
        nsView.unbind()
    }
}

// MARK: - SwiftUI Views (Edge magnetic window island)

private struct ClotheslineRackRootView: View {
    @Bindable var model: ClotheslineRackModel
    let onCardDrag: (UUID?) -> Void
    let onDragChanged: (UUID, CGSize, Bool) -> Bool
    let onSlideEnded: (UUID, CGFloat) -> Void
    let onTearOffPin: (UUID, CGPoint?, CGSize) -> Void
    let onLocatePin: (UUID) -> Void
    let onClosePin: (UUID) -> Void
    let onHideSidebar: () -> Void
    let onOverflowTapped: () -> Void
    let onSelectStudioPin: (UUID) -> Void
    let onStudioReferenceChanged: (UUID, Bool) -> Void
    let onAnalyzeStudioPin: (UUID) -> Void
    let onToggleBotPause: (UUID) -> Void
    let onFinishBot: (UUID) -> Void

    @GestureState private var dragging = false

    var body: some View {
        let frame = model.panelFrame
        let focus = model.hoveredPinID ?? model.studioHighlightedPinID
        ZStack(alignment: .trailing) {
            ForEach(Array(model.pageItems.enumerated()), id: \.element.id) { index, item in
                slot(item, index: index, focused: focus == item.id)
            }
            if model.items.count > model.capacity {
                Button(action: onOverflowTapped) {
                    Image(systemName: "ellipsis").frame(width: 28, height: 28).background(ReelKnob())
                        .frame(width: model.rowWidth, height: model.rowHeight).contentShape(Rectangle())
                }.buttonStyle(.plain).help("下一组窗口")
                    .position(x: model.rowCenterX, y: frame.height - model.firstRowY)
            }
            if model.highlightedDropHint {
                Label("松手放入侧边栏", systemImage: "sidebar.right")
                    .padding(12).background(.black, in: Capsule()).foregroundStyle(.white)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .coordinateSpace(name: "windowIsland")
        .onChange(of: dragging) { _, active in
            if !active && model.gesturePinID != nil { onCardDrag(nil) }
        }
    }

    private func slot(_ item: ClotheslinePinItem, index: Int, focused: Bool) -> some View {
        let y = model.firstRowY + CGFloat(index) * model.rowHeight
        let reference = model.studioReferencePinIDs.contains(item.id)
        let highlighted = model.studioSelectedPinID == item.id || reference
        let x = model.rowCenterX
        let focusIndex = model.pageItems.firstIndex { $0.id == model.hoveredPinID }
        let offset = model.gesturePinID == nil ? index - (focusIndex ?? (index + 10)) : 10
        let magnetic = offset == 0
        let push: CGFloat = abs(offset) == 1 ? CGFloat(offset) * 6 : 0
        let reaction = model.wormReactions[item.id] ?? .none
        let isSuperFruit = model.wormSuperFruitPinID == item.id

        let wormVisual = wormSlotTransform(reaction: reaction, slotLocalX: x, slotLocalY: y)
        let cardOpacity: Double = {
            if model.pullPreviewPinID == item.id || model.arrivingPinIDs.contains(item.id) {
                return 0.15
            }
            return wormVisual.opacity
        }()

        return ZStack {
            if focused && model.gesturePinID == nil {
                VStack(alignment: .leading, spacing: 6) {
                    if !item.isPrivacyMasked {
                        ClotheslineLiveSurfaceView(controller: item.controller)
                            .frame(width: 156, height: 92).clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                    if !item.isPrivacyMasked && !item.summary.isEmpty {
                        Text(item.summary).font(.system(size: 12)).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                    }
                    if item.unreadAlertCount > 0 {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color(red: 0.937, green: 0.267, blue: 0.267))
                                .frame(width: 6, height: 6)
                            Text("有 \(item.unreadAlertCount) 条新提醒 · 单击直达处理")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(red: 0.988, green: 0.647, blue: 0.647))
                                .lineLimit(1)
                        }
                    }
                    HStack(spacing: 5) {
                        if let dotColor = hoverStatusColor(for: item) {
                            Circle().fill(dotColor).frame(width: 6, height: 6)
                        }
                        Text(item.activity.isEmpty ? "待机" : item.activity)
                            .foregroundStyle(.white.opacity(0.78))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    Text(item.title.isEmpty ? item.appName : item.title).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white).lineLimit(1)
                }
                .frame(width: 156).padding(8).background(Color(red: 0.067, green: 0.094, blue: 0.153).opacity(0.95), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .position(x: max(88, x - 142), y: min(model.panelFrame.height - 84, max(84, y)))
                .allowsHitTesting(false)
            }
            if wormVisual.showsGhostSlot {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.14))
                    )
                    .frame(width: 36, height: 36)
                    .position(x: x, y: y)
                    .allowsHitTesting(false)
            }
            Group {
                if let icon = AppIconCache.shared.icon(pid: item.sourcePID, bundleID: item.bundleID) {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else { Image(systemName: "macwindow").frame(width: 28, height: 28).background(ReelKnob()) }
            }
            .frame(width: 28, height: 28)
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.90))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSuperFruit ? Color(red: 0.98, green: 0.76, blue: 0.22)
                            : (wormVisual.flashLanded ? Color(red: 0.20, green: 0.78, blue: 0.35)
                            : (focused ? Color.white : (highlighted ? Color(red: 0.231, green: 0.510, blue: 0.965) : Color.primary.opacity(0.14)))),
                        lineWidth: isSuperFruit || wormVisual.flashLanded ? 1.8 : (focused || highlighted ? 1.5 : 0.75)
                    )
            )
            .overlay(alignment: .topTrailing) {
                if item.unreadAlertCount > 0 {
                    let countText = item.unreadAlertCount > 99 ? "99+" : "\(item.unreadAlertCount)"
                    Text(countText)
                        .font(.system(size: 9.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Color(red: 0.937, green: 0.267, blue: 0.267), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 0.8))
                        .offset(x: 5, y: -5)
                } else if item.botBadge == .listening {
                    Image(systemName: "waveform.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(red: 0.145, green: 0.388, blue: 0.922))
                        .font(.system(size: 14))
                        .offset(x: 4, y: -4)
                } else if item.botBadge == .watching {
                    Image(systemName: "eye.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(red: 0.086, green: 0.639, blue: 0.290))
                        .font(.system(size: 14))
                        .offset(x: 4, y: -4)
                } else if item.botBadge == .paused {
                    Image(systemName: "pause.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.secondary)
                        .font(.system(size: 14))
                        .offset(x: 4, y: -4)
                } else if item.isAlertHighlighted {
                    Circle().fill(Color(red: 0.937, green: 0.267, blue: 0.267)).frame(width: 9, height: 9).offset(x: 3, y: -3)
                } else if reference {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(BrushedReelTokens.light.strip, BrushedReelTokens.light.readout)
                        .offset(x: 3, y: -3)
                }
            }
            .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.2)
            .shadow(color: Color(red: 0.98, green: 0.76, blue: 0.22).opacity(isSuperFruit ? 0.65 : 0), radius: 6)
            .shadow(color: Color(red: 0.231, green: 0.510, blue: 0.965).opacity(item.analyzing || item.isAlertHighlighted ? 0.50 : 0), radius: 5)
            .rotationEffect(.degrees(wormVisual.rotationDegrees))
            .scaleEffect((magnetic ? 1.16 : 1.0) * wormVisual.scale)
            .position(x: x - (magnetic ? 7 : 0) + wormVisual.offsetX, y: y + push + wormVisual.offsetY)
            .animation(ThemeManager.shouldReduceMotion ? nil : .interpolatingSpring(stiffness: 320, damping: 26), value: offset)
            .opacity(cardOpacity)
            .allowsHitTesting(false)
            Color.clear.frame(width: model.rowWidth, height: model.rowHeight).contentShape(Rectangle())
                .contextMenu {
                    if let runID = item.botRunID {
                        Button("打开对话") { onSelectStudioPin(item.id) }
                        Button(item.botBadge == .paused ? "继续关注" : "暂停关注") { onToggleBotPause(runID) }
                        Button("结束关注") { onFinishBot(runID) }
                        Divider()
                        Button("定位原窗") { onLocatePin(item.id) }
                        Button("在桌面预览") { onTearOffPin(item.id, nil, .zero) }
                        Button(L10n.tr("clothesline.hide", default: "收起侧边栏"), action: onHideSidebar)
                        if !item.isObservationOnly {
                            Button("关闭预览", role: .destructive) { onClosePin(item.id) }
                        }
                    } else {
                        Button("在工作台查看") { onSelectStudioPin(item.id) }
                        Divider()
                        Button("定位原窗") { onLocatePin(item.id) }
                        Button("在桌面预览") { onTearOffPin(item.id, nil, .zero) }
                        Button(L10n.tr("clothesline.hide", default: "收起侧边栏"), action: onHideSidebar)
                        Button("关闭预览", role: .destructive) { onClosePin(item.id) }
                    }
                }
                .onTapGesture(count: 2) { onTearOffPin(item.id, nil, .zero) }
                .onTapGesture { onLocatePin(item.id) }
                .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("windowIsland"))
                    .updating($dragging) { _, held, _ in held = true }
                    .onChanged { value in
                        if model.gesturePinID == nil { onCardDrag(item.id) }
                        _ = onDragChanged(item.id, value.translation, value.translation.width < -44)
                    }
                    .onEnded { value in
                        defer { onCardDrag(nil) }
                        guard model.cancelledGestureID != item.id else { return }
                        if value.translation.width < -44 { onTearOffPin(item.id, value.location, value.translation) }
                        else if value.translation.width > 22 && value.translation.width > abs(value.translation.height) { onHideSidebar() }
                        else { onSlideEnded(item.id, value.translation.height) }
                    })
                .help(item.unreadAlertCount > 0
                    ? "单击直达原 App 处理 \(item.unreadAlertCount) 条新提醒 · 右键打开对话 · 双击在桌面预览"
                    : "单击直达原 App · 右键打开对话 · 双击或左拖在桌面预览 · 上下拖动排序 · 右拖收起侧边栏")
                .accessibilityLabel(item.title).accessibilityAddTraits(.isButton)
                .position(x: x, y: y)
        }
    }

    private struct WormSlotVisual {
        let offsetX: CGFloat
        let offsetY: CGFloat
        let scale: CGFloat
        let rotationDegrees: Double
        let opacity: Double
        let showsGhostSlot: Bool
        let flashLanded: Bool
    }

    private func wormSlotTransform(reaction: WormAppReaction, slotLocalX: CGFloat, slotLocalY: CGFloat) -> WormSlotVisual {
        switch reaction {
        case .none:
            return WormSlotVisual(offsetX: 0, offsetY: 0, scale: 1, rotationDegrees: 0, opacity: 1, showsGhostSlot: false, flashLanded: false)

        case let .approaching(intensity):
            let wobble = sin(intensity * .pi * 4.0) * 4.2 * intensity
            return WormSlotVisual(
                offsetX: -3.5 * CGFloat(intensity),
                offsetY: 0,
                scale: 1.0 + 0.04 * CGFloat(intensity),
                rotationDegrees: wobble,
                opacity: 1,
                showsGhostSlot: false,
                flashLanded: false
            )

        case let .beingEaten(progress, mouthPoint):
            let slotScreenX = model.panelFrame.minX + slotLocalX
            let slotScreenY = model.panelFrame.maxY - slotLocalY
            let dx = (mouthPoint.x - slotScreenX) * CGFloat(progress * 0.88)
            let dy = (slotScreenY - mouthPoint.y) * CGFloat(progress * 0.88)
            return WormSlotVisual(
                offsetX: dx,
                offsetY: dy,
                scale: max(0.18, 1.0 - CGFloat(progress * 0.78)),
                rotationDegrees: progress * 16.0,
                opacity: max(0.0, 1.0 - progress * 0.92),
                showsGhostSlot: progress > 0.25,
                flashLanded: false
            )

        case .insideBelly:
            return WormSlotVisual(offsetX: 0, offsetY: 0, scale: 0.5, rotationDegrees: 0, opacity: 0, showsGhostSlot: true, flashLanded: false)

        case let .poppingOut(progress, _, _):
            if progress < 0.72 {
                return WormSlotVisual(offsetX: 0, offsetY: 0, scale: 0.5, rotationDegrees: 0, opacity: 0, showsGhostSlot: true, flashLanded: false)
            }
            let u = (progress - 0.72) / 0.28
            let bounce = 1.0 + 0.22 * sin(u * .pi)
            return WormSlotVisual(offsetX: 0, offsetY: 0, scale: CGFloat(bounce), rotationDegrees: 0, opacity: 1, showsGhostSlot: false, flashLanded: true)
        }
    }

    private func hoverStatusColor(for item: ClotheslinePinItem) -> Color? {
        if item.unreadAlertCount > 0 { return Color(red: 0.937, green: 0.267, blue: 0.267) }
        switch item.botBadge {
        case .listening: return Color(red: 0.145, green: 0.388, blue: 0.922)
        case .watching: return Color(red: 0.086, green: 0.639, blue: 0.290)
        case .paused: return .secondary
        case .none: return nil
        }
    }
}
