import CoreGraphics
import DingPinCore
import Foundation
import Observation

@MainActor
@Observable
public final class StudioDrawerState {
    public var isVisible = false
    public var isMinimized = true
    public var dockAnchor: CapsuleDockAnchor = .defaultTopCenter
    public var isCapsuleHovered = false
    public var showsHoverSummary = false
    public var isDragging = false
    public var dragPreviewEdge: CapsuleDockEdge?
    public var isTucked = false
    public var isAlertPeeking = false
    public var activePeekEventID: UUID?
    public var previewSampleEvent: ObservationEvent?
    public var isAlertCardHovered = false
    public var gazeOffset: CGSize = .zero
    public var isBlinking = false
    public var hasSeededInitialAlerts = false
    public var seenAlertEventIDs: Set<UUID> = []
    public var containerLayout: CapsuleContainerLayout?
    public var activePinID: UUID?
    public let fallbackWorkspacePinID = UUID()
    public var wormRenderFrame: CapsuleWormRenderFrame?
    public var isWormActive = false
    public var isSnakeGameActive = false

    public var isDockedTopCenter: Bool {
        dockAnchor.edge == .top && abs(dockAnchor.ratio - 0.5) < 0.03
    }

    func reconcileSources(_ ids: [UUID]) {
        if let activePinID, !ids.contains(activePinID) { self.activePinID = ids.first }
    }
}
