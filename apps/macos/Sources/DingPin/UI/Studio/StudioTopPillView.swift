import AppKit
import DingPinCore
import SwiftUI

/// Tally Unified 4-State Desktop Capsule (Porcelain Deck Espresso Dark):
/// 0. Idle / Tucked — whisper bar that reveals 3 instant action pills on hover (Agent / Meeting Summary / Live Q&A)
/// 1. Agent Companion — live working indicator & terracotta alert peek card (zero watch-window required)
/// 2. Meeting Summary — unobtrusive REC timer + live level bars + one-tap Highlight + Switch to Live Q&A + Stop & Summarize
/// 3. Live Q&A — stealth screen-share badge + Answer Now / Read Screen / Follow-Up triggers
struct StudioTopPillView: View {
    @Bindable var appState: AppState
    @Bindable var state: StudioDrawerState
    var onHeaderDragChanged: (CGSize) -> Void
    var onHeaderDragEnded: () -> Void
    var onToggleWorkspace: () -> Void
    var onVisitAlert: (ObservationEvent) -> Void
    var onMarkAlertRead: (ObservationEvent) -> Void
    var onAlertHoverChanged: (Bool) -> Void
    var onWormClick: () -> Void
    var onStopSnakeGame: () -> Void
    var onBuildContextMenu: @MainActor @Sendable () -> NSMenu

    @State private var highlightSavedFlash = false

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
            && !appState.isListenActive
            && appState.meetingDetector.pendingMeetingSuggestion == nil
    }

    private var borderStrokeColor: Color {
        if unreadCount > 0 || appState.isMeetingSummaryActive {
            return darkPaper.signal.opacity(0.75)
        }
        if appState.isLiveQAActive {
            return darkPaper.chipSageInk.opacity(0.65)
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
                    bundleID: bundleID(for: event),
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
            } else if !appState.isListenActive,
                      let suggestion = appState.meetingDetector.pendingMeetingSuggestion,
                      let accRect = layout?.accessoryLocalRect {
                meetingSuggestionCard(suggestion)
                    .frame(width: accRect.width, alignment: .leading)
                    .offset(x: accRect.minX, y: accRect.minY)
                    .transition(.opacity)
            } else if state.showsHoverSummary && !appState.isListenActive,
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
            if appState.isLiveQAActive, let coord = appState.standaloneListenCoordinator {
                liveQAPillContent(coord)
            } else if appState.isMeetingSummaryActive, let coord = appState.standaloneListenCoordinator {
                meetingSummaryPillContent(coord)
            } else if isTuckedVisual {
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
                    Text("Tally")
                        .font(.system(size: 12.5, weight: .medium, design: .serif))
                        .foregroundStyle(darkPaper.readout)
                    if appState.isStealthEnabled {
                        Text("隐身")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(darkPaper.chipSageInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(darkPaper.chipSage, in: Capsule())
                    }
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

    private func meetingSummaryPillContent(_ coord: ListenSessionCoordinator) -> some View {
        HStack(spacing: 8) {
            Button {
                appState.openActiveListenDrawer()
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(darkPaper.signal)
                        .frame(width: 7, height: 7)
                    Text("REC \(coord.elapsedClockText)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(darkPaper.readout)
                    levelBars(level: max(coord.windowLevel, coord.micLevel), tint: darkPaper.signal)
                }
            }
            .buttonStyle(.plain)
            .help("展开实时字幕与会议笔记")

            Spacer(minLength: 2)

            Button {
                appState.appendListenHighlightAnchor()
                highlightSavedFlash = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1200))
                    highlightSavedFlash = false
                }
            } label: {
                Text(highlightSavedFlash ? "已标 ✓" : "标重点")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(darkPaper.readout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(darkPaper.stripRaised, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appState.startDualLineListen(modeID: "interview")
            } label: {
                Text("切解答")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(darkPaper.readoutDim)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(darkPaper.stripRaised, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appState.stopAndSummarizeActiveListen()
            } label: {
                Text("结束总结")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(darkPaper.signal, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
    }

    private func liveQAPillContent(_ coord: ListenSessionCoordinator) -> some View {
        HStack(spacing: 7) {
            Button {
                appState.openActiveListenDrawer()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(darkPaper.chipSageInk)
                        .frame(width: 7, height: 7)
                    Text("实时解答")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(darkPaper.readout)
                    if appState.isStealthEnabled {
                        Text("隐身")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(darkPaper.chipSageInk)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(darkPaper.chipSage, in: Capsule())
                    }
                    Text(coord.elapsedClockText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(darkPaper.readoutDim)
                }
            }
            .buttonStyle(.plain)
            .help("展开实时提词面板")

            Spacer(minLength: 2)

            Button {
                appState.triggerActiveLiveQAAction(.answerNow)
            } label: {
                Text("帮我接话")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(darkPaper.strip)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(darkPaper.readout, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appState.triggerActiveLiveQAAction(.explainScreen)
            } label: {
                Text("看屏解惑")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(darkPaper.readout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(darkPaper.stripRaised, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                appState.triggerActiveLiveQAAction(.suggestFollowUp)
            } label: {
                Text("反问")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(darkPaper.readoutDim)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(darkPaper.stripRaised, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
    }

    private func levelBars(level: Float, tint: Color) -> some View {
        let clamped = CGFloat(max(0.15, min(1.0, level * 2.4)))
        return HStack(spacing: 2) {
            Capsule().fill(tint.opacity(0.75)).frame(width: 2, height: max(4, 10 * clamped))
            Capsule().fill(tint).frame(width: 2, height: max(5, 14 * clamped))
            Capsule().fill(tint.opacity(0.85)).frame(width: 2, height: max(4, 11 * clamped))
        }
        .frame(height: 14)
    }

    private var hoverQuickActionBar: some View {
        HStack(spacing: 6) {
            quickPillButton("Agent", symbol: "terminal") {
                onToggleWorkspace()
            }
            quickPillButton("会议总结", symbol: "waveform.and.mic") {
                appState.startDualLineListen(modeID: "meeting")
            }
            quickPillButton("实时解答", symbol: "sparkles", prominent: true) {
                appState.startDualLineListen(modeID: "interview")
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

    private func meetingSuggestionCard(_ suggestion: MeetingQuickStartBanner) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(darkPaper.signal)
                    .frame(width: 7, height: 7)
                Text(suggestion.title)
                    .font(.system(size: 12.5, weight: .semibold, design: .serif))
                    .foregroundStyle(darkPaper.readout)
                    .lineLimit(1)
                Spacer()
                Button {
                    appState.meetingDetector.dismissCurrentSuggestion()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(darkPaper.readoutDim)
                }
                .buttonStyle(.plain)
            }
            if !suggestion.subtitle.isEmpty {
                Text(suggestion.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(darkPaper.readoutDim)
                    .lineLimit(1)
            }
            HStack(spacing: 7) {
                Button("开启会议总结") {
                    appState.startDualLineListen(modeID: "meeting", titleOverride: suggestion.meetingItem?.title)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(darkPaper.strip)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(darkPaper.readout, in: Capsule())

                Button("实时解答") {
                    appState.startDualLineListen(modeID: "interview", titleOverride: suggestion.meetingItem?.title)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(darkPaper.readout)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(darkPaper.stripRaised, in: Capsule())
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(darkPaper.strip, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(darkPaper.signal.opacity(0.5), lineWidth: 0.85)
        )
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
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

    private func bundleID(for event: ObservationEvent) -> String {
        guard let pinID = event.pinID,
              let session = appState.sessions.first(where: { $0.id == pinID }) else { return "" }
        return session.record.source.bundleID
    }
}
