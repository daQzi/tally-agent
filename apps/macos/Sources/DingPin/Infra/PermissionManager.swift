import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation
import Network
@preconcurrency import ScreenCaptureKit
import Speech
@preconcurrency import UserNotifications

public enum SimplePermissionState: String, Equatable, Sendable {
    case authorized
    case denied
    case notDetermined
    case unavailable
}

/// Unified permission manager for `Tally Agent` macOS:
/// - Promptable in-app dialogs (Notifications, Speech Recognition, Local Network)
/// - System Settings TCC toggles (Screen Recording, Accessibility + PostEvent) with
///   first-prompt / second-deep-link persistence and ScreenCaptureKit pre-registration.
@MainActor
public final class PermissionManager {
    private static let screenPromptedKey = "Tally.Permission.screenPrompted"
    private static let accessibilityPromptedKey = "Tally.Permission.accessibilityPrompted"
    private static let localNetworkPromptedKey = "Tally.Permission.localNetworkPrompted"

    private var localNetworkProbeBrowser: NWBrowser?

    public init() {}

    private static var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    // MARK: - Level 1: Screen Recording

    public func hasScreenRecordingAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public var hasPromptedScreenRecording: Bool {
        UserDefaults.standard.bool(forKey: Self.screenPromptedKey)
    }

    /// Triggers ScreenCaptureKit off-MainActor so macOS 15+ reliably registers Tally in TCC
    /// without inheriting `@MainActor` isolation on ScreenCaptureKit's background XPC callback.
    private nonisolated static func preRegisterScreenCaptureKit() {
        Task.detached(priority: .utility) {
            _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
    }

    /// Requests Speech Recognition authorization outside `@MainActor` because Apple's `Speech`
    /// framework invokes the completion handler on a background XPC queue (which traps in Swift 6
    /// if the closure inherits `@MainActor` isolation).
    private nonisolated static func requestSpeechAuthorizationOffActor() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { auth in
                cont.resume(returning: auth)
            }
        }
    }

    /// Smart Screen Recording request:
    /// - Touches `SCShareableContent` first so macOS 15+ reliably registers Tally in the TCC list.
    /// - First tap triggers the native system prompt; subsequent taps jump straight to System Settings.
    @discardableResult
    public func requestScreenRecordingAccess(openPreferencesIfAlreadyPrompted: Bool = true) -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        Self.preRegisterScreenCaptureKit()
        if !hasPromptedScreenRecording {
            UserDefaults.standard.set(true, forKey: Self.screenPromptedKey)
            let granted = CGRequestScreenCaptureAccess()
            DiagnosticLogger.app.info("Screen Recording first prompt returned granted=\(granted)")
            return granted
        }
        if openPreferencesIfAlreadyPrompted {
            openScreenRecordingPreferences()
        } else {
            _ = CGRequestScreenCaptureAccess()
        }
        return CGPreflightScreenCaptureAccess()
    }

    public func openScreenRecordingPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Level 2: Accessibility & PostEvent

    public func hasAccessibilityAccess() -> Bool {
        AXIsProcessTrusted()
    }

    public var hasPromptedAccessibility: Bool {
        UserDefaults.standard.bool(forKey: Self.accessibilityPromptedKey)
    }

    @discardableResult
    public func requestAccessibilityAccess() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        DiagnosticLogger.app.info("Accessibility request returned trusted=\(trusted)")
        return trusted
    }

    public func openAccessibilityPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func passthroughPermissionStatus() -> PassthroughPermissionStatus {
        PassthroughPermissionStatus(
            accessibilityTrusted: AXIsProcessTrusted(),
            postEventPreflight: CGPreflightPostEventAccess()
        )
    }

    public func hasEventPassthroughAccess() -> Bool {
        passthroughPermissionStatus().canAttemptPassthrough
    }

    @discardableResult
    public func requestEventPassthroughAccess(openPreferencesIfDenied: Bool = false) -> Bool {
        NSApp?.activate()
        if passthroughPermissionStatus().isFullyVerified {
            return true
        }
        let alreadyPrompted = hasPromptedAccessibility
        if !alreadyPrompted {
            UserDefaults.standard.set(true, forKey: Self.accessibilityPromptedKey)
            _ = requestAccessibilityAccess()
            if !CGPreflightPostEventAccess() {
                _ = CGRequestPostEventAccess()
            }
        } else {
            openAccessibilityPreferences()
        }
        let status = passthroughPermissionStatus()
        if !status.canAttemptPassthrough && openPreferencesIfDenied && !alreadyPrompted {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                self?.openAccessibilityPreferences()
            }
        }
        DiagnosticLogger.app.info(
            "Event passthrough access check returned ax=\(status.accessibilityTrusted), postEvent=\(status.postEventPreflight), alreadyPrompted=\(alreadyPrompted)"
        )
        return status.canAttemptPassthrough
    }

    // MARK: - Level 3: Promptable In-App Permissions (Notifications, Speech, Local Network)

    public func notificationPermissionState() async -> SimplePermissionState {
        guard Self.isAppBundle else { return .unavailable }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    @discardableResult
    public func requestNotificationAccess() async -> Bool {
        guard Self.isAppBundle else { return false }
        let state = await notificationPermissionState()
        if state == .authorized { return true }
        if state == .denied {
            openNotificationPreferences()
            return false
        }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            DiagnosticLogger.app.info("Notification request returned granted=\(granted)")
            return granted
        } catch {
            DiagnosticLogger.app.warning("Notification request error: \(error.localizedDescription)")
            return false
        }
    }

    public func openNotificationPreferences() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    public func speechRecognitionPermissionState() -> SimplePermissionState {
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            return .unavailable
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return .authorized
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    @discardableResult
    public func requestSpeechRecognitionAccess() async -> Bool {
        let current = speechRecognitionPermissionState()
        if current == .authorized { return true }
        if current == .unavailable { return false }
        if current == .denied {
            openSpeechRecognitionPreferences()
            return false
        }
        let status = await Self.requestSpeechAuthorizationOffActor()
        DiagnosticLogger.app.info("Speech recognition request returned status=\(status.rawValue)")
        return status == .authorized
    }

    public func openSpeechRecognitionPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public var hasTriggeredLocalNetworkProbe: Bool {
        UserDefaults.standard.bool(forKey: Self.localNetworkPromptedKey)
    }

    /// Triggers macOS 15+ Local Network authorization dialog once during onboarding so LAN
    /// discovery and direct P2P streaming work smoothly without mid-session popups.
    public func triggerLocalNetworkPromptIfNeeded() {
        UserDefaults.standard.set(true, forKey: Self.localNetworkPromptedKey)
        localNetworkProbeBrowser?.cancel()
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_tally-remote._tcp", domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: descriptor, using: params)
        localNetworkProbeBrowser = browser
        browser.start(queue: DispatchQueue(label: "app.tally.local-network-probe", qos: .utility))
        Task { @MainActor [weak self, weak browser] in
            try? await Task.sleep(for: .milliseconds(1200))
            browser?.cancel()
            if self?.localNetworkProbeBrowser === browser {
                self?.localNetworkProbeBrowser = nil
            }
        }
    }

    public func openLocalNetworkPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// One-tap sequence that requests all in-app promptable macOS permissions in order.
    /// If any permission was previously denied in System Settings (so macOS will not show a dialog
    /// again), opens the corresponding System Settings pane and returns an actionable hint.
    @discardableResult
    public func requestAllPromptablePermissions() async -> String? {
        var openedSettingsFor: [String] = []

        let notifBefore = await notificationPermissionState()
        if notifBefore == .notDetermined {
            _ = await requestNotificationAccess()
        }
        let speechBefore = speechRecognitionPermissionState()
        if speechBefore == .notDetermined {
            _ = await requestSpeechRecognitionAccess()
        }
        if !hasTriggeredLocalNetworkProbe {
            triggerLocalNetworkPromptIfNeeded()
        }

        let notifAfter = await notificationPermissionState()
        let speechAfter = speechRecognitionPermissionState()
        if notifAfter == .denied {
            openNotificationPreferences()
            openedSettingsFor.append("系统通知")
        } else if speechAfter == .denied {
            openSpeechRecognitionPreferences()
            openedSettingsFor.append("语音识别")
        }

        if !openedSettingsFor.isEmpty {
            return "\(openedSettingsFor.joined(separator: "、"))曾被系统关闭，已打开系统设置，请在列表中允许「Tally Agent」"
        }
        return nil
    }

    // MARK: - App Reveal, TCC Reset & Relaunch

    /// Clears stale macOS TCC permission rows (for example after a signing-identity change)
    /// strictly scoped to this app's bundle identifier.
    @discardableResult
    public func resetTCCPermissions(
        services: [TCCPermissionService],
        openPreferencesAfter: Bool = true
    ) -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let argLists = TCCResetPlan.arguments(for: services, bundleIdentifier: bundleID)
        guard !argLists.isEmpty else {
            DiagnosticLogger.app.warning("Refusing TCC reset with invalid bundleIdentifier=\(bundleID)")
            return false
        }

        var allOK = true
        for args in argLists {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = args
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            do {
                try proc.run()
                proc.waitUntilExit()
                allOK = allOK && (proc.terminationStatus == 0)
            } catch {
                allOK = false
                DiagnosticLogger.app.warning("Failed to run tccutil \(args.joined(separator: " ")): \(error.localizedDescription)")
            }
        }

        if services.contains(.screenCapture) {
            UserDefaults.standard.removeObject(forKey: Self.screenPromptedKey)
        }
        if services.contains(.accessibility) {
            UserDefaults.standard.removeObject(forKey: Self.accessibilityPromptedKey)
        }

        let names = services.map(\.rawValue).joined(separator: ",")
        DiagnosticLogger.app.info("TCC reset bundle=\(bundleID) services=\(names) ok=\(allOK)")

        if openPreferencesAfter {
            if services.contains(.screenCapture) {
                openScreenRecordingPreferences()
            } else if services.contains(.accessibility) {
                openAccessibilityPreferences()
            }
        }
        return allOK
    }

    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier
        let quotedPath = appURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "sleep 0.45; while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; open -n '\(quotedPath)'"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", cmd]
        try? proc.run()
        NSApp?.terminate(nil)
    }
}
