import AppKit
import DingPinCore
import SwiftUI

public struct EdgeDockCapsuleItem: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let bundleID: String
    public let statusSummary: String
    public let alertSeverity: WatchAlertSeverity?
    public let isWatching: Bool
    public let snapshotCount: Int
    public let unreadAlertCount: Int
    public let alertDetail: String?

    public init(
        id: UUID,
        title: String,
        bundleID: String = "",
        statusSummary: String,
        alertSeverity: WatchAlertSeverity?,
        isWatching: Bool,
        snapshotCount: Int,
        unreadAlertCount: Int = 0,
        alertDetail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.bundleID = bundleID
        self.statusSummary = statusSummary
        self.alertSeverity = alertSeverity
        self.isWatching = isWatching
        self.snapshotCount = snapshotCount
        self.unreadAlertCount = unreadAlertCount
        self.alertDetail = alertDetail
    }
}

@Observable
@MainActor
final class EdgeDockUIModel {
    var items: [EdgeDockCapsuleItem] = []
    var queuedCount: Int = 0
    var side: EdgeDockSide = .right
    var isExpanded: Bool = false
    var isDragging: Bool = false
}

/// Non-activating vertical stack of `216x40pt` readout rows pinned to the screen edge,
/// with vertical drag positioning, cross-edge magnetic snap, and auto-tuck slim handle when idle.
@MainActor
public final class EdgeDockPanelController {
    private var panel: EdgeDockFloatingPanel?
    private let model = EdgeDockUIModel()
    private var currentVerticalRatio: Double = 0.5
    private var isPointerInside = false
    private var collapseTask: Task<Void, Never>?
    nonisolated(unsafe) private var hoverWatchdogTimer: Timer?
    private var pointerOutsideSince: Date?
    private var dragStartMouseLocation: CGPoint?
    private var dragStartOrigin: CGPoint?

    deinit {
        hoverWatchdogTimer?.invalidate()
    }

    public var onPopPin: ((UUID) -> Void)?
    public var onOpenWatchDrawer: ((UUID) -> Void)?
    public var onClosePin: ((UUID) -> Void)?
    public var onPopNextQueued: (() -> Void)?
    public var onLocateSource: ((UUID) -> Void)?
    public var onDockPositionChanged: ((EdgeDockSide, Double) -> Void)?

    public func update(
        items: [EdgeDockCapsuleItem],
        queuedCount: Int,
        side: EdgeDockSide,
        verticalRatio: Double = 0.5,
        stealthEnabled: Bool
    ) {
        model.items = items
        model.queuedCount = queuedCount
        model.side = side
        currentVerticalRatio = min(max(verticalRatio, 0.05), 0.95)

        guard !items.isEmpty else {
            collapseTask?.cancel()
            collapseTask = nil
            stopHoverWatchdog()
            pointerOutsideSince = nil
            isPointerInside = false
            model.isDragging = false
            dragStartMouseLocation = nil
            dragStartOrigin = nil
            panel?.orderOut(nil)
            return
        }

        if panel == nil {
            createPanel(stealthEnabled: stealthEnabled)
        }
        guard let panel else { return }
        panel.sharingType = stealthEnabled ? .none : .readOnly
        recomputeLayout(animated: true)
    }

    public func setStealthEnabled(_ stealth: Bool) {
        panel?.sharingType = stealth ? .none : .readOnly
    }

    public func close() {
        collapseTask?.cancel()
        collapseTask = nil
        stopHoverWatchdog()
        pointerOutsideSince = nil
        panel?.close()
        panel = nil
    }

    private func createPanel(stealthEnabled: Bool) {
        let p = EdgeDockFloatingPanel()
        p.sharingType = stealthEnabled ? .none : .readOnly
        p.onHoverChanged = { [weak self] inside in
            self?.handleHoverChanged(inside)
        }
        let view = EdgeDockView(
            model: model,
            onPopPin: { [weak self] id in self?.onPopPin?(id) },
            onOpenWatchDrawer: { [weak self] id in self?.onOpenWatchDrawer?(id) },
            onClosePin: { [weak self] id in self?.onClosePin?(id) },
            onPopNextQueued: { [weak self] in self?.onPopNextQueued?() },
            onLocateSource: { [weak self] id in self?.onLocateSource?(id) },
            onDragChanged: { [weak self] in self?.handleDragChanged() },
            onDragEnded: { [weak self] in self?.handleDragEnded() }
        )
        p.contentView = FirstMouseHostingView(rootView: view, sizingOptions: [])
        p.updateTracking()
        panel = p
    }

    private func handleHoverChanged(_ inside: Bool) {
        if inside {
            collapseTask?.cancel()
            collapseTask = nil
            pointerOutsideSince = nil
            isPointerInside = true
            if !model.isExpanded {
                recomputeLayout(animated: true)
            }
            startHoverWatchdogIfNeeded()
        } else {
            collapseTask?.cancel()
            collapseTask = nil
            pointerOutsideSince = pointerOutsideSince ?? Date()
            startHoverWatchdogIfNeeded()
        }
    }

    private func startHoverWatchdogIfNeeded() {
        guard hoverWatchdogTimer == nil else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.evaluateHoverWatchdogTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverWatchdogTimer = timer
    }

    private func stopHoverWatchdog() {
        hoverWatchdogTimer?.invalidate()
        hoverWatchdogTimer = nil
    }

    private func evaluateHoverWatchdogTick() {
        guard let panel, model.isExpanded else {
            stopHoverWatchdog()
            pointerOutsideSince = nil
            return
        }
        if model.isDragging {
            pointerOutsideSince = nil
            return
        }
        let mouse = NSEvent.mouseLocation
        if panel.frame.insetBy(dx: -4, dy: -4).contains(mouse) {
            pointerOutsideSince = nil
            return
        }
        let outsideSince = pointerOutsideSince ?? Date()
        pointerOutsideSince = outsideSince
        guard Date().timeIntervalSince(outsideSince) >= 0.18 else { return }

        stopHoverWatchdog()
        pointerOutsideSince = nil
        isPointerInside = false
        recomputeLayout(animated: true)
    }

    private func shouldBeExpanded() -> Bool {
        // Stay stowed as an unobtrusive red-dot notification badge when an alert arrives;
        // expand only on pointer hover or active drag.
        isPointerInside || model.isDragging
    }

    private func currentVisibleFrame(nearMouse: CGPoint? = nil) -> CGRect {
        if let mouse = nearMouse,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return screen.visibleFrame
        }
        if let panel,
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) {
            return screen.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func recomputeLayout(animated: Bool) {
        guard let panel, !model.items.isEmpty else { return }
        let expanded = shouldBeExpanded()
        model.isExpanded = expanded

        let visible = currentVisibleFrame()
        let totalUnread = model.items.reduce(0) { $0 + $1.unreadAlertCount }
        let width: CGFloat
        let height: CGFloat

        if expanded {
            width = 258
            let rowsHeight: CGFloat = model.items.reduce(0) { acc, item in
                let hasActions = item.unreadAlertCount > 0
                return acc + 46 + (hasActions ? 28 : 0)
            }
            let extraHeader: CGFloat = model.queuedCount > 0 ? 32 : 0
            let gripHeight: CGFloat = 20
            height = min(visible.height - 24, rowsHeight + extraHeader + gripHeight + 18)
        } else if totalUnread > 0 {
            width = 46
            let unreadVisibleCount = max(1, min(3, model.items.filter { $0.unreadAlertCount > 0 }.count))
            height = min(visible.height - 40, CGFloat(unreadVisibleCount) * 32 + 24)
        } else {
            width = 22
            height = min(visible.height - 40, max(58, CGFloat(model.items.count) * 20 + 28))
        }

        let x: CGFloat = (model.side == .right) ? (visible.maxX - width - 2) : (visible.minX + 2)
        let availableY = max(0, visible.height - height - 24)
        let y = visible.minY + 12 + CGFloat(currentVerticalRatio) * availableY

        let targetFrame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height.rounded())
        panel.setFrame(targetFrame, display: true, animate: animated)
        panel.updateTracking()
        panel.orderFrontRegardless()
        if expanded && !model.isDragging {
            startHoverWatchdogIfNeeded()
        } else if !expanded {
            stopHoverWatchdog()
            pointerOutsideSince = nil
        }
    }

    private func handleDragChanged() {
        guard let panel else { return }
        let currentMouse = NSEvent.mouseLocation
        if dragStartMouseLocation == nil {
            stopHoverWatchdog()
            pointerOutsideSince = nil
            model.isDragging = true
            if !model.isExpanded {
                recomputeLayout(animated: false)
            }
            dragStartMouseLocation = currentMouse
            dragStartOrigin = panel.frame.origin
            return
        }

        guard let startMouse = dragStartMouseLocation, let startOrigin = dragStartOrigin else { return }
        let dx = currentMouse.x - startMouse.x
        let dy = currentMouse.y - startMouse.y
        let visible = currentVisibleFrame(nearMouse: currentMouse)

        let rawX = startOrigin.x + dx
        let rawY = startOrigin.y + dy
        let clampedX = max(visible.minX + 2, min(visible.maxX - panel.frame.width - 2, rawX))
        let clampedY = max(visible.minY + 12, min(visible.maxY - panel.frame.height - 12, rawY))
        panel.setFrameOrigin(CGPoint(x: clampedX.rounded(), y: clampedY.rounded()))

        let previewSide: EdgeDockSide = (panel.frame.midX < visible.midX) ? .left : .right
        if model.side != previewSide {
            model.side = previewSide
        }
    }

    private func handleDragEnded() {
        guard let panel else { return }
        let currentMouse = NSEvent.mouseLocation
        let visible = currentVisibleFrame(nearMouse: currentMouse)

        let newSide: EdgeDockSide = (panel.frame.midX < visible.midX) ? .left : .right
        let availableY = max(1, visible.height - panel.frame.height - 24)
        let newRatio = Double(min(max((panel.frame.minY - (visible.minY + 12)) / availableY, 0.05), 0.95))

        dragStartMouseLocation = nil
        dragStartOrigin = nil
        model.isDragging = false
        model.side = newSide
        currentVerticalRatio = newRatio

        recomputeLayout(animated: true)
        onDockPositionChanged?(newSide, newRatio)
    }
}

@MainActor
private final class EdgeDockFloatingPanel: NSPanel {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 228, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func updateTracking() {
        guard let contentView else { return }
        if let existing = trackingArea {
            contentView.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: contentView.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        contentView.addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

private struct EdgeDockView: View {
    var model: EdgeDockUIModel
    let onPopPin: (UUID) -> Void
    let onOpenWatchDrawer: (UUID) -> Void
    let onClosePin: (UUID) -> Void
    let onPopNextQueued: () -> Void
    let onLocateSource: (UUID) -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredItemID: UUID?
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        Group {
            if model.isExpanded {
                expandedDockBody
            } else {
                tuckedEdgeHandle
            }
        }
        .animation(reduceMotion ? nil : ThemeManager.snappySpring, value: model.isExpanded)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var tuckedEdgeHandle: some View {
        let isRight = model.side == .right
        let unreadItems = model.items.filter { $0.unreadAlertCount > 0 }
        let totalUnread = unreadItems.reduce(0) { $0 + $1.unreadAlertCount }

        if totalUnread > 0, let primaryUnread = unreadItems.first {
            // IM / WeChat style tucked right-edge notification pill with prominent red badge
            Button {
                onOpenWatchDrawer(primaryUnread.id)
            } label: {
                VStack(spacing: 4) {
                    ZStack(alignment: .topLeading) {
                        Group {
                            if let icon = AppIconCache.shared.icon(pid: nil, bundleID: primaryUnread.bundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                            } else {
                                Image(systemName: "bell.badge.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        MessageRedBadgeView(count: totalUnread)
                            .offset(x: -7, y: -6)
                    }

                    if unreadItems.count > 1 {
                        Text("\(unreadItems.count) 窗")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 7)
                .frame(width: 40)
                .background(palette.capsuleBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(BrushedReelTokens.light.engraveDark, lineWidth: 1.1)
                )
            }
            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isRight ? .trailing : .leading)
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { _ in onDragChanged() }
                    .onEnded { _ in onDragEnded() }
            )
            .help("有 \(totalUnread) 条未读提醒：点击展开处理，悬停查看全部")
        } else {
            let anyWatching = model.items.contains(where: \.isWatching)
            VStack(spacing: 6) {
                BreathingDotView(
                    color: anyWatching ? palette.liveVermilion : palette.capsuleMuted,
                    size: 6,
                    isPulsing: false
                )

                Capsule()
                    .fill(palette.capsuleMuted)
                    .frame(width: 3.5, height: 22)

                if model.items.count > 1 {
                    Text("\(model.items.count)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(width: 16)
            .background(palette.capsuleBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.capsuleRimGradient, lineWidth: 0.85)
            )
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isRight ? .trailing : .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { _ in onDragChanged() }
                    .onEnded { _ in onDragEnded() }
            )
            .help("侧边停靠把手：悬停展开卡片；按住上下拖动调高度或拖过屏幕中线切换左右贴边")
        }
    }

    private var expandedDockBody: some View {
        VStack(alignment: model.side == .right ? .trailing : .leading, spacing: 6) {
            // 顶部细长拖动把手：支持沿屏幕边缘上下拖动及跨左/右边缘磁吸切换
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(palette.capsuleMuted)
                Text("上下拖动，拖过中线换边")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(palette.capsuleInk.opacity(0.76))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(width: 216, height: 18)
            .background(palette.capsuleBackground.opacity(0.92), in: Capsule())
            .overlay(Capsule().strokeBorder(palette.capsuleRimGradient, lineWidth: 0.75))
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { _ in onDragChanged() }
                    .onEnded { _ in onDragEnded() }
            )
            .help("按住此处可沿屏幕侧边上下移动停靠栏，拖到另一侧自动磁吸贴边")

            if model.queuedCount > 0 {
                Button(action: onPopNextQueued) {
                    HStack(spacing: 6) {
                        BreathingDotView(color: .orange, size: 6.5, isPulsing: true)
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                        Text("待处理提醒：\(model.queuedCount)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                    }
                    .frame(width: 216, height: 26)
                    .background(palette.capsuleMuted.opacity(0.24), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.capsuleMuted.opacity(0.65), lineWidth: 0.75))
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("查看下一条提醒")
            }

            ForEach(model.items) { item in
                let isHovered = hoveredItemID == item.id
                let peekOffset: CGFloat = (isHovered && !reduceMotion && !model.isDragging) ? (model.side == .right ? -6 : 6) : 0
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(dotColor(item))
                            .frame(width: 3, height: 22)

                        Button {
                            onPopPin(item.id)
                        } label: {
                            HStack(spacing: 7) {
                                ZStack(alignment: .topLeading) {
                                    ZStack(alignment: .bottomTrailing) {
                                        if let icon = AppIconCache.shared.icon(pid: nil, bundleID: item.bundleID) {
                                            Image(nsImage: icon)
                                                .resizable()
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 20, height: 20)
                                        } else {
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(palette.softFill)
                                                .frame(width: 20, height: 20)
                                                .overlay(
                                                    Image(systemName: "macwindow")
                                                        .font(.system(size: 10))
                                                        .foregroundStyle(palette.accentStart)
                                                )
                                        }

                                        if item.unreadAlertCount == 0 {
                                            BreathingDotView(color: dotColor(item), size: 6, isPulsing: item.isWatching)
                                                .offset(x: 3, y: 3)
                                        }
                                    }

                                    if item.unreadAlertCount > 0 {
                                        MessageRedBadgeView(count: item.unreadAlertCount)
                                            .offset(x: -5, y: -5)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(item.statusSummary)
                                        .font(.system(size: 9.5, weight: item.unreadAlertCount > 0 ? .medium : .regular))
                                        .foregroundStyle(item.unreadAlertCount > 0 ? palette.capsuleInk : .white.opacity(0.76))
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 2)

                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(item.unreadAlertCount > 0 ? "查看" : "恢复")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundStyle(palette.capsuleBackground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(palette.capsuleInk, in: Capsule())
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("展开监控预览，查看并处理提醒")

                        Button {
                            onClosePin(item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.72))
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("停止监控，保留原窗口")
                    }

                    if item.unreadAlertCount > 0 {
                        HStack(spacing: 5) {
                            Button {
                                onOpenWatchDrawer(item.id)
                            } label: {
                                Label("打开对话", systemImage: "eye")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(palette.capsuleBackground)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(palette.capsuleInk, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))

                            Button {
                                onLocateSource(item.id)
                            } label: {
                                Label("回到原窗口", systemImage: "arrow.up.forward")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
                        }
                        .padding(.leading, 9)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(width: 244)
                .background(palette.capsuleBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(
                        borderStyle(item, isHovered: isHovered),
                        lineWidth: (item.unreadAlertCount > 0 || item.alertSeverity != nil) ? 1.3 : (isHovered ? 1.1 : 0.85)
                    )
                )
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { _ in onDragChanged() }
                        .onEnded { _ in onDragEnded() }
                )
                .offset(x: peekOffset)
                .animation(reduceMotion ? nil : ThemeManager.snappySpring, value: hoveredItemID)
                .onHover { hovering in
                    hoveredItemID = hovering ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
                }
            }
        }
        .padding(6)
    }

    private func dotColor(_ item: EdgeDockCapsuleItem) -> Color {
        if model.items.first(where: { $0.unreadAlertCount > 0 })?.id == item.id { return palette.liveVermilion }
        return item.isWatching || item.unreadAlertCount > 0 ? palette.capsuleInk : palette.capsuleMuted
    }

    private func borderStyle(_ item: EdgeDockCapsuleItem, isHovered: Bool) -> AnyShapeStyle {
        AnyShapeStyle(isHovered || item.unreadAlertCount > 0 ? palette.capsuleInk : BrushedReelTokens.light.engraveDark)
    }
}

struct MessageRedBadgeView: View {
    let count: Int

    var body: some View {
        let text = count > 99 ? "99+" : "\(count)"
        Text(text)
            .font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(BrushedReelTokens.light.strip)
            .padding(.horizontal, 3).frame(minWidth: 16, minHeight: 16)
            .background(BrushedReelTokens.light.readout, in: RoundedRectangle(cornerRadius: 3))
    }
}
