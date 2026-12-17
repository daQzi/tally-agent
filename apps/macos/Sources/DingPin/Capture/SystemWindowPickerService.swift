import AppKit
import DingPinCore
import Foundation
@preconcurrency import ScreenCaptureKit

/// Sendable box wrapping an `SCContentFilter` across ScreenCaptureKit's nonisolated picker callbacks.
public struct SendableContentFilter: @unchecked Sendable {
    public let filter: SCContentFilter

    public init(_ filter: SCContentFilter) {
        self.filter = filter
    }
}

/// Output of macOS native `SCContentSharingPicker` single-window selection.
public struct SystemWindowPickerResult: @unchecked Sendable {
    public let window: WindowIdentity
    public let filter: SendableContentFilter

    public init(window: WindowIdentity, filter: SendableContentFilter) {
        self.window = window
        self.filter = filter
    }
}

/// Presents macOS native Control Center `SCContentSharingPicker` in single-window mode
/// so users can click any window or hover preview card visually without typing.
@MainActor
public final class SystemWindowPickerService: NSObject, SCContentSharingPickerObserver {
    private var isSessionActive = false
    private var onSelected: (@MainActor (SystemWindowPickerResult) -> Void)?
    private var onCancelled: (@MainActor () -> Void)?
    private var onFailed: (@MainActor (String) -> Void)?

    public override init() {
        super.init()
    }

    public func presentSingleWindowPicker(
        onSelected: @escaping @MainActor (SystemWindowPickerResult) -> Void,
        onCancelled: @escaping @MainActor () -> Void = {},
        onFailed: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        if isSessionActive {
            cancel()
        }

        self.isSessionActive = true
        self.onSelected = onSelected
        self.onCancelled = onCancelled
        self.onFailed = onFailed

        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow]
        config.allowsChangingSelectedContent = true
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            config.excludedBundleIDs = Array(Set([bundleID, "app.tally.desktop"]))
        } else {
            config.excludedBundleIDs = ["app.tally.desktop"]
        }

        let picker = SCContentSharingPicker.shared
        picker.maximumStreamCount = 32
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isSessionActive else { return }
                SCContentSharingPicker.shared.present(using: .window)
            }
        }
        DiagnosticLogger.capture.info("Presented macOS system SCContentSharingPicker (.window)")
    }

    public func cancel() {
        guard isSessionActive else { return }
        teardownPicker()
        clearCallbacks()
    }

    private func teardownPicker() {
        isSessionActive = false
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
    }

    private func clearCallbacks() {
        onSelected = nil
        onCancelled = nil
        onFailed = nil
    }

    // MARK: - SCContentSharingPickerObserver

    nonisolated public func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        let boxedFilter = SendableContentFilter(filter)
        Task { @MainActor [weak self] in
            await self?.handleFilterSelected(boxedFilter)
        }
    }

    nonisolated public func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didCancelFor stream: SCStream?
    ) {
        Task { @MainActor [weak self] in
            self?.handlePickerCancelled()
        }
    }

    nonisolated public func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.handlePickerFailed(message)
        }
    }

    // MARK: - MainActor Resolution

    private func handleFilterSelected(_ boxedFilter: SendableContentFilter) async {
        guard isSessionActive else { return }
        let selectedCB = onSelected
        let failedCB = onFailed
        teardownPicker()
        clearCallbacks()

        if let identity = await resolveWindowIdentity(from: boxedFilter.filter) {
            selectedCB?(SystemWindowPickerResult(window: identity, filter: boxedFilter))
        } else {
            failedCB?("未能识别所选窗口，请重试或使用键盘快搜")
        }
    }

    private func handlePickerCancelled() {
        guard isSessionActive else { return }
        let cancelledCB = onCancelled
        teardownPicker()
        clearCallbacks()
        cancelledCB?()
    }

    private func handlePickerFailed(_ message: String) {
        guard isSessionActive else { return }
        let failedCB = onFailed
        teardownPicker()
        clearCallbacks()
        DiagnosticLogger.capture.warning("System window picker failed: \(message)")
        failedCB?(message)
    }

    private func resolveWindowIdentity(from filter: SCContentFilter) async -> WindowIdentity? {
        if #available(macOS 15.2, *), let scWin = filter.includedWindows.first {
            let app = scWin.owningApplication
            let bundleID = app?.bundleIdentifier ?? ""
            let appName = (app?.applicationName.isEmpty == false)
                ? app!.applicationName
                : (bundleID.isEmpty ? "窗口 #\(scWin.windowID)" : bundleID)
            let rawTitle = (scWin.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = rawTitle.isEmpty ? appName : rawTitle
            return WindowIdentity(
                windowID: scWin.windowID,
                processID: app?.processID ?? 0,
                bundleID: bundleID,
                appName: appName,
                title: resolvedTitle,
                frame: scWin.frame,
                isOnScreen: scWin.isOnScreen
            )
        }

        // Fallback for macOS 15.0–15.1 or filters without `includedWindows` metadata
        guard let snapshot = try? await WindowDiscovery.fetchShareableTargets(onScreenOnly: false) else {
            return nil
        }

        let targetRect = filter.contentRect
        if targetRect.width > 1, targetRect.height > 1 {
            if let best = snapshot.windows.min(by: { lhs, rhs in
                let lhsScore = rectDistanceScore(lhs.frame, targetRect)
                let rhsScore = rectDistanceScore(rhs.frame, targetRect)
                return lhsScore < rhsScore
            }) {
                return best
            }
        }
        return snapshot.windows.first
    }

    private func rectDistanceScore(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) +
            abs(a.minY - b.minY) +
            abs(a.width - b.width) +
            abs(a.height - b.height)
    }
}
