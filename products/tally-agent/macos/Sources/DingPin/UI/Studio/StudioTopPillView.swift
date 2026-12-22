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
            && appState.persisted.studioCapsuleAutoTuck
            && !state.isCapsuleHovered
            && unreadCount == 0
    }

    private var borderStrokeColor: Color {
        if unreadCount > 0 {
            return darkPaper.signal.opacity(0.75)
        }
        return Color.white.opacity(0.14)
    }

    var body: some View {
        let layout = state.containerLayout
        let fallbackSize = CGSize(width: 132, height: 34)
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
                hoverQuickActionBar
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
                idleOrAgentPillContent
            }
        }
        .frame(width: size.width, height: size.height)
        .background(shape.fill(darkPaper.strip))
        .overlay(shape.strokeBorder(borderStrokeColor, lineWidth: unreadCount > 0 ? 1.1 : 0.75))
        .shadow(color: .black.opacity(isTuckedVisual ? 0.14 : 0.28), radius: isTuckedVisual ? 3 : 8, y: 2)
        .contentShape(shape)
        .background(
            StudioWindowDragArea(
                onChanged: onHeaderDragChanged,
                onEnded: onHeaderDragEnded,
                onClick: onToggleWorkspace,
                onBuildContextMenu: onBuildContextMenu
            )
        )
    }

    private var tuckedWhisperBar: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(runningAgentCount > 0 ? darkPaper.chipSageInk : darkPaper.readoutDim.opacity(0.65))
                .frame(width: 5, height: 5)
            if !effectiveEdge.isVerticalSide {
                Text("Tally")
                    .font(.system(size: 10, weight: .medium, design: .serif))
                    .foregroundStyle(darkPaper.readoutDim)
            }
        }
    }

    private var idleOrAgentPillContent: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(
                    unreadCount > 0
                        ? darkPaper.signal
                        : (runningAgentCount > 0 ? darkPaper.chipSageInk : darkPaper.readoutDim)
                )
                .frame(width: 7, height: 7)

            if !effectiveEdge.isVerticalSide {
                if unreadCount > 0 {
                    Text("\(unreadCount) 待处理")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(darkPaper.readout)
                    if let first = activePeekEvent ?? appState.totalUnreadCapsuleAlerts.first {
                        Text(first.source)
                            .font(.system(size: 11))
                            .foregroundStyle(darkPaper.readoutDim)
                            .lineLimit(1)
                    }
                } else if runningAgentCount > 0 {
                    Text("\(runningAgentCount) 个 Agent 运行中")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(darkPaper.readout)
                        .lineLimit(1)
                } else {
                    Text("Tally Agent")
                        .font(.system(size: 12.5, weight: .medium, design: .serif))
                        .foregroundStyle(darkPaper.readout)
                }
            }
        }
        .padding(.horizontal, 10)
        .overlay(
            StudioWindowDragArea(
                onChanged: onHeaderDragChanged,
                onEnded: onHeaderDragEnded,
                onClick: onToggleWorkspace,
                onBuildContextMenu: onBuildContextMenu
            )
        )
    }

    private var hoverQuickActionBar: some View {
        HStack(spacing: 6) {
            quickPillButton("Agent 提醒", symbol: "terminal", prominent: true) {
                onToggleWorkspace()
            }
            quickPillButton("手机远控", symbol: "iphone") {
                appState.openMainHome(section: .phoneRemote)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(darkPaper.strip, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }

    private func quickPillButton(_ title: String, symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(prominent ? darkPaper.strip : darkPaper.readout)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(prominent ? darkPaper.readout : darkPaper.stripRaised, in: Capsule())
        }
        .buttonStyle(.plain)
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
