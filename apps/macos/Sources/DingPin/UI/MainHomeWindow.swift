import TallySharedUI
import AppKit
import DingPinCore
import ScreenCaptureKit
import SwiftUI

public enum MainHomeSection: String, CaseIterable, Identifiable {
    case bots
    case phoneRemote
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bots: return "Agent 伴侣"
        case .phoneRemote: return L10n.tr("nav.remote", default: "手机远控")
        case .settings: return L10n.tr("nav.settings", default: "设置")
        }
    }

    public var symbol: String {
        switch self {
        case .bots: return "terminal"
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
    public var onWindowClosed: (() -> Void)?
    public var isOpen: Bool { window != nil && (window?.isVisible ?? false) }
    public var isKeyWindow: Bool { uiState.windowIsKey }

    public func show(
        appState: AppState,
        section: MainHomeSection = .bots,
        settingsSection: SettingsSection? = nil
    ) {
        self.appState = appState
        uiState.selectedSection = section
        if let settingsSection {
            uiState.selectedSettingsSection = settingsSection
        }

        if let existing = window {
            existing.appearance = ThemeManager.shared.preferredNSAppearance
            onWindowVisibilityChanged?()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 388, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Tally Agent"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.appearance = ThemeManager.shared.preferredNSAppearance
        win.minSize = NSSize(width: 360, height: 440)
        win.isReleasedWhenClosed = false
        win.delegate = self

        let hosting = NSHostingController(
            rootView: MainHomeRootView(
                appState: appState,
                uiState: uiState
            )
        )
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: 388, height: 500))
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
        uiState.windowIsKey = false
        window?.contentViewController = nil
        window = nil
        onWindowVisibilityChanged?()
        onWindowClosed?()
        DiagnosticLogger.ui.debug("MainHomeWindow closed and released")
    }
}

@Observable
@MainActor
final class MainHomeUIState {
    var windowIsKey = false
    var selectedSection: MainHomeSection = .bots
    var selectedSettingsSection: SettingsSection = .general
    var showsAgentDetail = false
}

private struct MainHomeRootView: View {
    @Bindable var appState: AppState
    @Bindable var uiState: MainHomeUIState

    @Environment(\.colorScheme) private var colorScheme
    @State private var isShowingIntroOverlay: Bool = false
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
                if appState.cloudAccount.requiresLoginGate {
                    CloudLoginGateView(cloud: appState.cloudAccount, palette: palette, compactLayout: true)
                        .background(palette.homeBackground)
                        .foregroundStyle(palette.homeInk)
                } else {
                    compactArea(palette: palette)
                        .background(palette.homeBackground)
                        .foregroundStyle(palette.homeInk)
                }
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
        .sheet(item: Binding(
            get: { appState.cloudAccount.pendingHostQuotaExceeded },
            set: { newValue in
                if newValue == nil {
                    appState.cloudAccount.dismissHostQuotaExceededPrompt()
                }
            }
        )) { info in
            HostQuotaExceededSheet(
                info: info,
                cloudAccount: appState.cloudAccount,
                palette: palette,
                onUpgradePro: {
                    appState.cloudAccount.dismissHostQuotaExceededPrompt()
                    uiState.selectedSection = .settings
                    uiState.selectedSettingsSection = .account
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

    // MARK: - Desktop navigation

    private func compactArea(palette: PrismPalette) -> some View {
        Group {
            if uiState.selectedSection == .settings {
                SettingsRootView(
                    appState: appState,
                    selectedSection: $uiState.selectedSettingsSection,
                    onBack: {
                        uiState.selectedSection = .bots
                        uiState.showsAgentDetail = false
                    }
                )
            } else if uiState.showsAgentDetail {
                CompactAgentDetailView(
                    appState: appState,
                    onBack: { uiState.showsAgentDetail = false }
                )
            } else {
                CompactCompanionHomeView(
                    appState: appState,
                    onOpenSettings: {
                        uiState.selectedSettingsSection = .general
                        uiState.selectedSection = .settings
                    },
                    onOpenAgentDetail: { uiState.showsAgentDetail = true }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HostQuotaExceededSheet: View {
    let info: HostQuotaExceededInfo
    @Bindable var cloudAccount: CloudAccountManager
    let palette: PrismPalette
    let onUpgradePro: () -> Void

    @State private var selectedHostID: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("hosts.quota_full_title", default: "已达账号绑定电脑上限"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                    Text(
                        L10n.format(
                            "hosts.quota_full_body",
                            default: "当前套餐最多支持绑定 %@ 台电脑。你可以选择替换一台旧电脑，或升级 Pro 解锁最多 4 台设备。",
                            "\(info.maxBoundHosts)"
                        )
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.homeMuted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            EngravedLine()

            if info.activeHosts.isEmpty {
                Text("当前已绑定设备列表为空，请稍后刷新重试。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.homeMuted)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(info.activeHosts) { host in
                        let isSelected = selectedHostID == host.hostID
                        Button {
                            selectedHostID = host.hostID
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? palette.homeAccent : palette.homeMuted)
                                Circle()
                                    .fill(host.online ? Color.green : palette.homeMuted.opacity(0.4))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host.displayName)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(palette.homeInk)
                                    Text("\(host.platform.uppercased()) · \(host.online ? "在线" : "离线")")
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.homeMuted)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                isSelected ? palette.homeSoftSelection : palette.homeSurface,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(isSelected ? palette.homeAccent : palette.homeBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let err = cloudAccount.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Button(L10n.tr("hosts.local_only_continue", default: "暂不绑定，仅本机使用")) {
                    cloudAccount.dismissHostQuotaExceededPrompt()
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))

                Spacer()

                if !cloudAccount.isPro {
                    Button("升级 Pro（解锁 4 台）") {
                        onUpgradePro()
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }

                Button(cloudAccount.isBusy ? "替换中…" : L10n.tr("hosts.replace_selected", default: "替换选中的电脑")) {
                    let target = selectedHostID
                    Task {
                        _ = await cloudAccount.replaceAndBindCurrentHost(replacingHostID: target)
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                .disabled(cloudAccount.isBusy || selectedHostID.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(palette.homeBackground)
        .onAppear {
            if selectedHostID.isEmpty {
                selectedHostID = info.activeHosts.first(where: { !$0.online })?.hostID
                    ?? info.activeHosts.first?.hostID
                    ?? ""
            }
        }
    }
}
