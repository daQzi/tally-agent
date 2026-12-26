import AppKit
import DingPinCore
import Foundation
@preconcurrency import ScreenCaptureKit

public enum PickerWindowScope: String, CaseIterable, Identifiable {
    case currentDisplay
    case onScreenOnly
    case allWindows

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .currentDisplay:
            return L10n.tr("picker.scope.current_display", default: "当前屏幕")
        case .allWindows:
            return L10n.tr("picker.scope.all", default: "全部窗口")
        case .onScreenOnly:
            return L10n.tr("picker.scope.onscreen", default: "当前可见")
        }
    }
}

public struct ShareableSnapshot: @unchecked Sendable {
    public let windows: [WindowIdentity]
    public let displays: [SCDisplay]
    public let applications: [SCRunningApplication]
    public let rawWindowsByID: [UInt32: SCWindow]
    public let ownApplication: SCRunningApplication?
}

public enum WindowDiscovery {
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.WindowManager",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.SystemUIServer",
        "com.apple.Spotlight"
    ]

    public static func currentDisplayBounds() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return CGDisplayBounds(CGMainDisplayID())
        }
        return CGDisplayBounds(CGDirectDisplayID(number.uintValue))
    }

    /// Window frames use CoreGraphics top-left coordinates; NSScreen frames use AppKit bottom-left.
    /// Callers must pass `CGDisplayBounds` or another CG-top-left rect here.
    public static func filterWindows(
        _ windows: [WindowIdentity],
        scope: PickerWindowScope,
        currentDisplayBounds: CGRect
    ) -> [WindowIdentity] {
        switch scope {
        case .allWindows:
            return windows
        case .onScreenOnly:
            return windows.filter { $0.isOnScreen }
        case .currentDisplay:
            return windows.filter { window in
                guard window.isOnScreen else { return false }
                return window.frame.intersects(currentDisplayBounds)
            }
        }
    }

    public static func fetchShareableTargets(onScreenOnly: Bool = false) async throws -> ShareableSnapshot {
        try await snapshot(onScreenOnly: onScreenOnly, selectableOnly: false, bundleID: nil)
    }

    /// Pickers and window counts must not expose the backing windows used by capture/reconnection.
    static func fetchSelectableTargets(bundleID: String? = nil) async throws -> ShareableSnapshot {
        try await snapshot(onScreenOnly: false, selectableOnly: true, bundleID: bundleID)
    }

    static func quickTargets(_ bundles: Set<String>) async throws -> ShareableSnapshot {
        try await snapshot(onScreenOnly: false, selectableOnly: true, bundleID: nil, bundles: bundles)
    }

    private static func snapshot(onScreenOnly: Bool, selectableOnly: Bool, bundleID requestedBundle: String?,
                                 bundles: Set<String>? = nil) async throws -> ShareableSnapshot {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onScreenOnly)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.first { $0.processID == ownPID }
        let inventory = selectableOnly ? SelectableAppWindows() : nil
        var eligible: [pid_t: Set<CGWindowID>] = [:]

        var rawByID: [UInt32: SCWindow] = [:]
        var identities: [WindowIdentity] = []

        for window in content.windows {
            guard let app = window.owningApplication else { continue }
            guard app.processID != ownPID else { continue }
            let bundleID = app.bundleIdentifier
            guard !excludedBundleIDs.contains(bundleID) else { continue }
            if let requestedBundle, bundleID != requestedBundle { continue }
            if let bundles, !bundles.contains(bundleID) { continue }
            if let inventory {
                guard (0...25).contains(window.windowLayer), window.frame.width >= 200, window.frame.height >= 180 else { continue }
                if eligible[app.processID] == nil {
                    let hidden = NSRunningApplication(processIdentifier: app.processID)?.isHidden ?? false
                    let windows = inventory.windows(pid: app.processID, appName: app.applicationName, isHidden: hidden)
                    eligible[app.processID] = Set(windows.map(\.id))
                }
                guard eligible[app.processID]?.contains(window.windowID) == true else { continue }
            } else if window.windowLayer != 0 { continue }
            guard window.frame.width >= 50, window.frame.height >= 50 else { continue }

            let title = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty && app.applicationName.isEmpty {
                continue
            }
            guard !RemoteRunningAppFilter.isExcludedSystemApp(
                bundleID: bundleID,
                appName: app.applicationName,
                windowTitle: title
            ) else {
                continue
            }

            rawByID[window.windowID] = window
            identities.append(WindowIdentity(
                windowID: window.windowID,
                processID: app.processID,
                bundleID: bundleID,
                appName: app.applicationName.isEmpty ? bundleID : app.applicationName,
                title: title.isEmpty ? app.applicationName : title,
                frame: window.frame,
                isOnScreen: window.isOnScreen
            ))
        }

        // Preserve the window server's front-to-back order within each application.
        identities.sort { lhs, rhs in
            if lhs.isOnScreen != rhs.isOnScreen {
                return lhs.isOnScreen && !rhs.isOnScreen
            }
            if lhs.appName != rhs.appName {
                return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
            }
            return false
        }

        return ShareableSnapshot(
            windows: identities,
            displays: content.displays,
            applications: content.applications,
            rawWindowsByID: rawByID,
            ownApplication: ownApp
        )
    }

    nonisolated static func currentWindowTitle(window: CGWindowID, pid: pid_t?) -> String? {
        guard let pid, let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]],
              let row = list.first, row[kCGWindowOwnerPID as String] as? pid_t == pid,
              let live = row[kCGWindowName as String] as? String else { return nil }
        return live.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Browser window IDs survive navigation. Normalize unread badge prefixes so incoming
    // alerts like "(1) Inbox" do not kill the Bot while distinct navigations still pause.
    nonisolated static func matchesTitle(_ title: String, window: CGWindowID, pid: pid_t?) -> Bool {
        guard let live = currentWindowTitle(window: window, pid: pid) else { return false }
        return BrowserTitleMatcher.matches(expected: title, live: live)
    }

    @MainActor
    static func isFocused(_ target: WindowIdentity) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == target.processID,
              front.bundleIdentifier == target.bundleID else { return false }
        if AXIsProcessTrusted(), let focused = AXWindowLookup.focusedWindowID(pid: target.processID) {
            return focused == target.id
        }
        // Without Accessibility, require the exact foremost normal window of the foreground app.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        let first = list?.first { info in
            (info[kCGWindowOwnerPID as String] as? Int32) == target.processID &&
            (info[kCGWindowLayer as String] as? Int) == 0 && (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }
        return (first?[kCGWindowNumber as String] as? UInt32) == target.id
    }

    @MainActor
    @discardableResult
    public static func activateSourceWindow(
        pid: Int32,
        windowID: UInt32?,
        frame: CGRect? = nil,
        preferredTitle: String? = nil
    ) -> Bool {
        let running = NSRunningApplication(processIdentifier: pid)
        let axWindow: AXUIElement? = {
            guard AXIsProcessTrusted() else { return nil }
            if let exact = AXWindowLookup.find(pid: pid, windowID: windowID ?? 0, frame: frame) {
                return exact
            }
            if (windowID ?? 0) == 0 && frame == nil {
                return AXWindowLookup.preferredWindow(pid: pid, preferredTitle: preferredTitle)
            }
            return nil
        }()
        let resolvedWindowID: UInt32 = {
            if let wid = windowID, wid != 0 { return wid }
            if let axWindow, let wid = AXWindowLookup.windowID(of: axWindow) { return wid }
            return 0
        }()

        guard running != nil || axWindow != nil else { return false }

        if let axWindow {
            AXWindowLookup.raise(axWindow)
        }

        AXWindowLookup.activateProcess(pid, windowID: resolvedWindowID)

        if axWindow == nil, let bundleURL = running?.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in }
        }

        if let axWindow {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(70))
                AXWindowLookup.activateProcess(pid, windowID: resolvedWindowID)
                AXWindowLookup.raise(axWindow)
            }
        }
        DiagnosticLogger.ui.debug("Requested source window activation pid=\(pid) windowID=\(resolvedWindowID)")
        return axWindow != nil || running != nil
    }
}
