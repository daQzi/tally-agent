import TallySharedUI
import AppKit
import DingPinCore
import SwiftUI

@MainActor
final class DingPinAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let appState = AppState()
    private var dockActionHandler: DockMenuActionHandler?

    func applicationDidFinishLaunching(_ notification: Notification) {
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
            title: "打开 Tally Agent",
            action: #selector(DockMenuActionHandler.openMainHome),
            keyEquivalent: ""
        )
        homeItem.target = handler
        menu.addItem(homeItem)
        guard appState.canUseMainFeatures else { return menu }

        let capsuleItem = NSMenuItem(
            title: appState.studioDrawerState.isVisible ? "隐藏悬浮胶囊" : "显示悬浮胶囊",
            action: #selector(DockMenuActionHandler.toggleCapsule),
            keyEquivalent: ""
        )
        capsuleItem.target = handler
        menu.addItem(capsuleItem)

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

    @objc func toggleCapsule() { appState?.toggleCapsuleVisibility() }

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
            Image(nsImage: TallyMenuBarIcon.image(
                hasUnread: delegate.appState.totalUnreadCapsuleCount > 0,
                isStealth: delegate.appState.isStealthEnabled
            ))
            .accessibilityLabel(delegate.appState.totalUnreadCapsuleCount > 0 ? "Tally，有待处理提醒" : "Tally")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Bespoke 18×18pt macOS menu bar icon matching the Tally rounded-frame + top-right Tally Light brand mark.
private enum TallyMenuBarIcon {
    static func image(hasUnread: Bool, isStealth: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            let strokeColor: NSColor = hasUnread ? NSColor.labelColor : NSColor.black
            strokeColor.setStroke()
            strokeColor.setFill()

            // Outer rounded monitor/tally chassis (optical match with macOS 18pt menu bar icons)
            let frameRect = NSRect(x: 2.0, y: 2.5, width: 14.0, height: 13.0)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.4, yRadius: 3.4)
            framePath.lineWidth = 1.5
            framePath.stroke()

            // Subtle inner bottom-left window frame divider echoing the Tally app icon
            let innerRect = NSRect(x: 4.4, y: 4.7, width: 6.4, height: 6.2)
            let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: 1.3, yRadius: 1.3)
            innerPath.lineWidth = 1.0
            strokeColor.withAlphaComponent(0.55).setStroke()
            innerPath.stroke()

            if isStealth {
                // Stealth slash across the Tally frame
                strokeColor.setStroke()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 3.2, y: 3.5))
                slash.line(to: NSPoint(x: 14.8, y: 14.5))
                slash.lineWidth = 1.5
                slash.lineCapStyle = .round
                slash.stroke()
            } else {
                // Top-right Tally Light dot: solid vermilion when unread, crisp monochrome indicator when idle
                let dotRect = NSRect(x: 11.4, y: 10.6, width: 3.1, height: 3.1)
                let dotPath = NSBezierPath(ovalIn: dotRect)
                if hasUnread {
                    NSColor(srgbRed: 0.90, green: 0.23, blue: 0.19, alpha: 1.0).setFill()
                    dotPath.fill()
                } else {
                    strokeColor.setFill()
                    dotPath.fill()
                }
            }
            return true
        }
        // Template mode in idle/stealth adapts automatically to any menu bar wallpaper;
        // colored mode when unread preserves the vivid Tally Red Light while still adapting frame stroke via labelColor.
        img.isTemplate = !hasUnread
        return img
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

            if appState.needsRemoteWindowOrVirtualDisplayRescue {
                Button {
                    appState.restoreAllRemoteHostWindows()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward.square")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(L10n.tr("menubar.rescue_virtual_display", default: "收回远程窗口并关闭虚拟屏"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(palette.homeInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(palette.recessedBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.specularRimGradient, lineWidth: 0.75)
                    )
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
            }

            // 2. 突出主入口：打开 Tally 主页
            Button {
                appState.openMainHome(section: .bots)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 12, weight: .semibold))
                    Text(L10n.tr("menubar.open_home", default: "打开 Tally 主页"))
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(palette.homeAccentInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(palette.homeAccent, in: Capsule())
            }
            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
            .help("打开 Agent 伴侣与手机远控")

            if appState.totalUnreadCapsuleCount > 0 {
                Button {
                    if !appState.visitSingleCapsuleAlert() {
                        appState.openMainHome(section: .bots)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(BrushedReelTokens.light.signal)
                            .frame(width: 7, height: 7)
                        Text("\(appState.totalUnreadCapsuleCount) 条 Agent 待处理")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.homeInk)
                        Spacer()
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.homeMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.recessedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // 3. 胶囊与快捷操作
            VStack(spacing: 4) {
                MenuActionRow(
                    title: appState.studioDrawerState.isVisible ? "隐藏桌面悬浮胶囊" : "显示桌面悬浮胶囊",
                    symbol: appState.studioDrawerState.isVisible ? "capsule.fill" : "capsule",
                    shortcut: "",
                    palette: palette,
                    tooltip: "显示或隐藏 Tally Agent 悬浮胶囊"
                ) {
                    appState.toggleCapsuleVisibility()
                }

                MenuActionRow(
                    title: appState.isAlertsMutedEffective ? "恢复提醒" : "暂停提醒 30 分钟",
                    symbol: appState.isAlertsMutedEffective ? "bell.fill" : "bell.slash",
                    shortcut: "",
                    palette: palette,
                    tooltip: "暂时静音胶囊与系统提醒"
                ) {
                    if appState.isAlertsMutedEffective {
                        appState.resumeAlerts()
                    } else {
                        appState.muteAlertsFor(minutes: 30)
                    }
                }

                MenuActionRow(
                    title: "打开手机远控",
                    symbol: "iphone",
                    shortcut: "",
                    palette: palette,
                    tooltip: "查看设备识别码与远程连接状态"
                ) {
                    appState.openMainHome(section: .phoneRemote)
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
                    tooltip: "管理胶囊、提醒与手机远控设置"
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
        } else if appState.totalUnreadCapsuleCount > 0 {
            Text("\(appState.totalUnreadCapsuleCount) 待处理")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(BrushedReelTokens.light.signal)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(BrushedReelTokens.light.signal.opacity(0.14), in: Capsule())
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
