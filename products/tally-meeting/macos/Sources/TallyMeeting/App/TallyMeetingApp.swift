import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedUI

@MainActor
final class TallyMeetingAppDelegate: NSObject, NSApplicationDelegate {
    let appState = MeetingAppState()
    private var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        appState.onShowMainWindow = { [weak self] section, settingsSection in
            self?.showMainWindow(section: section, settingsSection: settingsSection)
        }
        showMainWindow(section: .meetingAndQA, settingsSection: nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow(section: appState.selectedMainSection, settingsSection: nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.shutdown()
    }

    func showMainWindow(section: MeetingMainSection, settingsSection: MeetingSettingsSection?) {
        appState.selectedMainSection = section
        if let settingsSection {
            appState.selectedSettingsSection = settingsSection
        }
        if let existing = mainWindow {
            existing.appearance = ThemeManager.shared.preferredNSAppearance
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
        win.title = "Tally Meeting"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.appearance = ThemeManager.shared.preferredNSAppearance
        win.minSize = NSSize(width: 840, height: 560)
        win.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: MeetingMainRootView(appState: appState))
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: 1020, height: 688))
        win.center()
        mainWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

@main
struct TallyMeetingApp: App {
    @NSApplicationDelegateAdaptor(TallyMeetingAppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Button("打开 Tally Meeting 主页") {
                    delegate.showMainWindow(section: .meetingAndQA, settingsSection: nil)
                }
                Divider()
                Button(delegate.appState.isMeetingSummaryActive ? "展开会议总结" : "开始会议总结") {
                    delegate.appState.toggleDualLineListen(modeID: "meeting")
                }
                Button(delegate.appState.isLiveQAActive ? "展开实时解答" : "开始实时解答") {
                    delegate.appState.toggleDualLineListen(modeID: "interview")
                }
                Divider()
                Button("设置…") {
                    delegate.showMainWindow(section: .settings, settingsSection: .aiModel)
                }
                Button("退出 Tally Meeting") {
                    NSApp.terminate(nil)
                }
            }
            .padding(6)
        } label: {
            Image(systemName: delegate.appState.isListenActive ? "waveform.circle.fill" : "waveform.and.mic")
                .accessibilityLabel("Tally Meeting")
        }
    }
}
