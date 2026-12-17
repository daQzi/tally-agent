import AppKit
import DingPinCore
import SwiftUI

/// 紧凑可贴边的顶部/侧边悬浮胶囊与桌面哨兵伙伴。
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool {
        appState.persisted.studioCapsuleMaterial == .adaptivePlate
            ? ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            : ThemeManager.shared.effectiveAppKitIsDark
    }

    private var paper: BrushedReelTokens.Palette { isDark ? BrushedReelTokens.dark : BrushedReelTokens.light }
    private var unreadCount: Int {
        max(appState.totalUnreadCapsuleCount, state.previewSampleEvent != nil ? 1 : 0)
    }
    private var activeRuns: [BotRun] { appState.bots.runs.filter { !$0.paused } }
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

    private var currentMood: CompanionMood {
        if state.isDragging { return .dragging }
        if unreadCount > 0 { return .alerting }
        if state.isCapsuleHovered { return .happy }
        if state.isTucked && appState.persisted.studioCapsuleAutoTuck { return .sleeping }
        if activeRuns.contains(where: { $0.profile.audio }) { return .listening }
        if !activeRuns.isEmpty { return .watching }
        return .idle
    }

    private var actionTitle: String {
        if unreadCount == 0 { return activeRuns.isEmpty ? "打开工作台" : "正在看 \(activeRuns.count) 件 · 打开工作台" }
        if unreadCount > 1 { return "有 \(unreadCount) 条新提醒 · 点击选择" }
        guard let event = activePeekEvent ?? appState.totalUnreadCapsuleAlerts.first else { return "查看提醒" }
        return appState.canVisitCapsuleAlert(event) ? "返回原窗 · " + event.source : "查看记录 · " + event.source
    }

    private var surfaceForeground: Color {
        switch appState.persisted.studioCapsuleMaterial {
        case .brushedStrip, .frostedGlass:
            return paper.readout
        case .adaptivePlate:
            return isDark ? paper.readout : paper.ink
        }
    }

    private var surfaceBackgroundColor: Color {
        switch appState.persisted.studioCapsuleMaterial {
        case .brushedStrip:
            return paper.strip
        case .frostedGlass:
            return Color.black.opacity(0.62)
        case .adaptivePlate:
            return isDark ? paper.stripRaised : paper.plateTop
        }
    }

    private var borderStrokeColor: Color {
        if unreadCount > 0 { return paper.signal.opacity(0.80) }
        if state.isDragging && state.dragPreviewEdge != nil && state.dragPreviewEdge != .floating {
            return Color.accentColor.opacity(0.85)
        }
        switch appState.persisted.studioCapsuleMaterial {
        case .brushedStrip:
            return Color.white.opacity(0.14)
        case .frostedGlass:
            return Color.white.opacity(0.22)
        case .adaptivePlate:
            return isDark ? Color.white.opacity(0.16) : paper.engraveDark.opacity(0.65)
        }
    }

    private var capsuleOpacity: Double {
        let isIdleResting = unreadCount == 0
            && activeRuns.isEmpty
            && !state.isCapsuleHovered
            && !state.isDragging
            && activePeekEvent == nil
        return isIdleResting ? appState.persisted.studioCapsuleIdleOpacity : 1.0
    }

    private var blinkTaskKey: String {
        let motion = appState.persisted.studioCapsuleMotionLevel.rawValue
        let persona = appState.persisted.studioCapsulePersona.rawValue
        return "\(motion):\(persona):\(state.isTucked):\(state.isDragging)"
    }

    var body: some View {
        Group {
            if state.isWormActive, let wormFrame = state.wormRenderFrame {
                wormBody(wormFrame)
            } else {
                standardCapsuleBody
            }
        }
        .task(id: blinkTaskKey) {
            state.isBlinking = false
            let persona = appState.persisted.studioCapsulePersona
            let motion = appState.persisted.studioCapsuleMotionLevel
            guard motion != .off,
                  !reduceMotion,
                  !ThemeManager.shouldReduceMotion,
                  !state.isTucked,
                  !state.isDragging,
                  persona == .sentryEyes || persona == .edgeCat || persona == .mochi else {
                return
            }
            while !Task.isCancelled {
                let waitSeconds = motion == .lively ? Double.random(in: 4.0...6.4) : Double.random(in: 6.5...9.5)
                do {
                    try await Task.sleep(for: .seconds(waitSeconds))
                    guard !Task.isCancelled else { return }
                    state.isBlinking = true
                    try await Task.sleep(for: .milliseconds(130))
                    state.isBlinking = false
                } catch {
                    state.isBlinking = false
                    return
                }
            }
        }
    }

    @ViewBuilder
    private func wormBody(_ wormFrame: CapsuleWormRenderFrame) -> some View {
        let panel = wormFrame.panelScreenFrame
        let localHit = CGRect(
            x: max(0, wormFrame.wormHitRect.minX - panel.minX),
            y: max(0, panel.maxY - wormFrame.wormHitRect.maxY),
            width: min(panel.width, wormFrame.wormHitRect.width),
            height: min(panel.height, wormFrame.wormHitRect.height)
        )

        ZStack(alignment: .topLeading) {
            CapsuleWormRendererView(
                frame: wormFrame,
                persona: appState.persisted.studioCapsulePersona,
                material: appState.persisted.studioCapsuleMaterial,
                sizePreset: appState.persisted.studioCapsuleSizePreset,
                customAvatar: appState.persisted.studioCapsuleCustomAvatar,
                isDark: isDark,
                isBlinking: state.isBlinking,
                onStopSnakeGame: onStopSnakeGame
            )

            StudioWindowDragArea(
                onChanged: onHeaderDragChanged,
                onEnded: onHeaderDragEnded,
                onClick: {
                    if state.isSnakeGameActive {
                        onWormClick()
                    } else {
                        onWormClick()
                        onToggleWorkspace()
                    }
                },
                onBuildContextMenu: onBuildContextMenu
            )
            .frame(width: max(24, localHit.width), height: max(24, localHit.height))
            .offset(x: localHit.minX, y: localHit.minY)
        }
        .frame(width: panel.width, height: panel.height, alignment: .topLeading)
    }

    private var standardCapsuleBody: some View {
        let layout = state.containerLayout
        let fallbackSize = CapsuleDockGeometry.capsuleSize(
            edge: effectiveEdge,
            sizePreset: appState.persisted.studioCapsuleSizePreset,
            state: unreadCount > 0 ? .unread : (activeRuns.isEmpty ? .resting : .active),
            unreadCount: unreadCount
        )
        let capRect = layout?.capsuleLocalRect ?? CGRect(origin: .zero, size: fallbackSize)

        return ZStack(alignment: .topLeading) {
            capsuleBody(size: capRect.size)
                .offset(x: capRect.minX, y: capRect.minY)

            if let event = activePeekEvent, let accRect = layout?.accessoryLocalRect {
                CapsuleAlertPeekView(
                    event: event,
                    bundleID: bundleID(for: event),
                    unreadCount: unreadCount,
                    edge: effectiveEdge,
                    material: appState.persisted.studioCapsuleMaterial,
                    sizePreset: appState.persisted.studioCapsuleSizePreset,
                    onVisit: { onVisitAlert(event) },
                    onMarkRead: { onMarkAlertRead(event) },
                    onHoverChanged: onAlertHoverChanged
                )
                .offset(x: accRect.minX, y: accRect.minY)
                .transition(.opacity)
            } else if state.showsHoverSummary && state.isCapsuleHovered && state.isMinimized,
                      let accRect = layout?.accessoryLocalRect {
                hoverSummaryPill
                    .frame(maxWidth: accRect.width, alignment: effectiveEdge == .right ? .trailing : .leading)
                    .offset(x: accRect.minX, y: accRect.minY)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .frame(
            width: layout?.panelFrame.width ?? capRect.width,
            height: layout?.panelFrame.height ?? capRect.height,
            alignment: .topLeading
        )
    }

    private func capsuleBody(size: CGSize) -> some View {
        let shape = dockedCapsuleShape(for: effectiveEdge)
        let isTucked = state.isTucked && appState.persisted.studioCapsuleAutoTuck && !state.isCapsuleHovered && unreadCount == 0

        return CapsuleCompanionAvatarView(
            persona: appState.persisted.studioCapsulePersona,
            mood: currentMood,
            edge: effectiveEdge,
            sizePreset: appState.persisted.studioCapsuleSizePreset,
            motionLevel: appState.persisted.studioCapsuleMotionLevel,
            customAvatar: appState.persisted.studioCapsuleCustomAvatar,
            foreground: surfaceForeground,
            surfaceBackground: surfaceBackgroundColor,
            signalColor: paper.signal,
            gazeOffset: state.gazeOffset,
            isBlinking: state.isBlinking,
            isTucked: isTucked,
            activeCount: activeRuns.count,
            unreadCount: unreadCount
        )
        .padding(.horizontal, effectiveEdge.isVerticalSide ? 2 : 6)
        .padding(.vertical, effectiveEdge.isVerticalSide ? 5 : 2)
        .frame(width: size.width, height: size.height)
        .background {
            switch appState.persisted.studioCapsuleMaterial {
            case .brushedStrip:
                shape.fill(paper.strip)
            case .frostedGlass:
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(Color.black.opacity(0.32)))
            case .adaptivePlate:
                shape.fill(isDark ? paper.stripRaised : paper.plateTop)
            }
        }
        .overlay(
            shape.strokeBorder(borderStrokeColor, lineWidth: unreadCount > 0 ? 1.15 : 0.75)
        )
        .shadow(color: .black.opacity(isTucked ? 0.12 : 0.22), radius: isTucked ? 2 : 5, y: 1.5)
        .opacity(capsuleOpacity)
        .contentShape(shape)
        .overlay(
            StudioWindowDragArea(
                onChanged: onHeaderDragChanged,
                onEnded: onHeaderDragEnded,
                onClick: onToggleWorkspace,
                onBuildContextMenu: onBuildContextMenu
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(actionTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(appState.bots.readout)
        .accessibilityHint("轻点查看，按住可拖动贴边，右键打开快捷菜单")
        .accessibilityAction { onToggleWorkspace() }
        .help(actionTitle)
    }

    private var hoverSummaryPill: some View {
        Text(actionTitle)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(surfaceForeground)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                let capsule = Capsule()
                switch appState.persisted.studioCapsuleMaterial {
                case .brushedStrip:
                    capsule.fill(paper.strip)
                case .frostedGlass:
                    capsule.fill(.ultraThinMaterial).overlay(capsule.fill(Color.black.opacity(0.32)))
                case .adaptivePlate:
                    capsule.fill(isDark ? paper.stripRaised : paper.plateTop)
                }
            }
            .overlay(Capsule().strokeBorder(borderStrokeColor, lineWidth: 0.75))
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
    }

    private func dockedCapsuleShape(for edge: CapsuleDockEdge) -> UnevenRoundedRectangle {
        let r: CGFloat = 11
        switch edge {
        case .top:
            return UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: r, bottomTrailingRadius: r, topTrailingRadius: 0, style: .continuous)
        case .left:
            return UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous)
        case .right:
            return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: 0, topTrailingRadius: 0, style: .continuous)
        case .floating:
            return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous)
        }
    }

    private func bundleID(for event: ObservationEvent) -> String {
        if let pinID = event.pinID,
           let sessionBundle = appState.sessions.first(where: { $0.id == pinID })?.record.source.bundleID {
            return sessionBundle
        }
        if let runBundle = appState.bots.runs.first(where: { $0.artifact.pending.contains { $0.id == event.id } })?.bundle {
            return runBundle
        }
        return ""
    }
}
