import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation

/// Permission manager dedicated to `Tally Agent`:
/// - Level 1: Screen Recording (used when remote-controlling the desktop)
/// - Level 2: Accessibility (used for jump-back window focus and remote input injection)
/// Intentionally omits Microphone, Speech Recognition, and Calendar frameworks.
@MainActor
public final class PermissionManager {
    public init() {}

    // MARK: - Level 1: Screen Recording

    public func hasScreenRecordingAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func requestScreenRecordingAccess() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        DiagnosticLogger.app.info("Screen Recording request returned granted=\(granted)")
        return granted
    }

    public func openScreenRecordingPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Level 2: Accessibility

    public func hasAccessibilityAccess() -> Bool {
        AXIsProcessTrusted()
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
        _ = requestAccessibilityAccess()
        if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        let status = passthroughPermissionStatus()
        if !status.canAttemptPassthrough && openPreferencesIfDenied {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                self?.openAccessibilityPreferences()
            }
        }
        DiagnosticLogger.app.info(
            "Event passthrough access check returned ax=\(status.accessibilityTrusted), postEvent=\(status.postEventPreflight)"
        )
        return status.canAttemptPassthrough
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
