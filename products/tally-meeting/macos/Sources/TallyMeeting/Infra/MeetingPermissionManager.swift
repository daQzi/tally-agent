import AppKit
import AVFoundation
import CoreGraphics
@preconcurrency import EventKit
import Foundation
import os
@preconcurrency import Speech
import TallyMeetingCore

/// Permission manager dedicated to `Tally Meeting`:
/// System Audio / Screen Recording, Microphone, Speech Recognition, and optional Apple Calendar.
/// Intentionally omits Accessibility / Event Injection APIs.
@MainActor
public final class MeetingPermissionManager {
    private var pendingMicrophoneRequest: Task<Bool, Never>?
    private var pendingSpeechRequest: Task<Bool, Never>?
    private var pendingCalendarRequest: Task<Bool, Never>?

    public init() {}

    // MARK: - System Audio / Screen Recording

    public func hasScreenRecordingAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func requestScreenRecordingAccess() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        DiagnosticLogger.app.info("Meeting Screen Recording request returned granted=\(granted)")
        return granted
    }

    public func openScreenRecordingPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Microphone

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
            DiagnosticLogger.app.info("Meeting Microphone request returned granted=\(granted)")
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
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Speech Recognition

    public func hasSpeechRecognitionAccess() -> Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    public func isSpeechRecognitionDenied() -> Bool {
        let sp = SFSpeechRecognizer.authorizationStatus()
        return sp == .denied || sp == .restricted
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
            DiagnosticLogger.app.info("Meeting Speech request returned granted=\(granted)")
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
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Apple Calendar (Optional Read-Only)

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
            DiagnosticLogger.app.info("Meeting Calendar request returned granted=\(granted)")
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
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }

    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}
