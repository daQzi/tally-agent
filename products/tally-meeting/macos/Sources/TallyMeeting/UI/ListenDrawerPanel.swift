import AppKit
import TallyMeetingCore
import TallySharedUI
import SwiftUI

public enum ListenDrawerPlacement: Sendable {
    case beside(CGRect)
    case topCenter
}

@Observable
@MainActor
final class ListenDrawerPanelUIState {
    var isMinimized: Bool = false
}

private struct HUDVisualEffectBackground: View {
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

/// 双层磨砂玻璃多路听窗中枢面板（与 WatchDrawerPanel 统一视觉体系）：
/// - 顶部独立悬浮药丸（状态脉冲 + 计时 + ⌃ 收起 / ⌄ 展开 + 开始/停止 + 停止并总结）
/// - 下方透明毛玻璃交互卡（多应用听窗切换栏 + 问题气泡 + 流式回答 + 声纹分人对话流 + 5 枚动作胶囊 + ⌘↩ 提问栏 + 内联 ⚙ 设置 + 极简底栏）
/// - 按 `Esc` 或点 `⌃ 收起` 立即折叠成顶部紧凑胶囊，后台多路各自独立持续听音识别绝不中断。
@MainActor
public final class ListenDrawerPanel: NSPanel {
    public let pinID: UUID
    public let hubStore: ListenHubStore
    private let fallbackCoordinator: ListenSessionCoordinator
    private let uiState = ListenDrawerPanelUIState()
    private let hostingView: FirstMouseHostingView<ListenDrawerRootView>
    private var expandedSize = CGSize(width: 560, height: 430)

    public var coordinator: ListenSessionCoordinator {
        hubStore.activeEntry?.coordinator ?? fallbackCoordinator
    }

    public var isMinimized: Bool { uiState.isMinimized }

    public var onCloseRequested: (() -> Void)?
    public var onOpenHubRequested: ((ListenHubSection) -> Void)?
    public var onOpenSettingsRequested: (() -> Void)?
    public var onOpenPermissionSettings: ((String) -> Void)?
    public var onSwitchToWatch: ((UUID) -> Void)?

    public convenience init(
        coordinator: ListenSessionCoordinator,
        placement: ListenDrawerPlacement,
        stealthEnabled: Bool,
        onOpenHub: @escaping (ListenHubSection) -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenPermissionSettings: @escaping (String) -> Void
    ) {
        let singleStore = ListenHubStore()
        singleStore.upsert(
            pinID: coordinator.pinID,
            isStandalone: coordinator.isStandalone,
            appName: coordinator.appName,
            title: coordinator.windowTitle,
            coordinator: coordinator
        )
        self.init(
            hubStore: singleStore,
            fallbackCoordinator: coordinator,
            placement: placement,
            stealthEnabled: stealthEnabled,
            onOpenHub: onOpenHub,
            onOpenSettings: onOpenSettings,
            onOpenPermissionSettings: onOpenPermissionSettings
        )
    }

    public init(
        hubStore: ListenHubStore,
        fallbackCoordinator: ListenSessionCoordinator,
        placement: ListenDrawerPlacement,
        stealthEnabled: Bool,
        onOpenHub: @escaping (ListenHubSection) -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenPermissionSettings: @escaping (String) -> Void
    ) {
        self.pinID = fallbackCoordinator.pinID
        self.hubStore = hubStore
        self.fallbackCoordinator = fallbackCoordinator
        self.onOpenHubRequested = onOpenHub
        self.onOpenSettingsRequested = onOpenSettings
        self.onOpenPermissionSettings = onOpenPermissionSettings

        let initialRect = Self.preferredFrame(for: placement, size: CGSize(width: 560, height: 430))
        let placeholderRoot = ListenDrawerRootView(
            hubStore: hubStore,
            fallbackCoordinator: fallbackCoordinator,
            uiState: uiState,
            onClose: {},
            onToggleMinimize: {},
            onStopAndSummarize: {},
            onOpenHub: onOpenHub,
            onOpenSettings: onOpenSettings,
            onOpenPermissionSettings: onOpenPermissionSettings,
            onSwitchToWatch: { _ in },
            onHeaderDrag: {}
        )
        self.hostingView = FirstMouseHostingView(rootView: placeholderRoot, sizingOptions: [])

        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        self.hostingView.rootView = ListenDrawerRootView(
            hubStore: hubStore,
            fallbackCoordinator: fallbackCoordinator,
            uiState: uiState,
            onClose: { [weak self] in
                self?.hubStore.isInlineSettingsOpen = false
                self?.onCloseRequested?()
            },
            onToggleMinimize: { [weak self] in
                guard let self else { return }
                self.setMinimized(!self.uiState.isMinimized)
            },
            onStopAndSummarize: { [weak self] in
                guard let self else { return }
                if self.uiState.isMinimized {
                    self.setMinimized(false)
                }
                self.coordinator.stopAndSummarize()
            },
            onOpenHub: { [weak self] sec in self?.onOpenHubRequested?(sec) },
            onOpenSettings: { [weak self] in self?.onOpenSettingsRequested?() },
            onOpenPermissionSettings: { [weak self] target in self?.onOpenPermissionSettings?(target) },
            onSwitchToWatch: { [weak self] pinID in self?.onSwitchToWatch?(pinID) },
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
        if hubStore.isInlineSettingsOpen {
            hubStore.isInlineSettingsOpen = false
        } else if !uiState.isMinimized {
            setMinimized(true)
        } else {
            onCloseRequested?()
        }
    }

    public func setStealthEnabled(_ hiddenInShare: Bool) {
        sharingType = hiddenInShare ? .none : .readOnly
    }

    public func anchorBeside(_ pinFrame: CGRect) {
        let next = Self.preferredFrame(for: .beside(pinFrame), size: frame.size)
        setFrameOrigin(next.origin)
    }

    public func setMinimized(_ minimized: Bool) {
        guard uiState.isMinimized != minimized else { return }
        let currentFrame = frame
        let anchorMidX = currentFrame.midX
        let anchorMaxY = currentFrame.maxY

        if minimized {
            expandedSize = CGSize(
                width: max(460, currentFrame.width),
                height: max(300, currentFrame.height)
            )
            minSize = NSSize(width: 240, height: 40)
            maxSize = NSSize(width: 400, height: 64)
        } else {
            minSize = NSSize(width: 460, height: 300)
            maxSize = NSSize(width: 780, height: 760)
        }

        let targetSize = minimized ? CGSize(width: 280, height: 44) : expandedSize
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

        uiState.isMinimized = minimized
        hubStore.isDrawerMinimized = minimized
        setFrame(targetRect, display: true, animate: true)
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
        minSize = NSSize(width: 460, height: 300)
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

    private static func preferredFrame(for placement: ListenDrawerPlacement, size: CGSize) -> CGRect {
        switch placement {
        case let .beside(anchorFrame):
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) }) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let gap: CGFloat = 12

            var originX = anchorFrame.maxX + gap
            if originX + size.width > visible.maxX - 8 {
                originX = anchorFrame.minX - size.width - gap
            }
            originX = max(visible.minX + 8, min(visible.maxX - size.width - 8, originX))

            var originY = anchorFrame.maxY - size.height
            originY = max(visible.minY + 8, min(visible.maxY - size.height - 8, originY))
            return CGRect(x: originX, y: originY, width: size.width, height: size.height)

        case .topCenter:
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let originX = max(visible.minX + 8, min(visible.maxX - size.width - 8, (visible.midX - size.width / 2.0).rounded()))
            let originY = max(visible.minY + 8, visible.maxY - size.height - 14)
            return CGRect(x: originX, y: originY, width: size.width, height: size.height)
        }
    }
}

private enum ListenTimelineFilter: String, CaseIterable, Identifiable {
    case all
    case transcripts
    case ai

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .transcripts: return "字幕"
        case .ai: return "AI"
        }
    }
}

private enum ListenChatTimelineItem: Identifiable {
    case transcript(TranscriptEntry)
    case aiCard(CopilotAnswerCard)

    var id: String {
        switch self {
        case let .transcript(entry): return "t-\(entry.id.uuidString)"
        case let .aiCard(card): return "a-\(card.id.uuidString)"
        }
    }

    var sortDate: Date {
        switch self {
        case let .transcript(entry): return entry.timestamp
        case let .aiCard(card): return card.createdAt
        }
    }
}

struct ListenDrawerRootView: View {
    @Bindable var hubStore: ListenHubStore
    let fallbackCoordinator: ListenSessionCoordinator
    @Bindable var uiState: ListenDrawerPanelUIState
    var onClose: () -> Void
    var onToggleMinimize: () -> Void
    var onStopAndSummarize: () -> Void
    var onOpenHub: (ListenHubSection) -> Void
    var onOpenSettings: () -> Void
    var onOpenPermissionSettings: (String) -> Void
    var onSwitchToWatch: (UUID) -> Void
    var onHeaderDrag: () -> Void
    var embeddedInStudio: Bool = false

    var body: some View {
        let active = embeddedInStudio ? fallbackCoordinator : (hubStore.activeEntry?.coordinator ?? fallbackCoordinator)
        ListenDrawerActiveView(
            coordinator: active,
            hubStore: hubStore,
            uiState: uiState,
            onClose: onClose,
            onToggleMinimize: onToggleMinimize,
            onStopAndSummarize: onStopAndSummarize,
            onOpenHub: onOpenHub,
            onOpenSettings: onOpenSettings,
            onOpenPermissionSettings: onOpenPermissionSettings,
            onSwitchToWatch: onSwitchToWatch,
            onHeaderDrag: onHeaderDrag,
            embeddedInStudio: embeddedInStudio
        )
    }
}

private struct ListenDrawerActiveView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    @Bindable var hubStore: ListenHubStore
    @Bindable var uiState: ListenDrawerPanelUIState
    var onClose: () -> Void
    var onToggleMinimize: () -> Void
    var onStopAndSummarize: () -> Void
    var onOpenHub: (ListenHubSection) -> Void
    var onOpenSettings: () -> Void
    var onOpenPermissionSettings: (String) -> Void
    var onSwitchToWatch: (UUID) -> Void
    var onHeaderDrag: () -> Void
    var embeddedInStudio: Bool = false

    @State private var timelineFilter: ListenTimelineFilter = .all
    @State private var autoFollowBottom: Bool = true
    @State private var selectedTranscriptID: UUID?
    @State private var renamingEntryID: UUID?
    @State private var renameDraft: String = ""
    @State private var lightboxJPEG: Data?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorScheme) private var colorScheme
    private var palette: PrismPalette {
        embeddedInStudio ? .brushedReel(isDark: colorScheme == .dark) : ThemeManager.shared.palette
    }
    private var drawerInk: Color { embeddedInStudio ? palette.homeInk : .white }
    private var drawerButtonInk: Color { palette.accentInk }

    private var totalTranscriptCount: Int {
        coordinator.entries.count
            + (coordinator.displayedWindowPartial == nil ? 0 : 1)
            + (coordinator.displayedMicPartial == nil ? 0 : 1)
    }

    var body: some View {
        Group {
            if embeddedInStudio {
                embeddedCardContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: uiState.isMinimized ? 0 : 8) {
                    floatingTopPill

                    if !uiState.isMinimized {
                        mainGlassCard
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .foregroundStyle(drawerInk)
        .preferredColorScheme(embeddedInStudio ? nil : .dark)
        .onChange(of: uiState.isMinimized) { _, minimized in
            if minimized {
                renamingEntryID = nil
                selectedTranscriptID = nil
            }
        }
    }

    // MARK: - Piece 1: 顶部居中悬浮胶囊（收起后仅留此胶囊）

    private var floatingTopPill: some View {
        ZStack {
            HUDVisualEffectBackground(cornerRadius: 18)
                .overlay(Capsule().fill(Color.black.opacity(0.28)))
                .overlay(
                    Capsule().strokeBorder(
                        coordinator.isListening ? AnyShapeStyle(palette.horizontalAccentGradient) : AnyShapeStyle(palette.specularRimGradient),
                        lineWidth: coordinator.isListening ? 1.25 : 0.9
                    )
                )
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { _ in onHeaderDrag() }
                )

            HStack(spacing: 7) {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(coordinator.isListening ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(drawerInk.opacity(0.14)))
                            .frame(width: 24, height: 24)
                        Image(systemName: coordinator.isListening ? "waveform" : "rectangle.on.rectangle.angled")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(coordinator.isListening ? drawerButtonInk : drawerInk)
                    }
                    .shadow(color: coordinator.isListening ? palette.glow.opacity(0.75) : .clear, radius: 6)

                    if coordinator.isListening {
                        CompactVoicePulseView(
                            windowLevel: coordinator.windowLevel,
                            micLevel: coordinator.micEnabled ? coordinator.micLevel : 0,
                            palette: palette
                        )
                        .help("实时音频波形（亮色：对方 / 系统声 · 青绿：我方麦克风）")

                        if hubStore.entries.count > 1 {
                            Text(coordinator.isStandalone ? "独立" : coordinator.appName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(drawerInk.opacity(0.88))
                                .lineLimit(1)
                                .frame(maxWidth: 72, alignment: .leading)
                        }

                        Text(coordinator.elapsedClockText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(drawerInk.opacity(0.92))
                    } else {
                        Text(
                            hubStore.entries.count > 1
                                ? "听窗 · \(hubStore.entries.count)路"
                                : (coordinator.isStandalone ? "独立听会" : coordinator.appName)
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 96, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { _ in onHeaderDrag() }
                )
                .help("按住此处可自由拖动顶部悬浮胶囊位置")

                Button(action: onToggleMinimize) {
                    HStack(spacing: 3) {
                        Image(systemName: uiState.isMinimized ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9, weight: .bold))
                        Text(uiState.isMinimized ? "展开" : "收起")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(drawerInk.opacity(0.11), in: Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help(uiState.isMinimized ? "展开对话和 AI 副驾面板（⌃⌥L）" : "收起为顶部紧凑胶囊（按 Esc 也可收起），收起后后台持续监听不遮挡屏幕")

                Button {
                    coordinator.toggleListening()
                } label: {
                    if coordinator.isListening {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(drawerButtonInk)
                            .frame(width: 24, height: 24)
                            .background(palette.alertVermilion, in: Circle())
                            .overlay(Circle().strokeBorder(drawerInk.opacity(0.24), lineWidth: 0.75))
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: "waveform")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("开始")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(palette.accentGradient, in: Capsule())
                    }
                }
                .buttonStyle(TactilePressButtonStyle())
                .disabled(coordinator.isStarting || coordinator.isFinishing)
                .help(coordinator.isListening ? "停止监听并保存本场对话历史" : "开始无打扰监听声音与说话人识别")

                if coordinator.isListening {
                    Button(action: onStopAndSummarize) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(drawerButtonInk)
                            .frame(width: 24, height: 24)
                            .background(palette.accentMid.opacity(0.82), in: Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help(coordinator.activeMode.id == "study" ? "结束监听并整理整节课程笔记" : "结束监听并整理整场会议纪要")
                }

                if !coordinator.isStandalone {
                    Button {
                        onSwitchToWatch(coordinator.pinID)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "eye")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("盯屏")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(drawerInk.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(drawerInk.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("一键切换并打开当前窗口的盯屏控制台")
                }

                Button {
                    coordinator.toggleStealthShareHidden()
                } label: {
                    Image(systemName: coordinator.isStealthShareHidden ? "eye.slash.fill" : "eye")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(coordinator.isStealthShareHidden ? drawerInk : drawerInk.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(
                            coordinator.isStealthShareHidden ? drawerInk.opacity(0.18) : drawerInk.opacity(0.09),
                            in: Circle()
                        )
                }
                .buttonStyle(TactilePressButtonStyle())
                .help(
                    coordinator.isStealthShareHidden
                        ? "已开启共享隐身，点击后允许在截图和录屏中显示听窗面板"
                        : "点击后在支持的共享和录屏应用中隐藏听窗面板"
                )

                if !uiState.isMinimized {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(drawerInk.opacity(0.75))
                            .frame(width: 22, height: 22)
                            .background(drawerInk.opacity(0.09), in: Circle())
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .help("隐藏听窗面板并保留记录，按 ⌃⌥L 或从菜单栏重新打开")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .frame(height: 36)
        .fixedSize(horizontal: true, vertical: true)
        .shadow(color: (coordinator.isListening ? palette.glow.opacity(0.28) : Color.black.opacity(0.32)), radius: 12, x: 0, y: 4)
    }

    // MARK: - Piece 2: 下方透明毛玻璃主交互卡片

    private var mainGlassCard: some View {
        embeddedCardContent
            .background(
                ZStack {
                    HUDVisualEffectBackground(cornerRadius: 18)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.floatingGlassFill)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.ambientHeaderGradient.opacity(0.55))
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(palette.specularRimGradient, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.36), radius: 16, x: 0, y: 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var embeddedCardContent: some View {
        VStack(spacing: 0) {
            if !embeddedInStudio && hubStore.entries.count > 1 {
                multiAppSessionTabBar
                Divider().overlay(drawerInk.opacity(0.08))
            }

            if hubStore.isInlineSettingsOpen {
                ListenInlineSettingsCard(
                    coordinator: coordinator,
                    palette: palette,
                    onDone: { hubStore.isInlineSettingsOpen = false },
                    onOpenFullSettings: onOpenSettings
                )
            } else {
                if embeddedInStudio {
                    embeddedControlBar
                    Divider().overlay(drawerInk.opacity(0.08))
                }

                if let err = coordinator.errorBanner {
                    alertStrip(err, isWarning: true)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                } else if let feedback = coordinator.exportFeedback {
                    alertStrip(feedback, isWarning: false)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                }

                timelineFilterBar

                Divider().overlay(drawerInk.opacity(0.08))

                groupChatTimelineCanvas

                if !coordinator.capturedScreenSnippets.isEmpty || !coordinator.capturedScreenImages.isEmpty {
                    screenshotContextStrip
                }

                Divider().overlay(drawerInk.opacity(0.09))
                bottomDockSection
            }
        }
        .overlay {
            if let data = lightboxJPEG, let img = NSImage(data: data) {
                ZStack {
                    Color.black.opacity(0.86)
                    VStack(spacing: 10) {
                        HStack {
                            Text("画面真图预览")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Button {
                                lightboxJPEG = nil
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
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
    }

    private var multiAppSessionTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(hubStore.entries) { entry in
                    let isSelected = entry.pinID == coordinator.pinID
                    let isMicOwner = hubStore.micOwnerPinID == entry.pinID && entry.coordinator.micEnabled
                    let tabLabel = entry.isStandalone ? "独立听会" : entry.appName

                    Button {
                        hubStore.select(pinID: entry.pinID)
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(entry.coordinator.isListening ? drawerInk : drawerInk.opacity(0.28))
                                .frame(width: 6, height: 6)

                            Text(tabLabel)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                                .lineLimit(1)

                            if isMicOwner {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.mint)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? palette.floatingChipOnFill : drawerInk.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? palette.floatingChipOnBorder : drawerInk.opacity(0.09), lineWidth: 0.85)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("切换到「\(tabLabel)」音轨与对话流（各路独立持续监听，麦克风仅全局独占一路）")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private func alertStrip(_ text: String, isWarning: Bool) -> some View {
        let tint: Color = isWarning ? .orange : .green
        return HStack(spacing: 6) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
                .font(.system(size: 10.5))
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(drawerInk.opacity(0.92))
                .lineLimit(2)
            Spacer(minLength: 4)
            if isWarning && text.contains("语音识别") {
                Button("去授权") { onOpenPermissionSettings("speech") }
                    .font(.system(size: 10, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .help("前往系统设置授予语音识别权限")
            } else if isWarning && text.contains("麦克风") {
                Button("去授权") { onOpenPermissionSettings("mic") }
                    .font(.system(size: 10, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .help("前往系统设置授予麦克风权限")
            } else if isWarning && text.contains("屏幕录制") {
                Button("去授权") { onOpenPermissionSettings("screen") }
                    .font(.system(size: 10, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .help("前往系统设置授予屏幕录制权限")
            }
            Button {
                if isWarning { coordinator.errorBanner = nil } else { coordinator.exportFeedback = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9))
                    .foregroundStyle(drawerInk.opacity(0.6))
            }
            .buttonStyle(.plain)
            .help("关闭提示条")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 群聊 / Agent 统一正序时间轴（旧在上、新在下 + 实时说话流）

    private var filteredTimelineItems: [ListenChatTimelineItem] {
        var combined: [ListenChatTimelineItem] = []
        if timelineFilter != .ai {
            combined.append(contentsOf: coordinator.entries.suffix(120).map { .transcript($0) })
        }
        if timelineFilter != .transcripts {
            combined.append(contentsOf: coordinator.cards.map { .aiCard($0) })
        }
        return combined.sorted { lhs, rhs in
            if lhs.sortDate == rhs.sortDate {
                return lhs.id < rhs.id
            }
            return lhs.sortDate < rhs.sortDate
        }
    }

    private var embeddedControlBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if coordinator.isListening {
                    CompactVoicePulseView(
                        windowLevel: coordinator.windowLevel,
                        micLevel: coordinator.micEnabled ? coordinator.micLevel : 0,
                        palette: palette
                    )
                    Text("听窗中")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(drawerInk)
                    Text(coordinator.elapsedClockText)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(drawerInk.opacity(0.85))
                } else if coordinator.isStarting || coordinator.isFinishing {
                    ProgressView()
                        .controlSize(.mini)
                    Text(coordinator.isFinishing ? "正在保存最后一句…" : "正在连接音频…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.82))
                } else {
                    Circle()
                        .fill(drawerInk.opacity(0.35))
                        .frame(width: 6.5, height: 6.5)
                    Text("听窗未开启")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.68))
                }
            }

            Spacer(minLength: 6)

            if coordinator.isListening {
                Button(action: onStopAndSummarize) {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("总结")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(drawerInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(drawerInk.opacity(0.12), in: Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("结束监听并立即生成本场总结")

                Button {
                    coordinator.toggleListening()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("结束")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(drawerButtonInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(palette.alertVermilion.opacity(0.92), in: Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("停止监听并保存对话记录")
            } else {
                Button {
                    coordinator.toggleListening()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("开始听窗")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(drawerButtonInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4.5)
                    .background(palette.accentGradient, in: Capsule())
                }
                .buttonStyle(TactilePressButtonStyle())
                .disabled(coordinator.isStarting || coordinator.isFinishing)
                .help("开始监听窗口音频与说话人识别")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var timelineFilterBar: some View {
        HStack(spacing: 6) {
            ForEach(ListenTimelineFilter.allCases) { filter in
                let selected = timelineFilter == filter
                let badgeCount: Int = {
                    switch filter {
                    case .all: return totalTranscriptCount + coordinator.cards.count
                    case .transcripts: return totalTranscriptCount
                    case .ai: return coordinator.cards.count
                    }
                }()

                Button {
                    timelineFilter = filter
                } label: {
                    HStack(spacing: 4) {
                        Text(filter.title)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                        if badgeCount > 0 {
                            Text("\(badgeCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(selected ? drawerButtonInk : drawerInk.opacity(0.65))
                                .contentTransition(.numericText())
                        }
                    }
                    .foregroundStyle(selected ? drawerButtonInk : drawerInk.opacity(0.70))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        selected
                            ? AnyShapeStyle(palette.accentGradient)
                            : AnyShapeStyle(drawerInk.opacity(0.08)),
                        in: Capsule()
                    )
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("筛选消息流：\(filter.title)")
            }

            Spacer(minLength: 4)

            if coordinator.isListening {
                if embeddedInStudio {
                    Text("实时转写中")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.55))
                } else {
                    HStack(spacing: 4) {
                        BreathingDotView(color: drawerInk, size: 6, isPulsing: false)
                        Text("实时文字上屏中")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(drawerInk.opacity(0.75))
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var groupChatTimelineCanvas: some View {
        let items = filteredTimelineItems
        let hasLivePartials = timelineFilter != .ai && (coordinator.displayedWindowPartial != nil || coordinator.displayedMicPartial != nil)

        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if items.isEmpty && !hasLivePartials {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(coordinator.statusBanner)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(drawerInk.opacity(0.92))

                                if embeddedInStudio && !coordinator.isListening && !coordinator.isStarting && !coordinator.isFinishing {
                                    Button {
                                        coordinator.toggleListening()
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 9.5, weight: .bold))
                                            Text("开始听窗")
                                                .font(.system(size: 11.5, weight: .semibold))
                                        }
                                        .foregroundStyle(drawerButtonInk)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(palette.accentGradient, in: Capsule())
                                    }
                                    .buttonStyle(TactilePressButtonStyle())
                                }

                                HStack(spacing: 6) {
                                    shortcutBadge("⌘↩", label: "立即协助")
                                    shortcutBadge("⌘⇧↩", label: "连续截屏入上下文")
                                    shortcutBadge("Esc", label: "收起成胶囊")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                        } else {
                            ForEach(items) { item in
                                switch item {
                                case let .transcript(entry):
                                    transcriptBubbleRow(entry)
                                        .id(item.id)
                                case let .aiCard(card):
                                    CopilotRichAnswerCardView(card: card, paperInk: embeddedInStudio ? drawerInk : nil) { imgData in
                                        lightboxJPEG = imgData
                                    }
                                    .id(item.id)
                                }
                            }

                            if timelineFilter != .ai {
                                if let winPartial = coordinator.displayedWindowPartial {
                                    livePartialBubbleRow(winPartial)
                                        .id("partial-win")
                                }
                                if let micPartial = coordinator.displayedMicPartial {
                                    livePartialBubbleRow(micPartial)
                                        .id("partial-mic")
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("timeline-bottom-anchor")
                            .onAppear {
                                autoFollowBottom = true
                            }
                            .onDisappear {
                                if !items.isEmpty || hasLivePartials {
                                    autoFollowBottom = false
                                }
                            }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .defaultScrollAnchor(.bottom)

                if !autoFollowBottom {
                    Button {
                        autoFollowBottom = true
                        scrollToTimelineBottom(proxy: proxy, animated: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("最新")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(drawerButtonInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.accentGradient, in: Capsule())
                        .overlay(Capsule().strokeBorder(drawerInk.opacity(0.28), lineWidth: 0.75))
                        .shadow(color: palette.glow.opacity(0.4), radius: 8, x: 0, y: 2)
                    }
                    .buttonStyle(TactilePressButtonStyle())
                    .padding(12)
                    .help("跳回对话时间轴最底部并继续自动跟随最新消息")
                }
            }
            .frame(maxHeight: .infinity)
            .onAppear {
                autoFollowBottom = true
                DispatchQueue.main.async {
                    scrollToTimelineBottom(proxy: proxy, animated: false)
                }
            }
            .onChange(of: coordinator.pinID) { _, _ in
                autoFollowBottom = true
                DispatchQueue.main.async {
                    scrollToTimelineBottom(proxy: proxy, animated: false)
                }
            }
            .onChange(of: coordinator.entries.count) { _, _ in
                if autoFollowBottom { scrollToTimelineBottom(proxy: proxy, animated: !reduceMotion) }
            }
            .onChange(of: coordinator.entries.last?.text) { _, _ in
                if autoFollowBottom { scrollToTimelineBottom(proxy: proxy, animated: false) }
            }
            .onChange(of: coordinator.cards.count) { _, _ in
                if autoFollowBottom { scrollToTimelineBottom(proxy: proxy, animated: !reduceMotion) }
            }
            .onChange(of: coordinator.cards.last?.markdownAnswer.count) { _, _ in
                if autoFollowBottom { scrollToTimelineBottom(proxy: proxy, animated: false) }
            }
            .onChange(of: coordinator.displayedWindowPartial?.text) { _, _ in
                if autoFollowBottom { scrollToTimelineBottom(proxy: proxy, animated: false) }
            }
            .onChange(of: coordinator.displayedMicPartial?.text) { _, _ in
                if autoFollowBottom { scrollToTimelineBottom(proxy: proxy, animated: false) }
            }
            .onChange(of: timelineFilter) { _, _ in
                autoFollowBottom = true
                scrollToTimelineBottom(proxy: proxy, animated: false)
            }
        }
    }

    private func scrollToTimelineBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo("timeline-bottom-anchor", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("timeline-bottom-anchor", anchor: .bottom)
        }
    }

    private func shortcutBadge(_ keys: String, label: String) -> some View {
        HStack(spacing: 4) {
            KeycapBadge(keys, darkSurface: true)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(drawerInk.opacity(0.62))
        }
    }

    private func transcriptBubbleRow(_ entry: TranscriptEntry) -> some View {
        let isMine = entry.speaker == .mic
        let isNote = entry.speaker == .note
        let isSelected = selectedTranscriptID == entry.id
        let isRenaming = renamingEntryID == entry.id
        let tint = entryTint(for: entry)
        let avatarText = isNote ? "记" : String(entry.resolvedSpeakerLabel.prefix(1))

        return VStack(alignment: isNote ? .center : (isMine ? .trailing : .leading), spacing: 4) {
            HStack(alignment: .top, spacing: 7) {
                if isMine { Spacer(minLength: 28) }
                if isNote { Spacer(minLength: 16) }

                if !isMine && !isNote {
                    speakerAvatarBadge(initial: avatarText, tint: tint)
                }

                VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(entry.resolvedSpeakerLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tint)
                        Text(entry.formattedWallClockTime)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(drawerInk.opacity(0.48))
                        if entry.isTodo {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.yellow)
                        }
                    }

                    Text(entry.text)
                        .font(.system(size: 12))
                        .foregroundStyle(entry.isTodo ? .yellow : .white.opacity(0.95))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(
                            isSelected ? drawerInk.opacity(0.19) : tint.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? tint.opacity(0.75) : drawerInk.opacity(0.08), lineWidth: 0.75)
                        )
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if isSelected {
                        selectedTranscriptID = nil
                        renamingEntryID = nil
                    } else {
                        selectedTranscriptID = entry.id
                        renamingEntryID = nil
                    }
                }
                .help("时间：\(entry.formattedWallClockTime) (+\(entry.formattedElapsedTime)) · 点击可针对回答、改名同声纹发言人或标为待办")

                if isMine {
                    speakerAvatarBadge(initial: "我", tint: tint)
                }
                if !isMine && !isNote { Spacer(minLength: 28) }
                if isNote { Spacer(minLength: 16) }
            }

            if isSelected {
                HStack(spacing: 6) {
                    Button {
                        coordinator.triggerQuickAction(.answerNow, focusEntry: entry)
                        selectedTranscriptID = nil
                        renamingEntryID = nil
                    } label: {
                        Label("针对这句回答", systemImage: "sparkles")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .controlSize(.mini)
                    .help("立即针对选中原话生成回答或解释")

                    if entry.speaker == .window {
                        Button {
                            if isRenaming {
                                renamingEntryID = nil
                            } else {
                                renameDraft = entry.speakerName ?? ""
                                renamingEntryID = entry.id
                            }
                        } label: {
                            Label("改名", systemImage: "person.text.rectangle")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("为该声纹对应的发言人设置真实姓名（如“张三”），将自动同步本场整段历史记录")
                    }

                    Button {
                        coordinator.toggleTodo(for: entry.id)
                        selectedTranscriptID = nil
                        renamingEntryID = nil
                    } label: {
                        Label(entry.isTodo ? "取消待办" : "标为待办", systemImage: "checklist")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("标记或取消标记为本场待办事项")

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType: .string)
                        coordinator.exportFeedback = "已复制该条发言内容"
                        selectedTranscriptID = nil
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("复制整段文字到剪贴板（也可用鼠标直接划选部分文字）")
                }

                if isRenaming && entry.speaker == .window {
                    HStack(spacing: 6) {
                        TextField("输入发言人真实姓名（如：张三 / 王总）…", text: $renameDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(drawerInk.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                            .onSubmit {
                                commitRename(for: entry)
                            }
                            .frame(maxWidth: 220)
                            .help("输入姓名并按回车保存，整场同声纹发言都会同步更新")

                        Button("保存") {
                            commitRename(for: entry)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .controlSize(.mini)
                        .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("保存并批量同步同声纹发言人姓名")
                    }
                }
            }
        }
    }

    private func speakerAvatarBadge(initial: String, tint: Color) -> some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.24))
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(tint.opacity(0.55), lineWidth: 0.75))
            Text(initial)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(drawerInk)
        }
        .padding(.top, 14)
    }

    private func commitRename(for entry: TranscriptEntry) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.renameRemoteSpeaker(
            clusterID: entry.speakerClusterID,
            entryID: entry.id,
            newName: trimmed
        )
        renamingEntryID = nil
        selectedTranscriptID = nil
    }

    private func livePartialBubbleRow(_ partial: TranscriptEntry) -> some View {
        let isMine = partial.speaker == .mic
        let tint = entryTint(for: partial)
        let avatarText = isMine ? "我" : String(partial.resolvedSpeakerLabel.prefix(1))

        return HStack(alignment: .top, spacing: 7) {
            if isMine { Spacer(minLength: 28) }
            if !isMine {
                speakerAvatarBadge(initial: avatarText, tint: tint)
            }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 5) {
                    BreathingDotView(color: tint, size: 5.5, isPulsing: true)
                    Text("\(partial.resolvedSpeakerLabel)正在说…")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(partial.formattedWallClockTime)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(drawerInk.opacity(0.45))
                }
                Text(partial.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(drawerInk.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(drawerInk.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(tint.opacity(0.48), style: StrokeStyle(lineWidth: 0.85, dash: [3, 3]))
                    )
            }

            if isMine {
                speakerAvatarBadge(initial: "我", tint: tint)
            }
            if !isMine { Spacer(minLength: 28) }
        }
    }

    private func entryTint(for entry: TranscriptEntry) -> Color {
        switch entry.speaker {
        case .window:
            let palette: [Color] = [.purple, .blue, .teal, .orange, .pink, .indigo]
            let idx = coordinator.speakerColorIndex(for: entry.speakerClusterID)
            return palette[abs(idx) % palette.count]
        case .mic:
            return .mint
        case .note:
            return .orange
        }
    }

    // MARK: - 连续截屏提示条 & 底部极简控制区

    private var screenshotContextStrip: some View {
        let count = max(coordinator.capturedScreenSnippets.count, coordinator.capturedScreenImages.count)
        return HStack(spacing: 6) {
            if let lastData = coordinator.capturedScreenImages.last, let img = NSImage(data: lastData) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .onTapGesture {
                        lightboxJPEG = lastData
                    }
            } else {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 10))
                    .foregroundStyle(.blue)
            }
            Text("已追加 \(count) 屏画面（提问时将连同原图交给 AI 分析）")
                .font(.system(size: 10.5))
                .foregroundStyle(drawerInk.opacity(0.88))
            Spacer()
            Button {
                coordinator.clearCapturedScreenSnippets()
            } label: {
                Text("清空截屏")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(drawerInk.opacity(0.75))
            }
            .buttonStyle(.plain)
            .help("清空已叠加的连续截屏上下文")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.blue.opacity(0.14))
    }

    private var bottomDockSection: some View {
        VStack(spacing: 8) {
            // 单行 5 枚高清情景胶囊（对齐 Natively 交互）
            HStack(spacing: 5) {
                pillActionButton(title: "怎么回答", symbol: "wand.and.stars", tooltip: ListenQuickActionKind.answerNow.tooltip) {
                    coordinator.triggerQuickAction(.answerNow)
                }
                pillActionButton(title: "帮我解释", symbol: "text.bubble", tooltip: ListenQuickActionKind.explainScreen.tooltip) {
                    coordinator.triggerQuickAction(.explainScreen)
                }
                pillActionButton(title: "刚才漏了啥", symbol: "arrow.clockwise", tooltip: ListenQuickActionKind.catchUpMissed.tooltip) {
                    coordinator.triggerQuickAction(.catchUpMissed)
                }
                pillActionButton(title: "反问一句", symbol: "questionmark.bubble", tooltip: ListenQuickActionKind.suggestFollowUp.tooltip) {
                    coordinator.triggerQuickAction(.suggestFollowUp)
                }
                pillActionButton(
                    title: coordinator.activeMode.id == "study" ? "课程笔记" : "总结会议",
                    symbol: "doc.text.magnifyingglass",
                    tooltip: coordinator.activeMode.id == "study" ? "按授课顺序整理知识点、例子和复习提纲" : "整理本场发言人观点、关键结论与待办"
                ) {
                    coordinator.summarizeMeeting()
                }
                Spacer(minLength: 0)
            }

            // 干净提问输入行 + 连续截屏 + ⌘↩ 发送
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    TextField("问屏幕画面或刚才的对话，或按 ⌘↩ 立即协助", text: $coordinator.customQuestionText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .onSubmit {
                            coordinator.submitCustomQuestion()
                        }
                        .help("自动融合双方实时转写 + 屏幕画面 + 本地资料库回答，支持 /图 /代码 /待办 /邮件")

                    Button {
                        coordinator.captureScreenContextFrame()
                    } label: {
                        Image(systemName: coordinator.isCapturingScreenContext ? "hourglass" : "camera.viewfinder")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle((coordinator.capturedScreenSnippets.isEmpty && coordinator.capturedScreenImages.isEmpty) ? drawerInk.opacity(0.66) : .blue)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(coordinator.isCapturingScreenContext)
                    .help("连续截屏入上下文（⌘⇧↩）：可多次点击叠加多页题面或图表")

                    Text("⌘↩")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(drawerInk.opacity(0.45))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(drawerInk.opacity(0.12), lineWidth: 0.75)
                )

                Button {
                    if coordinator.customQuestionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        coordinator.triggerQuickAction(.answerNow)
                    } else {
                        coordinator.submitCustomQuestion()
                    }
                } label: {
                    let hasQuestion = !coordinator.customQuestionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(hasQuestion ? drawerButtonInk : drawerInk)
                        .frame(width: 28, height: 28)
                        .background(
                            hasQuestion ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(palette.softFill),
                            in: Circle()
                        )
                        .overlay(Circle().strokeBorder(drawerInk.opacity(0.18), lineWidth: 0.75))
                }
                .buttonStyle(TactilePressButtonStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .help("发送提问（输入框为空时按 ⌘↩ 将立即执行「怎么回答」）")
            }

            // 极简底栏：DingPin AI 模式选择器 + 折叠对话 / 独占麦克风 / 资料库 / ⋯ / 内联⚙
            HStack(spacing: 6) {
                Menu {
                    ForEach(coordinator.allAvailableModes) { preset in
                        Button {
                            coordinator.selectMode(preset)
                        } label: {
                            HStack {
                                Text(preset.name)
                                if coordinator.activeMode.id == preset.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        coordinator.toggleAutoAnswer()
                    } label: {
                        Label(
                            coordinator.autoAnswerEnabled ? "自动接话：已开启" : "自动接话：已关闭",
                            systemImage: coordinator.autoAnswerEnabled ? "checkmark.circle.fill" : "circle"
                        )
                    }
                    Button {
                        hubStore.isInlineSettingsOpen = true
                    } label: {
                        Label("听窗参数与引擎快捷调节…", systemImage: "slider.horizontal.3")
                    }
                    Button(action: onOpenSettings) {
                        Label("完整模型与密钥设置…", systemImage: "gearshape")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Tally AI · \(coordinator.activeMode.name)")
                            .font(.system(size: 10.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5))
                    }
                    .foregroundStyle(drawerInk.opacity(0.88))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(drawerInk.opacity(0.08), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("切换 AI 副驾当前场景人设、开关停顿自动接话或打开语音模型设置")

                Spacer(minLength: 4)

                Button {
                    if hubStore.entry(for: coordinator.pinID) != nil {
                        hubStore.toggleMicrophone(for: coordinator.pinID)
                    } else {
                        coordinator.toggleMicrophone()
                    }
                } label: {
                    Image(systemName: coordinator.micEnabled ? "mic.fill" : "mic.slash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(coordinator.micEnabled ? .mint : drawerInk.opacity(0.65))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(coordinator.micEnabled ? 0.14 : 0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help(coordinator.micEnabled ? "当前窗口独占我方麦克风混音（含防回声），点击关闭" : "启用我方麦克风（全局仅允许一个听窗会话独占麦克风）")

                Button {
                    onOpenHub(.pastMeetings)
                } label: {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(drawerInk.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("打开「资料与历史主控台」管理背景卡、专业词典、PDF 知识库与历史会议记忆")

                Menu {
                    Button { coordinator.stopAndSummarize() } label: {
                        Label("停止监听并生成本场总结", systemImage: "doc.text.magnifyingglass")
                    }
                    Divider()
                    Button { coordinator.triggerQuickAction(.drawArchitecture) } label: {
                        Label("画架构 / 时序图", systemImage: "flowchart")
                    }
                    Button { coordinator.triggerQuickAction(.askCodebase) } label: {
                        Label("问绑定代码库（只读）", systemImage: "terminal")
                    }
                    Button { coordinator.triggerQuickAction(.extractTodos) } label: {
                        Label("提炼待办清单", systemImage: "checklist")
                    }
                    Button { coordinator.triggerQuickAction(.draftFollowUpEmail) } label: {
                        Label("起草会后跟进邮件", systemImage: "envelope.badge")
                    }

                    Divider()
                    Button { onOpenHub(.notesAndExport) } label: {
                        Label("随手速记与导出…", systemImage: "note.text")
                    }
                    Button { onOpenHub(.pastMeetings) } label: {
                        Label("历史会议记忆库…", systemImage: "clock.arrow.circlepath")
                    }
                    Button { coordinator.saveObsidianMarkdownToDisk() } label: {
                        Label("直接存为 Obsidian 笔记", systemImage: "square.and.arrow.down")
                    }
                    Button { coordinator.pushSummaryToWebhook() } label: {
                        Label("推送摘要到 Webhook", systemImage: "paperplane")
                    }
                    Divider()
                    Button(role: .destructive) { coordinator.clearCurrentSession() } label: {
                        Label("清空当前对话重开", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(drawerInk.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .background(drawerInk.opacity(0.08), in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("更多工具：停止并总结、画架构图、问代码库、提炼待办、跟进邮件与笔记导出")

                Text(coordinator.activeEngineBadge)
                    .font(.system(size: 9.5))
                    .foregroundStyle(drawerInk.opacity(0.52))
                    .lineLimit(1)

                Button {
                    hubStore.isInlineSettingsOpen.toggle()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hubStore.isInlineSettingsOpen ? drawerButtonInk : drawerInk.opacity(0.76))
                        .frame(width: 24, height: 24)
                        .background(
                            hubStore.isInlineSettingsOpen
                                ? AnyShapeStyle(palette.accentGradient)
                                : AnyShapeStyle(drawerInk.opacity(0.08)),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .help("展开/收起听窗参数与模型引擎内联设置（语音引擎、语言、自动接话、屏幕共享隐身）")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func pillActionButton(title: String, symbol: String, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(drawerInk.opacity(0.94))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(drawerInk.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(drawerInk.opacity(0.12), lineWidth: 0.75)
            )
        }
        .buttonStyle(TactilePressButtonStyle())
        .help(tooltip)
    }
}

// MARK: - 富文本回答卡片（右侧青蓝用户问题胶囊 + 左侧白色 Markdown 回答）

private struct CopilotRichAnswerCardView: View {
    let card: CopilotAnswerCard
    var paperInk: Color? = nil
    var onPreviewImage: ((Data) -> Void)? = nil

    private var ink: Color { paperInk ?? .white }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PrismBrandMark(size: 16, palette: ThemeManager.shared.palette)
                Text("Tally AI")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.92))
                Text(card.formattedWallClockTime)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(ink.opacity(0.68))
                Spacer()
                Text(card.triggerReason.displayName)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(ink.opacity(0.68))
            }

            // 用户/触发问题胶囊
            HStack {
                if paperInk == nil { Spacer(minLength: 36) }
                Text(card.questionSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        paperInk.map { $0.opacity(0.08) } ?? Color(red: 0.21, green: 0.29, blue: 0.47).opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                    )
                    .help(card.questionSummary)
            }

            if !card.citedSources.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.purple)
                    Text("引用资料：\(card.citedSources.joined(separator: "、"))")
                        .font(.system(size: 10))
                        .foregroundStyle(.purple.opacity(0.95))
                }
            }

            if card.markdownAnswer.isEmpty {
                Text("正在融合上下文思考...")
                    .font(.system(size: 12.5))
                    .foregroundStyle(ink.opacity(0.68))
            } else {
                MarkdownRichTextView(markdown: card.markdownAnswer, ivoryInk: paperInk)
            }

            if let imgData = card.snapshotJPEGData, let nsImg = NSImage(data: imgData) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 126)
                        .clipped()
                    Text("放大原图")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .padding(6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .onTapGesture {
                    onPreviewImage?(imgData)
                }
            }

            if let mermaid = card.mermaidBlock, !mermaid.isEmpty {
                MermaidDiagramCanvasView(mermaidCode: mermaid)
            }

            HStack(spacing: 6) {
                Text(card.triggerReason.displayName)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(ink.opacity(0.68))
                if !card.contextSummary.isEmpty {
                    Text("· \(card.contextSummary)")
                        .font(.system(size: 9))
                        .foregroundStyle(ink.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer()
                if card.isStreaming {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                } else {
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(card.markdownAnswer, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundStyle(ink.opacity(0.68))
                    }
                    .buttonStyle(.plain)
                    .help("复制这段回答全文")
                }
            }
        }
        .padding(.bottom, 6)
    }
}

struct CompactVoicePulseView: View {
    let windowLevel: Float
    let micLevel: Float
    let palette: PrismPalette

    var body: some View {
        HStack(spacing: 2) {
            bar(level: windowLevel * 0.68, fill: AnyShapeStyle(palette.darkSurfaceHighlight.opacity(0.75)))
            bar(level: windowLevel, fill: AnyShapeStyle(palette.darkSurfaceHighlight))
            bar(level: windowLevel * 0.80, fill: AnyShapeStyle(palette.darkSurfaceHighlight.opacity(0.85)))
            if micLevel > 0.001 {
                bar(level: micLevel, fill: AnyShapeStyle(Color.mint))
            }
        }
        .frame(height: 12)
    }

    private func bar(level: Float, fill: AnyShapeStyle) -> some View {
        let h = max(3, min(12, 3 + CGFloat(level) * 9))
        return Capsule()
            .fill(fill)
            .frame(width: 2.5, height: h)
            .animation(.easeOut(duration: 0.08), value: level)
    }
}

private struct ListenInlineSettingsCard: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    var onDone: () -> Void
    var onOpenFullSettings: () -> Void
    @State private var refreshNonce: Int = 0

    var body: some View {
        let config = coordinator.currentConfig
        let _ = refreshNonce

        VStack(spacing: 0) {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.darkSurfaceHighlight)
                Text("听窗内联设置")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("完成", action: onDone)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.accentInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(palette.accentGradient, in: Capsule())
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.08))

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本次会话回答篇幅")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                        HStack(spacing: 6) {
                            ForEach(ListenAnswerLength.allCases) { len in
                                let selected = coordinator.answerLength == len
                                Button {
                                    coordinator.setAnswerLength(len)
                                    refreshNonce &+= 1
                                } label: {
                                    Text(len.displayName)
                                        .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(.white.opacity(selected ? 0.98 : 0.72))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            selected ? palette.floatingChipOnFill : Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(selected ? palette.floatingChipOnBorder : Color.white.opacity(0.08), lineWidth: 0.85)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(spacing: 8) {
                        inlineToggleRow(
                            title: "停顿自动接话建议",
                            subtitle: "默认关闭；开启后在对方停顿达到设定秒数且看似提问时自动给出参考回复",
                            isOn: coordinator.autoAnswerEnabled
                        ) {
                            coordinator.toggleAutoAnswer()
                            refreshNonce &+= 1
                        }

                        if coordinator.autoAnswerEnabled {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("停顿多久触发")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.84))
                                    Spacer()
                                    Text(String(format: "%.1f 秒", Double(config.silenceTailMs) / 1000.0))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.cyan)
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(config.silenceTailMs) / 1000.0 },
                                        set: { secs in
                                            coordinator.setSilenceTailMs(Int((secs * 1000.0).rounded()))
                                            refreshNonce &+= 1
                                        }
                                    ),
                                    in: 1.0...8.0,
                                    step: 0.5
                                )
                                .controlSize(.small)

                                HStack {
                                    Text("两次接话最小冷却")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.84))
                                    Spacer()
                                    Text("\(Int(config.autoAnswerCooldownSeconds.rounded())) 秒")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.cyan)
                                }
                                Slider(
                                    value: Binding(
                                        get: { config.autoAnswerCooldownSeconds },
                                        set: { secs in
                                            coordinator.setAutoAnswerCooldownSeconds(secs)
                                            refreshNonce &+= 1
                                        }
                                    ),
                                    in: 5.0...60.0,
                                    step: 5.0
                                )
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }

                        inlineToggleRow(
                            title: "严格资料模式",
                            subtitle: "仅依据绑定的代码库、PDF 与画面事实作答，降低自由发挥",
                            isOn: coordinator.seminarStrictMode
                        ) {
                            coordinator.toggleSeminarStrictMode()
                            refreshNonce &+= 1
                        }

                        inlineToggleRow(
                            title: "共享屏幕时隐藏听窗",
                            subtitle: "在支持的共享和录屏应用中隐藏听窗面板",
                            isOn: config.stealthShareHidden
                        ) {
                            coordinator.toggleStealthShareHidden()
                            refreshNonce &+= 1
                        }
                    }

                    Button(action: onOpenFullSettings) {
                        HStack {
                            Text("语音引擎、语种与 AI 模型设置")
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Text("偏好设置 →")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.darkSurfaceHighlight)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inlineToggleRow(title: String, subtitle: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.56))
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? Color.green.opacity(0.85) : Color.white.opacity(0.16))
                    .frame(width: 30, height: 17)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(.white)
                            .frame(width: 13, height: 13)
                            .padding(2)
                    }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
