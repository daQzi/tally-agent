import AppKit
import DingPinCore
import SwiftUI

@MainActor
final class DingPinAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let appState = AppState()
    private var dockActionHandler: DockMenuActionHandler?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--verify-remote-pipeline") {
            RemotePipelineSelfTest.runAndExit()
            return
        }
        appState.bootstrapIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        appState.handleDockIconReopen(hasVisibleWindows: flag)
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let handler = dockActionHandler ?? DockMenuActionHandler(appState: appState)
        dockActionHandler = handler

        let menu = NSMenu(title: "Tally")

        let homeItem = NSMenuItem(
            title: "打开 Tally",
            action: #selector(DockMenuActionHandler.openMainHome),
            keyEquivalent: ""
        )
        homeItem.target = handler
        menu.addItem(homeItem)
        guard appState.canUseMainFeatures else { return menu }

        for (title, action) in [("新对话", #selector(DockMenuActionHandler.newChat)),
                                ("关注当前窗口…", #selector(DockMenuActionHandler.follow)),
                                ("会议纪要…", #selector(DockMenuActionHandler.meeting))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = handler; menu.addItem(item)
        }

        let visibilityItem = NSMenuItem(
            title: appState.arePinsHidden ? "显示全部预览" : "隐藏全部预览",
            action: #selector(DockMenuActionHandler.togglePinsVisibility),
            keyEquivalent: ""
        )
        visibilityItem.target = handler
        menu.addItem(visibilityItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "偏好设置…",
            action: #selector(DockMenuActionHandler.openSettings),
            keyEquivalent: ""
        )
        settingsItem.target = handler
        menu.addItem(settingsItem)

        let hideDockItem = NSMenuItem(
            title: "退回仅菜单栏托管",
            action: #selector(DockMenuActionHandler.hideToMenuBar),
            keyEquivalent: ""
        )
        hideDockItem.target = handler
        menu.addItem(hideDockItem)

        return menu
    }
}

@MainActor
private final class DockMenuActionHandler: NSObject {
    weak var appState: AppState?

    init(appState: AppState) {
        self.appState = appState
    }

    @objc func openMainHome() {
        appState?.openMainHome(section: .bots)
    }

    @objc func newChat() { appState?.bots.newConversation(); appState?.openMainHome() }
    @objc func follow() { appState?.followFrontWindow() }
    @objc func meeting() { appState?.bots.compose(template: "meeting") }

    @objc func togglePinsVisibility() {
        appState?.toggleAllVisibility()
    }

    @objc func openSettings() {
        appState?.showSettings()
    }

    @objc func hideToMenuBar() {
        appState?.hideToMenuBarOnly()
    }
}

@main
struct DingPinApp: App {
    @NSApplicationDelegateAdaptor(DingPinAppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(appState: delegate.appState)
        } label: {
            Image(systemName: delegate.appState.isStealthEnabled ? "eye.slash" : "camera.fill")
                .symbolRenderingMode(.monochrome)
                .accessibilityLabel("Tally")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarPopoverView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var palette: PrismPalette { ThemeManager.shared.resolvedPalette(for: colorScheme) }

    var body: some View {
        let _ = appState.languageRevision
        VStack(alignment: .leading, spacing: 8) {
            // 1. 极简状态头
            HStack(spacing: 8) {
                PrismBrandMark(size: 20, palette: palette)
                Text("Tally")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                statusBadge
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(palette.ambientHeaderGradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(palette.specularRimGradient, lineWidth: 0.75)
            )

            if appState.isPrivacyCurtainActive {
                Button {
                    _ = appState.togglePrivacyCurtainLocally(lockOnDisconnect: false)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "eye.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(L10n.tr("settings.remote.privacy_exit", default: "立即解除纯黑防窥"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
            }

            // 2. 突出主入口：打开 DingPin 主页
            Button {
                appState.openMainHome(section: .bots)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 12, weight: .semibold))
                    Text(L10n.tr("menubar.open_home", default: "打开 Tally 主页"))
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(palette.homeCTAGradient, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(palette.isDark ? 0.16 : 0.12), lineWidth: 0.75)
                )
            }
            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
            .help("打开对话、提醒和笔记")

            Button { appState.followFrontWindow() } label: {
                Label("关注当前窗口", systemImage: "eye")
            }
            if appState.totalUnreadCapsuleCount > 0 || !appState.bots.runs.isEmpty {
                HStack {
                    Button(appState.bots.pendingCount == 0 && appState.totalUnreadCapsuleCount > 0
                           ? "\(appState.totalUnreadCapsuleCount) 条新提醒"
                           : appState.bots.readout) {
                        if !appState.visitSingleCapsuleAlert() { appState.bots.showReminders() }
                    }
                    Spacer()
                    if appState.bots.activeCount > 0 {
                        Button("暂停全部关注") { appState.bots.pauseAll("已暂停全部关注") }
                    }
                }
            }
            // 3. 高频操作
            VStack(spacing: 4) {
                MenuActionRow(
                    title: "新建关注…",
                    symbol: "macwindow.badge.plus",
                    shortcut: hotkeyDisplay(.pinPicker),
                    palette: palette,
                    tooltip: "选择要监控的应用"
                ) {
                    appState.chooseBotWindow { appState.bots.present($0) }
                }

                Menu("桌面预览") {
                    Button("窗口预览…") { appState.showWindowPicker() }
                    Button("桌面预览…") { appState.showDesktopPicker() }
                    Button("显示器预览…") { appState.showDisplayPicker() }
                }
                if appState.clotheslineController.hasItems {
                    MenuActionRow(
                        title: appState.clotheslineController.toggleTitle,
                        symbol: "sidebar.right",
                        shortcut: hotkeyDisplay(.toggleClothesline),
                        palette: palette,
                        tooltip: appState.clotheslineController.toggleTitle
                    ) {
                        appState.toggleClotheslineVisibility()
                    }
                }

                MenuActionRow(
                    title: appState.arePinsHidden ? L10n.tr("menu.show_all", default: "显示全部预览") : L10n.tr("menu.hide_all", default: "隐藏全部预览"),
                    symbol: appState.arePinsHidden ? "eye" : "eye.slash",
                    shortcut: hotkeyDisplay(.toggleVisibility),
                    palette: palette,
                    tooltip: "显示或隐藏桌面预览，后台监控继续运行"
                ) {
                    appState.toggleAllVisibility()
                }

                MenuActionRow(
                    title: "还原远控窗口尺寸",
                    symbol: "arrow.uturn.backward.square",
                    shortcut: "",
                    palette: palette,
                    tooltip: "将手机伴侣调整或隔离到虚拟屏的窗口立即还原到电脑主屏原尺寸"
                ) {
                    appState.restoreAllRemoteHostWindows()
                }
            }
            .disabled(!appState.canUseMainFeatures)

            Divider()
                .padding(.vertical, 2)

            // 4. 偏好设置与退出
            VStack(spacing: 4) {
                MenuActionRow(
                    title: L10n.tr("menubar.settings", default: "偏好设置…"),
                    symbol: "gearshape",
                    shortcut: "⌘,",
                    palette: palette,
                    tooltip: "管理模型、通知和声音"
                ) {
                    appState.showSettings()
                }

                MenuActionRow(
                    title: L10n.tr("menubar.quit", default: "退出 Tally"),
                    symbol: "power",
                    shortcut: "⌘Q",
                    palette: palette,
                    tooltip: "退出 Tally，停止所有监控和托管服务"
                ) {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(12)
        .frame(width: 244)
        .onAppear {
            if appState.startupUpdateCheckComplete && (appState.requiredUpdate != nil || appState.launchUpdate != nil) {
                appState.openMainHome()
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if appState.isPrivacyCurtainActive {
            Text(L10n.tr("menubar.privacy_curtain", default: "熄屏防窥"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.red.opacity(0.14), in: Capsule())
        } else if appState.updateBannerVisibility != .hidden {
            HStack(spacing: 4) {
                Circle()
                    .fill(palette.updateAmber)
                    .frame(width: 5.5, height: 5.5)
                Text("v\(updateShortVersion)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.updateAmber)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(palette.updateAmberSoft, in: Capsule())
        } else if appState.isStealthEnabled {
            Text(L10n.tr("menu.stealth_on", default: "隐身中"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.liveVermilion)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(palette.liveVermilion.opacity(0.14), in: Capsule())
        } else if !appState.sessions.isEmpty {
            Text(L10n.format("menu.active_pins", default: "%d 窗运行", appState.sessions.count))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.homeInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(palette.softFill, in: Capsule())
        } else {
            Text(L10n.tr("common.idle", default: "待命"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }

    private var updateShortVersion: String {
        if case .updateAvailable(let item) = appState.updateCheckOutcome {
            return item.shortVersion
        }
        return ""
    }

    private func hotkeyDisplay(_ action: HotkeyAction) -> String {
        let binding = appState.hotkeyBindings[action]
        return binding?.isEnabled == true ? binding!.displayString : ""
    }
}

private struct MenuActionRow: View {
    let title: String
    let symbol: String
    let shortcut: String
    var highlighted: Bool = false
    let palette: PrismPalette
    var tooltip: String = ""
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(highlighted ? palette.liveVermilion : palette.homeMuted)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12))
                Spacer()
                if !shortcut.isEmpty {
                    KeycapBadge(shortcut, darkSurface: false)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        highlighted
                            ? palette.softFill
                            : (isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
        .onHover { isHovered = $0 }
        .help(tooltip)
    }
}
