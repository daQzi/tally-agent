import AppKit
import DingPinCore
import ScreenCaptureKit
import SwiftUI

public enum MainHomeSection: String, CaseIterable, Identifiable {
    case bots
    case extensions
    case phoneRemote
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bots: return L10n.tr("bot.home", default: "工作台")
        case .extensions: return "技能与插件"
        case .phoneRemote: return L10n.tr("nav.remote", default: "手机伴侣")
        case .settings: return L10n.tr("nav.settings", default: "设置")
        }
    }

    public var symbol: String {
        switch self {
        case .bots: return "rectangle.split.2x1"
        case .extensions: return "puzzlepiece.extension"
        case .phoneRemote: return "iphone"
        case .settings: return "gearshape"
        }
    }

}

@MainActor
public final class MainHomeWindowController: NSObject, NSWindowDelegate {
    private weak var appState: AppState?
    private var window: NSWindow?
    private let uiState = MainHomeUIState()
    public var onWindowVisibilityChanged: (() -> Void)?
    public var isOpen: Bool { window != nil && (window?.isVisible ?? false) }
    public var isKeyWindow: Bool { uiState.windowIsKey }

    public func show(
        appState: AppState,
        section: MainHomeSection = .bots,
        settingsSection: SettingsSection? = nil,
        listenHubSection: ListenHubSection? = nil
    ) {
        self.appState = appState
        uiState.selectedSection = section
        if let settingsSection {
            uiState.selectedSettingsSection = settingsSection
        }
        uiState.requestedListenHubSection = listenHubSection
        if section != .bots { appState.bots.closePanels() }

        if let existing = window {
            existing.appearance = ThemeManager.shared.preferredNSAppearance
            onWindowVisibilityChanged?()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1020, height: 688),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Tally"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.appearance = ThemeManager.shared.preferredNSAppearance
        win.minSize = NSSize(width: 860, height: 580)
        win.isReleasedWhenClosed = false
        win.delegate = self

        let hosting = NSHostingController(rootView: MainHomeRootView(appState: appState, uiState: uiState))
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: 1020, height: 688))
        win.center()
        window = win
        onWindowVisibilityChanged?()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func refreshAppearance() {
        window?.appearance = ThemeManager.shared.preferredNSAppearance
    }

    public func close() {
        window?.close()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        uiState.windowIsKey = true
        onWindowVisibilityChanged?()
    }

    public func windowDidResignKey(_ notification: Notification) {
        uiState.windowIsKey = false
    }

    public func windowWillClose(_ notification: Notification) {
        appState?.bots.closePanels()
        uiState.windowIsKey = false
        window?.contentViewController = nil
        window = nil
        onWindowVisibilityChanged?()
        DiagnosticLogger.ui.debug("MainHomeWindow closed and released")
    }
}

@Observable
@MainActor
final class MainHomeUIState {
    var windowIsKey = false
    var selectedSection: MainHomeSection = .bots
    var selectedSettingsSection: SettingsSection = .general
    var requestedListenHubSection: ListenHubSection? = nil
}

private struct MainHomeRootView: View {
    @Bindable var appState: AppState
    @Bindable var uiState: MainHomeUIState

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isShowingIntroOverlay: Bool = false
    @State private var isShowingHelpSheet: Bool = false
    @State private var replayIntroAfterHelp: Bool = false
    @State private var helpSheetTab: Int = 0
    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    var body: some View {
        let _ = appState.persisted.visualTheme
        let _ = appState.persisted.appearanceMode
        let _ = appState.languageRevision
        let waitingForFirstWindow = !appState.hasPlayedLaunchIntro && !isShowingIntroOverlay &&
            appState.persisted.playLaunchIntroAnimation

        ZStack {
            if appState.canUseMainFeatures && appState.launchUpdate == nil && !waitingForFirstWindow {
                detailArea(palette: palette)
                    .background(palette.homeBackground)
                    .foregroundStyle(palette.homeInk)
            } else {
                palette.homeBackground.ignoresSafeArea()
                if !isShowingIntroOverlay && !waitingForFirstWindow {
                    if appState.startupUpdateCheckComplete, let release = appState.requiredUpdate ?? appState.launchUpdate {
                        launchUpdateDialog(release, required: appState.requiredUpdate != nil)
                    } else {
                        ProgressView(L10n.tr("update.checking", default: "Checking for updates…"))
                    }
                }
            }

            if isShowingIntroOverlay {
                LaunchIntroOverlayView(style: appState.persisted.launchIntroStyle) {
                    appState.hasPlayedLaunchIntro = true
                    isShowingIntroOverlay = false
                    appState.runPendingStartupPermissionCheckAfterHomeEntered()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // On-demand Split Permission Sheet inside Home Window (shown strictly after intro finishes)
            if !isShowingIntroOverlay, !waitingForFirstWindow, appState.canUseMainFeatures, appState.launchUpdate == nil,
               let scenario = appState.activePermissionGuideScenario {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .onTapGesture {
                        appState.dismissPermissionGuide()
                    }

                PermissionGuideModalView(
                    scenario: scenario,
                    permissionManager: PermissionManager(),
                    onContinue: {
                        appState.completePermissionGuideAndContinue()
                    },
                    onDismiss: {
                        appState.dismissPermissionGuide()
                    }
                )
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: uiState.windowIsKey, initial: true) { _, isKey in
            guard isKey, !appState.hasPlayedLaunchIntro, !isShowingIntroOverlay else { return }
            if appState.persisted.playLaunchIntroAnimation {
                isShowingIntroOverlay = true
            } else {
                appState.hasPlayedLaunchIntro = true
                appState.runPendingStartupPermissionCheckAfterHomeEntered()
            }
        }
        .sheet(isPresented: $isShowingHelpSheet, onDismiss: {
            if replayIntroAfterHelp {
                replayIntroAfterHelp = false
                isShowingIntroOverlay = true
            }
        }) {
            HomeHelpAndAboutSheet(
                appState: appState,
                palette: palette,
                selectedTab: $helpSheetTab,
                onDismiss: { isShowingHelpSheet = false },
                onReplayIntro: {
                    replayIntroAfterHelp = true
                    isShowingHelpSheet = false
                }
            )
            .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        }
    }

    private func launchUpdateDialog(_ release: MacUpdateRelease, required: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr(required ? "update.required_title" : "update.available_title", default: "Tally Update"))
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Text(L10n.format(
                required ? "update.required_message" : "update.available",
                default: "Update to %@.", "v\(release.shortVersion)"
            ))
            .foregroundStyle(palette.homeMuted)
            if appState.isCheckingForUpdates {
                ProgressView(L10n.tr("update.checking", default: "Checking for updates…"))
                    .controlSize(.small)
            } else if appState.updateInstallFailed {
                Text(L10n.tr("update.install_failed", default: "Could not open the installer."))
                    .foregroundStyle(palette.homeMuted)
            } else if case .failed = appState.updateCheckOutcome {
                Text(L10n.tr("update.check_unavailable", default: "Could not check for updates."))
                    .foregroundStyle(palette.homeMuted)
            }

            HStack {
                if required {
                    Button(L10n.tr("update.quit", default: "Quit")) { NSApp.terminate(nil) }
                    Button(L10n.tr("update.retry_check", default: "Check Again")) { appState.checkForUpdatesNow() }
                        .disabled(appState.isCheckingForUpdates)
                } else {
                    Button(L10n.tr("update.remind_later", default: "Later")) { appState.dismissLaunchUpdate() }
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button(L10n.tr("update.now", default: "Update Now")) { appState.installAvailableUpdate() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(appState.isCheckingForUpdates)
            }
        }
        .frame(width: 380)
        .padding(24)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.homeBorder))
    }

    private var appVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.9.0"
    }

    // MARK: - Desktop navigation

    private func detailArea(palette: PrismPalette) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    TallyLogo().frame(width: 38, height: 38)
                    Text("Tally").font(.system(size: 24, weight: .light))
                }.padding(.bottom, 18)
                BotConversationList(host: appState, palette: palette, uiState: uiState)
                sidebarButton(.extensions, palette: palette)
                sidebarButton(.phoneRemote, palette: palette)
                EngravedLine().padding(.vertical, 6)
                sidebarButton(.settings, palette: palette).padding(.bottom, 10)
            }
            .padding(.horizontal, 14).padding(.top, 24)
            .frame(width: 204, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(WorkbenchSurface(palette: palette, sidebar: true))
            .overlay(alignment: .trailing) { Rectangle().fill(palette.homeBorder).frame(width: 1) }

            VStack(alignment: .leading, spacing: 0) {
                BotWorkbenchBar(palette: palette, host: appState, ui: uiState) {
                    helpSheetTab = 0; isShowingHelpSheet = true
                }
                if let suggestion = appState.meetingDetector.pendingMeetingSuggestion {
                    meetingReminderStrip(suggestion, palette: palette)
                        .padding(.horizontal, BrushedReelTokens.pageMargin)
                }

                Group {
                    switch uiState.selectedSection {
                    case .bots:
                        BotHomeView(host: appState, palette: palette)
                    case .extensions:
                        BotExtensionsView(host: appState, palette: palette, ui: uiState)
                    case .phoneRemote:
                        PhoneRemoteHomeContentView(appState: appState, palette: palette)
                    case .settings:
                        SettingsRootView(appState: appState, selectedSection: $uiState.selectedSettingsSection)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(alignment: .bottom) {
                WorkbenchSurface(palette: palette)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.homeBackground)
    }

    private func sidebarButton(_ section: MainHomeSection, palette: PrismPalette) -> some View {
        let selected = uiState.selectedSection == section
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: Double(BrushedReelTokens.screenMs) / 1000)) {
                appState.bots.closePanels()
                uiState.requestedListenHubSection = nil
                uiState.selectedSection = section
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: section.symbol)
                    .foregroundStyle(selected ? palette.homeInk : palette.homeMuted)
                    .frame(width: 20, height: 22)
                Text(section.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if section == .settings && appState.updateBannerVisibility == .badgeOnly {
                    Circle().fill(palette.homeInk).frame(width: 5, height: 5)
                }
            }
            .font(.system(size: 13, weight: selected ? .medium : .regular))
            .foregroundStyle(selected ? palette.homeAccent : palette.homeMuted)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func meetingReminderStrip(_ banner: MeetingQuickStartBanner, palette: PrismPalette) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(banner.isOngoing ? palette.homeInk : palette.homeMuted)
                .frame(width: 8, height: 8)
            Text(banner.title)
                .font(.system(size: 12.5, weight: .semibold))
            Text("· \(banner.subtitle)")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.homeMuted)
            Spacer()

            Button("准备会议纪要") {
                appState.startMeetingListen(for: banner.meetingItem)
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))

            Button {
                appState.meetingDetector.dismissCurrentSuggestion()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.homeMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
        .background(palette.homeSoftPillTint.opacity(0.65))
    }
}

private struct PhoneRemoteHomeContentView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @State private var controller: CompanionController?

    var body: some View {
        Group {
            if let controller {
                CompanionWorkspaceContentView(appState: appState, companion: controller)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
            } else {
                ProgressView("正在启动手机伴侣服务…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            let c = appState.ensureCompanionController()
            c.refreshNetworkAddresses()
            if !c.isRunning && !c.isStarting {
                Task { @MainActor in
                    await c.start()
                }
            }
            controller = c
        }
    }
}

private struct HomeHelpAndAboutSheet: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @Binding var selectedTab: Int
    let onDismiss: () -> Void
    let onReplayIntro: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $selectedTab) {
                    Text("使用指南与快捷键").tag(0)
                    Text("关于 Tally").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)

                Spacer()

                Button("关闭", action: onDismiss)
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(palette.homeTopbar)

            Rectangle()
                .fill(palette.homeBorder)
                .frame(height: 0.5)

            if selectedTab == 0 {
                GuideHomeContentView(appState: appState, palette: palette)
            } else {
                AboutHomeContentView(appState: appState, palette: palette, onDismiss: onDismiss, onReplayIntro: onReplayIntro)
            }
        }
        .frame(width: 740, height: 540)
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
    }
}

// MARK: - Section 5: 使用指南与权限检查

private struct GuideHomeContentView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("全局快捷键速查")
                        .font(.system(size: 14, weight: .semibold))

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        shortcutRow("⌃⌥P", title: "新建关注", desc: "选择一个应用窗口，在对话里确认关注范围")
                        shortcutRow("⌃⌥L", title: "会议纪要", desc: "开始新的会议对话或返回正在记录的对话")
                        shortcutRow("⌃⌥W", title: "隐藏 / 显示全部预览", desc: "隐藏桌面预览后，后台监控继续运行")
                        shortcutRow("⌃⌥S", title: "屏幕共享隐身切换", desc: "腾讯会议 / 飞书共享屏幕隐藏自身")
                        shortcutRow("Esc", title: "收起抽屉成小药丸", desc: "不影响正在进行的关注")
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("系统权限健康检查")
                        .font(.system(size: 14, weight: .semibold))

                    permissionRow(
                        title: "屏幕录制",
                        granted: appState.hasScreenRecordingPermission(),
                        desc: "实时低功耗捕获应用窗口画面"
                    ) {
                        appState.presentPermissionGuide(for: .pin)
                    }

                    permissionRow(
                        title: "设备控制与辅助功能",
                        granted: appState.passthroughPermissionStatus().isFullyVerified,
                        desc: "键鼠穿透、后台静默发送命令与跨桌面拉窗"
                    ) {
                        appState.presentPermissionGuide(for: .accessibility)
                    }

                    permissionRow(
                        title: "语音识别与麦克风",
                        granted: appState.hasSpeechRecognitionPermission(),
                        desc: "本地端侧语音转文字上屏（完全离线可用）"
                    ) {
                        appState.presentPermissionGuide(for: .listen)
                    }

                    permissionRow(
                        title: "Apple 日历（只读）",
                        granted: appState.hasCalendarPermission(),
                        desc: "获取今日会议日程并在会前提醒「一键开听」"
                    ) {
                        appState.presentPermissionGuide(for: .calendar)
                    }
                }
            }
            .padding(24)
        }
    }

    private func shortcutRow(_ keys: String, title: String, desc: String) -> some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.homeInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(palette.homeSidebar, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.homeMuted)
            }
            Spacer()
        }
        .padding(12)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 1))
    }

    private func permissionRow(title: String, granted: Bool, desc: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? palette.homeInk : palette.homeMuted)
                .font(.system(size: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.homeMuted)
            }
            Spacer()
            Button(granted ? "已就绪" : "前往授权", action: action)
                .buttonStyle(DingPinButtonStyle(granted ? .subtle : .secondary, size: .compact, palette: palette))
        }
        .padding(12)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 1))
    }
}

// MARK: - Section 7: 关于、本地用量透明卡与离线授权

private struct AboutHomeContentView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    let onDismiss: () -> Void
    let onReplayIntro: () -> Void

    @State private var telemetry = MemoryAndPowerSnapshot.sampleCurrentProcess()
    @State private var benchmarkFeedback: String?

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "2"
        return "v\(short) (\(build))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Hero Centered Brand Card with clickable replay
                VStack(spacing: 12) {
                    Button(action: onReplayIntro) {
                        PrismBrandMark(size: 76, palette: palette)
                    }
                    .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
                    .help("重播开屏动画")

                    VStack(spacing: 4) {
                        let tagline = L10n.tr("app.tagline", default: "给重要窗口，装一盏哨灯。")
                        Text("Tally")
                            .font(.system(size: 20, weight: .bold))
                        Text(tagline)
                        Text(L10n.tr("app.story", default: "Tally Light 是演播室摄像机上的直播指示灯。"))
                            .font(.body).multilineTextAlignment(.center).frame(maxWidth: 420).padding(.vertical, 6)
                        Text(appVersionText)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.homeMuted)
                    }

                    Button {
                        onReplayIntro()
                    } label: {
                        Label("重播开屏动画（\(appState.persisted.launchIntroStyle.displayName)）", systemImage: "play.circle")
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, palette: palette))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 1))

                // Transparent Local Usage Telemetry Cards
                VStack(alignment: .leading, spacing: 10) {
                    Text("本机透明运行与用量统计")
                        .font(.system(size: 13.5, weight: .semibold))

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                        usageCard(
                            title: "AI 问答次数",
                            value: "\(appState.persisted.localAICallCount) 次",
                            sub: "直接使用自带 Key / 本地引擎"
                        )
                        usageCard(
                            title: "语音转写时长",
                            value: "\(max(0, appState.persisted.localTranscribedSeconds / 60)) 分钟",
                            sub: "音频全程端侧或直连模型"
                        )
                        usageCard(
                            title: "本地知识库索引",
                            value: "\(appState.totalLocalKnowledgeChunks()) 片段",
                            sub: "SQLite FTS5 全文瞬时检索"
                        )
                    }
                }

                // Updates & Telemetry Card
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Button(L10n.tr("update.about_title", default: "About & Updates")) {
                            onDismiss()
                            appState.openMainHome(section: .settings, settingsSection: .about)
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        Spacer()

                        Text(String(format: "内存 %.1f MB · 空闲唤醒 %llu", telemetry.physicalFootprintMB, telemetry.packageIdleWakeups))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.homeMuted)

                        Button("复制基准报告") {
                            telemetry = MemoryAndPowerSnapshot.sampleCurrentProcess()
                            benchmarkFeedback = appState.copyPowerBenchmarkReport()
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    }

                    if let benchmarkFeedback {
                        Text(benchmarkFeedback)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.green)
                    }
                }
                .padding(16)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 1))
            }
            .padding(24)
        }
        .onAppear {
            telemetry = MemoryAndPowerSnapshot.sampleCurrentProcess()
        }
    }

    private func usageCard(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.homeMuted)
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.homeInk)
            Text(sub)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.homeMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 1))
    }
}
