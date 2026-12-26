import TallySharedUI
import AppKit
import DingPinCore
import SwiftUI

public enum PermissionGuideScenario: String, Identifiable, Equatable, Sendable {
    case startupCore
    case pin
    case accessibility

    public var id: String { rawValue }

    public var headline: String {
        switch self {
        case .startupCore: return "一次性开启 Tally 所需权限"
        case .pin: return "允许屏幕录制以支持手机远控画面传输"
        case .accessibility: return "开启辅助功能以支持远控操控与会话定位"
        }
    }

    public var subtitle: String {
        switch self {
        case .startupCore:
            return "按顺序点完通知、语音与系统核心开关，全部勾完后只需重启 1 次即可就绪。"
        case .pin:
            return "允许「屏幕录制」后，手机远控可流畅显示电脑画面。"
        case .accessibility:
            return "手机远控输入、语音回复写入与一键激活目标会话窗口需要「辅助功能」权限。授权后可能需要重启 Tally。"
        }
    }

    public var systemSettingBreadcrumbs: String {
        switch self {
        case .startupCore, .pin:
            return "系统设置 → 隐私与安全性 → 屏幕录制与系统录音"
        case .accessibility:
            return "系统设置 → 隐私与安全性 → 辅助功能"
        }
    }

    public var dialogPromptText: String {
        switch self {
        case .startupCore, .pin: return "“Tally”想要录制此电脑的屏幕与音频内容。"
        case .accessibility: return "“Tally”想要使用辅助功能控制此电脑。"
        }
    }
}

@MainActor
public final class PermissionGuideWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    public var onWindowVisibilityChanged: (() -> Void)?

    public var isOpen: Bool { window != nil && (window?.isVisible ?? false) }

    public func show(
        scenario: PermissionGuideScenario,
        permissionManager: PermissionManager,
        appState: AppState? = nil,
        onContinue: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        let rootView = PermissionGuideModalView(
            scenario: scenario,
            permissionManager: permissionManager,
            appState: appState,
            onContinue: { [weak self] in
                self?.close()
                onContinue()
            },
            onDismiss: { [weak self] in
                self?.close()
                onClose()
            }
        )

        let preferredSize = scenario == .startupCore
            ? NSSize(width: 724, height: 604)
            : NSSize(width: 656, height: 412)

        if let existing = window {
            existing.contentViewController = NSHostingController(rootView: rootView)
            existing.setContentSize(preferredSize)
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            onWindowVisibilityChanged?()
            return
        }

        let win = NSWindow(
            contentRect: CGRect(origin: .zero, size: preferredSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = true
        win.isReleasedWhenClosed = false
        win.delegate = self

        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(preferredSize)
        win.center()
        win.level = .normal
        window = win
        onWindowVisibilityChanged?()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        onWindowVisibilityChanged?()
    }
}

private enum StartupCoreFocus {
    case screenRecording
    case accessibility
}

public struct PermissionGuideModalView: View {
    public let scenario: PermissionGuideScenario
    public let permissionManager: PermissionManager
    public let appState: AppState?
    public var onContinue: () -> Void
    public var onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var screenGranted = false
    @State private var axStatus = PassthroughPermissionStatus(accessibilityTrusted: false, postEventPreflight: false)
    @State private var notifState: SimplePermissionState = .notDetermined
    @State private var speechState: SimplePermissionState = .notDetermined
    @State private var localNetworkTriggered = false
    @State private var requestingPromptables = false
    @State private var promptableNotice: String?
    @State private var isWaitingSettingsToggle = false
    @State private var waitingScreenToggle = false
    @State private var waitingAXToggle = false
    @State private var startupFocus: StartupCoreFocus = .screenRecording
    @State private var toggleDemoOn = true
    @State private var tccResetNotice: String?
    @State private var copiedAIPrompt = false

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    public init(
        scenario: PermissionGuideScenario,
        permissionManager: PermissionManager,
        appState: AppState? = nil,
        onContinue: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.scenario = scenario
        self.permissionManager = permissionManager
        self.appState = appState
        self.onContinue = onContinue
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 0) {
            leftColumn
                .frame(width: scenario == .startupCore ? 412 : 344)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .background(palette.homeSurface)

            Rectangle()
                .fill(palette.homeBorder)
                .frame(width: 1)

            rightIllustrationColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.homeSidebar.opacity(0.75))
        }
        .frame(width: scenario == .startupCore ? 724 : 656, height: scenario == .startupCore ? 604 : 412)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 28, x: 0, y: 12)
        .onAppear {
            refreshStatuses()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatuses()
        }
        .task(id: scenario) {
            while !Task.isCancelled {
                refreshStatuses()
                await refreshAsyncStatuses()
                try? await Task.sleep(for: .milliseconds(800))
            }
        }
    }

    // MARK: - Left Action Column

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(scenario.headline)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.homeInk)

                Text(scenario.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.homeMuted)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if scenario == .startupCore {
                promptablePermissionsCard
            }

            VStack(alignment: .leading, spacing: 8) {
                if scenario == .startupCore {
                    HStack(spacing: 6) {
                        Text("2. 系统核心权限（全部勾完统一重启 1 次）")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.homeInk)
                        Spacer()
                        if screenGranted && axStatus.isFullyVerified {
                            Text("已就绪")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color.green)
                        }
                    }
                    .padding(.top, 2)
                }
                switch scenario {
                case .startupCore:
                    permissionRow(
                        title: "屏幕录制（远控画面必需）",
                        detail: screenGranted
                            ? "已授权，手机远控画面传输已就绪"
                            : (waitingScreenToggle
                                ? "已触发系统设置，请勾选 Tally；勾完先继续勾下一项再统一重启"
                                : (permissionManager.hasPromptedScreenRecording
                                    ? "点击直达「系统设置 → 屏幕录制」勾选 Tally"
                                    : "点击弹出系统授权框并勾选 Tally")),
                        symbol: "macwindow",
                        granted: screenGranted,
                        waiting: waitingScreenToggle && !screenGranted,
                        emphasized: startupFocus == .screenRecording && !screenGranted
                    ) {
                        startupFocus = .screenRecording
                        _ = permissionManager.requestScreenRecordingAccess()
                        waitingScreenToggle = true
                        refreshStatuses()
                    }

                    permissionRow(
                        title: "辅助功能（远控操控与定位必需）",
                        detail: axStatus.isFullyVerified
                            ? "已授权，远控输入与一键定位会话已就绪"
                            : (axStatus.needsRelaunchForPostEventCache
                                ? "系统已勾选，点击底部「立即重启」即可生效"
                                : (waitingAXToggle
                                    ? "请在「辅助功能」中勾选 Tally；再次点击可直达系统设置"
                                    : (permissionManager.hasPromptedAccessibility
                                        ? "点击直达「系统设置 → 辅助功能」勾选 Tally"
                                        : "点击弹出系统授权框并勾选 Tally"))),
                        symbol: "hand.tap.fill",
                        granted: axStatus.isFullyVerified,
                        waiting: axStatus.needsRelaunchForPostEventCache || (waitingAXToggle && !axStatus.isFullyVerified),
                        emphasized: startupFocus == .accessibility && !axStatus.isFullyVerified
                    ) {
                        startupFocus = .accessibility
                        _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                        waitingAXToggle = true
                        refreshStatuses()
                    }

                case .pin:
                    permissionRow(
                        title: "屏幕录制与画面读取",
                        detail: screenGranted
                            ? "已授权，手机远控画面传输已就绪"
                            : (isWaitingSettingsToggle ? "请在「屏幕录制」勾选 Tally；再次点击直达设置" : "点击请求系统授权或直达「屏幕录制」设置"),
                        symbol: "macwindow",
                        granted: screenGranted,
                        waiting: isWaitingSettingsToggle
                    ) {
                        _ = permissionManager.requestScreenRecordingAccess()
                        isWaitingSettingsToggle = true
                    }

                case .accessibility:
                    permissionRow(
                        title: "辅助功能与操控",
                        detail: axStatus.isFullyVerified
                            ? "已就绪，支持远控输入与窗口定位"
                            : (axStatus.needsRelaunchForPostEventCache
                                ? "系统已勾选，需要重启 Tally 让事件通道生效"
                                : (isWaitingSettingsToggle ? "请在「辅助功能」勾选 Tally；再次点击直达设置" : "点击请求系统授权或直达「辅助功能」设置")),
                        symbol: "hand.tap.fill",
                        granted: axStatus.isFullyVerified,
                        waiting: axStatus.needsRelaunchForPostEventCache || isWaitingSettingsToggle
                    ) {
                        _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                        isWaitingSettingsToggle = true
                    }
                }
            }

            if scenario == .startupCore, let appState {
                systemServicesCard(appState: appState)
            }

            Spacer(minLength: 4)

            VStack(spacing: 7) {
                Button(action: handlePrimaryCTA) {
                    HStack(spacing: 7) {
                        Image(systemName: primaryCTASymbol)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(primaryCTALabel)
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(palette.homeAccentInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background(palette.homeCTAGradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.32 : 0.14), radius: 8, x: 0, y: 4)
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))

                HStack(spacing: 12) {
                    if needsRelaunchForCurrentScenario {
                        Button("手动打开系统设置") {
                            openFallbackSystemPreferences()
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.homeAccent)
                        .buttonStyle(.plain)
                    }

                    Button("稍后再说，先继续浏览", action: onDismiss)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                        .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Section 1: In-App Promptable Permissions

    private var allPromptablesReady: Bool {
        let notifOK = notifState == .authorized || notifState == .unavailable
        let speechOK = speechState == .authorized || speechState == .unavailable
        return notifOK && speechOK && localNetworkTriggered
    }

    private var hasUndeterminedPromptable: Bool {
        notifState == .notDetermined || speechState == .notDetermined || !localNetworkTriggered
    }

    private var promptablePermissionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: allPromptablesReady ? "checkmark.seal.fill" : "bolt.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(allPromptablesReady ? Color.green : palette.homeAccent)
                Text("1. 基础弹窗权限（一键连续触发）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                Spacer()
                if !allPromptablesReady {
                    Button {
                        guard !requestingPromptables else { return }
                        requestingPromptables = true
                        promptableNotice = nil
                        Task { @MainActor in
                            let notice = await permissionManager.requestAllPromptablePermissions()
                            await refreshAsyncStatuses()
                            speechState = permissionManager.speechRecognitionPermissionState()
                            localNetworkTriggered = permissionManager.hasTriggeredLocalNetworkProbe
                            promptableNotice = notice
                            requestingPromptables = false
                        }
                    } label: {
                        Text(requestingPromptables ? "请求中…" : (hasUndeterminedPromptable ? "一键授权" : "前往系统开启"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.homeAccentInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.homeAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(requestingPromptables)
                } else {
                    Text("已就绪")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.green)
                }
            }

            HStack(spacing: 6) {
                miniPermPill(
                    title: notifState == .denied ? "系统通知 · 去开启" : "系统通知",
                    granted: notifState == .authorized,
                    denied: notifState == .denied
                ) {
                    Task { @MainActor in
                        let ok = await permissionManager.requestNotificationAccess()
                        await refreshAsyncStatuses()
                        if !ok && notifState == .denied {
                            promptableNotice = "请在系统设置 → 通知中开启「Tally Agent」允许通知"
                        }
                    }
                }
                miniPermPill(
                    title: speechState == .denied ? "语音识别 · 去开启" : "语音识别",
                    granted: speechState == .authorized,
                    denied: speechState == .denied
                ) {
                    Task { @MainActor in
                        let ok = await permissionManager.requestSpeechRecognitionAccess()
                        speechState = permissionManager.speechRecognitionPermissionState()
                        if !ok && speechState == .denied {
                            promptableNotice = "请在系统设置 → 隐私与安全性 → 语音识别中勾选 Tally"
                        }
                    }
                }
                miniPermPill(
                    title: localNetworkTriggered ? "本地网络 · 已触发" : "本地网络",
                    granted: localNetworkTriggered,
                    denied: false
                ) {
                    if localNetworkTriggered {
                        permissionManager.openLocalNetworkPreferences()
                        promptableNotice = "已打开「本地网络」设置，若局域网连不上请确认 Tally 已勾选"
                    } else {
                        permissionManager.triggerLocalNetworkPromptIfNeeded()
                        localNetworkTriggered = true
                    }
                }
            }

            if let promptableNotice, !promptableNotice.isEmpty {
                Text(promptableNotice)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(allPromptablesReady ? Color.green.opacity(0.32) : palette.homeBorder, lineWidth: 1)
        )
    }

    private func miniPermPill(
        title: String,
        granted: Bool,
        denied: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: granted ? "checkmark.circle.fill" : (denied ? "exclamationmark.circle.fill" : "circle"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(granted ? Color.green : (denied ? Color.orange : palette.homeMuted))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.homeInk)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(palette.homeSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 3: System Background Services (`SMAppService`)

    private func systemServicesCard(appState: AppState) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("3. 系统服务（开机自启与锁屏解锁）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                Spacer()
                if appState.unlockDaemonStatus == .requiresApproval || appState.loginItemStatus == .requiresApproval {
                    Button("打开登录项批准") {
                        appState.openLoginItemsSettings()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "power")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.homeMuted)
                    .frame(width: 16)
                Text("开机自动启动 Tally")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.homeInk)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { appState.launchAtLogin },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.homeSwitchAccent)
            }

            Divider().opacity(0.4)

            HStack(spacing: 8) {
                Image(systemName: "lock.open.desktopcomputer")
                    .font(.system(size: 11.5))
                    .foregroundStyle(appState.unlockDaemonStatus == .enabled ? Color.green : palette.homeMuted)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("锁屏远程解锁服务")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.homeInk)
                    Text(unlockDaemonHint(appState.unlockDaemonStatus))
                        .font(.system(size: 10))
                        .foregroundStyle(appState.unlockDaemonStatus == .requiresApproval ? Color.orange : palette.homeMuted)
                        .lineLimit(2)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { appState.unlockDaemonStatus.isRegistered },
                    set: { appState.setUnlockDaemonEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.homeSwitchAccent)
                .disabled(appState.unlockDaemonStatus == .notInApplications)
            }

            if let daemonErr = appState.unlockDaemonError, !daemonErr.isEmpty {
                Text("启用失败：\(daemonErr)（请确认使用有效证书签名并放在「应用程序」目录）")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 1)
        )
    }

    private func unlockDaemonHint(_ status: PrivilegedUnlockDaemonStatus) -> String {
        switch status {
        case .enabled:
            return "已启用，支持手机指纹 / 面容突破系统锁屏一键解锁"
        case .requiresApproval:
            return "需在「系统设置 → 通用 → 登录项与扩展」中批准 Tally"
        case .notInApplications:
            return "将 Tally Agent.app 拖入「应用程序」文件夹后即可开启"
        case .disabled:
            return "允许手机通过系统后台服务突破 macOS 锁屏安全输入限制"
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        symbol: String,
        granted: Bool,
        waiting: Bool,
        emphasized: Bool = false,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(granted ? Color.green.opacity(0.14) : palette.homeSoftSelection)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(granted ? Color.green : palette.homeAccent)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.homeMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.green)
                } else if waiting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("去开启")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(emphasized ? palette.homeAccentInk : palette.homeInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            emphasized ? palette.homeAccent : palette.homeSurface,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(emphasized ? Color.clear : palette.homeBorder, lineWidth: 0.7)
                        )
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        granted
                            ? Color.green.opacity(0.35)
                            : (emphasized ? palette.homeAccent.opacity(0.75) : palette.homeBorder),
                        lineWidth: emphasized && !granted ? 1.4 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Dot-Grid Illustration Column

    private var rightIllustrationColumn: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { ctx, size in
                let step: CGFloat = 18
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += step
                }
                ctx.stroke(path, with: .color(palette.homeInk.opacity(0.055)), lineWidth: 0.7)
            }

            VStack(spacing: 12) {
                Spacer(minLength: 10)

                VStack(spacing: 10) {
                    PrismBrandMark(size: 32, palette: palette)

                    Text(activePromptText)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)

                    HStack(spacing: 8) {
                        Text("拒绝")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.homeMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.homeBorder, lineWidth: 0.8)
                            )

                        Text("打开系统设置")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.homeAccentInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(palette.homeCTAGradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .padding(14)
                .frame(width: 224)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.homeBorder, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 6)

                Rectangle()
                    .fill(palette.homeBorder)
                    .frame(width: 1, height: 14)

                HStack(spacing: 10) {
                    PrismBrandMark(size: 20, palette: palette)
                    Text("Tally")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                    Spacer()
                    ZStack(alignment: toggleDemoOn ? .trailing : .leading) {
                        Capsule()
                            .fill(Color(red: 0.19, green: 0.78, blue: 0.45))
                            .frame(width: 34, height: 19)
                        Circle()
                            .fill(.white)
                            .frame(width: 15, height: 15)
                            .padding(2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(width: 224)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.homeBorder, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 3)

                Text(activeBreadcrumbs)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.homeMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)

                Spacer(minLength: 4)

                VStack(spacing: 6) {
                    Button {
                        permissionManager.revealAppInFinder()
                    } label: {
                        Label("在访达中定位 Tally", systemImage: "folder")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.homeMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.homeSurface.opacity(0.85), in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    if !isScenarioSatisfied {
                        Button {
                            let ok = permissionManager.resetTCCPermissions(
                                services: resettableServices,
                                openPreferencesAfter: true
                            )
                            switch scenario {
                            case .startupCore:
                                if !screenGranted { waitingScreenToggle = true }
                                if !axStatus.isFullyVerified { waitingAXToggle = true }
                            case .pin, .accessibility:
                                isWaitingSettingsToggle = true
                            }
                            refreshStatuses()
                            tccResetNotice = ok
                                ? "已清除旧授权记录，请在系统设置中重新勾选并重启 Tally"
                                : "未能自动重置，请尝试在系统设置中先删掉旧条目再重新添加"
                        } label: {
                            Label("重置授权记录并重新勾选", systemImage: "arrow.counterclockwise")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.homeAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(palette.homeSurface.opacity(0.85), in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.homeAccent.opacity(0.35), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }

                    if let appState {
                        Button {
                            Task { @MainActor in
                                _ = await appState.copyAITroubleshootPrompt(
                                    scenario: "macOS 权限与锁屏服务配置",
                                    error: appState.unlockDaemonError ?? (tccResetNotice ?? "")
                                )
                                copiedAIPrompt = true
                                try? await Task.sleep(for: .seconds(2.2))
                                copiedAIPrompt = false
                            }
                        } label: {
                            Label(
                                copiedAIPrompt ? "已复制脱敏排障信息" : "复制排障信息给 AI",
                                systemImage: copiedAIPrompt ? "checkmark.circle.fill" : "sparkles"
                            )
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(copiedAIPrompt ? Color.green : palette.homeMuted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.homeSurface.opacity(0.85), in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }

                    if let tccResetNotice {
                        Text(tccResetNotice)
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.homeMuted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.homeMuted)
                    .frame(width: 26, height: 26)
                    .background(palette.homeSurface.opacity(0.85), in: Circle())
                    .overlay(Circle().strokeBorder(palette.homeBorder, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .padding(12)
        }
    }

    // MARK: - Helpers

    private var activePromptText: String {
        if scenario == .startupCore {
            switch startupFocus {
            case .screenRecording:
                return "“Tally”想要录制此电脑的屏幕与音频内容。"
            case .accessibility:
                return "“Tally”想要使用辅助功能控制此电脑。"
            }
        }
        return scenario.dialogPromptText
    }

    private var activeBreadcrumbs: String {
        if scenario == .startupCore {
            switch startupFocus {
            case .screenRecording:
                return "系统设置 → 隐私与安全性 → 屏幕录制与系统录音"
            case .accessibility:
                return "系统设置 → 隐私与安全性 → 辅助功能"
            }
        }
        return scenario.systemSettingBreadcrumbs
    }

    private var isScenarioSatisfied: Bool {
        switch scenario {
        case .startupCore: return screenGranted && axStatus.isFullyVerified
        case .pin: return screenGranted
        case .accessibility: return axStatus.isFullyVerified
        }
    }

    private var resettableServices: [TCCPermissionService] {
        switch scenario {
        case .startupCore: return [.screenCapture, .accessibility]
        case .pin: return [.screenCapture]
        case .accessibility: return [.accessibility]
        }
    }

    private var readyForSingleRelaunch: Bool {
        switch scenario {
        case .startupCore:
            let screenAddressed = screenGranted || waitingScreenToggle
            let axAddressed = axStatus.isFullyVerified || axStatus.needsRelaunchForPostEventCache || waitingAXToggle
            return !isScenarioSatisfied && screenAddressed && axAddressed
        case .accessibility:
            return axStatus.needsRelaunchForPostEventCache
        case .pin:
            return isWaitingSettingsToggle && !screenGranted
        }
    }

    private var needsRelaunchForCurrentScenario: Bool {
        readyForSingleRelaunch || (!screenGranted && waitingScreenToggle) || axStatus.needsRelaunchForPostEventCache
    }

    private var primaryCTALabel: String {
        if isScenarioSatisfied {
            return "核心权限已就绪，立即继续"
        }
        switch scenario {
        case .startupCore:
            if readyForSingleRelaunch {
                return "全部勾完？立即重启 Tally 一次生效"
            }
            if !screenGranted && !waitingScreenToggle {
                return "第 1 项：去开启「屏幕录制」"
            }
            if !axStatus.isFullyVerified && !axStatus.needsRelaunchForPostEventCache && !waitingAXToggle {
                return "第 2 项：去开启「辅助功能」"
            }
            return "立即重启 Tally 使权限生效"
        case .accessibility:
            return axStatus.needsRelaunchForPostEventCache ? "重启 Tally 立即生效" : "请求「辅助功能」授权"
        case .pin:
            return isWaitingSettingsToggle ? "已勾选？重启 Tally 生效" : "请求「屏幕录制」授权"
        }
    }

    private var primaryCTASymbol: String {
        if isScenarioSatisfied { return "checkmark.circle.fill" }
        if readyForSingleRelaunch { return "arrow.clockwise" }
        return "gearshape"
    }

    private func handlePrimaryCTA() {
        if isScenarioSatisfied {
            onContinue()
            return
        }
        switch scenario {
        case .startupCore:
            if readyForSingleRelaunch {
                permissionManager.relaunchApp()
                return
            }
            if !screenGranted && !waitingScreenToggle {
                startupFocus = .screenRecording
                _ = permissionManager.requestScreenRecordingAccess()
                waitingScreenToggle = true
            } else if !axStatus.isFullyVerified && !axStatus.needsRelaunchForPostEventCache && !waitingAXToggle {
                startupFocus = .accessibility
                _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                waitingAXToggle = true
            } else {
                permissionManager.relaunchApp()
            }
        case .pin:
            if isWaitingSettingsToggle {
                permissionManager.relaunchApp()
            } else {
                _ = permissionManager.requestScreenRecordingAccess()
                isWaitingSettingsToggle = true
            }
        case .accessibility:
            if axStatus.needsRelaunchForPostEventCache {
                permissionManager.relaunchApp()
            } else {
                _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                isWaitingSettingsToggle = true
            }
        }
    }

    private func refreshStatuses() {
        screenGranted = permissionManager.hasScreenRecordingAccess()
        axStatus = permissionManager.passthroughPermissionStatus()
        speechState = permissionManager.speechRecognitionPermissionState()
        localNetworkTriggered = permissionManager.hasTriggeredLocalNetworkProbe
        appState?.refreshLaunchAtLoginStatus()
        if scenario == .startupCore, (screenGranted || waitingScreenToggle), !axStatus.isFullyVerified {
            startupFocus = .accessibility
        }
    }

    private func refreshAsyncStatuses() async {
        notifState = await permissionManager.notificationPermissionState()
    }

    private func openFallbackSystemPreferences() {
        switch scenario {
        case .startupCore:
            if !screenGranted && startupFocus == .screenRecording {
                permissionManager.openScreenRecordingPreferences()
            } else {
                permissionManager.openAccessibilityPreferences()
            }
        case .pin:
            permissionManager.openScreenRecordingPreferences()
        case .accessibility:
            permissionManager.openAccessibilityPreferences()
        }
    }
}
