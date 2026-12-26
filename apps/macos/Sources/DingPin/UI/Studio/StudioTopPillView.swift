import AppKit
import DingPinCore
import SwiftUI
import TallySharedUI

/// Tally Agent Desktop Capsule (Porcelain Deck Espresso Dark):
/// Pure Coding Agent Companion — idle whisper bar, live working status, and terracotta alert peek card.
struct StudioTopPillView: View {
    @Bindable var appState: AppState
    @Bindable var state: StudioDrawerState
    var onHeaderDragChanged: (CGSize) -> Void
    var onHeaderDragEnded: () -> Void
    var onToggleWorkspace: () -> Void
    var onVisitAlert: (ObservationEvent) -> Void
    var onMarkAlertRead: (ObservationEvent) -> Void
    var onAlertHoverChanged: (Bool) -> Void
    var onBuildContextMenu: @MainActor @Sendable () -> NSMenu
    var onHideCapsule: () -> Void

    private var darkPaper: BrushedReelTokens.Palette { BrushedReelTokens.dark }
    private var unreadCount: Int {
        max(appState.totalUnreadCapsuleCount, state.previewSampleEvent != nil ? 1 : 0)
    }
    private var runningAgentCount: Int {
        appState.agentHooks.sessions.values.filter { $0.phase == .working }.count
    }
    private var effectiveEdge: CapsuleDockEdge {
        state.isDragging ? .floating : state.dockAnchor.edge
    }

    private var activePeekEvent: ObservationEvent? {
        if let sample = state.previewSampleEvent { return sample }
        guard state.isAlertPeeking else { return nil }
        if let activeID = state.activePeekEventID,
           let matched = appState.totalUnreadCapsuleAlerts.first(where: { $0.id == activeID }) {
            return matched
        }
        return appState.totalUnreadCapsuleAlerts.first
    }

    private var isTuckedVisual: Bool {
        state.isTucked
            && state.dockAnchor.edge != .floating
            && appState.persisted.studioCapsuleAutoTuck
            && !state.isCapsuleHovered
            && unreadCount == 0
    }

    private var isFloatingIdle: Bool {
        state.dockAnchor.edge == .floating
            && state.isMinimized
            && unreadCount == 0
    }

    private var borderStrokeColor: Color {
        if unreadCount > 0 {
            return darkPaper.stateAlert // Flight Deck Alert #E5383B
        }
        if isTuckedVisual {
            return runningAgentCount > 0
                ? darkPaper.stateOk.opacity(0.88)
                : darkPaper.selectedViolet.opacity(0.88) // Flight Deck Violet/Green edge cue
        }
        return darkPaper.stageHairline // Crisp 0.5pt cockpit hairline #3A3A3F
    }

    var body: some View {
        let layout = state.containerLayout
        let fallbackSize = CapsuleDockGeometry.capsuleSize(
            edge: state.dockAnchor.edge,
            sizePreset: appState.persisted.studioCapsuleSizePreset,
            state: unreadCount > 0 ? .unread : .resting,
            unreadCount: unreadCount
        )
        let capRect = layout?.capsuleLocalRect ?? CGRect(origin: .zero, size: fallbackSize)

        ZStack(alignment: .topLeading) {
            capsuleBody(size: capRect.size)
                .offset(x: capRect.minX, y: capRect.minY)

            if let event = activePeekEvent, let accRect = layout?.accessoryLocalRect {
                CapsuleAlertPeekView(
                    event: event,
                    bundleID: "",
                    unreadCount: unreadCount,
                    edge: effectiveEdge,
                    material: .brushedStrip,
                    sizePreset: appState.persisted.studioCapsuleSizePreset,
                    onVisit: { onVisitAlert(event) },
                    onMarkRead: { onMarkAlertRead(event) },
                    onHoverChanged: onAlertHoverChanged
                )
                .offset(x: accRect.minX, y: accRect.minY)
                .transition(.opacity)
            } else if state.showsHoverSummary,
                      let accRect = layout?.accessoryLocalRect {
                hoverStatusBar
                    .frame(width: accRect.width, height: accRect.height)
                    .offset(x: accRect.minX, y: accRect.minY)
                    .transition(.opacity)
            }
        }
        .frame(
            width: layout?.panelFrame.width ?? capRect.width,
            height: layout?.panelFrame.height ?? capRect.height,
            alignment: .topLeading
        )
    }

    @ViewBuilder
    private func capsuleBody(size: CGSize) -> some View {
        let shape = dockedCapsuleShape(for: effectiveEdge)

        Group {
            if isTuckedVisual {
                tuckedWhisperBar
            } else {
                idleOrAgentPillContent(size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(shape.fill(darkPaper.strip))
        .overlay(shape.strokeBorder(borderStrokeColor, lineWidth: unreadCount > 0 ? 1.1 : 0.75))
        .shadow(color: .black.opacity(isTuckedVisual ? 0.14 : 0.28), radius: isTuckedVisual ? 3 : 8, y: 2)
        .opacity(isFloatingIdle ? 0.78 : 1)
        .contentShape(shape)
        .overlay(
            StudioWindowDragArea(
                onChanged: onHeaderDragChanged,
                onEnded: onHeaderDragEnded,
                onClick: onToggleWorkspace,
                onBuildContextMenu: onBuildContextMenu
            )
        )
    }

    private var tuckedWhisperBar: some View {
        let indicatorColor: Color = runningAgentCount > 0
            ? darkPaper.stateOk         // Flight Deck OK #1DB954
            : darkPaper.selectedViolet  // Flight Deck Violet #8E7CF8
        return Capsule()
            .fill(indicatorColor)
            .frame(
                width: effectiveEdge.isVerticalSide ? 3.5 : 18,
                height: effectiveEdge.isVerticalSide ? 18 : 3.5
            )
    }

    private func idleOrAgentPillContent(size: CGSize) -> some View {
        let compact = size.width < 96 || effectiveEdge.isVerticalSide
        let dotColor: Color = unreadCount > 0
            ? darkPaper.stateAlert
            : (runningAgentCount > 0 ? darkPaper.stateOk : darkPaper.readoutDim)
        let activeCount = unreadCount > 0 ? unreadCount : runningAgentCount
        let countText = CapsuleDockGeometry.compactCountBadge(activeCount)

        return Group {
            if effectiveEdge.isVerticalSide {
                VStack(spacing: 3) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5, height: 5)
                    if !countText.isEmpty {
                        Text(countText)
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(darkPaper.readout)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .padding(.horizontal, 1)
            } else {
                HStack(spacing: compact ? 4 : 7) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: compact ? 5 : 7, height: compact ? 5 : 7)

                    if compact {
                        if !countText.isEmpty {
                            Text(countText)
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(darkPaper.readout)
                                .lineLimit(1)
                        } else {
                            Text("T")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(darkPaper.readoutDim)
                        }
                    } else {
                        if unreadCount > 0 {
                            Text("\(countText) 待处理")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(darkPaper.readout)
                            if let first = activePeekEvent ?? appState.totalUnreadCapsuleAlerts.first {
                                Text(first.source)
                                    .font(.system(size: 11))
                                    .foregroundStyle(darkPaper.readoutDim)
                                    .lineLimit(1)
                            }
                        } else if runningAgentCount > 0 {
                            Text("\(countText) 运行中")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(darkPaper.readout)
                                .lineLimit(1)
                        } else {
                            Text("Tally")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(darkPaper.readout)
                        }
                    }
                }
                .padding(.horizontal, compact ? 6 : 10)
            }
        }
    }

    private var hoverStatusBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(unreadCount > 0 ? darkPaper.signal : (runningAgentCount > 0 ? darkPaper.chipSageInk : darkPaper.readoutDim))
                .frame(width: 5, height: 5)
            Text(hoverSummaryText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(darkPaper.readout)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: onHideCapsule) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(darkPaper.readout)
                    .frame(width: 22, height: 22)
                    .background(darkPaper.stripRaised, in: Circle())
            }
            .buttonStyle(.plain)
            .help("隐藏胶囊")
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 30)
        .background(darkPaper.strip, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }

    private var hoverSummaryText: String {
        if unreadCount > 0 {
            return "\(unreadCount) 条待处理"
        }
        if runningAgentCount > 0 {
            return "\(runningAgentCount) 个会话运行中"
        }
        return "Tally Agent · 就绪"
    }

    private func dockedCapsuleShape(for edge: CapsuleDockEdge) -> UnevenRoundedRectangle {
        switch edge {
        case .top:
            return UnevenRoundedRectangle(
                cornerRadii: RectangleCornerRadii(topLeading: 6, bottomLeading: 18, bottomTrailing: 18, topTrailing: 6),
                style: .continuous
            )
        case .left:
            return UnevenRoundedRectangle(
                cornerRadii: RectangleCornerRadii(topLeading: 5, bottomLeading: 5, bottomTrailing: 16, topTrailing: 16),
                style: .continuous
            )
        case .right:
            return UnevenRoundedRectangle(
                cornerRadii: RectangleCornerRadii(topLeading: 16, bottomLeading: 16, bottomTrailing: 5, topTrailing: 5),
                style: .continuous
            )
        case .floating:
            return UnevenRoundedRectangle(
                cornerRadii: RectangleCornerRadii(topLeading: 18, bottomLeading: 18, bottomTrailing: 18, topTrailing: 18),
                style: .continuous
            )
        }
    }
}
