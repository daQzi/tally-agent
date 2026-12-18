import AppKit
import DingPinCore
import SwiftUI
import UniformTypeIdentifiers

public enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case aiModel
    case watchAndListen
    case phoneRemote
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return L10n.tr("settings.section.general", default: "通用")
        case .aiModel: return L10n.tr("settings.section.ai_model", default: "AI 与扩展")
        case .watchAndListen: return "提醒与声音"
        case .phoneRemote: return L10n.tr("settings.section.phone_remote", default: "手机伴侣")
        case .about: return L10n.tr("update.about_title", default: "About & Updates")
        }
    }

    public var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .aiModel: return "sparkles"
        case .watchAndListen: return "eye"
        case .phoneRemote: return "iphone"
        case .about: return "info.circle"
        }
    }
}

struct SettingsRootView: View {
    @Bindable var appState: AppState
    @Binding var selectedSection: SettingsSection

    @Environment(\.colorScheme) private var colorScheme

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    var body: some View {
        let _ = appState.persisted.visualTheme
        let _ = appState.persisted.appearanceMode
        let _ = appState.languageRevision

        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SettingsSection.allCases) { section in
                        let selected = selectedSection == section
                        Button {
                            selectedSection = section
                        } label: {
                            Label(section.title, systemImage: section.symbol)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? palette.homeAccentInk : palette.homeInk)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? palette.homeAccent : palette.homeSurface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(selected ? Color.clear : palette.homeBorder, lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 11)
            }
            .background(palette.homeTopbar)

            Rectangle()
                .fill(palette.homeBorder)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch selectedSection {
                    case .general:
                        GeneralSettingsView(appState: appState, palette: palette)
                    case .aiModel:
                        AIModelSettingsView(appState: appState, palette: palette)
                    case .watchAndListen:
                        WatchAndListenSettingsView(appState: appState, palette: palette)
                    case .phoneRemote:
                        PhoneRemoteSettingsView(appState: appState, palette: palette)
                    case .about:
                        AboutUpdateSettingsView(appState: appState, palette: palette) {
                            selectedSection = .phoneRemote
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.homeBackground)
        }
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
    }
}

// MARK: - Shared Card & Row Chrome

struct SettingsCardGroup<Content: View>: View {
    let title: String
    let subtitle: String?
    let palette: PrismPalette
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        palette: PrismPalette,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                }
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.homeBorder, lineWidth: 0.5)
            )
        }
    }
}

struct SettingsIconRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let subtitle: String?
    let palette: PrismPalette
    @ViewBuilder let trailing: () -> Trailing

    init(
        symbol: String,
        title: String,
        subtitle: String? = nil,
        palette: PrismPalette,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.homeMuted)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.homeInk)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                }
            }

            Spacer(minLength: 10)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10.5)
    }
}

struct SettingsRowDivider: View {
    let palette: PrismPalette
    var body: some View {
        Rectangle()
            .fill(palette.homeBorder)
            .frame(height: 0.5)
            .padding(.leading, 46)
    }
}

// MARK: - 1. 通用

private struct GeneralSettingsView: View {
    @AppStorage("tally.messageAliases") private var messageAliases = ""
    @Bindable var appState: AppState
    let palette: PrismPalette

    @State private var recordingAction: HotkeyAction?
    @State private var localMonitor: Any?
    @State private var hasScreenPermission = CGPreflightScreenCaptureAccess()
    @State private var passthroughStatus = PassthroughPermissionStatus(
        accessibilityTrusted: false,
        postEventPreflight: false
    )
    @State private var hasSpeechPermission = false
    @State private var hasMicPermission = false
    @State private var hasCalendarPermission = false
    @State private var showAdvanced = false
    @State private var resetFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardGroup(
                title: L10n.tr("settings.general.appearance_card", default: "外观与运行方式"),
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "circle.lefthalf.filled",
                    title: L10n.tr("theme.title", default: "应用外观"),
                    subtitle: L10n.tr("theme.subtitle", default: "跟随系统或固定浅色 / 深色工作台界面"),
                    palette: palette
                ) {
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
                    .frame(width: 196)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "globe",
                    title: L10n.tr("lang.title", default: "界面语言"),
                    subtitle: L10n.tr("lang.subtitle", default: "默认跟随系统语言，也可手动指定显示语言"),
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.appLanguage },
                        set: { appState.setAppLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 196)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "paintbrush",
                    title: "工作台配色",
                    subtitle: "同时应用到侧边栏、顶栏和快捷关注",
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.visualTheme },
                        set: { appState.setVisualTheme($0) }
                    )) {
                        ForEach(VisualThemePreset.allCases) { preset in
                            Text(preset.displayName)
                                .tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 196)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "at", title: "我的称呼", subtitle: "聊天应用快捷关注时，额外留意这些称呼", palette: palette) {
                    TextField("姓名、昵称，用逗号分隔", text: $messageAliases).frame(width: 196)
                }
                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "power",
                    title: L10n.tr("settings.general.launch_login", default: "登录 macOS 时自动启动"),
                    subtitle: L10n.tr("settings.general.launch_login_sub", default: "开机后静默托管在顶部菜单栏"),
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.launchAtLogin },
                        set: { appState.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                if appState.loginItemStatus == .requiresApproval {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Text(L10n.tr("settings.general.launch_approval_hint", default: "需要在「系统设置 → 登录项」中手动允许后生效"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.homeMuted)
                        Spacer()
                        Button(L10n.tr("settings.general.open_login_items", default: "打开登录项设置")) {
                            appState.openLoginItemsSettings()
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "dock.rectangle",
                    title: L10n.tr("dock.mode.title", default: "程序坞与启动行为"),
                    subtitle: appState.persisted.dockPresenceMode.summary,
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.dockPresenceMode },
                        set: { mode in
                            appState.setDockPresenceMode(mode)
                            appState.persisted.openHomeOnLaunch = (mode != .menuBarOnly)
                            appState.schedulePersist()
                        }
                    )) {
                        ForEach(DockPresenceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "eye.slash",
                    title: L10n.tr("settings.general.stealth", default: "共享屏幕时隐身"),
                    subtitle: L10n.tr("settings.general.stealth_sub", default: "在支持的共享和录屏应用中隐藏窗口预览和提示面板"),
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.isStealthEnabled },
                        set: { newVal in
                            if newVal != appState.isStealthEnabled {
                                appState.toggleStealth()
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "gobackward.60",
                    title: L10n.tr("settings.replay.enabled", default: "窗口画面回放"),
                    subtitle: L10n.tr("settings.replay.hint", default: "在内存中保留最近的画面。关闭后清空回放，减少后台处理和内存占用。"),
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.replayBufferEnabled },
                        set: { appState.setReplayBufferEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "rectangle.righthalf.inset.filled",
                    title: "新建监控时在右侧排列预览",
                    subtitle: "在电脑上新建监控时，将桌面预览缩小并沿屏幕右侧依次排列。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.defaultPinSpawnCompactRightAligned },
                        set: { newVal in
                            appState.persisted.defaultPinSpawnCompactRightAligned = newVal
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "sidebar.right",
                    title: "手机新建的监控放入侧边栏",
                    subtitle: "关闭后使用默认预览位置。已有的监控预览保持原位。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.remoteCreatedPinsStartMinimized },
                        set: { newVal in
                            appState.persisted.remoteCreatedPinsStartMinimized = newVal
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "sidebar.right",
                    title: "收起或展开侧边栏",
                    subtitle: "收起预览不会暂停正在进行的关注。",
                    palette: palette
                ) {
                    let binding = appState.hotkeyBindings[.toggleClothesline] ?? HotkeySpec.defaultBindings[.toggleClothesline]!
                    Text(binding.isEnabled ? binding.displayString : "未设置快捷键")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                }


                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "macwindow.on.rectangle",
                    title: L10n.tr("clothesline.default_target", default: "新建监控的预览位置"),
                    subtitle: L10n.tr("clothesline.default_target_sub", default: "选择在桌面或右侧栏显示新建监控的预览。"),
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.defaultNewPinTarget },
                        set: { newVal in
                            appState.persisted.defaultNewPinTarget = newVal
                            appState.schedulePersist()
                        }
                    )) {
                        ForEach(NewPinTarget.allCases) { target in
                            Text(target.displayName).tag(target)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "square.grid.3x2",
                    title: L10n.tr("picker.mode_title", default: "选窗器交互方式"),
                    subtitle: L10n.tr("picker.mode_sub", default: "选择 DockDoor 液态玻璃横向实时缩略图选窗器或 macOS 原生选窗器"),
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.windowPickerMode },
                        set: { newVal in
                            appState.persisted.windowPickerMode = newVal
                            appState.schedulePersist()
                        }
                    )) {
                        ForEach(WindowPickerMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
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

                permissionStatusRow("屏幕录制（监控应用画面时需要）", granted: hasScreenPermission) {
                    appState.presentPermissionGuide(for: .pin)
                }
                SettingsRowDivider(palette: palette)
                permissionStatusRow("辅助功能（手机伴侣与滚轮透传）", granted: passthroughStatus.isFullyVerified) {
                    appState.presentPermissionGuide(for: .accessibility)
                }
                SettingsRowDivider(palette: palette)
                permissionStatusRow("语音识别 / 麦克风（应用声音）", granted: hasSpeechPermission && hasMicPermission) {
                    appState.presentPermissionGuide(for: .listen)
                }
                SettingsRowDivider(palette: palette)
                permissionStatusRow("Apple 本地日历（日程一键开听）", granted: hasCalendarPermission) {
                    appState.presentPermissionGuide(for: .calendar)
                }

                ForEach(HotkeyAction.allCases) { action in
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

            SettingsCardGroup(
                title: L10n.tr("settings.general.advanced_card", default: "高级选项与诊断"),
                palette: palette
            ) {
                DisclosureGroup(isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Tally 会自动调整预览的圆角、色彩和帧率。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.homeMuted)

                        HStack(spacing: 10) {
                            Button("恢复默认预览设置") {
                                appState.persisted.pinCornerRadius = 16.0
                                appState.persisted.autoHidePinChrome = true
                                appState.persisted.defaultSpawnCorner = .topRight
                                appState.persisted.defaultInitialScalePercent = 45.0
                                appState.persisted.defaultPinFPSMode = .smartDynamic
                                appState.persisted.defaultAlwaysOnTop = true
                                appState.persisted.defaultShowInAllSpaces = true
                                appState.persisted.defaultKeepRendering = true
                                appState.persisted.defaultPinOpacity = 1.0
                                appState.persisted.useDisplayP3 = true
                                appState.persisted.dynamicFPSEnabled = true
                                appState.persisted.defaultPinSpawnCompactRightAligned = true
                                appState.persisted.remoteCreatedPinsStartMinimized = true
                                appState.applyGlobalPinChromePreferences()
                                appState.applyCaptureSettingsToActivePins()
                                appState.schedulePersist()
                                resetFeedback = "已恢复默认参数"
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))

                            if let resetFeedback {
                                Text(resetFeedback)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    HStack {
                        Text("展开高级默认参数")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                    }
                }
                .padding(14)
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
        hasSpeechPermission = appState.hasSpeechRecognitionPermission()
        hasMicPermission = appState.hasMicrophonePermission()
        hasCalendarPermission = appState.hasCalendarPermission()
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
                        Text(L10n.tr("app.tagline", default: "给重要窗口，装一盏哨灯。"))
                        Text(L10n.tr("app.story", default: "Tally Light 是演播室摄像机上的直播指示灯。"))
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
                    .frame(width: 220)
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
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.tr("ops.network.title", default: "Operations & Diagnostics"))
                .font(.title3.weight(.semibold))

            Form {
                TextField(L10n.tr("ops.network.coord", default: "Device lookup URL"), text: $draft.coord_url)
                TextField(L10n.tr("ops.network.relay", default: "Relay URL"), text: $draft.relay_url)
                SecureField(L10n.tr("ops.network.token", default: "Relay token (optional)"), text: $draft.relay_auth_token)
            }

            HStack {
                Button(L10n.tr("ops.network.restore", default: "Restore defaults")) { draft = .defaults }
                Spacer()
                Button(L10n.tr("ops.network.test", default: "Check connectivity")) { checkConnectivity() }
                    .disabled(checking)
                if checking { ProgressView().controlSize(.small) }
            }
            if let result {
                LabeledContent(L10n.tr("ops.network.coord", default: "Device lookup URL"), value: status(result & 1 != 0))
                LabeledContent(L10n.tr("ops.network.relay", default: "Relay URL"), value: status(result & 2 != 0))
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

    private func status(_ reachable: Bool) -> String {
        reachable
            ? L10n.tr("ops.network.reachable", default: "Reachable")
            : L10n.tr("ops.network.unreachable", default: "Unreachable")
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

// MARK: - 2. AI 模型（独立分页 · 本地加密库零弹窗）

private struct AIModelSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    @State private var isTesting: Bool = false
    @State private var connectionResult: (ok: Bool, message: String)?

    private var activePresetID: String {
        appState.persisted.listenConfig.aiProviderPresetID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardGroup(
                title: "模型配置",
                subtitle: "对话、关注和纪要使用的默认模型",
                palette: palette
            ) {
                SettingsIconRow(symbol: "cpu", title: L10n.tr("settings.ai.primary_channel", default: "主推理通道"), palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.listenConfig.preferredProvider },
                        set: {
                            appState.persisted.listenConfig.preferredProvider = $0
                            appState.schedulePersist()
                            connectionResult = nil
                        }
                    )) {
                        ForEach(ReasoningProviderKind.allCases.filter { $0 != .localCLIAgent }) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }

                SettingsRowDivider(palette: palette)

                if appState.persisted.listenConfig.preferredProvider == .openAICompatible {
                    VStack(alignment: .leading, spacing: 12) {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(AIProviderPreset.catalog) { preset in
                                let selected = activePresetID == preset.id
                                let hasStored = appState.persisted.listenConfig.hasStoredOpenAIAPIKey(for: preset.id)
                                Button {
                                    appState.persisted.listenConfig.aiProviderPresetID = preset.id
                                    appState.persisted.listenConfig.openAIBaseURL = preset.baseURL
                                    appState.persisted.listenConfig.openAIModel = preset.defaultModel
                                    appState.scheduleQuickPersist()
                                    connectionResult = nil
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(preset.name)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(palette.homeInk)
                                            Spacer()
                                            Text(hasStored ? "已存 Key" : preset.badge)
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(selected ? palette.homeAccentInk : (hasStored ? Color.green : palette.homeAccent))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(selected ? palette.homeAccent : (hasStored ? Color.green.opacity(0.14) : palette.homeSoftSelection), in: Capsule())
                                        }
                                        Text(preset.defaultModel)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(palette.homeMuted)
                                            .lineLimit(1)
                                    }
                                    .padding(11)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? palette.homeSoftSelection.opacity(0.7) : palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(selected ? palette.homeAccent : palette.homeBorder, lineWidth: selected ? 1.3 : 0.8)
                                    )
                                }
                                .buttonStyle(TactilePressButtonStyle())
                            }
                        }

                        HStack {
                            Text("Base URL")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 84, alignment: .leading)
                            TextField(AIProviderPreset.code1024.baseURL, text: Binding(
                                get: { appState.persisted.listenConfig.openAIBaseURL },
                                set: {
                                    appState.persisted.listenConfig.openAIBaseURL = $0
                                    appState.scheduleQuickPersist()
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            Text("模型名称")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 84, alignment: .leading)
                            TextField("gpt-4o-mini / deepseek-chat", text: Binding(
                                get: { appState.persisted.listenConfig.openAIModel },
                                set: {
                                    appState.persisted.listenConfig.openAIModel = $0
                                    appState.scheduleQuickPersist()
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                        }

                        HStack(spacing: 8) {
                            Text("API Key")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 84, alignment: .leading)
                            RevealableAPIKeyField(
                                placeholder: "sk-...",
                                text: Binding(
                                    get: { appState.persisted.listenConfig.resolvedOpenAIAPIKey(for: activePresetID) },
                                    set: {
                                        appState.persisted.listenConfig.setOpenAIAPIKey($0, for: activePresetID)
                                        appState.scheduleQuickPersist()
                                    }
                                ),
                                palette: palette,
                                onCommit: { appState.persistNow() }
                            )
                        }

                        HStack(spacing: 10) {
                            Button {
                                isTesting = true
                                Task { @MainActor in
                                    appState.persistNow()
                                    connectionResult = await appState.testListenConnection()
                                    isTesting = false
                                }
                            } label: {
                                if isTesting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("测试当前模型连通性")
                                }
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                            .disabled(isTesting)

                            if let res = connectionResult {
                                Label(res.message, systemImage: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(res.ok ? Color.green : Color.orange)
                            }
                        }
                    }
                    .padding(14)
                } else if appState.persisted.listenConfig.preferredProvider == .appleIntelligence {
                    HStack(spacing: 10) {
                        Image(systemName: appState.isAppleIntelligenceReady() ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(appState.isAppleIntelligenceReady() ? .green : .orange)
                        Text(appState.isAppleIntelligenceReady()
                            ? "Apple 端侧大模型 (macOS 26+) 已就绪，完全离线零费用。"
                            : "当前系统暂未就绪（需 macOS 26 且在系统设置启用 Apple 智能）。")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.homeMuted)
                    }
                    .padding(14)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Ollama 地址")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 90, alignment: .leading)
                            TextField("http://127.0.0.1:11434", text: Binding(
                                get: { appState.persisted.listenConfig.ollamaBaseURL },
                                set: {
                                    appState.persisted.listenConfig.ollamaBaseURL = $0
                                    appState.schedulePersist()
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            Text("Ollama 模型")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 90, alignment: .leading)
                            TextField("qwen2.5:7b", text: Binding(
                                get: { appState.persisted.listenConfig.ollamaModel },
                                set: {
                                    appState.persisted.listenConfig.ollamaModel = $0
                                    appState.schedulePersist()
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                        }
                    }
                    .padding(14)
                }
            }

            AIExtensionsSettingsCards(appState: appState, palette: palette)
        }
        .onDisappear {
            appState.persistNow()
        }
    }
}

// MARK: - 3. 提醒与声音

private struct CapsuleSettingsCardView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @State private var previewMood: CompanionMood = .idle
    @State private var importError: String = ""
    @Environment(\.colorScheme) private var colorScheme

    private let quickEmojis = ["🐱", "🦊", "🤖", "🫧", "⭐"]

    private var isDark: Bool {
        appState.persisted.studioCapsuleMaterial == .adaptivePlate
            ? ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            : ThemeManager.shared.effectiveAppKitIsDark
    }

    private var paper: BrushedReelTokens.Palette { isDark ? BrushedReelTokens.dark : BrushedReelTokens.light }

    private var previewSize: CGSize {
        let state: CapsulePresentationState = previewMood == .alerting ? .unread : (previewMood == .watching ? .active : .resting)
        return CapsuleDockGeometry.capsuleSize(
            edge: .top,
            sizePreset: appState.persisted.studioCapsuleSizePreset,
            state: state,
            unreadCount: previewMood == .alerting ? 2 : 0
        )
    }

    var body: some View {
        SettingsCardGroup(
            title: "悬浮胶囊与桌面伙伴",
            subtitle: "紧贴屏幕顶部或左右边缘吸附，支持右键快速换装与消息直达",
            palette: palette
        ) {
            previewStrip

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "sparkles",
                title: "外观角色",
                subtitle: appState.persisted.studioCapsulePersona.summary,
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsulePersona },
                    set: {
                        appState.persisted.studioCapsulePersona = $0
                        appState.schedulePersist()
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
                    }
                )) {
                    ForEach(StudioCapsulePersona.allCases) { persona in
                        Text(persona.displayName).tag(persona)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            if appState.persisted.studioCapsulePersona == .custom {
                SettingsRowDivider(palette: palette)
                customAvatarRow
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "rectangle.dock",
                title: "停靠边缘",
                subtitle: "也可直接在屏幕上按住胶囊拖到顶部、左侧或右侧",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: {
                        let edge = appState.persisted.studioCapsuleDockAnchor.edge
                        return edge == .floating ? .top : edge
                    },
                    set: { newEdge in
                        let ratio: Double
                        switch newEdge {
                        case .top, .floating: ratio = 0.5
                        case .left: ratio = 0.36
                        case .right:
                            let occupied = appState.clotheslineController.isShown
                            ratio = CapsuleDockGeometry.defaultSideRatioAvoidingOverlap(occupiedRightMidBand: occupied)
                        }
                        let next = CapsuleDockAnchor(
                            edge: newEdge,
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
                .frame(width: 170)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "arrow.up.left.and.arrow.down.right",
                title: "允许屏幕中间自由悬浮",
                subtitle: "关闭时松手始终自动磁吸回最近的屏幕边缘",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.studioCapsuleAllowFreeFloat },
                    set: {
                        appState.persisted.studioCapsuleAllowFreeFloat = $0
                        appState.schedulePersist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "aspectratio",
                title: "尺寸预设",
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
                    ForEach(StudioCapsuleSizePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 170)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "circle.lefthalf.filled",
                title: "胶囊材质",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsuleMaterial },
                    set: {
                        appState.persisted.studioCapsuleMaterial = $0
                        appState.schedulePersist()
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: false)
                    }
                )) {
                    ForEach(StudioCapsuleMaterial.allCases) { mat in
                        Text(mat.displayName).tag(mat)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 224)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "sidebar.right",
                title: "闲置自动半藏",
                subtitle: "空闲 5 秒后自动收窄贴边，悬停或来消息立即唤醒",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.studioCapsuleAutoTuck },
                    set: {
                        appState.persisted.studioCapsuleAutoTuck = $0
                        appState.schedulePersist()
                        if !$0 { appState.studioDrawerState.isTucked = false }
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "sun.min",
                title: "静默透明度",
                subtitle: "空闲未关注时淡化存在感（\(Int((appState.persisted.studioCapsuleIdleOpacity * 100).rounded()))%）",
                palette: palette
            ) {
                Slider(
                    value: Binding(
                        get: { appState.persisted.studioCapsuleIdleOpacity },
                        set: {
                            appState.persisted.studioCapsuleIdleOpacity = $0
                            appState.schedulePersist()
                        }
                    ),
                    in: 0.45...1.0,
                    step: 0.05
                )
                .frame(width: 150)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "eye",
                title: "伙伴动效等级",
                subtitle: "灵动包含眨眼与近距离眼神轻跟随；跟随系统减少动态效果",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsuleMotionLevel },
                    set: {
                        appState.persisted.studioCapsuleMotionLevel = $0
                        appState.schedulePersist()
                        appState.capsuleWormCoordinator?.refreshConfiguration()
                    }
                )) {
                    ForEach(StudioCapsuleMotionLevel.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 170)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "bell.and.waves.left.and.right",
                title: "新消息预览停留",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsuleAlertPeekSeconds },
                    set: {
                        appState.persisted.studioCapsuleAlertPeekSeconds = $0
                        appState.schedulePersist()
                    }
                )) {
                    Text("3 秒").tag(3)
                    Text("5 秒").tag(5)
                    Text("8 秒").tag(8)
                    Text("保持直到处理").tag(0)
                }
                .labelsHidden()
                .frame(width: 140)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "escape",
                title: "按 Esc 键快捷收起",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.studioEscCollapseEnabled },
                    set: {
                        appState.persisted.studioEscCollapseEnabled = $0
                        appState.schedulePersist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "hare",
                title: "猫猫虫边缘巡游",
                subtitle: appState.persisted.studioCapsuleWormConfig.patrolPace.summary,
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsuleWormConfig.patrolPace },
                    set: {
                        appState.persisted.studioCapsuleWormConfig.patrolPace = $0
                        appState.schedulePersist()
                        appState.capsuleWormCoordinator?.refreshConfiguration()
                    }
                )) {
                    ForEach(CapsuleWormPatrolPace.allCases) { pace in
                        Text(pace.displayName).tag(pace)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "sparkles",
                title: "吞吐关注 App 联动",
                subtitle: "路过右侧关注 App 时吞入鼓包再弹回原位，来消息时自动冲刺提醒",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.studioCapsuleWormConfig.eatWatchedAppsEnabled },
                    set: {
                        appState.persisted.studioCapsuleWormConfig.eatWatchedAppsEnabled = $0
                        appState.schedulePersist()
                        appState.capsuleWormCoordinator?.refreshConfiguration()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "arrow.triangle.turn.up.right.diamond",
                title: "巡游轨道",
                subtitle: "三边轨道默认避开底部 Dock；四边闭环可绕屏幕全周爬行",
                palette: palette
            ) {
                Picker("", selection: Binding(
                    get: { appState.persisted.studioCapsuleWormConfig.trackMode },
                    set: {
                        appState.persisted.studioCapsuleWormConfig.trackMode = $0
                        appState.schedulePersist()
                        appState.capsuleWormCoordinator?.refreshConfiguration()
                    }
                )) {
                    ForEach(CapsuleWormTrackMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }

            SettingsRowDivider(palette: palette)

            SettingsIconRow(
                symbol: "gamecontroller",
                title: "边缘贪吃蛇互动",
                subtitle: "已吞吐 \(appState.persisted.studioCapsuleWormConfig.lifetimeEatenCount) 次 · 小游戏最高分 \(appState.persisted.studioCapsuleWormConfig.miniGameHighScore)",
                palette: palette
            ) {
                HStack(spacing: 8) {
                    Button("立刻去吃一圈") {
                        appState.capsuleWormCoordinator?.triggerEatRoundNow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(appState.studioDrawerState.isSnakeGameActive ? "结束小游戏" : "开始贪吃蛇") {
                        appState.capsuleWormCoordinator?.toggleSnakeGame()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(palette.homeAccent)
                }
            }
        }
    }

    private var previewStrip: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.homeBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.homeBorder, lineWidth: 0.5)
                    )

                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 6)

                    CapsuleCompanionAvatarView(
                        persona: appState.persisted.studioCapsulePersona,
                        mood: previewMood,
                        edge: .top,
                        sizePreset: appState.persisted.studioCapsuleSizePreset,
                        motionLevel: appState.persisted.studioCapsuleMotionLevel,
                        customAvatar: appState.persisted.studioCapsuleCustomAvatar,
                        foreground: previewForeground,
                        surfaceBackground: previewBackground,
                        signalColor: paper.signal,
                        gazeOffset: .zero,
                        isBlinking: false,
                        isTucked: false,
                        activeCount: previewMood == .watching ? 2 : 0,
                        unreadCount: previewMood == .alerting ? 2 : 0
                    )
                    .padding(.horizontal, 6)
                    .frame(width: previewSize.width, height: previewSize.height)
                    .background(previewBackground, in: UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 10,
                        bottomTrailingRadius: 10,
                        topTrailingRadius: 0,
                        style: .continuous
                    ))
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0,
                            bottomLeadingRadius: 10,
                            bottomTrailingRadius: 10,
                            topTrailingRadius: 0,
                            style: .continuous
                        )
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    )

                    Spacer(minLength: 4)
                }
            }
            .frame(width: 132, height: 48)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach([
                        ("空闲", CompanionMood.idle),
                        ("关注", CompanionMood.watching),
                        ("有消息", CompanionMood.alerting)
                    ], id: \.0) { title, mood in
                        Button(title) { previewMood = mood }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(previewMood == mood ? palette.homeAccent : nil)
                    }
                }
                Button("在桌面模拟一条消息提醒") {
                    appState.studioDrawer?.triggerSimulatedAlertPreview()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var customAvatarRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Emoji / 头像")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.homeMuted)

                ForEach(quickEmojis, id: \.self) { emoji in
                    Button(emoji) {
                        importError = ""
                        let old = appState.persisted.studioCapsuleCustomAvatar.imageFilename
                        appState.persisted.studioCapsuleCustomAvatar.imageFilename = nil
                        appState.persisted.studioCapsuleCustomAvatar.emoji = emoji
                        appState.persisted.studioCapsuleCustomAvatar.caption = ""
                        CapsuleAvatarStorage.shared.deleteAvatar(filename: old)
                        appState.schedulePersist()
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                TextField("短字/Emoji", text: Binding(
                    get: { appState.persisted.studioCapsuleCustomAvatar.caption },
                    set: {
                        let next = String($0.prefix(6))
                        appState.persisted.studioCapsuleCustomAvatar.caption = next
                        if !next.isEmpty, let old = appState.persisted.studioCapsuleCustomAvatar.imageFilename {
                            appState.persisted.studioCapsuleCustomAvatar.imageFilename = nil
                            CapsuleAvatarStorage.shared.deleteAvatar(filename: old)
                        }
                        appState.schedulePersist()
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: false)
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(width: 84)

                Button("选择图片 / GIF…") { pickCustomImage() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                if let existing = appState.persisted.studioCapsuleCustomAvatar.imageFilename, !existing.isEmpty {
                    Button("清除图片") {
                        appState.persisted.studioCapsuleCustomAvatar.imageFilename = nil
                        CapsuleAvatarStorage.shared.deleteAvatar(filename: existing)
                        appState.schedulePersist()
                        appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                }
            }

            if !importError.isEmpty {
                Text(importError)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func pickCustomImage() {
        importError = ""
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .heic, .gif]
        panel.prompt = "设为胶囊头像"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let old = appState.persisted.studioCapsuleCustomAvatar.imageFilename
            let saved = try CapsuleAvatarStorage.shared.importImage(from: url)
            appState.persisted.studioCapsuleCustomAvatar.imageFilename = saved
            CapsuleAvatarStorage.shared.deleteAvatar(filename: old)
            appState.schedulePersist()
            appState.studioDrawer?.relayoutCollapsedFrame(animated: true)
        } catch {
            importError = error.localizedDescription
        }
    }

    private var previewForeground: Color {
        switch appState.persisted.studioCapsuleMaterial {
        case .brushedStrip, .frostedGlass:
            return paper.readout
        case .adaptivePlate:
            return isDark ? paper.readout : paper.ink
        }
    }

    private var previewBackground: Color {
        switch appState.persisted.studioCapsuleMaterial {
        case .brushedStrip:
            return paper.strip
        case .frostedGlass:
            return Color.black.opacity(0.68)
        case .adaptivePlate:
            return isDark ? paper.stripRaised : paper.plateTop
        }
    }
}

private struct WatchAndListenSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    @State private var inputDevices: [AudioDeviceInfo] = []
    @State private var testMonitor = AudioLevelTestMonitor()
    @State private var modernSTTStatus: SpeechTranscriptionService.ModernSTTAssetStatus?
    @State private var isDownloadingSTTAsset: Bool = false
    @State private var sttAssetFeedback: (ok: Bool, message: String)?
    @State private var onnxTestResult: (ok: Bool, message: String)?
    @State private var showMoreONNXModels: Bool = false
    @State private var showONNXMirrorInput: Bool = false
    @State private var newDictionaryTermInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardGroup(
                title: "关注提醒",
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "bell.badge",
                    title: "系统通知",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: {
                            appState.persisted.watchSystemNotificationEnabled
                        },
                        set: { enabled in
                            appState.persisted.watchSystemNotificationEnabled = enabled
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsIconRow(
                    symbol: "eye.slash",
                    title: "通知隐藏具体内容（隐私模式）",
                    subtitle: "开启后仅提示有新提醒，不在横幅显示窗口内容摘要。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: {
                            appState.persisted.watchNotificationHideDetails
                        },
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

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "bell.slash",
                    title: "暂停全部关注提醒与推送",
                    subtitle: "开启后保留本地记录，但不再弹窗、亮灯或发送任何外部推送。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: {
                            appState.persisted.watchAlertsPaused
                        },
                        set: { paused in
                            appState.persisted.watchAlertsPaused = paused
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }
            }

            AgentIntegrationSettingsCardView(appState: appState, palette: palette)

            PresenceAndExternalPushCardView(appState: appState, palette: palette)

            CapsuleSettingsCardView(appState: appState, palette: palette)

            SettingsCardGroup(
                title: L10n.tr("settings.listen.stt_card", default: "语音转写与麦克风"),
                subtitle: "应用声音与麦克风可以分别选择。",
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "waveform.and.mic",
                    title: "语音识别引擎",
                    subtitle: voiceEngineSubtitle,
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.listenConfig.sttEngine },
                        set: {
                            appState.persisted.listenConfig.sttEngine = $0
                            appState.schedulePersist()
                        }
                    )) {
                        Text("Apple 原生").tag(ListenSTTEngineKind.appleNative)
                        Text("本机离线").tag(ListenSTTEngineKind.localONNX)
                        Text("云端 Whisper").tag(ListenSTTEngineKind.openAICompatibleSTT)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 248)
                }

                if appState.persisted.listenConfig.sttEngine == .appleNative {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 8) {
                        Image(
                            systemName: (modernSTTStatus?.isInstalled == true)
                                ? "checkmark.circle.fill"
                                : (modernSTTStatus?.canDownload == true ? "arrow.down.circle" : "info.circle")
                        )
                        .foregroundStyle(
                            (modernSTTStatus?.isInstalled == true)
                                ? .green
                                : (modernSTTStatus?.canDownload == true ? .blue : .secondary)
                        )
                        Text(modernSTTStatus?.summary ?? "正在检测端侧语音识别状态…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.homeMuted)
                        Spacer()
                        if modernSTTStatus?.canDownload == true {
                            Button(isDownloadingSTTAsset ? "下载中…" : "下载高精度语音包") {
                                guard !isDownloadingSTTAsset else { return }
                                isDownloadingSTTAsset = true
                                sttAssetFeedback = nil
                                let loc = appState.persisted.listenConfig.speechLocaleIdentifier
                                Task { @MainActor in
                                    let res = await SpeechTranscriptionService.downloadModernAnalyzerAsset(localeIdentifier: loc)
                                    sttAssetFeedback = res
                                    modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: loc)
                                    isDownloadingSTTAsset = false
                                }
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                            .disabled(isDownloadingSTTAsset)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if let fb = sttAssetFeedback {
                        Label(fb.message, systemImage: fb.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(fb.ok ? .green : .orange)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                    }
                } else if appState.persisted.listenConfig.sttEngine == .localONNX {
                    SettingsRowDivider(palette: palette)
                    localONNXSection
                        .padding(14)
                } else {
                    SettingsRowDivider(palette: palette)
                    cloudSTTSection
                        .padding(14)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "globe", title: "主识别语种", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.listenConfig.speechLocaleIdentifier },
                        set: { newValue in
                            appState.persisted.listenConfig.speechLocaleIdentifier = newValue
                            appState.schedulePersist()
                            Task { @MainActor in
                                modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: newValue)
                            }
                        }
                    )) {
                        Text("自动 (中英双语)").tag("auto")
                        Text("简体中文 (zh-CN)").tag("zh-CN")
                        Text("英文 (en-US)").tag("en-US")
                        Text("日语 (ja-JP)").tag("ja-JP")
                        Text("韩语 (ko-KR)").tag("ko-KR")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                if appState.persisted.listenConfig.sttEngine == .appleNative,
                   appState.persisted.listenConfig.speechLocaleIdentifier == "auto" {
                    Text("提示：Apple 原生仅支持单语种；如需自动中英混说建议切至「本机离线 → SenseVoice / Whisper Turbo」，或手动切换「英文 (en-US)」。")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "mic.fill",
                    title: "输入麦克风",
                    palette: palette
                ) {
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(
                            get: { appState.persisted.listenConfig.preferredMicDeviceUID },
                            set: {
                                appState.persisted.listenConfig.preferredMicDeviceUID = $0
                                appState.schedulePersist()
                                if testMonitor.isTesting {
                                    testMonitor.start(preferredMicUID: $0)
                                }
                            }
                        )) {
                            Text("系统默认").tag("")
                            ForEach(inputDevices) { dev in
                                Text(dev.name).tag(dev.uid)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        Button(testMonitor.isTesting ? "停止检测" : "测试声卡") {
                            if !testMonitor.isTesting {
                                reloadDevices()
                            }
                            testMonitor.toggleTest(preferredMicUID: appState.persisted.listenConfig.preferredMicDeviceUID)
                        }
                        .buttonStyle(DingPinButtonStyle(testMonitor.isTesting ? .destructive : .secondary, size: .compact, palette: palette))
                    }
                }

                if testMonitor.isTesting {
                    SettingsRowDivider(palette: palette)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 18) {
                            meterBar(label: "麦克风输入", level: testMonitor.inputLevel, tint: Color.green)
                            meterBar(label: "系统声音", level: testMonitor.systemAudioLevel, tint: palette.homeAccent)
                        }
                        if let err = testMonitor.statusMessage {
                            Text(err)
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(14)
                }
            }

            SettingsCardGroup(
                title: "会议与专有热词",
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "video",
                    title: "识别会议应用并提示创建纪要",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.autoDetectMeetingsEnabled },
                        set: {
                            appState.persisted.autoDetectMeetingsEnabled = $0
                            appState.refreshCalendarConfig()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "moon.zzz",
                    title: "连续静音自动结束并总结",
                    palette: palette
                ) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.autoStopMeetingAfterSilenceMinutes },
                        set: {
                            appState.persisted.autoStopMeetingAfterSilenceMinutes = $0
                            appState.schedulePersist()
                        }
                    )) {
                        Text("关闭").tag(0)
                        Text("5 分钟").tag(5)
                        Text("10 分钟").tag(10)
                        Text("15 分钟（推荐）").tag(15)
                        Text("30 分钟").tag(30)
                    }
                    .labelsHidden()
                    .frame(width: 148)
                }

                SettingsRowDivider(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("添加专有热词、人名或缩写（逗号分隔）", text: $newDictionaryTermInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { addDictionaryTerms() }

                        Button("添加", action: addDictionaryTerms)
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }

                    if appState.persisted.listenConfig.sttEngine == .localONNX {
                        let words = LocalONNXModelCatalog.qwenHotwords(appState.persisted.listenConfig.customDictionaryTerms)
                        Text(appState.persisted.listenConfig.localONNXModelId == "qwen3-asr-0.6b-int8"
                            ? "Qwen3 下次开始监听时使用的热词：\(words.isEmpty ? "暂无" : words)"
                            : "本地转写仅 Qwen3 支持热词提示。其他本地模型仍可在 AI 总结时参考词典。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !appState.persisted.listenConfig.customDictionaryTerms.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(appState.persisted.listenConfig.customDictionaryTerms, id: \.self) { term in
                                    HStack(spacing: 4) {
                                        Text(term)
                                            .font(.system(size: 11, weight: .medium))
                                        Button {
                                            appState.persisted.listenConfig.customDictionaryTerms.removeAll { $0 == term }
                                            appState.schedulePersist()
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 9, weight: .bold))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(palette.homeSoftSelection, in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .onAppear {
            reloadDevices()
            appState.localONNXManager.refreshInventory()
            let loc = appState.persisted.listenConfig.speechLocaleIdentifier
            Task { @MainActor in
                modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: loc)
            }
        }
        .onDisappear {
            testMonitor.stop()
            appState.persistNow()
        }
    }

    private func meterBar(label: String, level: Float, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.homeMuted)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.homeBackground)
                        .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.75))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * CGFloat(min(1.0, max(0.0, level)))))
                        .animation(.easeOut(duration: 0.08), value: level)
                }
            }
            .frame(height: 8)
        }
        .frame(maxWidth: .infinity)
    }

    private func reloadDevices() {
        inputDevices = AudioDeviceCatalog.listInputDevices()
    }

    private func addDictionaryTerms() {
        let seps = CharacterSet(charactersIn: ",，、;\n")
        let additions = newDictionaryTermInput
            .components(separatedBy: seps)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        newDictionaryTermInput = ""
        guard !additions.isEmpty else { return }
        for item in additions where !appState.persisted.listenConfig.customDictionaryTerms.contains(item) {
            appState.persisted.listenConfig.customDictionaryTerms.append(item)
        }
        appState.schedulePersist()
    }

    private var voiceEngineSubtitle: String {
        switch appState.persisted.listenConfig.sttEngine {
        case .appleNative: return "macOS 端侧原生识别"
        case .localONNX: return "本机离线大模型识别"
        case .openAICompatibleSTT: return "云端接口语音识别"
        }
    }

    @ViewBuilder
    private var cloudSTTSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("快速填入")
                    .font(.caption)
                    .foregroundStyle(palette.homeMuted)
                Button("硅基流动 SenseVoice") {
                    appState.persisted.listenConfig.sttBaseURL = "https://api.siliconflow.cn/v1"
                    appState.persisted.listenConfig.sttModel = "FunAudioLLM/SenseVoiceSmall"
                    appState.schedulePersist()
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                Button("Groq Whisper") {
                    appState.persisted.listenConfig.sttBaseURL = "https://api.groq.com/openai/v1"
                    appState.persisted.listenConfig.sttModel = "whisper-large-v3-turbo"
                    appState.schedulePersist()
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                Button("OpenAI Whisper") {
                    appState.persisted.listenConfig.sttBaseURL = "https://api.openai.com/v1"
                    appState.persisted.listenConfig.sttModel = "whisper-1"
                    appState.schedulePersist()
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
            }

            TextField("STT Base URL（留空复用 AI 模型接口）", text: Binding(
                get: { appState.persisted.listenConfig.sttBaseURL },
                set: {
                    appState.persisted.listenConfig.sttBaseURL = $0
                    appState.scheduleQuickPersist()
                }
            ))
            .textFieldStyle(.roundedBorder)

            TextField("模型（如 FunAudioLLM/SenseVoiceSmall / whisper-1）", text: Binding(
                get: { appState.persisted.listenConfig.sttModel },
                set: {
                    appState.persisted.listenConfig.sttModel = $0
                    appState.scheduleQuickPersist()
                }
            ))
            .textFieldStyle(.roundedBorder)

            RevealableAPIKeyField(
                placeholder: "语音专用 API Key（留空复用当前 AI Key）",
                text: Binding(
                    get: { appState.persisted.listenConfig.sttAPIKey },
                    set: {
                        appState.persisted.listenConfig.sttAPIKey = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                        appState.scheduleQuickPersist()
                    }
                ),
                palette: palette,
                onCommit: { appState.persistNow() }
            )
        }
    }

    @ViewBuilder
    private var localONNXSection: some View {
        let manager = appState.localONNXManager
        let selectedID = appState.persisted.listenConfig.localONNXModelId
        let mirrorPrefix = appState.persisted.listenConfig.localONNXDownloadMirror
        let localeID = appState.persisted.listenConfig.speechLocaleIdentifier
        let primaryIDs: Set<String> = ["sensevoice-small-int8", "sensevoice-small-fp32", "qwen3-asr-0.6b-int8"]
        let primaryPresets = LocalONNXModelCatalog.presets.filter { preset in
            let assessment = preset.qualityAssessment(forLocale: localeID)
            return assessment.isRecommendedForLocale
                || primaryIDs.contains(preset.id)
                || selectedID == preset.id
                || manager.installedModelIDs.contains(preset.id)
        }
        let primarySet = Set(primaryPresets.map(\.id))
        let secondaryPresets = LocalONNXModelCatalog.presets.filter { !primarySet.contains($0.id) }

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: manager.isRuntimeInstalled ? "checkmark.seal.fill" : "shippingbox")
                    .foregroundStyle(manager.isRuntimeInstalled ? .green : .secondary)
                Text(manager.isRuntimeInstalled ? "sherpa-onnx \(LocalONNXModelCatalog.runtimeVersion) 就绪" : "运行时未安装（首次下载模型时自动安装）")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if manager.installedModelIDs.contains(selectedID) && manager.isRuntimeInstalled {
                    Button(manager.isTesting ? "自检中…" : "测试模型") {
                        onnxTestResult = nil
                        Task { @MainActor in
                            onnxTestResult = await manager.testModel(id: selectedID, localeIdentifier: localeID)
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(manager.isTesting || manager.isBusy)
                }
                Button("导入本地包…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        manager.importLocalArchive(url: url, targetModelID: selectedID) { activatedID in
                            appState.persisted.listenConfig.localONNXModelId = activatedID
                            appState.schedulePersist()
                        }
                    }
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                .disabled(manager.isBusy)
                Button("打开目录") { manager.revealStorageInFinder() }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
            }

            if manager.isBusy {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(manager.activeStageTitle ?? "正在处理本地模型…")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        if let detail = manager.downloadDetailText, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(palette.homeMuted)
                        }
                        Button("取消") {
                            manager.cancelActiveDownload()
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    }
                    ProgressView(value: manager.downloadProgress)
                        .progressViewStyle(.linear)
                }
                .padding(10)
                .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let fb = manager.feedbackMessage, !fb.isEmpty {
                Label(fb, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            if let err = manager.errorMessage, !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let res = onnxTestResult {
                Label(res.message, systemImage: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(res.ok ? .green : .orange)
            }

            ForEach(primaryPresets) { preset in
                localONNXModelRow(
                    preset: preset,
                    manager: manager,
                    selectedID: selectedID,
                    mirrorPrefix: mirrorPrefix,
                    localeID: localeID
                )
            }

            // CAM++ 深度声纹模型行
            let spk = LocalONNXModelCatalog.speakerEmbeddingPreset
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(spk.name).font(.system(size: 12, weight: .semibold))
                        Text("声纹增强")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.14), in: Capsule())
                    }
                    Text("\(spk.summary) · \(manager.speakerModelDiskSize ?? "\(spk.approxSizeMB) MB")")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.homeMuted)
                }
                Spacer()
                if manager.isSpeakerModelInstalled && manager.isRuntimeInstalled {
                    Text("已安装").font(.caption2.bold()).foregroundStyle(.green)
                    Button("删除") {
                        manager.deleteSpeakerModel()
                    }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    .disabled(manager.isBusy)
                } else {
                    Button(manager.isBusy && manager.activeModelDownloadID == spk.id ? "下载中" : "下载") {
                        manager.installSpeakerModel(mirrorPrefix: mirrorPrefix)
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(manager.isBusy)
                }
            }
            .padding(.vertical, 4)

            if !secondaryPresets.isEmpty {
                DisclosureGroup(isExpanded: $showMoreONNXModels) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(secondaryPresets) { preset in
                            localONNXModelRow(
                                preset: preset,
                                manager: manager,
                                selectedID: selectedID,
                                mirrorPrefix: mirrorPrefix,
                                localeID: localeID
                            )
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("展开更多离线语音模型（\(secondaryPresets.count)）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                }
            }

            DisclosureGroup(isExpanded: $showONNXMirrorInput) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("可选下载镜像前缀（留空直连 GitHub Releases）", text: Binding(
                        get: { appState.persisted.listenConfig.localONNXDownloadMirror },
                        set: {
                            appState.persisted.listenConfig.localONNXDownloadMirror = $0
                            appState.scheduleQuickPersist()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    Text("填写镜像前缀后将优先通过镜像下载，失败时自动回退直连 GitHub。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.homeMuted)
                }
                .padding(.top, 6)
            } label: {
                Text("下载镜像加速（国内网络可选）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.homeMuted)
            }
        }
    }

    @ViewBuilder
    private func localONNXModelRow(
        preset: LocalONNXModelPreset,
        manager: LocalONNXModelManager,
        selectedID: String,
        mirrorPrefix: String,
        localeID: String
    ) -> some View {
        let isInstalled = manager.installedModelIDs.contains(preset.id)
        let isReady = isInstalled && manager.isRuntimeInstalled
        let isOutdated = manager.outdatedModelIDs.contains(preset.id)
        let isSelected = selectedID == preset.id
        let assessment = preset.qualityAssessment(forLocale: localeID)

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preset.name).font(.system(size: 12, weight: .semibold))
                    if assessment.isRecommendedForLocale {
                        Text("推荐")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.14), in: Capsule())
                    } else if !assessment.isSupported {
                        Text(assessment.label)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
                if isReady && isOutdated {
                    Text("检测到旧版粤语微调包，英文识别易退化，建议一键升级官方中英原版")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                } else {
                    Text("\(preset.summary) · \(manager.modelDiskSizes[preset.id] ?? "\(preset.approxSizeMB) MB")")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.homeMuted)
                }
            }
            Spacer()
            if isReady && isOutdated {
                Button(manager.isBusy && manager.activeModelDownloadID == preset.id ? "升级中" : "升级原版") {
                    manager.installAndActivate(modelID: preset.id, mirrorPrefix: mirrorPrefix, forceReinstall: true) { activatedID in
                        appState.persisted.listenConfig.localONNXModelId = activatedID
                        appState.schedulePersist()
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                .disabled(manager.isBusy)
            } else if isReady && isSelected {
                Text("使用中").font(.caption2.bold()).foregroundStyle(.green)
            } else if isReady {
                Button("使用") {
                    appState.persisted.listenConfig.localONNXModelId = preset.id
                    appState.schedulePersist()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            } else {
                Button(manager.isBusy ? "处理中" : "下载") {
                    manager.installAndActivate(modelID: preset.id, mirrorPrefix: mirrorPrefix) { activatedID in
                        appState.persisted.listenConfig.localONNXModelId = activatedID
                        appState.schedulePersist()
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                .disabled(manager.isBusy)
            }

            if isInstalled {
                Button("删除") {
                    manager.deleteModel(id: preset.id)
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                .disabled(manager.isBusy)
            }
        }
        .padding(.vertical, 4)
    }
}

struct FlowCalendarWrap: View {
    let calendars: [CalendarSourceSummary]
    @Binding var selectedIDs: [String]
    let onChanged: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(calendars) { cal in
                    let isOn = selectedIDs.contains(cal.id)
                    Button {
                        if isOn {
                            selectedIDs.removeAll { $0 == cal.id }
                        } else {
                            selectedIDs.append(cal.id)
                        }
                        onChanged()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11))
                            Text(cal.title)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - 4. 手机伴侣（精简版 · 图六）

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
                    SettingsIconRow(symbol: "network", title: "Tailscale",
                                    subtitle: companion.tailscaleEndpoint ?? L10n.tr("connection.tailscale_missing", default: "Tailscale not detected"),
                                    palette: palette) {
                        Toggle("Tailscale", isOn: Binding(
                            get: { companion.allowTailscale },
                            set: { companion.setConnectionModes(dingPin: companion.allowDingPinNetwork, tailscale: $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(palette.homeSwitchAccent)
                        .disabled(companion.isStarting || (!companion.allowTailscale && companion.tailscaleAddress == nil))
                    }
                    SettingsRowDivider(palette: palette)
                    SettingsIconRow(symbol: "qrcode", title: L10n.tr("connection.scan", default: "Pair with QR code"),
                                    subtitle: companion.allowDingPinNetwork && companion.allowTailscale && companion.tailscaleAddress != nil
                                        ? L10n.tr("connection.qr_both", default: "One scan saves both connection methods") : nil,
                                    palette: palette) {
                        Button(L10n.tr("connection.show_qr", default: "Show QR code")) { appState.openCompanionPanel() }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                            .disabled(!companion.allowDingPinNetwork && (!companion.allowTailscale || companion.tailscaleAddress == nil))
                    }
                }
            }

            SettingsCardGroup(
                title: L10n.tr("connection.access", default: "Access"),
                palette: palette
            ) {
                SettingsIconRow(
                    symbol: "iphone.radiowaves.left.and.right",
                    title: "启动时自动开启远控",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.autoStartRemoteHost },
                        set: { appState.setAutoStartRemoteHost($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "sun.max.fill",
                    title: "保持电脑常亮不锁屏",
                    subtitle: appState.isKeepAwakeActive ? "防休眠生效中" : "防止空闲锁屏导致远控中断",
                    palette: palette
                ) {
                    HStack(spacing: 8) {
                        Button(appState.isPrivacyCurtainActive ? "解除防窥" : "熄屏防窥") {
                            _ = appState.togglePrivacyCurtainLocally(lockOnDisconnect: false)
                        }
                        .buttonStyle(DingPinButtonStyle(appState.isPrivacyCurtainActive ? .destructive : .secondary, size: .compact, palette: palette))

                        Toggle("", isOn: Binding(
                            get: { appState.persisted.manualKeepAwakeEnabled },
                            set: { appState.setManualKeepAwake($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(palette.homeSwitchAccent)
                    }
                }

                if let companion {
                    SettingsRowDivider(palette: palette)

                    SettingsIconRow(
                        symbol: "hand.tap",
                        title: "允许手机操控电脑",
                        subtitle: "关闭后手机端仅可查看画面与审批",
                        palette: palette
                    ) {
                        Toggle("", isOn: Binding(
                            get: { companion.allowControl },
                            set: { companion.allowControl = $0 }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(palette.homeSwitchAccent)
                    }
                }
            }

            if let companion {
                SettingsCardGroup(title: L10n.tr("wb.open_advanced_network", default: "Advanced Network"), palette: palette) {
                    DisclosureGroup(isExpanded: $showNetworkAdvanced) {
                        VStack(alignment: .leading, spacing: 12) {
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

private struct RevealableAPIKeyField: View {
    let placeholder: String
    @Binding var text: String
    let palette: PrismPalette
    var onCommit: (() -> Void)? = nil

    @State private var isRevealed: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: .monospaced))
            .onSubmit {
                onCommit?()
            }

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.homeMuted)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRevealed ? "隐藏 API Key" : "显示 API Key")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 0.75)
        )
    }
}

private struct AgentIntegrationSettingsCardView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @State private var showExtendedAgents = false
    @State private var copiedCommand = false

    var body: some View {
        SettingsCardGroup(
            title: "Agent 原生集成",
            subtitle: "默认仅在对应窗口「开启了关注」时触发提醒与推送；暂停或关闭关注立即静默，不打扰 Agent。",
            palette: palette
        ) {
            SettingsIconRow(
                symbol: "wand.and.stars",
                title: "启动时自动接入本机 Agent",
                subtitle: "首次启动自动配置，后续启动补齐新安装的工具。手动卸载的集成会跳过。",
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
                subtitle: "包含 Stop / AfterAgent / session.idle 完成通知（默认开启）。",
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
                symbol: "sparkles",
                title: "未手动关注时也自动提醒",
                subtitle: "默认关闭。开启后，任意终端运行已集成 Agent 都会自动在胶囊亮灯。",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.agentHookConfig.autoWatchUnpinnedSessions },
                    set: {
                        appState.persisted.agentHookConfig.autoWatchUnpinnedSessions = $0
                        appState.schedulePersist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            ForEach(AgentKind.installableCases.filter(\.isCoreTier)) { kind in
                SettingsRowDivider(palette: palette)
                agentRow(kind)
            }

            SettingsRowDivider(palette: palette)

            DisclosureGroup("更多主流 Agent（Copilot / Kimi / Qoder / Windsurf / Trae / Droid / Kiro）", isExpanded: $showExtendedAgents) {
                ForEach(AgentKind.installableCases.filter { !$0.isCoreTier }) { kind in
                    SettingsRowDivider(palette: palette)
                    agentRow(kind)
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(palette.homeInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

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

            if !appState.agentHooks.statusMessage.isEmpty {
                SettingsRowDivider(palette: palette)
                Text(appState.agentHooks.statusMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.homeMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
            }
        }
        .onAppear {
            appState.agentHooks.refreshStatuses()
        }
    }

    @ViewBuilder
    private func agentRow(_ kind: AgentKind) -> some View {
        let status = appState.agentHooks.statuses[kind] ?? .notDetected
        let last = appState.agentHooks.sessions.values.filter { $0.agent == kind }.max { $0.updatedAt < $1.updatedAt }
        let codex = kind == .codex && status == .installed
        let authorization = codex ? appState.agentHooks.codexStatus : ""
        let ready = status == .installed && (!codex || authorization == "已授权")
        let tint: Color = ready ? .green : (codex || status == .needsUpdate ? .orange : palette.homeMuted)
        HStack(spacing: 12) {
            Image(systemName: ready ? "checkmark.seal.fill" : "bolt.horizontal")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(kind.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.homeInk)
                    Text(authorization.isEmpty ? status.label : authorization)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            tint.opacity(0.12),
                            in: Capsule()
                        )
                }
                Text(kind.configSummary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.homeMuted)
                if status == .installed, let last {
                    let silent = last.matchedPinID == nil && !appState.persisted.agentHookConfig.autoWatchUnpinnedSessions
                    Text("最近收到事件：\(last.updatedAt.formatted(date: .omitted, time: .standard))\(silent ? " · 未匹配关注，不提醒" : "")")
                        .font(.system(size: 11)).foregroundStyle(palette.homeMuted)
                }
            }

            Spacer(minLength: 8)

            if codex {
                Button(authorization == "待授权" ? "授权" : "检查授权") { appState.agentHooks.reviewCodex() }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
            if status == .installed {
                Button("卸载") { appState.agentHooks.uninstall(kind) }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
            } else if status != .disabled {
                Button(status == .needsUpdate ? "更新" : "一键启用") { appState.agentHooks.install(kind) }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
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

            SettingsIconRow(
                symbol: "paperplane.fill",
                title: "开启离线必达推送（Webhook / Bark）",
                subtitle: "允许开启提醒的关注任务与 Hook 在满足条件时推送至外部渠道。",
                palette: palette
            ) {
                Toggle("", isOn: Binding(
                    get: { appState.persisted.agentHookConfig.botExternalPushEnabled },
                    set: {
                        appState.persisted.agentHookConfig.botExternalPushEnabled = $0
                        appState.schedulePersist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.homeSwitchAccent)
            }

            if appState.persisted.agentHookConfig.botExternalPushEnabled {
                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "bell.and.waves.left.and.right",
                    title: "在电脑前也始终发外部推送",
                    subtitle: "开启后无需等到离开电脑或锁屏，看其他窗口时也同步发送。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.agentHookConfig.alwaysDispatchExternalPush },
                        set: {
                            appState.persisted.agentHookConfig.alwaysDispatchExternalPush = $0
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("推送渠道")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 88, alignment: .leading)
                        Picker("", selection: $appState.persisted.webhookConfig.provider) {
                            ForEach(WebhookProviderKind.allCases) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: appState.persisted.webhookConfig.provider) { _, newProvider in
                            if newProvider == .bark {
                                appState.persisted.agentHookConfig.externalPushLinkMode = .appScheme
                            }
                            appState.schedulePersist()
                        }
                    }

                    if appState.persisted.webhookConfig.provider != .disabled {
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
}
