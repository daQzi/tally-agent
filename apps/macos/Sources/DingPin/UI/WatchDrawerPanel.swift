import AppKit
import DingPinCore
import SwiftUI

private struct WatchHUDVisualEffectBackground: View {
    let cornerRadius: CGFloat

    var body: some View {
        AdaptiveGlassBackground(
            material: .hudWindow,
            blendingMode: .behindWindow,
            cornerRadius: cornerRadius,
            fallbackColor: Color(red: 0.098, green: 0.102, blue: 0.114),
            forcedDark: true
        )
    }
}

/// ListenDrawer-matched dual-layer Liquid Glass Watch Hub Panel:
/// - Piece 1 (`floatingTopPill`, 36pt): eye orb + red-dot unread badge + timer + `⌃ 收起` + `👁 开始` / red `■` Stop + `⇥` + `✕`
/// - Piece 2 (`mainGlassCard`, 18pt): adaptive multi-app tab bar + filter pills + positive-order timeline (with inline reply
///   and unconditional `↗ 回到原窗口处理`) + instant-effect 5-pill dock + custom goal input + inline `⚙` notification & watch settings.
@MainActor
public final class WatchDrawerPanel: NSPanel {
    public let store: WatchHubStore
    private let hostingView: FirstMouseHostingView<WatchDrawerRootView>
    private var expandedSize = CGSize(width: 548, height: 456)

    public var isMinimized: Bool { store.isDrawerMinimized }

    public var onHideRequested: (() -> Void)?
    public var onSelectScope: ((WatchHubScope) -> Void)?
    public var onToggleWatchForPin: ((UUID, Bool) -> Void)?
    public var onStopAllWatching: (() -> Void)?
    public var onUpdateWatchConfig: ((UUID, WatchRuleConfig, Bool) -> Void)?
    public var onTriggerManualAIAnalysis: ((UUID) -> Void)?
    public var onTriggerAllAIAnalysis: (() -> Void)?
    public var onAskWatchAgent: ((UUID, String, Bool) -> Void)?
    public var onSwitchToListen: ((UUID) -> Void)?
    public var onCaptureFrameSnippet: ((UUID) -> Void)?
    public var onLocateSource: ((UUID) -> Void)?
    public var onDockPin: ((UUID) -> Void)?
    public var onDockAllPins: (() -> Void)?
    public var onMarkAllRead: (() -> Void)?

    public init(store: WatchHubStore, stealthEnabled: Bool) {
        self.store = store
        let initialRect = Self.preferredFrame(beside: nil, size: CGSize(width: 548, height: 456))

        let placeholder = WatchDrawerRootView(store: store)
        self.hostingView = FirstMouseHostingView(rootView: placeholder, sizingOptions: [])

        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        self.hostingView.rootView = WatchDrawerRootView(
            store: store,
            onHide: { [weak self] in self?.onHideRequested?() },
            onToggleMinimize: { [weak self] in
                guard let self else { return }
                self.setMinimized(!self.store.isDrawerMinimized)
            },
            onExpandToUrgentUnread: { [weak self] in
                guard let self else { return }
                if let urgentID = self.store.mostUrgentUnreadPinID() {
                    self.store.selectedScope = .pin(urgentID)
                    self.onSelectScope?(.pin(urgentID))
                }
                self.setMinimized(false)
            },
            onSelectScope: { [weak self] scope in
                guard let self else { return }
                self.store.selectedScope = scope
                self.store.markRead(scope: scope)
                self.onSelectScope?(scope)
            },
            onToggleWatchForPin: { [weak self] pinID, enabled in
                self?.onToggleWatchForPin?(pinID, enabled)
            },
            onStopAllWatching: { [weak self] in
                self?.onStopAllWatching?()
            },
            onUpdateWatchConfig: { [weak self] pinID, cfg, saveAsDefault in
                self?.onUpdateWatchConfig?(pinID, cfg, saveAsDefault)
            },
            onTriggerManualAIAnalysis: { [weak self] pinID in
                self?.onTriggerManualAIAnalysis?(pinID)
            },
            onTriggerAllAIAnalysis: { [weak self] in
                self?.onTriggerAllAIAnalysis?()
            },
            onAskWatchAgent: { [weak self] pinID, question, setAsGoal in
                self?.onAskWatchAgent?(pinID, question, setAsGoal)
            },
            onSwitchToListen: { [weak self] pinID in
                self?.onSwitchToListen?(pinID)
            },
            onCaptureFrameSnippet: { [weak self] pinID in
                self?.onCaptureFrameSnippet?(pinID)
            },
            onLocateSource: { [weak self] pinID in
                self?.onLocateSource?(pinID)
            },
            onDockPin: { [weak self] pinID in
                self?.onDockPin?(pinID)
            },
            onDockAllPins: { [weak self] in
                self?.onDockAllPins?()
            },
            onMarkAllRead: { [weak self] in
                self?.onMarkAllRead?()
            },
            onHeaderDrag: { [weak self] in
                guard let self, let event = NSApp.currentEvent else { return }
                self.performDrag(with: event)
            }
        )

        configurePanel(stealthEnabled: stealthEnabled)
    }

    override public var canBecomeKey: Bool { true }
    override public var canBecomeMain: Bool { false }

    override public func cancelOperation(_ sender: Any?) {
        if store.isInlineSettingsOpen {
            store.isInlineSettingsOpen = false
        } else if !store.isDrawerMinimized {
            setMinimized(true)
        } else {
            onHideRequested?()
        }
    }

    public func setStealthEnabled(_ hiddenInShare: Bool) {
        sharingType = hiddenInShare ? .none : .readOnly
    }

    public func anchorBeside(_ pinFrame: CGRect?) {
        guard !store.isDrawerMinimized else { return }
        let targetSize = frame.size.width >= 440 ? frame.size : expandedSize
        let next = Self.preferredFrame(beside: pinFrame, size: targetSize)
        setFrameOrigin(next.origin)
    }

    public func setMinimized(_ minimized: Bool) {
        guard store.isDrawerMinimized != minimized else { return }
        let currentFrame = frame
        let anchorMidX = currentFrame.midX
        let anchorMaxY = currentFrame.maxY

        if minimized {
            expandedSize = CGSize(
                width: max(460, currentFrame.width),
                height: max(320, currentFrame.height)
            )
            minSize = NSSize(width: 240, height: 42)
            maxSize = NSSize(width: 460, height: 96)
        } else {
            store.markRead(scope: store.effectiveScope)
            minSize = NSSize(width: 460, height: 320)
            maxSize = NSSize(width: 780, height: 760)
        }

        let hasTicker = minimized && store.totalUnreadCount > 0
        let targetSize = minimized
            ? CGSize(width: hasTicker ? 360 : 296, height: hasTicker ? 78 : 44)
            : expandedSize

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(currentFrame) }) ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 8, dy: 8)

        let rawX = anchorMidX - targetSize.width / 2.0
        let clampedX = max(visible.minX, min(visible.maxX - targetSize.width, rawX))
        let rawY = anchorMaxY - targetSize.height
        let clampedY = max(visible.minY, min(visible.maxY - targetSize.height, rawY))
        let targetRect = CGRect(
            x: clampedX.rounded(),
            y: clampedY.rounded(),
            width: targetSize.width,
            height: targetSize.height
        )

        store.isDrawerMinimized = minimized
        setFrame(targetRect, display: true, animate: true)
    }

    public func syncCollapsedHeightIfNeeded() {
        guard store.isDrawerMinimized else { return }
        let hasTicker = store.totalUnreadCount > 0
        let desiredW: CGFloat = hasTicker ? 360 : 296
        let desiredH: CGFloat = hasTicker ? 78 : 44
        guard abs(frame.height - desiredH) > 2 || abs(frame.width - desiredW) > 2 else { return }
        let anchorMidX = frame.midX
        let anchorMaxY = frame.maxY
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 8, dy: 8)
        let clampedX = max(visible.minX, min(visible.maxX - desiredW, anchorMidX - desiredW * 0.5))
        let clampedY = max(visible.minY, min(visible.maxY - desiredH, anchorMaxY - desiredH))
        setFrame(CGRect(x: clampedX.rounded(), y: clampedY.rounded(), width: desiredW, height: desiredH), display: true, animate: false)
    }

    private func configurePanel(stealthEnabled: Bool) {
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        minSize = NSSize(width: 460, height: 320)
        maxSize = NSSize(width: 780, height: 760)
        setStealthEnabled(stealthEnabled)

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = root
        root.addSubview(hostingView)

        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: root.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    private static func preferredFrame(beside anchorFrame: CGRect?, size: CGSize) -> CGRect {
        let screen: NSScreen?
        if let anchorFrame {
            screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) }) ?? NSScreen.main
        } else {
            screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        }
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        if let anchorFrame {
            let gap: CGFloat = 12
            var originX = anchorFrame.maxX + gap
            if originX + size.width > visible.maxX - 8 {
                originX = anchorFrame.minX - size.width - gap
            }
            originX = max(visible.minX + 8, min(visible.maxX - size.width - 8, originX))
            let originY = max(visible.minY + 8, min(visible.maxY - size.height - 8, anchorFrame.maxY - size.height))
            return CGRect(x: originX, y: originY, width: size.width, height: size.height)
        }

        let originX = max(visible.minX + 8, min(visible.maxX - size.width - 8, (visible.midX - size.width / 2.0).rounded()))
        let originY = max(visible.minY + 8, visible.maxY - size.height - 24)
        return CGRect(x: originX, y: originY, width: size.width, height: size.height)
    }
}

struct WatchDrawerRootView: View {
    @Bindable var store: WatchHubStore
    var onHide: () -> Void = {}
    var onToggleMinimize: () -> Void = {}
    var onExpandToUrgentUnread: () -> Void = {}
    var onSelectScope: (WatchHubScope) -> Void = { _ in }
    var onToggleWatchForPin: (UUID, Bool) -> Void = { _, _ in }
    var onStopAllWatching: () -> Void = {}
    var onUpdateWatchConfig: (UUID, WatchRuleConfig, Bool) -> Void = { _, _, _ in }
    var onTriggerManualAIAnalysis: (UUID) -> Void = { _ in }
    var onTriggerAllAIAnalysis: () -> Void = {}
    var onAskWatchAgent: (UUID, String, Bool) -> Void = { _, _, _ in }
    var onSwitchToListen: (UUID) -> Void = { _ in }
    var onCaptureFrameSnippet: (UUID) -> Void = { _ in }
    var onLocateSource: (UUID) -> Void = { _ in }
    var onDockPin: (UUID) -> Void = { _ in }
    var onDockAllPins: () -> Void = {}
    var onMarkAllRead: () -> Void = {}
    var onHeaderDrag: () -> Void = {}
    var embeddedInStudio: Bool = false

    @State private var timelineFilter: WatchTimelineFilter = .all
    @State private var autoFollowBottom: Bool = true
    @State private var selectedRuleItemID: UUID?
    @State private var lightboxSnapshotURL: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private var palette: PrismPalette {
        embeddedInStudio ? .brushedReel(isDark: colorScheme == .dark) : ThemeManager.shared.palette
    }
    private var drawerInk: Color { embeddedInStudio ? palette.homeInk : .white }
    private var drawerButtonInk: Color { palette.accentInk }

    var body: some View {
        Group {
            if embeddedInStudio {
                embeddedCardContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: store.isDrawerMinimized ? 6 : 8) {
                    floatingTopPill

                    if store.isDrawerMinimized && store.totalUnreadCount > 0 {
                        collapsedUnreadTicker
                    }

                    if !store.isDrawerMinimized {
                        mainGlassCard
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .foregroundStyle(drawerInk)
        .preferredColorScheme(embeddedInStudio ? nil : .dark)
    }

    // MARK: - Piece 1: Top 36pt Floating Pill

    private var floatingTopPill: some View {
        let single = store.activeSingleEntry
        let isAnyWatching = single?.isWatching ?? (store.activeWatchingCount > 0)
        let unreadCount = store.totalUnreadCount
        let isCrit = store.highestUnreadSeverity == .critical

        return ZStack {
            WatchHUDVisualEffectBackground(cornerRadius: 18)
                .overlay(Capsule().fill(palette.floatingGlassFill))
                .overlay(
                    Capsule().strokeBorder(
                        (store.isDrawerMinimized && unreadCount > 0)
                            ? AnyShapeStyle((isCrit ? palette.alertVermilion : palette.darkSurfaceHighlight).opacity(0.88))
                            : AnyShapeStyle(isAnyWatching ? palette.floatingChipOnBorder : palette.floatingBorder),
                        lineWidth: isAnyWatching ? 1.15 : 0.9
                    )
                )
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { _ in onHeaderDrag() }
                )

            HStack(spacing: 7) {
                HStack(spacing: 6) {
                    ZStack(alignment: .topTrailing) {
                        ZStack {
                            Circle()
                                .fill(isAnyWatching ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(drawerInk.opacity(0.12)))
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(drawerInk.opacity(isAnyWatching ? 0.28 : 0.10), lineWidth: 0.75))
                            Image(systemName: isAnyWatching ? "eye.fill" : "eye")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(drawerInk)
                        }

                        if store.isDrawerMinimized && unreadCount > 0 {
                            MessageRedBadgeView(count: unreadCount)
                                .offset(x: 6, y: -5)
                        }
                    }

                    if isAnyWatching {
                        WatchActivityPulseView(isAnalyzing: single?.isAnalyzingAIVision ?? false, palette: palette)
                        Text(store.primaryTimerText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(drawerInk.opacity(0.92))
                    }

                    Text(pillScopeLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.82))
                        .lineLimit(1)
                        .frame(maxWidth: 94, alignment: .leading)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { _ in onHeaderDrag() }
                )
                .help("按住此处可自由拖动顶部盯屏胶囊")

                Button(action: onToggleMinimize) {
                    HStack(spacing: 3) {
                        Image(systemName: store.isDrawerMinimized ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9, weight: .bold))
                        Text(store.isDrawerMinimized ? "展开" : "收起")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(drawerInk.opacity(0.11), in: Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help(store.isDrawerMinimized ? "展开完整盯屏控制台" : "收起为 36pt 顶胶囊（按 Esc 也可收起），后台继续盯屏")

                // Start / Stop Control (Matches ListenDrawerPanel Red Stop Circle!)
                if let single {
                    if single.isWatching {
                        Button {
                            onToggleWatchForPin(single.id, false)
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(drawerButtonInk)
                                .frame(width: 24, height: 24)
                                .background(palette.alertVermilion.opacity(0.92), in: Circle())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("一键停止「\(single.title)」盯屏")
                    } else {
                        Button {
                            onToggleWatchForPin(single.id, true)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "eye")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("开始")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(drawerButtonInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(palette.accentGradient, in: Capsule())
                            .overlay(Capsule().strokeBorder(drawerInk.opacity(0.24), lineWidth: 0.75))
                        }
                        .buttonStyle(TactilePressButtonStyle())
                        .help("立即开启「\(single.title)」盯屏")
                    }
                } else {
                    if store.activeWatchingCount > 0 {
                        Menu {
                            ForEach(store.entries.filter(\.isWatching)) { entry in
                                Button {
                                    onToggleWatchForPin(entry.id, false)
                                } label: {
                                    Label("仅停止「\(entry.title)」", systemImage: "stop.circle")
                                }
                            }
                            Divider()
                            Button(role: .destructive) {
                                onStopAllWatching()
                            } label: {
                                Label("全部停止盯屏", systemImage: "stop.fill")
                            }
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(drawerButtonInk)
                                .frame(width: 24, height: 24)
                                .background(palette.alertVermilion.opacity(0.92), in: Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 24, height: 24)
                        .help("选择停止单个或全部应用的后台盯屏")
                    } else if let first = store.entries.first {
                        Button {
                            onToggleWatchForPin(first.id, true)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "eye")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("开始")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(drawerButtonInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(palette.accentGradient, in: Capsule())
                        }
                        .buttonStyle(TactilePressButtonStyle())
                    }
                }

                if let single {
                    Button {
                        onSwitchToListen(single.id)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "waveform")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("切听窗")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(drawerInk.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(drawerInk.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("一键切换并打开当前窗口的听窗面板")
                }

                if isAnyWatching {
                    Button {
                        if let single {
                            onDockPin(single.id)
                        } else {
                            onDockAllPins()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(drawerInk)
                            .frame(width: 24, height: 24)
                            .background(drawerInk.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("将预览收至屏幕边缘，保留提醒红点")
                }

                if !store.isDrawerMinimized {
                    Button(action: onHide) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(drawerInk.opacity(0.75))
                            .frame(width: 22, height: 22)
                            .background(drawerInk.opacity(0.09), in: Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("隐藏控制台并继续盯屏。点击预览中的「盯屏」或提醒红点可重新打开")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .frame(height: 36)
        .fixedSize(horizontal: true, vertical: true)
        .shadow(color: Color.black.opacity(0.36), radius: 12, x: 0, y: 4)
    }

    private var pillScopeLabel: String {
        if let single = store.activeSingleEntry {
            return single.title
        }
        if store.activeWatchingCount > 0 {
            return "\(store.activeWatchingCount) 窗盯屏"
        }
        return "\(store.entries.count) 窗"
    }

    private var collapsedUnreadTicker: some View {
        let isCrit = store.highestUnreadSeverity == .critical
        return Button(action: onExpandToUrgentUnread) {
            HStack(spacing: 6) {
                MessageRedBadgeView(count: store.totalUnreadCount)
                Text(store.collapsedTickerText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(drawerInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                AdaptiveGlassBackground(
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    cornerRadius: 18,
                    fallbackColor: Color(red: 0.098, green: 0.102, blue: 0.114),
                    tintOverlay: palette.floatingGlassFill,
                    forcedDark: true
                )
            )
            .overlay(
                Capsule()
                    .strokeBorder((isCrit ? palette.alertVermilion : palette.darkSurfaceHighlight).opacity(0.82), lineWidth: 1.0)
            )
            .shadow(color: Color.black.opacity(0.42), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(TactilePressButtonStyle())
        .help("点击直接展开并定位到未读盯屏建议")
    }

    // MARK: - Piece 2: Frosted Liquid Glass Card

    private var mainGlassCard: some View {
        embeddedCardContent
            .background(
                ZStack {
                    WatchHUDVisualEffectBackground(cornerRadius: 18)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.floatingGlassFill)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.ambientHeaderGradient)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(palette.floatingBorder, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.40), radius: 18, x: 0, y: 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var embeddedCardContent: some View {
        ZStack {
            VStack(spacing: 0) {
                if embeddedInStudio {
                    embeddedControlBar
                    Divider().overlay(drawerInk.opacity(0.08))
                } else if store.entries.count >= 2 {
                    multiAppSwitcherStrip
                    Divider().overlay(drawerInk.opacity(0.08))
                }

                filterBar
                Divider().overlay(drawerInk.opacity(0.08))

                timelineCanvas
                Divider().overlay(drawerInk.opacity(0.09))

                bottomDockSection
            }

            if store.isInlineSettingsOpen {
                WatchInlineSettingsSheet(
                    store: store,
                    onUpdateWatchConfig: onUpdateWatchConfig,
                    onClose: { store.isInlineSettingsOpen = false }
                )
                .transition(.opacity)
            }

            if let snapURL = lightboxSnapshotURL, let img = NSImage(contentsOf: snapURL) {
                ZStack {
                    Color.black.opacity(0.88)
                    VStack(spacing: 10) {
                        HStack {
                            Text("高清画面抓拍预览")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Button {
                                lightboxSnapshotURL = nil
                            } label: {
                                Text("关闭")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .padding(14)
                }
                .transition(.opacity)
            }
        }
    }

    private var multiAppSwitcherStrip: some View {
        let activeScope = store.effectiveScope
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let allSelected = activeScope == .all
                let totalUnread = store.totalUnreadCount
                Button {
                    onSelectScope(.all)
                } label: {
                    HStack(spacing: 5) {
                        Text("全部")
                            .font(.system(size: 11, weight: allSelected ? .semibold : .medium))
                        if totalUnread > 0 {
                            MessageRedBadgeView(count: totalUnread)
                        }
                    }
                    .foregroundStyle(allSelected ? drawerButtonInk : drawerInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        allSelected ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(drawerInk.opacity(0.07)),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            allSelected ? drawerInk.opacity(0.30) : drawerInk.opacity(0.10),
                            lineWidth: 0.75
                        )
                    )
                }
                .buttonStyle(TactilePressButtonStyle())

                ForEach(store.entries) { entry in
                    let isSelected = activeScope == .pin(entry.id)
                    Button {
                        onSelectScope(.pin(entry.id))
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .opacity(entry.isWatching ? 1 : 0.32)
                                .frame(width: 6, height: 6)
                            Text(entry.title)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if entry.unreadCount > 0 {
                                MessageRedBadgeView(count: entry.unreadCount)
                            }
                        }
                        .foregroundStyle(isSelected ? drawerButtonInk : drawerInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(
                            isSelected ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(drawerInk.opacity(0.07)),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? drawerInk.opacity(0.30) : drawerInk.opacity(0.10),
                                lineWidth: 0.75
                            )
                        )
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private var embeddedControlBar: some View {
        let single = store.activeSingleEntry
        let isWatching = single?.isWatching ?? (store.activeWatchingCount > 0)

        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                BreathingDotView(
                    color: isWatching ? drawerInk : drawerInk.opacity(0.35),
                    size: 6.5,
                    isPulsing: isWatching
                )

                if single?.isAnalyzingAIVision == true {
                    Text("AI 视觉分析中…")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(drawerInk)
                } else if isWatching {
                    Text("盯屏中")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(drawerInk)
                    Text(store.primaryTimerText)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(drawerInk.opacity(0.85))
                } else {
                    Text("盯屏未开启")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.68))
                }

                if store.entries.count >= 2 {
                    Menu {
                        Button {
                            onSelectScope(.all)
                        } label: {
                            Label(
                                "全部 (\(store.entries.count)窗)",
                                systemImage: store.effectiveScope == .all ? "checkmark.circle.fill" : "square.stack"
                            )
                        }
                        Divider()
                        ForEach(store.entries) { entry in
                            Button {
                                onSelectScope(.pin(entry.id))
                            } label: {
                                Label(
                                    entry.title,
                                    systemImage: store.effectiveScope == .pin(entry.id) ? "checkmark.circle.fill" : "macwindow"
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(store.effectiveScope == .all ? "全部 (\(store.entries.count)窗)" : (single?.title ?? "当前窗口"))
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .opacity(0.72)
                        }
                        .foregroundStyle(drawerInk.opacity(0.86))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(drawerInk.opacity(0.08), in: Capsule())
                        .frame(maxWidth: 110, alignment: .leading)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }
            }

            Spacer(minLength: 6)

            if isWatching {
                Button {
                    if let single {
                        onDockPin(single.id)
                    } else {
                        onDockAllPins()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(drawerInk.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(0.10), in: Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("将预览收至屏幕边缘")

                if let single {
                    Button {
                        onToggleWatchForPin(single.id, false)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("结束盯屏")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(palette.alertVermilion.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("停止「\(single.title)」盯屏")
                } else {
                    Menu {
                        ForEach(store.entries.filter(\.isWatching)) { entry in
                            Button {
                                onToggleWatchForPin(entry.id, false)
                            } label: {
                                Label("停止「\(entry.title)」", systemImage: "stop.circle")
                            }
                        }
                        Divider()
                        Button(role: .destructive) {
                            onStopAllWatching()
                        } label: {
                            Label("全部结束盯屏", systemImage: "stop.fill")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("结束盯屏")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(palette.alertVermilion.opacity(0.92), in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("选择停止单个或全部窗口盯屏")
                }
            } else if let targetID = single?.id ?? store.entries.first?.id {
                Button {
                    onToggleWatchForPin(targetID, true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("开始盯屏")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(drawerButtonInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4.5)
                    .background(palette.accentGradient, in: Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("开启实时规则与画面盯屏巡检")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var filterBar: some View {
        let single = store.activeSingleEntry
        let isWatching = single?.isWatching ?? (store.activeWatchingCount > 0)
        return HStack(spacing: 6) {
            ForEach(WatchTimelineFilter.allCases) { filter in
                let selected = timelineFilter == filter
                Button {
                    timelineFilter = filter
                } label: {
                    Text(filter.title)
                        .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? drawerButtonInk : drawerInk.opacity(0.70))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            selected ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(drawerInk.opacity(0.08)),
                            in: Capsule()
                        )
                }
                .buttonStyle(TactilePressButtonStyle())
            }

            Spacer(minLength: 4)

            if embeddedInStudio {
                if store.totalUnreadCount > 0 {
                    Button("全部已读") {
                        onMarkAllRead()
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(drawerInk.opacity(0.86))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(drawerInk.opacity(0.10), in: Capsule())
                    .buttonStyle(.plain)
                } else if isWatching {
                    Text("本地 0 Token 巡检")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.60))
                }
            } else {
                HStack(spacing: 4) {
                    BreathingDotView(color: isWatching ? .green : .secondary, size: 5.5, isPulsing: isWatching)
                    Text(
                        single?.isAnalyzingAIVision == true
                            ? "AI 视觉分析中…"
                            : (isWatching ? "本地 0 Token 巡检中" : "已停止 · 点「开始」恢复")
                    )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(drawerInk.opacity(0.74))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var timelineCanvas: some View {
        let items = store.visibleTimelineItems(filter: timelineFilter)

        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if items.isEmpty {
                            emptyStateView
                        } else {
                            ForEach(items) { item in
                                switch item {
                                case let .ruleOrSnapshot(id, pinID, appName, _, severity, _, headline, ocrExcerpt, markdownBody, _):
                                    ruleEventRow(
                                        id: id,
                                        pinID: pinID,
                                        appName: appName,
                                        severity: severity,
                                        timeText: item.formattedWallClockTime,
                                        headline: headline,
                                        excerpt: markdownBody ?? ocrExcerpt
                                    )
                                    .id(item.id)

                                case let .userQuestion(_, _, _, text, attachedFrame):
                                    userQuestionBubbleRow(
                                        text: text,
                                        timeText: item.formattedWallClockTime,
                                        attachedFrame: attachedFrame
                                    )
                                    .id(item.id)

                                case let .aiSuggestion(id, pinID, appName, alert, snapURL, receipt):
                                    aiSuggestionCard(
                                        alertID: id,
                                        pinID: pinID,
                                        appName: appName,
                                        timeText: item.formattedWallClockTime,
                                        alert: alert,
                                        snapshotURL: snapURL,
                                        receipt: receipt
                                    )
                                    .id(item.id)
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("watch-timeline-bottom")
                            .onAppear { autoFollowBottom = true }
                            .onDisappear {
                                if !items.isEmpty { autoFollowBottom = false }
                            }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .defaultScrollAnchor(.bottom)

                if !autoFollowBottom {
                    Button {
                        autoFollowBottom = true
                        proxy.scrollTo("watch-timeline-bottom", anchor: .bottom)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down").font(.system(size: 9.5, weight: .bold))
                            Text("最新").font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.accentGradient, in: Capsule())
                        .overlay(Capsule().strokeBorder(drawerInk.opacity(0.28), lineWidth: 0.75))
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .padding(12)
                }
            }
            .frame(maxHeight: .infinity)
            .onAppear {
                autoFollowBottom = true
                DispatchQueue.main.async {
                    proxy.scrollTo("watch-timeline-bottom", anchor: .bottom)
                }
            }
            .onChange(of: items.count) { _, _ in
                if autoFollowBottom {
                    if reduceMotion {
                        proxy.scrollTo("watch-timeline-bottom", anchor: .bottom)
                    } else {
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("watch-timeline-bottom", anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        let single = store.activeSingleEntry
        let isWatching = single?.isWatching ?? (store.activeWatchingCount > 0)

        return VStack(alignment: .leading, spacing: 10) {
            if embeddedInStudio && !isWatching {
                Text("开启盯屏后，将自动监测等待确认、报错或任务完成并推送提醒")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(drawerInk.opacity(0.86))

                if let targetID = single?.id ?? store.entries.first?.id {
                    Button {
                        onToggleWatchForPin(targetID, true)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("开始盯屏")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.accentGradient, in: Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }
            } else {
                Text("👁 盯屏待命中：发现等待确认、报错或画面完成时，将统一推送到这里并按策略亮红点")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(drawerInk.opacity(0.88))

                HStack(spacing: 8) {
                    HStack(spacing: 4) { KeycapBadge("⌘↩"); Text("立即 AI 诊断一帧").font(.system(size: 10)).foregroundStyle(drawerInk.opacity(0.62)) }
                    HStack(spacing: 4) { KeycapBadge("Esc"); Text("收起成顶部胶囊").font(.system(size: 10)).foregroundStyle(drawerInk.opacity(0.62)) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }

    private func ruleEventRow(
        id: UUID,
        pinID: UUID,
        appName: String,
        severity: WatchAlertSeverity,
        timeText: String,
        headline: String,
        excerpt: String
    ) -> some View {
        let isSelected = selectedRuleItemID == id
        let tint: Color = (severity == .critical) ? palette.alertVermilion : .green
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 7) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.22))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(tint.opacity(0.55), lineWidth: 0.75))
                    Text(String(appName.prefix(1)))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(drawerInk)
                }
                .padding(.top, 12)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if store.effectiveScope == .all {
                            Text(appName)
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(drawerInk.opacity(0.12), in: Capsule())
                        }
                        Text(headline)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(drawerInk.opacity(0.92))
                        Text(timeText)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(drawerInk.opacity(0.48))
                    }

                    MarkdownRichTextView(
                        markdown: excerpt.isEmpty ? headline : excerpt,
                        ivoryInk: drawerInk.opacity(0.90),
                        fontSize: 11.5,
                        collapsible: true,
                        collapsedBlockLimit: 5
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(drawerInk.opacity(isSelected ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(drawerInk.opacity(isSelected ? 0.30 : 0.10), lineWidth: 0.75)
                    )
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    selectedRuleItemID = isSelected ? nil : id
                }
            }

            if isSelected {
                HStack(spacing: 6) {
                    Button {
                        onTriggerManualAIAnalysis(pinID)
                    } label: {
                        Text("✦ 立即 AI 诊断一帧")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    Button {
                        onLocateSource(pinID)
                    } label: {
                        Text("↗ 回到原窗口处理")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.leading, 29)
            }
        }
    }

    private func aiSuggestionCard(
        alertID: UUID,
        pinID: UUID,
        appName: String,
        timeText: String,
        alert: WatchAlertEvent,
        snapshotURL: URL?,
        receipt: String?
    ) -> some View {
        let isCrit = alert.severity == .critical

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                PrismBrandMark(size: 16, palette: palette)
                if store.effectiveScope == .all {
                    Text(appName)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(drawerInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(drawerInk.opacity(0.14), in: Capsule())
                }
                Text("Tally AI")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(drawerInk.opacity(0.92))
                Text(timeText)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(drawerInk.opacity(0.48))
                Spacer()
                Text("点击直达原窗")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isCrit ? palette.alertVermilion : drawerInk.opacity(0.70))
            }

            HStack {
                Spacer(minLength: 28)
                Text(alert.headline)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(drawerInk)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(drawerInk.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(drawerInk.opacity(0.14), lineWidth: 0.75))
            }

            let detail = (alert.markdownBody?.isEmpty == false)
                ? (alert.markdownBody ?? "")
                : ((alert.aiSummary?.isEmpty == false) ? (alert.aiSummary ?? "") : alert.ocrExcerpt)
            if !detail.isEmpty {
                MarkdownRichTextView(
                    markdown: detail,
                    ivoryInk: drawerInk.opacity(0.92),
                    fontSize: 11.5,
                    collapsible: true,
                    collapsedBlockLimit: 5
                )
            }

            if let snapshotURL, let img = NSImage(contentsOf: snapshotURL) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 146)
                        .clipped()
                    Text("点击放大高清图")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.black.opacity(0.64), in: Capsule())
                        .padding(7)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(drawerInk.opacity(0.15), lineWidth: 0.75))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onTapGesture {
                    lightboxSnapshotURL = snapshotURL
                }
                .help("点击查看大图细节")
            }

            HStack {
                Spacer()
                Button {
                    onLocateSource(pinID)
                } label: {
                    Text("↗ 回到原窗口处理")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(
                            isCrit ? AnyShapeStyle(palette.alertVermilion.opacity(0.84)) : AnyShapeStyle(palette.accentGradient),
                            in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(drawerInk.opacity(0.22), lineWidth: 0.75)
                        )
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("立即前置并切回「\(appName)」原窗口")
            }

            if let receipt, !receipt.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.green)
                    Text(receipt).font(.system(size: 10.5)).foregroundStyle(.green.opacity(0.95))
                }
            }
        }
        .padding(10)
        .background(embeddedInStudio ? palette.homeSurface : palette.floatingCardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isCrit ? palette.alertVermilion.opacity(0.55) : drawerInk.opacity(0.10), lineWidth: 0.85)
        )
    }

    private func userQuestionBubbleRow(text: String, timeText: String, attachedFrame: Bool) -> some View {
        HStack {
            Spacer(minLength: 44)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    if attachedFrame {
                        Text("📷 附带当前画面")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(drawerInk.opacity(0.75))
                    }
                    Text(timeText)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(drawerInk.opacity(0.55))
                }
                Text(text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(drawerButtonInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(palette.accentGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    // MARK: - Bottom 3-Row Dock

    @ViewBuilder
    private var bottomDockSection: some View {
        if let single = store.activeSingleEntry {
            singlePinBottomDock(single)
        } else {
            allOverviewBottomDock
        }
    }

    private var allOverviewBottomDock: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                watchDockPill(title: "全部 AI 诊断", symbol: "sparkles", isOn: false) {
                    onTriggerAllAIAnalysis()
                }
                watchDockPill(title: "全部已读", symbol: "checkmark.circle", isOn: false) {
                    onMarkAllRead()
                }
                watchDockPill(title: "全部贴边", symbol: "sidebar.right", isOn: false) {
                    onDockAllPins()
                }
                if store.activeWatchingCount > 0 {
                    watchDockPill(title: "全部停止", symbol: "stop.fill", isOn: false) {
                        onStopAllWatching()
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Text("点上方应用胶囊可单独调该窗口规则、目标或只停单窗")
                    .font(.system(size: 10))
                    .foregroundStyle(drawerInk.opacity(0.62))
                Spacer()
                Button {
                    store.isInlineSettingsOpen = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(drawerInk.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .help("打开盯屏与异常提醒方式设置")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func singlePinBottomDock(_ entry: WatchPinSessionState) -> some View {
        VStack(spacing: 8) {
            // Row 1: 5 Instant-Effect Rule / Action Pills (Mirrors ListenDrawerPanel 5-pill row!)
            HStack(spacing: 5) {
                watchDockPill(title: "等待确认", symbol: "questionmark.bubble", isOn: entry.watchConfig.awaitingConfirmationEnabled) {
                    var cfg = entry.watchConfig
                    cfg.awaitingConfirmationEnabled.toggle()
                    onUpdateWatchConfig(entry.id, cfg, false)
                }

                watchDockPill(title: "报错异常", symbol: "exclamationmark.triangle", isOn: entry.watchConfig.errorAnomalyEnabled) {
                    var cfg = entry.watchConfig
                    cfg.errorAnomalyEnabled.toggle()
                    onUpdateWatchConfig(entry.id, cfg, false)
                }

                watchDockPill(title: "静止完工", symbol: "checkmark.circle", isOn: entry.watchConfig.idleCompletionEnabled) {
                    var cfg = entry.watchConfig
                    cfg.idleCompletionEnabled.toggle()
                    onUpdateWatchConfig(entry.id, cfg, false)
                }

                watchDockPill(title: "AI 诊断一帧", symbol: "sparkles", isOn: entry.isAnalyzingAIVision) {
                    onTriggerManualAIAnalysis(entry.id)
                }

                watchDockPill(title: "缩到右侧", symbol: "sidebar.right", isOn: false) {
                    onDockPin(entry.id)
                }

                Spacer(minLength: 0)
            }

            let savedGoal = entry.watchConfig.aiVision.customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !savedGoal.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                    Text("常驻目标：\(savedGoal)")
                        .font(.system(size: 10))
                        .foregroundStyle(drawerInk.opacity(0.84))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        var cfg = entry.watchConfig
                        cfg.aiVision.customPrompt = ""
                        onUpdateWatchConfig(entry.id, cfg, false)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(drawerInk.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .help("清除常驻关注目标")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            // Row 2: Decoupled Agent Question Input (high contrast placeholder) + Set Persistent Goal + Camera Capture + Send
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        if entry.customGoalDraft.isEmpty {
                            Text("问「\(entry.title)」当前画面，或输入后点 📌 设为常驻目标")
                                .font(.system(size: 11.5))
                                .foregroundStyle(drawerInk.opacity(0.55))
                                .lineLimit(1)
                                .allowsHitTesting(false)
                        }
                        TextField("", text: Binding(
                            get: { entry.customGoalDraft },
                            set: { entry.customGoalDraft = $0 }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(drawerInk)
                        .onSubmit {
                            let draft = entry.customGoalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if draft.isEmpty {
                                onTriggerManualAIAnalysis(entry.id)
                            } else {
                                entry.customGoalDraft = ""
                                onAskWatchAgent(entry.id, draft, false)
                            }
                        }
                    }

                    if !entry.customGoalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            let draft = entry.customGoalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !draft.isEmpty else { return }
                            entry.customGoalDraft = ""
                            onAskWatchAgent(entry.id, draft, true)
                        } label: {
                            Text("📌 设目标")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .help("将这段话设为长期常驻盯屏目标并立即诊断一帧")
                    }

                    Button {
                        onCaptureFrameSnippet(entry.id)
                    } label: {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(drawerInk.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                    .help("立即抓拍一帧入盯屏时间轴")

                    Text("⌘↩")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(drawerInk.opacity(0.55))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(drawerInk.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(drawerInk.opacity(0.16), lineWidth: 0.75))

                Button {
                    let draft = entry.customGoalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if draft.isEmpty {
                        onTriggerManualAIAnalysis(entry.id)
                    } else {
                        entry.customGoalDraft = ""
                        onAskWatchAgent(entry.id, draft, false)
                    }
                } label: {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(drawerButtonInk)
                        .frame(width: 28, height: 28)
                        .background(palette.accentGradient, in: Circle())
                        .overlay(Circle().strokeBorder(drawerInk.opacity(0.20), lineWidth: 0.75))
                }
                .buttonStyle(TactilePressButtonStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .help("向 Agent 提问当前画面（空输入框时立即 AI 诊断一帧）")
            }

            // Row 3: Minimal Footer
            let autoRoute = SceneSkillRegistry.route(
                bundleID: entry.bundleID,
                appName: entry.appName,
                windowTitle: entry.title,
                profile: entry.appProfile
            )
            let isAutoMatched = entry.watchConfig.aiVision.strategyPreset == autoRoute.watchPreset
            HStack(spacing: 6) {
                Menu {
                    ForEach(AIVisionStrategyPreset.allCases) { preset in
                        Button {
                            var cfg = entry.watchConfig
                            cfg.aiVision.strategyPreset = preset
                            cfg.aiVision.isEnabled = true
                            onUpdateWatchConfig(entry.id, cfg, false)
                        } label: {
                            HStack {
                                Text(preset.displayName)
                                if entry.watchConfig.aiVision.strategyPreset == preset {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    ForEach(AIVisionTriggerPolicy.allCases) { policy in
                        Button {
                            var cfg = entry.watchConfig
                            cfg.aiVision.triggerPolicy = policy
                            onUpdateWatchConfig(entry.id, cfg, false)
                        } label: {
                            HStack {
                                Text(policy.displayName)
                                if entry.watchConfig.aiVision.triggerPolicy == policy {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        onUpdateWatchConfig(entry.id, entry.watchConfig, true)
                    } label: {
                        Label("存为「\(entry.appName)」的默认盯屏规则", systemImage: "star")
                    }
                } label: {
                    let modeTitle = isAutoMatched
                        ? "自动匹配 · \(entry.watchConfig.aiVision.strategyPreset.displayName)"
                        : "Tally AI · \(entry.watchConfig.aiVision.strategyPreset.displayName)"
                    HStack(spacing: 5) {
                        if isAutoMatched {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                        }
                        Text(modeTitle)
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5))
                    }
                    .foregroundStyle(drawerInk.opacity(0.92))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(drawerInk.opacity(0.09), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)

                Spacer(minLength: 4)

                Button {
                    var cfg = entry.watchConfig
                    cfg.aiVision.isEnabled.toggle()
                    onUpdateWatchConfig(entry.id, cfg, false)
                } label: {
                    let aiOn = entry.watchConfig.aiVision.isEnabled
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                        Text(aiOn
                            ? "AI巡检 \(entry.aiCallsThisHour)/\(entry.watchConfig.aiVision.maxCallsPerHour)h"
                            : "AI巡检 · 关")
                            .font(.system(size: 10, weight: .semibold, design: aiOn ? .monospaced : .default))
                            .lineLimit(1)
                    }
                    .foregroundStyle(aiOn ? drawerInk : drawerInk.opacity(0.66))
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        aiOn
                            ? AnyShapeStyle(palette.floatingChipOnFill)
                            : AnyShapeStyle(drawerInk.opacity(0.07)),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            aiOn ? palette.floatingChipOnBorder : drawerInk.opacity(0.10),
                            lineWidth: 0.75
                        )
                    )
                }
                .buttonStyle(.plain)
                .help(
                    entry.watchConfig.aiVision.isEnabled
                        ? "AI 视觉自动巡检已开启（本小时已用 \(entry.aiCallsThisHour)/\(entry.watchConfig.aiVision.maxCallsPerHour) 次，点击关闭省 Token）"
                        : "AI 视觉自动巡检已关闭（当前仅跑 0 Token 本地规则，点击开启后台 AI 自动研判；上方「AI 诊断一帧」仍可随时单次手动调用）"
                )

                Button {
                    timelineFilter = (timelineFilter == .rules) ? .all : .rules
                } label: {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(timelineFilter == .rules ? drawerInk : drawerInk.opacity(0.82))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(timelineFilter == .rules ? 0.16 : 0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("筛选查看本地规则与抓拍记录")

                Button {
                    store.isInlineSettingsOpen = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(drawerInk.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .help("盯屏与异常提醒方式设置")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func watchDockPill(title: String, symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "checkmark.circle.fill" : symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isOn ? .green : drawerInk.opacity(0.76))
                Text(title)
                    .font(.system(size: 10.5, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(drawerInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                isOn ? Color.green.opacity(0.16) : drawerInk.opacity(0.09),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isOn ? Color.green.opacity(0.55) : drawerInk.opacity(0.12), lineWidth: 0.75)
            )
        }
        .buttonStyle(TactilePressButtonStyle())
    }
}

// MARK: - Inline Settings Sheet Inside WatchDrawerPanel ("各归其位")

private struct WatchInlineSettingsSheet: View {
    @Bindable var store: WatchHubStore
    let onUpdateWatchConfig: (UUID, WatchRuleConfig, Bool) -> Void
    let onClose: () -> Void

    @State private var saveAsAppDefault: Bool = false
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        let targetEntry = store.activeSingleEntry ?? store.entries.first
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("⚙ 盯屏与异常提醒方式（即时生效）")
                        .font(.system(size: 12.5, weight: .bold))
                    Spacer()
                    Button(action: onClose) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left").font(.system(size: 9.5, weight: .bold))
                            Text("返回盯屏").font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }

                if let entry = targetEntry {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("🔔 「\(entry.title)」异常提醒方式（原画面始终 0 遮挡）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.86))

                        ForEach(WatchAlertNotificationPolicy.allCases) { policy in
                            let selected = entry.watchConfig.notificationPolicy == policy
                            Button {
                                var cfg = entry.watchConfig
                                cfg.notificationPolicy = policy
                                onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(selected ? .green : .white.opacity(0.45))
                                        .padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(policy.displayName)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text(policy.subtitle)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.white.opacity(0.62))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                }
                                .padding(8)
                                .background(
                                    selected ? palette.floatingChipOnFill : Color.white.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(selected ? palette.floatingChipOnBorder : Color.white.opacity(0.10), lineWidth: 0.85)
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        Toggle(
                            "有未读建议时底栏自动驻留「盯屏 🔴」（移开鼠标也可见）",
                            isOn: Binding(
                                get: { entry.watchConfig.keepDockBadgeVisibleWhenUnread },
                                set: { val in
                                    var cfg = entry.watchConfig
                                    cfg.keepDockBadgeVisibleWhenUnread = val
                                    onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                }
                            )
                        )
                        .font(.system(size: 11))

                        Toggle(
                            "异常轻提示音 (Sound)",
                            isOn: Binding(
                                get: { entry.watchConfig.soundAlertEnabled },
                                set: { val in
                                    var cfg = entry.watchConfig
                                    cfg.soundAlertEnabled = val
                                    onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                }
                            )
                        )
                        .font(.system(size: 11))

                        HStack(spacing: 14) {
                            Toggle(
                                "语音播报 (TTS)",
                                isOn: Binding(
                                    get: { entry.watchConfig.ttsEnabled },
                                    set: { val in
                                        var cfg = entry.watchConfig
                                        cfg.ttsEnabled = val
                                        onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                    }
                                )
                            )
                            .font(.system(size: 11))

                            Toggle(
                                "Webhook 推送",
                                isOn: Binding(
                                    get: { entry.watchConfig.webhookEnabled },
                                    set: { val in
                                        var cfg = entry.watchConfig
                                        cfg.webhookEnabled = val
                                        onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                    }
                                )
                            )
                            .font(.system(size: 11))
                        }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    VStack(alignment: .leading, spacing: 8) {
                        let currentPace = WatchPacePreset.matching(
                            minIntervalSeconds: entry.watchConfig.aiVision.minIntervalSeconds,
                            maxCallsPerHour: entry.watchConfig.aiVision.maxCallsPerHour
                        )
                        HStack {
                            Text("AI 巡检频率档位")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.86))
                            Spacer()
                            Text(currentPace.displayName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.70))
                        }

                        HStack(spacing: 6) {
                            ForEach(WatchPacePreset.allCases) { preset in
                                let selected = currentPace == preset
                                Button {
                                    var cfg = entry.watchConfig
                                    cfg.aiVision.minIntervalSeconds = preset.minIntervalSeconds
                                    cfg.aiVision.maxCallsPerHour = preset.maxCallsPerHour
                                    cfg.idleCompletionSeconds = preset.idleCompletionSeconds
                                    onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                } label: {
                                    Text(preset.displayName)
                                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(.white.opacity(selected ? 0.98 : 0.72))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(
                                            selected ? palette.floatingChipOnFill : Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(selected ? palette.floatingChipOnBorder : Color.white.opacity(0.09), lineWidth: 0.85)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(currentPace.summary)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.55))

                        HStack(spacing: 6) {
                            Toggle(
                                "关键词监控",
                                isOn: Binding(
                                    get: { entry.watchConfig.numericOrKeywordEnabled },
                                    set: { val in
                                        var cfg = entry.watchConfig
                                        cfg.numericOrKeywordEnabled = val
                                        onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                    }
                                )
                            )
                            .font(.system(size: 11))

                            TextField(
                                "关键词（如：完成 / Failed / @我）",
                                text: Binding(
                                    get: { entry.watchConfig.keyword },
                                    set: { val in
                                        var cfg = entry.watchConfig
                                        cfg.keyword = val
                                        onUpdateWatchConfig(entry.id, cfg, saveAsAppDefault)
                                    }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        }

                        Toggle("同步存为「\(entry.appName)」的默认盯屏规则", isOn: $saveAsAppDefault)
                            .font(.system(size: 10.5))
                            .onChange(of: saveAsAppDefault) { _, isOn in
                                if isOn {
                                    onUpdateWatchConfig(entry.id, entry.watchConfig, true)
                                }
                            }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    Text("请先新建应用监控，再调整盯屏规则。")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .padding(14)
        }
        .background(palette.floatingGlassFill.opacity(0.98))
    }
}

private struct WatchActivityPulseView: View {
    let isAnalyzing: Bool
    let palette: PrismPalette

    var body: some View {
        HStack(spacing: 2) {
            Capsule().fill(Color.white.opacity(0.75)).frame(width: 2.5, height: isAnalyzing ? 11 : 6)
            Capsule().fill(Color.green).frame(width: 2.5, height: isAnalyzing ? 12 : 9)
            Capsule().fill(Color.white.opacity(0.75)).frame(width: 2.5, height: isAnalyzing ? 9 : 5)
        }
        .frame(height: 12)
    }
}
