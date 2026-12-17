import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
@preconcurrency import EventKit
import DingPinCore
import Foundation
import os
@preconcurrency import Speech

/// Progressive permission manager:
/// - Level 1: Screen Recording (required at cold start)
/// - Level 2: Accessibility (deferred until user invokes M3 Peek-and-Return / Pull / Scroll Passthrough)
/// - Level 3: Microphone + Speech Recognition (deferred until user starts M4 Listen or clicks Authorize)
@MainActor
public final class PermissionManager {
    private var pendingMicrophoneRequest: Task<Bool, Never>?
    private var pendingSpeechRequest: Task<Bool, Never>?
    private var pendingCalendarRequest: Task<Bool, Never>?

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

    // MARK: - Level 2: Accessibility (Progressive, On-Demand Only)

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

    // MARK: - Level 3: Microphone & Speech Recognition (M4 Listen On-Demand Only)

    public func hasMicrophoneAccess() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public func isMicrophoneDenied() -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    public func requestMicrophoneAccess() async -> Bool {
        if let pendingMicrophoneRequest {
            return await pendingMicrophoneRequest.value
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            NSApp?.activate()
            let task = Task<Bool, Never> {
                await Self.requestMicrophoneAccessNonisolated()
            }
            pendingMicrophoneRequest = task
            let granted = await task.value
            pendingMicrophoneRequest = nil
            DiagnosticLogger.app.info("Microphone request returned granted=\(granted)")
            return granted
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestMicrophoneAccessNonisolated() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func openMicrophonePreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func hasSpeechRecognitionAccess() -> Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    public func isSpeechRecognitionDenied() -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        return status == .denied || status == .restricted
    }

    public func requestSpeechRecognitionAccess() async -> Bool {
        if let pendingSpeechRequest {
            return await pendingSpeechRequest.value
        }
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            NSApp?.activate()
            let task = Task<Bool, Never> {
                let newStatus = await Self.requestSpeechAuthorizationNonisolated()
                return newStatus == .authorized
            }
            pendingSpeechRequest = task
            let granted = await task.value
            pendingSpeechRequest = nil
            DiagnosticLogger.app.info("Speech recognition request returned granted=\(granted)")
            return granted
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestSpeechAuthorizationNonisolated() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            SFSpeechRecognizer.requestAuthorization { authStatus in
                let shouldResume = resumed.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: authStatus)
                }
            }
        }
    }

    public func openSpeechRecognitionPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Level 4: Apple Calendar (EventKit Read-Only, On-Demand)

    public func hasCalendarAccess() -> Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    public func isCalendarDenied() -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .denied || status == .restricted
    }

    public func requestCalendarAccess() async -> Bool {
        if let pendingCalendarRequest {
            return await pendingCalendarRequest.value
        }
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess:
            return true
        case .notDetermined, .writeOnly:
            NSApp?.activate()
            let task = Task<Bool, Never> {
                await Self.requestCalendarFullAccessNonisolated()
            }
            pendingCalendarRequest = task
            let granted = await task.value
            pendingCalendarRequest = nil
            DiagnosticLogger.app.info("Calendar fullAccess request returned granted=\(granted)")
            return granted
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestCalendarFullAccessNonisolated() async -> Bool {
        let store = EKEventStore()
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    public func openCalendarPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - App Reveal & Relaunch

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
