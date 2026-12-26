import TallySharedUI
import AppKit
import DingPinCore
import SwiftUI
import UniformTypeIdentifiers

public enum SettingsSection: String, CaseIterable, Identifiable {
    case account
    case general
    case watchAndListen
    case phoneRemote
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .account: return "账号与会员"
        case .general: return L10n.tr("settings.section.general", default: "通用")
        case .watchAndListen: return "胶囊与提醒"
        case .phoneRemote: return L10n.tr("settings.section.phone_remote", default: "手机远控")
        case .about: return L10n.tr("update.about_title", default: "About & Updates")
        }
    }

    public var symbol: String {
        switch self {
        case .account: return "person.crop.circle"
        case .general: return "gearshape"
        case .watchAndListen: return "bell.badge"
        case .phoneRemote: return "iphone"
        case .about: return "info.circle"
        }
    }
}

struct SettingsRootView: View {
    @Bindable var appState: AppState
    @Binding var selectedSection: SettingsSection
    var onBack: (() -> Void)? = nil
    var hideRootTopBar: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var showingSubpage = false

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    var body: some View {
        let _ = appState.persisted.visualTheme
        let _ = appState.persisted.appearanceMode
        let _ = appState.languageRevision

        VStack(spacing: 0) {
            if showingSubpage || !hideRootTopBar {
                compactHeader
                Rectangle().fill(palette.homeBorder).frame(height: 0.5)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if showingSubpage {
                        subpageContent
                    } else {
                        settingsHome
                    }
                }
                .padding(14)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
        .onAppear {
            showingSubpage = selectedSection != .general
        }
        .onChange(of: selectedSection) { _, newValue in
            showingSubpage = newValue != .general
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 6) {
            Button {
                if showingSubpage {
                    showingSubpage = false
                    selectedSection = .general
                } else {
                    onBack?()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L10n.tr("common.back", default: "返回"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(palette.homeMuted)
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text(showingSubpage ? selectedSection.title : L10n.tr("settings.compact.title", default: "设置"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.homeInk)

            Spacer()

            Color.clear.frame(width: 46, height: 1)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(palette.homeTopbar)
    }

    @ViewBuilder
    private var subpageContent: some View {
        switch selectedSection {
        case .account:
            AccountSettingsView(appState: appState, palette: palette)
        case .general:
            GeneralSettingsView(appState: appState, palette: palette)
        case .watchAndListen:
            WatchAndListenSettingsView(appState: appState, palette: palette)
        case .phoneRemote:
            PhoneRemoteSettingsView(appState: appState, palette: palette)
        case .about:
            AboutUpdateSettingsView(appState: appState, palette: palette) {
                selectedSection = .phoneRemote
                showingSubpage = true
            }
        }
    }

    private var settingsHome: some View {
        let currentVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return VStack(alignment: .leading, spacing: 14) {
            if appState.cloudAccount.isFeatureEnabled {
                accountRow
            }

            settingsGroup(L10n.tr("settings.compact.basic", default: "基础")) {
                toggleRow(
                    symbol: "power",
                    title: L10n.tr("settings.general.launch_login", default: "开机自启"),
                    isOn: Binding(
                        get: { appState.launchAtLogin },
                        set: { appState.setLaunchAtLogin($0) }
                    )
                )
                if appState.loginItemStatus == .requiresApproval {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text(L10n.tr("settings.general.launch_approval_hint", default: "需要在「系统设置 → 登录项」中手动允许后生效"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.homeMuted)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button(L10n.tr("settings.general.open_login_items", default: "打开登录项设置")) {
                            appState.openLoginItemsSettings()
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "lock.open.desktopcomputer",
                    title: "锁屏远程解锁服务",
                    isOn: Binding(
                        get: { appState.unlockDaemonStatus.isRegistered },
                        set: { appState.setUnlockDaemonEnabled($0) }
                    )
                )
                .disabled(appState.unlockDaemonStatus == .notInApplications)
                if appState.unlockDaemonStatus == .requiresApproval || appState.unlockDaemonStatus == .notInApplications || appState.unlockDaemonError != nil {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(appState.unlockDaemonStatus == .requiresApproval ? .orange : palette.homeMuted)
                        Text(
                            appState.unlockDaemonError ?? (
                                appState.unlockDaemonStatus == .requiresApproval
                                    ? "请在「系统设置 → 通用 → 登录项与扩展」中批准 Tally 后台解锁服务"
                                    : "将 Tally Agent.app 拖入「应用程序 (/Applications)」文件夹后即可启用锁屏解锁"
                            )
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.homeMuted)
                        .lineLimit(2)
                        Spacer(minLength: 4)
                        if appState.unlockDaemonStatus == .requiresApproval {
                            Button("打开登录项设置") {
                                appState.openLoginItemsSettings()
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
                SettingsRowDivider(palette: palette)
                HStack(spacing: 9) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                        .frame(width: 18)
                    Text(L10n.tr("theme.title", default: "应用外观"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Picker("", selection: Binding(
                        get: { appState.persisted.appearanceMode },
                        set: { appState.setAppearanceMode($0) }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 146)
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                SettingsRowDivider(palette: palette)
                HStack(spacing: 9) {
                    Image(systemName: "globe")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                        .frame(width: 18)
                    Text(L10n.tr("lang.title", default: "界面语言"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Picker("", selection: Binding(
                        get: { appState.persisted.appLanguage },
                        set: { appState.setAppLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 136)
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                SettingsRowDivider(palette: palette)
                navRow(symbol: "command", title: L10n.tr("settings.general.permissions_card", default: "权限与快捷键"), section: .general)
            }

            settingsGroup(L10n.tr("settings.compact.capsule_alerts", default: "胶囊与提醒")) {
                toggleRow(
                    symbol: "capsule",
                    title: L10n.tr("settings.compact.show_capsule", default: "显示桌面胶囊"),
                    isOn: Binding(
                        get: { appState.persisted.studioCapsuleVisible },
                        set: { appState.setCapsuleVisible($0) }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "bubble.left",
                    title: "待确认/异常时弹出单行轻提示",
                    isOn: Binding(
                        get: { appState.persisted.studioCapsuleAlertPeekEnabled },
                        set: {
                            appState.persisted.studioCapsuleAlertPeekEnabled = $0
                            appState.schedulePersist()
                        }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "checkmark.circle",
                    title: "切回原窗口自动消退提醒",
                    isOn: Binding(
                        get: { appState.persisted.autoDismissAlertsOnFocus },
                        set: {
                            appState.persisted.autoDismissAlertsOnFocus = $0
                            appState.schedulePersist()
                        }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "rectangle.compress.vertical",
                    title: L10n.tr("settings.compact.auto_tuck", default: "闲置自动缩边"),
                    isOn: Binding(
                        get: { appState.persisted.studioCapsuleAutoTuck },
                        set: {
                            appState.persisted.studioCapsuleAutoTuck = $0
                            if !$0 { appState.studioDrawerState.isTucked = false }
                            appState.schedulePersist()
                            appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
                        }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "eye.slash",
                    title: L10n.tr("settings.general.stealth", default: "共享屏幕时隐身"),
                    isOn: Binding(
                        get: { appState.isStealthEnabled },
                        set: { appState.setStealthEnabled($0) }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "bell.slash",
                    title: L10n.tr("settings.alerts.pause_all", default: "暂停全部提醒"),
                    isOn: Binding(
                        get: { appState.persisted.watchAlertsPaused },
                        set: { paused in
                            appState.persisted.watchAlertsPaused = paused
                            appState.schedulePersist()
                        }
                    )
                )
                SettingsRowDivider(palette: palette)
                navRow(symbol: "bell.badge", title: L10n.tr("settings.compact.alerts_tools_push", default: "提醒、工具与外部推送"), section: .watchAndListen)
            }

            settingsGroup(L10n.tr("agent.compact.phone_remote", default: "手机远控")) {
                toggleRow(
                    symbol: "iphone",
                    title: L10n.tr("settings.compact.auto_start_remote", default: "启动时自动开启远控"),
                    isOn: Binding(
                        get: { appState.persisted.autoStartRemoteHost },
                        set: { appState.setAutoStartRemoteHost($0) }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "sun.max",
                    title: L10n.tr("settings.compact.keep_awake", default: "保持电脑常亮不锁屏"),
                    isOn: Binding(
                        get: { appState.persisted.manualKeepAwakeEnabled },
                        set: { appState.setManualKeepAwake($0) }
                    )
                )
                SettingsRowDivider(palette: palette)
                toggleRow(
                    symbol: "hand.tap",
                    title: L10n.tr("remote.allow_control", default: "允许手机操控电脑"),
                    isOn: Binding(
                        get: { appState.companionController?.allowControl ?? true },
                        set: { allowed in
                            appState.ensureCompanionController().allowControl = allowed
                        }
                    )
                )
                SettingsRowDivider(palette: palette)
                navRow(symbol: "network", title: L10n.tr("settings.compact.network_permissions_diag", default: "网络、权限与诊断"), section: .phoneRemote)
            }

            settingsGroup(L10n.tr("settings.compact.about", default: "关于")) {
                navRow(symbol: "info.circle", title: L10n.tr("update.about_title", default: "关于与更新"), value: "v\(currentVer)", section: .about)
            }
        }
    }

    private var accountRow: some View {
        let cloud = appState.cloudAccount
        return Button {
            selectedSection = .account
            showingSubpage = true
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(palette.homeSoftSelection)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Text((cloud.user?.displayName ?? cloud.user?.identifier ?? "T").prefix(1).uppercased())
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.homeInk)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(cloud.user?.displayName.isEmpty == false ? cloud.user!.displayName : (cloud.user?.identifier ?? "Tally Cloud"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                        .lineLimit(1)
                    Text("\(cloud.isPro ? "Pro" : "Free") · \(L10n.format("settings.compact.bound_hosts", default: "已绑 %d/%d 台", cloud.activeHostCount, cloud.maxBoundHosts))")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.homeMuted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.homeMuted)
            }
            .padding(.horizontal, 12)
            .frame(height: 52)
            .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.homeBorder, lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    private func settingsGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.homeMuted)
                .padding(.horizontal, 2)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.homeBorder, lineWidth: 0.6)
            )
        }
    }

    private func toggleRow(
        symbol: String,
        title: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.homeMuted)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(palette.homeInk)
                .lineLimit(1)
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.homeSwitchAccent)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    private func navRow(symbol: String, title: String, value: String = "", section: SettingsSection) -> some View {
        Button {
            selectedSection = section
            showingSubpage = true
        } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.homeMuted)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.homeInk)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !value.isEmpty {
                    Text(value)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.homeMuted)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 1. 权限与快捷键（次级子页，与外层零重复）

private struct GeneralSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    @State private var recordingAction: HotkeyAction?
    @State private var localMonitor: Any?
    @State private var hasScreenPermission = CGPreflightScreenCaptureAccess()
    @State private var passthroughStatus = PassthroughPermissionStatus(
        accessibilityTrusted: false,
        postEventPreflight: false
    )
    @State private var notifState: SimplePermissionState = .notDetermined
    @State private var speechState: SimplePermissionState = .notDetermined
    @State private var copiedAIDiag = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardGroup(
                title: L10n.tr("settings.compact.open_home_on_launch", default: "启动行为"),
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "macwindow",
                    title: L10n.tr("settings.compact.open_home_on_launch", default: "启动时打开主窗口"),
                    subtitle: L10n.tr("settings.general.launch_login_sub", default: "关闭后启动仅静默常驻菜单栏与桌面胶囊"),
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.openHomeOnLaunch },
                        set: {
                            appState.persisted.openHomeOnLaunch = $0
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "sparkles",
                    title: "启动开场动画",
                    subtitle: "默认关闭，开启后首次打开主窗口播放品牌过场动画",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.playLaunchIntroAnimation },
                        set: {
                            appState.persisted.playLaunchIntroAnimation = $0
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }
            }

            SettingsCardGroup(
                title: L10n.tr("settings.general.permissions_card", default: "系统权限与全局快捷键"),
                palette: palette
            ) {
                if !hasScreenPermission || !passthroughStatus.isFullyVerified {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("核心权限尚未全部开启（屏幕录制 + 辅助功能）")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Button("一键打开双权限引导") {
                            appState.showStartupCorePermissionGuideIfNeeded(force: true)
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.08))

                    SettingsRowDivider(palette: palette)
                }

                permissionStatusRow("屏幕录制（手机远控画面传输时需要）", granted: hasScreenPermission) {
                    appState.presentPermissionGuide(for: .pin)
                }
                SettingsRowDivider(palette: palette)
                permissionStatusRow("辅助功能（手机远控操控与跳回窗口）", granted: passthroughStatus.isFullyVerified) {
                    appState.presentPermissionGuide(for: .accessibility)
                }
                SettingsRowDivider(palette: palette)
                permissionStatusRow("系统通知（Agent 待确认/完成提醒）", granted: notifState == .authorized) {
                    Task { @MainActor in
                        _ = await appState.requestNotificationPermission()
                        notifState = await appState.notificationPermissionState()
                    }
                }
                SettingsRowDivider(palette: palette)
                permissionStatusRow("语音识别（远控与回复语音转文字）", granted: speechState == .authorized) {
                    Task { @MainActor in
                        _ = await appState.requestSpeechRecognitionPermission()
                        speechState = appState.speechRecognitionPermissionState()
                    }
                }
                SettingsRowDivider(palette: palette)
                HStack {
                    Image(systemName: appState.unlockDaemonStatus == .enabled ? "checkmark.circle.fill" : "lock.open.desktopcomputer")
                        .foregroundStyle(appState.unlockDaemonStatus == .enabled ? Color.green : palette.homeMuted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("锁屏远程解锁服务（突破系统锁屏安全输入）")
                            .font(.system(size: 12.5))
                        if appState.unlockDaemonStatus == .notInApplications {
                            Text("需先将 Tally Agent.app 放入 /Applications 目录")
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.homeMuted)
                        } else if appState.unlockDaemonStatus == .requiresApproval {
                            Text("已在系统注册，请在「登录项与扩展」中批准")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    if appState.unlockDaemonStatus == .requiresApproval {
                        Button("去批准") { appState.openLoginItemsSettings() }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    } else {
                        Toggle("", isOn: Binding(
                            get: { appState.unlockDaemonStatus.isRegistered },
                            set: { appState.setUnlockDaemonEnabled($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(palette.homeSwitchAccent)
                        .disabled(appState.unlockDaemonStatus == .notInApplications)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8.5)
                SettingsRowDivider(palette: palette)
                HStack {
                    Button("打开全量权限清单") {
                        appState.showStartupCorePermissionGuideIfNeeded(force: true)
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    Spacer()
                    Button(copiedAIDiag ? "已复制脱敏排障信息" : "复制排障信息给 AI") {
                        Task { @MainActor in
                            _ = await appState.copyAITroubleshootPrompt(
                                scenario: "macOS 权限、解锁服务或连接异常",
                                error: appState.unlockDaemonError ?? ""
                            )
                            copiedAIDiag = true
                            try? await Task.sleep(for: .seconds(2.2))
                            copiedAIDiag = false
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8.5)

                ForEach(HotkeyAction.agentShortcutCases) { action in
                    SettingsRowDivider(palette: palette)
                    let binding = appState.hotkeyBindings[action] ?? HotkeySpec.defaultBindings[action]!
                    HStack {
                        Text(action.displayTitle)
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Button(recordingAction == action ? "按下新快捷键…" : (binding.isEnabled ? binding.displayString : "未设置")) {
                            beginRecording(action)
                        }
                        .buttonStyle(DingPinButtonStyle(recordingAction == action ? .primary : .secondary, size: .compact, palette: palette))

                        Button("清除") {
                            appState.clearHotkey(action)
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8.5)
                }

                SettingsRowDivider(palette: palette)

                HStack {
                    Button("恢复默认快捷键") {
                        appState.resetDefaultHotkeys()
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            refreshPermissionStates()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStates()
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func permissionStatusRow(_ title: String, granted: Bool, onFix: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(title)
                .font(.system(size: 12.5))
            Spacer()
            Button(granted ? "已授权" : "引导授权", action: onFix)
                .buttonStyle(DingPinButtonStyle(granted ? .subtle : .secondary, size: .compact, palette: palette))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8.5)
    }

    private func refreshPermissionStates() {
        hasScreenPermission = appState.hasScreenRecordingPermission()
        passthroughStatus = appState.passthroughPermissionStatus()
        speechState = appState.speechRecognitionPermissionState()
        appState.refreshLaunchAtLoginStatus()
        Task { @MainActor in
            notifState = await appState.notificationPermissionState()
        }
    }

    private func beginRecording(_ action: HotkeyAction) {
        stopRecording()
        recordingAction = action
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            var carbonMods: UInt32 = 0
            if event.modifierFlags.contains(.control) { carbonMods |= HotkeyBinding.CarbonModifier.control }
            if event.modifierFlags.contains(.option) { carbonMods |= HotkeyBinding.CarbonModifier.option }
            if event.modifierFlags.contains(.shift) { carbonMods |= HotkeyBinding.CarbonModifier.shift }
            if event.modifierFlags.contains(.command) { carbonMods |= HotkeyBinding.CarbonModifier.command }
            guard carbonMods != 0 else { return nil }
            appState.updateHotkey(action, keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        recordingAction = nil
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }
}

private struct AboutUpdateSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    let openDiagnostics: () -> Void
    @State private var versionClicks = 0
    @State private var lastVersionClick: ContinuousClock.Instant?
    @State private var showOperations = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCardGroup(
                title: L10n.tr("update.about_title", default: "About & Updates"),
                palette: palette
            ) {
                HStack(spacing: 14) {
                    TallyLogo().frame(width: 68, height: 68)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Tally").font(.title2.weight(.light))
                        Text(L10n.tr("app.tagline", default: "代码等你，手机接手。"))
                        Text(L10n.tr("app.story", default: "演播室里，摄像机亮起 Tally 红灯代表画面就绪；现在，Claude Code、Codex、Cursor 等编程助手需要你时，Tally 立刻提醒，并用手机随时接管会话与桌面。"))
                            .foregroundStyle(palette.homeMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(14)
                SettingsRowDivider(palette: palette)
                let currentVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"

                SettingsIconRow(
                    symbol: "arrow.triangle.2.circlepath.circle",
                    title: L10n.tr("update.section_title", default: "Software Updates"),
                    palette: palette
                ) {
                    Button(L10n.format("update.current_version", default: "Current Version: v%@", currentVer)) {
                        let now = ContinuousClock().now
                        if let lastVersionClick, lastVersionClick.duration(to: now) >= .seconds(2) {
                            versionClicks = 0
                        }
                        lastVersionClick = now
                        versionClicks += 1
                        if versionClicks == 10 {
                            versionClicks = 0
                            showOperations = true
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.homeMuted)

                    Button(
                        appState.isCheckingForUpdates
                            ? L10n.tr("update.checking", default: "Checking for updates…")
                            : L10n.tr("update.check_button", default: "Check for Updates")
                    ) {
                        appState.checkForUpdatesNow()
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(appState.isCheckingForUpdates)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "shippingbox",
                    title: L10n.tr("update.channel_title", default: "Update Channel"),
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.updateChannel },
                        set: { appState.setUpdateChannel($0) }
                    )) {
                        Text(L10n.tr("update.channel_stable", default: "Stable")).tag("stable")
                        Text(L10n.tr("update.channel_beta", default: "Beta (Prerelease)")).tag("beta")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 152)
                }

                if !ManagedNetworkEndpoints.current.is_cloud_managed {
                    SettingsRowDivider(palette: palette)
                    SettingsIconRow(
                        symbol: "server.rack",
                        title: L10n.tr("ops.network.selfhost_section", default: "Self-Hosted Network Service"),
                        palette: palette
                    ) {
                        Button(L10n.tr("ops.network.title", default: "Operations & Diagnostics")) {
                            showOperations = true
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                }

                if let outcome = appState.updateCheckOutcome {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 10) {
                        switch outcome {
                        case .upToDate(let current):
                            Label(
                                L10n.format("update.up_to_date", default: "Up to date (v%@)", current),
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                        case .updateAvailable(let item):
                            Label(
                                L10n.format("update.available", default: "New version available: %@", "v\(item.shortVersion)"),
                                systemImage: "arrow.down.circle.fill"
                            )
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.updateAmber)
                            Spacer()
                            Button(L10n.tr("update.ignore_version", default: "Skip This Version")) {
                                appState.ignoreCurrentUpdateVersion()
                            }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                            Button(L10n.tr("update.download_install", default: "Download & Install")) {
                                appState.installAvailableUpdate()
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                        case .failed(let message):
                            Text(L10n.tr(message, default: "Could not check for updates."))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
            if appState.updateInstallFailed {
                Text(L10n.tr("update.install_failed", default: "Could not open the installer."))
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showOperations) {
            NetworkOperationsSheet(
                exportLog: appState.exportDiagnosticLog,
                openDiagnostics: {
                    showOperations = false
                    openDiagnostics()
                }
            )
        }
    }
}

private struct NetworkOperationsSheet: View {
    let exportLog: () -> String
    let openDiagnostics: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = NetworkOperationsSettings.load()
    @State private var result: Int32?
    @State private var checking = false
    @State private var discovering = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(
                ManagedNetworkEndpoints.current.is_cloud_managed
                    ? L10n.tr("ops.network.title", default: "Operations & Diagnostics")
                    : L10n.tr("ops.network.selfhost_section", default: "Self-Hosted Network Service")
            )
            .font(.title3.weight(.semibold))
            Text(L10n.tr("ops.network.selfhost_desc", default: "LAN, direct IP, and Tailscale work without a server."))
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField(L10n.tr("ops.network.coord", default: "Device lookup URL"), text: $draft.coord_url)
                TextField(L10n.tr("ops.network.relay", default: "Relay URL"), text: $draft.relay_url)
                SecureField(L10n.tr("ops.network.token", default: "Relay token (optional)"), text: $draft.relay_auth_token)
            }

            HStack {
                Button(L10n.tr("ops.network.restore", default: "Restore defaults")) { draft = .defaults }
                Button(
                    discovering
                        ? L10n.tr("ops.network.discovering", default: "Discovering…")
                        : L10n.tr("ops.network.discover", default: "Auto-discover")
                ) { discoverBootstrap() }
                .disabled(discovering || checking || draft.coord_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Button(L10n.tr("ops.network.test", default: "Check connectivity")) { checkConnectivity() }
                    .disabled(checking || discovering)
                if checking || discovering { ProgressView().controlSize(.small) }
            }
            if let result {
                LabeledContent(
                    L10n.tr("ops.network.coord", default: "Device lookup URL"),
                    value: status(configured: (result & 4) != 0 || !draft.coord_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reachable: (result & 1) != 0)
                )
                LabeledContent(
                    L10n.tr("ops.network.relay", default: "Relay URL"),
                    value: status(configured: (result & 8) != 0 || !draft.relay_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reachable: (result & 2) != 0)
                )
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                Button(L10n.tr("tab.link_diagnostics", default: "Link diagnostics"), action: openDiagnostics)
                Button(L10n.tr("ops.network.export", default: "Export diagnostic log")) { message = exportLog() }
            }
            HStack {
                Spacer()
                Button(L10n.tr("common.cancel", default: "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("common.save", default: "Save")) {
                    switch draft.save() {
                    case 0: message = L10n.tr("ops.network.saved", default: "Saved. Restart Tally to apply.")
                    case -3: message = invalidMessage
                    default: message = L10n.tr("ops.network.save_failed", default: "Could not save settings.")
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 500)
        .onChange(of: draft) {
            result = nil
            message = nil
        }
    }

    private var invalidMessage: String {
        L10n.tr("ops.network.invalid", default: "Enter valid HTTPS URLs and check the token.")
    }

    private func status(configured: Bool, reachable: Bool) -> String {
        if !configured {
            return L10n.tr("ops.network.unconfigured", default: "Not configured")
        }
        return reachable
            ? L10n.tr("ops.network.reachable", default: "Reachable")
            : L10n.tr("ops.network.unreachable", default: "Unreachable")
    }

    private func discoverBootstrap() {
        let coordURL = draft.coord_url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !coordURL.isEmpty else { return }
        discovering = true
        message = nil
        result = nil
        Task {
            let resp = await NetworkOperationsSettings.fetchBootstrap(coordURL: coordURL)
            discovering = false
            if resp.ok {
                if let c = resp.coord_url, !c.isEmpty { draft.coord_url = c }
                if let relays = resp.relay_urls, !relays.isEmpty {
                    draft.relay_url = relays.joined(separator: ",")
                }
                message = L10n.tr("ops.network.discover_ok", default: "Coordinator & relay endpoints loaded.")
            } else {
                message = L10n.tr("ops.network.discover_failed", default: "Auto-discover failed. Enter a valid HTTPS coordinator URL.")
            }
        }
    }

    private func checkConnectivity() {
        let settings = draft
        checking = true
        message = nil
        result = nil
        Task {
            let response = await settings.checkConnectivity()
            checking = false
            guard settings == draft else { return }
            if response >= 0 {
                result = response
            } else {
                message = response == -3 ? invalidMessage
                    : L10n.tr("ops.network.test_failed", default: "Could not run the check.")
            }
        }
    }
}

// MARK: - 3. 提醒与声音

private struct CapsuleSettingsCardView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    var body: some View {
        SettingsCardGroup(
            title: "桌面灵动胶囊",
            subtitle: "所有 Coding Agent 提醒与状态都在顶部胶囊一步完成，点击即可直接跳回原窗口。",
            palette: palette
        ) {
            SettingsIconRow(
                symbol: "rectangle.topthird.inset.filled",
                title: "停靠边缘",
                subtitle: "也可直接按住胶囊拖到顶部、左侧或右侧边缘吸附",
                palette: palette
            ) {
                Picker("", selection: Binding<CapsuleDockEdge>(
                    get: {
                        let edge = appState.persisted.studioCapsuleDockAnchor.edge
                        return edge == .floating ? .top : edge
                    },
                    set: { edge in
                        let ratio: Double = edge == .top ? 0.5 : 0.36
                        let next = CapsuleDockAnchor(
                            edge: edge,
                            ratio: ratio,
                            displayID: appState.persisted.studioCapsuleDockAnchor.displayID
                        )
                        appState.persisted.studioCapsuleDockAnchor = next
                        appState.schedulePersist()
                        appState.studioDrawer?.applyDockAnchor(next, animated: true)
                    }
                )) {
                    Text("顶部").tag(CapsuleDockEdge.top)
                    Text("左侧").tag(CapsuleDockEdge.left)
                    Text("右侧").tag(CapsuleDockEdge.right)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 148)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "timer",
                title: "轻提示停留时长",
                subtitle: "超时后自动收起，仅保留胶囊圆点",
                palette: palette
            ) {
                Picker("", selection: Binding<Int>(
                    get: { appState.persisted.studioCapsuleAlertPeekSeconds },
                    set: {
                        appState.persisted.studioCapsuleAlertPeekSeconds = $0
                        appState.schedulePersist()
                    }
                )) {
                    Text("2 秒").tag(2)
                    Text("3 秒").tag(3)
                    Text("5 秒").tag(5)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 148)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "ruler",
                title: "胶囊尺寸",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsuleSizePreset },
                    set: {
                        appState.persisted.studioCapsuleSizePreset = $0
                        appState.schedulePersist()
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
                    }
                )) {
                    Text("迷你").tag(StudioCapsuleSizePreset.mini)
                    Text("标准").tag(StudioCapsuleSizePreset.compact)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 120)
            }
        }
    }
}

private struct WatchAndListenSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            CapsuleSettingsCardView(appState: appState, palette: palette)

            SettingsCardGroup(
                title: "Agent 提醒与通知",
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "bell.badge",
                    title: "系统通知",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.watchSystemNotificationEnabled },
                        set: { enabled in
                            appState.persisted.watchSystemNotificationEnabled = enabled
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "eye.slash",
                    title: "通知隐藏具体内容（隐私模式）",
                    subtitle: "开启后仅提示有新提醒，不在横幅显示窗口内容摘要。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.watchNotificationHideDetails },
                        set: { hidden in
                            appState.persisted.watchNotificationHideDetails = hidden
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                    .disabled(!appState.persisted.watchSystemNotificationEnabled)
                }
            }

            AgentIntegrationSettingsCardView(appState: appState, palette: palette)

            PresenceAndExternalPushCardView(appState: appState, palette: palette)
        }
        .onDisappear {
            appState.persistNow()
        }
    }
}

// MARK: - 4. 网络、权限与诊断（次级子页，与外层零重复）

private struct PhoneRemoteSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    @State private var companion: CompanionController?
    @State private var showNetworkAdvanced: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let companion {
                SettingsCardGroup(title: L10n.tr("connection.pairing", default: "Connection & Pairing"), palette: palette) {
                    SettingsIconRow(symbol: "globe", title: L10n.tr("connection.dingpin", default: "Tally Network"),
                                    subtitle: L10n.tr("connection.with_code", default: "Connect using the device code"), palette: palette) {
                        Toggle(L10n.tr("connection.dingpin", default: "Tally Network"), isOn: Binding(
                            get: { companion.allowDingPinNetwork },
                            set: { companion.setConnectionModes(dingPin: $0, tailscale: companion.allowTailscale) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(palette.homeSwitchAccent)
                        .disabled(companion.isStarting)
                    }
                    SettingsRowDivider(palette: palette)
                    SettingsIconRow(symbol: "qrcode", title: L10n.tr("connection.scan", default: "Pair with QR code"),
                                    subtitle: "手机扫码即可绑定本机并自动探测最优直连",
                                    palette: palette) {
                        Button(L10n.tr("connection.show_qr", default: "Show QR code")) { appState.openCompanionPanel() }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                            .disabled(!companion.allowDingPinNetwork && (!companion.allowTailscale || companion.tailscaleAddress == nil))
                    }
                    SettingsRowDivider(palette: palette)
                    SettingsIconRow(
                        symbol: "eye.slash",
                        title: L10n.tr("ws.quick_privacy", default: "熄屏防窥"),
                        subtitle: appState.isPrivacyCurtainActive ? "当前已开启本机黑屏防窥" : "远程操控时可随时屏蔽电脑本地画面",
                        palette: palette
                    ) {
                        Button(appState.isPrivacyCurtainActive ? "解除防窥" : "立即开启") {
                            _ = appState.togglePrivacyCurtainLocally(lockOnDisconnect: false)
                        }
                        .buttonStyle(DingPinButtonStyle(appState.isPrivacyCurtainActive ? .destructive : .secondary, size: .compact, palette: palette))
                    }
                }
            }

            if let companion {
                SettingsCardGroup(title: L10n.tr("wb.open_advanced_network", default: "Advanced Network"), palette: palette) {
                    DisclosureGroup(isExpanded: $showNetworkAdvanced) {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle("Tailscale（\(companion.tailscaleEndpoint ?? L10n.tr("connection.tailscale_missing", default: "未检测到"))）", isOn: Binding(
                                get: { companion.allowTailscale },
                                set: { companion.setConnectionModes(dingPin: companion.allowDingPinNetwork, tailscale: $0) }
                            ))
                            .toggleStyle(.switch)
                            .tint(palette.homeSwitchAccent)
                            .disabled(companion.isStarting || (!companion.allowTailscale && companion.tailscaleAddress == nil))

                            Toggle(L10n.tr("net.mode_direct_only", default: "Direct Only"), isOn: Binding(
                                get: { companion.directOnlyNoRelay },
                                set: { companion.setDirectOnlyNoRelay($0) }
                            ))
                            .toggleStyle(.switch)
                            .tint(palette.homeSwitchAccent)
                            .disabled(!companion.allowDingPinNetwork)
                        }
                        .padding(.top, 10)
                    } label: {
                        Text(L10n.tr("net.mode_title", default: "Connection Mode"))
                    }
                    .padding(14)
                }

                LinkDiagnosticsCardView(
                    companion: companion,
                    diagnostics: companion.linkDiagnosticsCoordinator,
                    palette: palette
                )
            }
        }
        .task {
            let controller = appState.ensureCompanionController()
            companion = controller
            while !Task.isCancelled {
                controller.refreshNetworkAddresses()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

private struct AgentIntegrationSettingsCardView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @State private var copiedCommand = false

    var body: some View {
        SettingsCardGroup(
            title: "Agent 原生自动接入",
            subtitle: "已安装的编程工具默认自动提醒并同步顶部胶囊；工具列表可在「Agent 伴侣」主页按需启停。",
            palette: palette
        ) {
            SettingsIconRow(
                symbol: "wand.and.stars",
                title: "启动时自动接入本机 Agent",
                subtitle: "首次启动自动配置，后续启动补齐新安装的工具；手动关闭的工具会跳过。",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.agentHookConfig.autoInstallDetectedAgents },
                    set: { enabled in
                        appState.persisted.agentHookConfig.autoInstallDetectedAgents = enabled
                        appState.schedulePersist()
                        if enabled {
                            appState.agentHooks.autoInstallDetectedAgents()
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "checkmark.circle",
                title: "单轮任务完成时提醒并推送",
                subtitle: "默认开启；Stop / AfterAgent 单轮完成后弹出桌面与手机提醒，需要极致安静时可关闭。",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.agentHookConfig.notifyOnCompletion },
                    set: {
                        appState.persisted.agentHookConfig.notifyOnCompletion = $0
                        appState.schedulePersist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "terminal",
                title: "通用 CLI / 构建脚本上报",
                subtitle: "复制命令即可在 CI 或其他工具内一行接入（tally-hook emit）。",
                palette: palette
            ) {
                Button(copiedCommand ? "已复制" : "复制命令") {
                    let cmd = AgentHookInstaller.sampleEmitCommand(binaryPath: appState.agentHooks.syncedBinaryPath)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                    copiedCommand = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        copiedCommand = false
                    }
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
        }
        .onAppear {
            appState.agentHooks.refreshStatuses()
        }
    }
}

private struct PresenceAndExternalPushCardView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @State private var webhookTestStatus: String?

    var body: some View {
        SettingsCardGroup(
            title: "在场感知与离线推送",
            subtitle: "在智能体窗口前也会及时提醒；锁屏、离席或连手机时再升级推到手机与外部渠道。",
            palette: palette
        ) {
            SettingsIconRow(
                symbol: "person.wave.2",
                title: "键鼠闲置多久判定为「离开电脑」",
                subtitle: "离开后自动升级通知到手机伴侣与外部推送渠道。",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.agentHookConfig.presenceAwaySeconds },
                    set: {
                        appState.persisted.agentHookConfig.presenceAwaySeconds = $0
                        appState.schedulePersist()
                    }
                )) {
                    Text("15 秒").tag(15)
                    Text("30 秒").tag(30)
                    Text("45 秒").tag(45)
                    Text("60 秒").tag(60)
                    Text("120 秒").tag(120)
                }
                .labelsHidden()
                .frame(width: 110)
            }

            SettingsRowDivider(palette: palette)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("外部推送渠道")
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 88, alignment: .leading)
                    Picker("", selection: Binding(
                        get: {
                            appState.persisted.agentHookConfig.botExternalPushEnabled
                                ? appState.persisted.webhookConfig.provider
                                : .disabled
                        },
                        set: { newProvider in
                            appState.persisted.webhookConfig.provider = newProvider
                            appState.persisted.agentHookConfig.botExternalPushEnabled = (newProvider != .disabled)
                            if newProvider == .bark {
                                appState.persisted.agentHookConfig.externalPushLinkMode = .appScheme
                            }
                            appState.schedulePersist()
                        }
                    )) {
                        ForEach(WebhookProviderKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                }

                if appState.persisted.agentHookConfig.botExternalPushEnabled && appState.persisted.webhookConfig.provider != .disabled {
                    Toggle("在电脑前也始终发外部推送", isOn: Binding(
                        get: { appState.persisted.agentHookConfig.alwaysDispatchExternalPush },
                        set: {
                            appState.persisted.agentHookConfig.alwaysDispatchExternalPush = $0
                            appState.schedulePersist()
                        }
                    ))
                    .font(.system(size: 12))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(palette.homeSwitchAccent)

                    HStack {
                        Text("Webhook URL")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 88, alignment: .leading)
                        TextField("https://...", text: $appState.persisted.webhookConfig.endpointURL)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: appState.persisted.webhookConfig.endpointURL) { _, _ in appState.schedulePersist() }
                    }

                    if appState.persisted.webhookConfig.provider == .telegram {
                        HStack {
                            Text("Chat ID")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 88, alignment: .leading)
                            TextField("Telegram 会话 ID", text: $appState.persisted.webhookConfig.telegramChatID)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: appState.persisted.webhookConfig.telegramChatID) { _, _ in appState.schedulePersist() }
                        }
                    }

                    HStack {
                        Text("远控链接")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 88, alignment: .leading)
                        Picker("", selection: Binding(
                            get: { appState.persisted.agentHookConfig.externalPushLinkMode },
                            set: {
                                appState.persisted.agentHookConfig.externalPushLinkMode = $0
                                appState.schedulePersist()
                            }
                        )) {
                            ForEach(ExternalPushLinkMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                    }

                    HStack {
                        if let webhookTestStatus {
                            Text(webhookTestStatus)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.homeMuted)
                        }
                        Spacer()
                        Button("发送测试推送") {
                            webhookTestStatus = "正在发送…"
                            Task {
                                let res = await appState.sendTestWebhook()
                                await MainActor.run {
                                    switch res {
                                    case .success(let msg): webhookTestStatus = "成功：\(msg)"
                                    case .failure(let err): webhookTestStatus = "失败：\(err.localizedDescription)"
                                    }
                                }
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}
