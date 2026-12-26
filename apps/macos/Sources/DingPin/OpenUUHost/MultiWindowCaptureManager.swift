import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import DingPinCore
import Foundation
import os
@preconcurrency import ScreenCaptureKit

struct WindowTopologyItem: Codable, Sendable, Equatable {
    let window_id: UInt32
    let bundle_id: String?
    let parent_window_id: UInt32
    let kind: Int32
    let rel_x: Float
    let rel_y: Float
    let width: Float
    let height: Float
    let title: String
    let icon_png_b64: String?
}

/// Tracks ALL normal windows and floating popovers across one or more shared apps (e.g., WeChat + Safari + Finder),
/// plus optional Full Remote Desktop mode (`__openuu_full_desktop__`).
/// Automatically starts a ScreenCaptureEngine for each newly opened child window and stops it when closed.
@MainActor
final class MultiWindowCaptureManager {
    nonisolated static let fullDesktopBundleID = "__openuu_full_desktop__"
    nonisolated static let fullDesktopWindowID: UInt32 = 0x7FFF_FF00

    private struct SuppressedWindowState: Sendable {
        let bundleID: String
        var seenBehindActiveWindow: Bool
        var lastFrame: CGRect
        var lastTitle: String
        var lastMemoryUsage: Int
        let suppressedAtInteractionSeq: UInt64
        let suppressedAtContentClickSeq: UInt64
    }

    private struct MinimizedWindowState: Sendable {
        let bundleID: String
        var lastFrame: CGRect
        var lastTitle: String
        var lastMemoryUsage: Int
        let minimizedAtInteractionSeq: UInt64
        let minimizedAtContentClickSeq: UInt64
    }

    private struct PIDExecCacheKey: Hashable, Sendable {
        let pid: pid_t
        let startSec: Int
    }

    private struct RunningAppInfo: Sendable {
        let pid: pid_t
        let bundleID: String?
        let bundlePrefix: String?
        let isHidden: Bool
        let localizedName: String
    }

    private struct SendableAXElement: @unchecked Sendable {
        let element: AXUIElement
    }

    private struct OnScreenSnapshot: Sendable {
        let signature: [Int]
        let visibleIDs: Set<UInt32>
    }

    private struct OpenAXSnapshot: Sendable {
        let items: [OpenAXWindowItem]
        let openIDs: Set<UInt32>
        let standardIDs: Set<UInt32>
        let dialogIDs: Set<UInt32>
        var backdropIDs: Set<UInt32> = []
        let closableIDs: Set<UInt32>?
        let unminimizedAny: Bool
        let signature: [Int]

        // The phone merges this stream list into the app catalog. Don't reintroduce
        // backing windows or disabled panels, but keep a document behind a save sheet.
        func allowsNormalWindow(_ win: SCWindow, alreadyShared: Bool) -> Bool {
            guard let closableIDs else { return win.windowLayer == 0 }
            let id = win.windowID
            guard !backdropIDs.contains(id) else { return false }
            // AX can temporarily omit the window or disable its controls during a modal operation.
            return alreadyShared || closableIDs.contains(id) || dialogIDs.contains(id)
        }
    }

    private struct PreSyncProbeResult: Sendable {
        let fastPathHit: Bool
        let pidToSharedBundle: [pid_t: String]
        let updatedExecPathCache: [PIDExecCacheKey: String]
        let updatedMinimizedWindows: [UInt32: MinimizedWindowState]
        let cgSnap: OnScreenSnapshot
        let cgsPreSnap: CGAllSpacesSnapshot
        let axPreSnap: OpenAXSnapshot
    }

    private struct WindowIconState {
        var iconB64: String?
        var dockTitle: String?
        var lastTitle: String
        var attempts: Int
        var nextRetryAt: CFAbsoluteTime
    }

    private var sharedBundleIDs: Set<String> = []
    private var primaryWindowByBundle: [String: UInt32] = [:]
    private var suppressedWindows: [UInt32: SuppressedWindowState] = [:]
    private var minimizedWindows: [UInt32: MinimizedWindowState] = [:]
    private var pidExecPathCache: [PIDExecCacheKey: String] = [:]
    private(set) var mobileFocusWindowID: UInt32?
    private var pendingWindowFollow: RemoteWindowFollow?
    private var followedWindowID: UInt32?
    private var popoverEngines: Set<UInt32> = []
    private var engines: [UInt32: ScreenCaptureEngine] = [:]
    private var syncingGeneration: UInt64?
    private var startingEngines = Set<ObjectIdentifier>()
    private var needsResyncAppWindows = false
    private var pendingResyncForcePublish = false
    private var syncGeneration: UInt64 = 0
    private var displaySleeping = false
    private var recoveryTasks: [UInt32: Task<Void, Never>] = [:]
    private var desktopGeneration: UInt64 = 0
    nonisolated private let sessionGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    var onCaptureState: ((UInt32, String, String?) -> Void)?
    var ensureDisplayAwakeProvider: (() async -> Bool)?
    var isScreenLockedProvider: (() -> Bool)?

    nonisolated var currentSessionGeneration: UInt64 {
        sessionGeneration.withLock { $0 }
    }

    nonisolated func setSessionGeneration(_ generation: UInt64) {
        sessionGeneration.withLock { $0 = generation }
    }

    var activeStreamCount: Int {
        engines.count
    }

    func confirmLayoutStream(_ id: UInt32) async -> Bool {
        guard let engine = engines[id], acceptsMobileViewport(windowID: id) else { return false }
        let previous = engine.layoutFrame.sequence
        engine.checkWindowSizeNow()
        engine.requestKeyframe()
        for _ in 0..<80 {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return false }
            guard engines[id] === engine, acceptsMobileViewport(windowID: id),
                  let target = lastTopology.first(where: { $0.window_id == id }) else { return false }
            let frame = engine.layoutFrame
            if frame.sequence > previous, abs(frame.size.width - CGFloat(target.width)) <= 4,
               abs(frame.size.height - CGFloat(target.height)) <= 4 { return true }
        }
        return false
    }

    func acceptsMobileViewport(windowID: UInt32) -> Bool {
        (mobileFocusWindowID == nil || mobileFocusWindowID == windowID) &&
            lastTopology.contains { $0.window_id == windowID && $0.kind != 2 }
    }

    func touchFeedbackTarget(windowID: UInt32, requiresMainWindow: Bool) -> UInt32? {
        if windowID == Self.fullDesktopWindowID && isSharingFullDesktop {
            return windowID
        }
        guard let item = lastTopology.first(where: { $0.window_id == windowID }) else { return nil }
        if requiresMainWindow && (item.kind != 0 || item.parent_window_id != 0) { return nil }
        let target = item.kind == 2 ? item.parent_window_id : windowID
        return acceptsMobileViewport(windowID: target) ? target : nil
    }

    private var isSharingFullDesktop = false
    private var fullDesktopSize = CGSize(width: 1920, height: 1080)
    private var windowIconStates: [UInt32: WindowIconState] = [:]
    private var cachedAXHelperTitles: [UInt32: String] = [:]
    private var windowContentInsets: [UInt32: CGPoint] = [:]
    private var windowCroppedSizes: [UInt32: CGSize] = [:]
    private var lastAppWindows: [SCWindow] = []
    private var lastCGWindowSignature: [Int] = []
    private var knownOpenAXWindowIDs: Set<UInt32> = []
    private var knownStandardAXWindowIDs: Set<UInt32> = []
    private var knownDialogAXWindowIDs: Set<UInt32> = []
    private var knownOffSpaceCGWindowIDs: Set<UInt32> = []
    private var interactionSeq: UInt64 = 0
    private var contentClickSeqByBundle: [String: UInt64] = [:]
    private var pollTask: Task<Void, Never>?
    private var interactionSyncTask: Task<Void, Never>?
    private let axObserver = AXWindowObserver()
    private var lastTopology: [WindowTopologyItem] = []

    var videoEncodeBudget: ScreenCaptureEngine.BudgetProvider?
    var onEncodedFrame: ScreenCaptureEngine.EncodedFrameHandler?
    var onTopologyChanged: (([WindowTopologyItem]) -> Void)?
    var onStatus: ((String) -> Void)?
    var onWindowContentInset: ((UInt32, CGPoint, CGSize?) -> Void)?
    var onBackdropWindowsChanged: ((Set<UInt32>) -> Void)?
    var virtualDisplayManager: VirtualDisplayManager?
    var useVirtualDisplayMode: Bool = false
    var isRelocationPaused: Bool = false
    var lastInteractedWindowID: UInt32 = 0
    var dynamicResolutionEnabled: Bool = true {
        didSet {
            for engine in engines.values {
                engine.setDynamicResolutionEnabled(dynamicResolutionEnabled)
            }
        }
    }
    var targetFPS: Int { clientQuality.targetFPS }
    var networkTier: StreamNetworkTier = .lan {
        didSet {
            guard networkTier != oldValue else { return }
            for engine in engines.values {
                engine.setNetworkTier(networkTier, rttMs: linkRTTMs)
            }
        }
    }
    var linkRTTMs: UInt32 = 0 {
        didSet {
            guard linkRTTMs != oldValue else { return }
            for engine in engines.values {
                engine.setNetworkTier(networkTier, rttMs: linkRTTMs)
            }
        }
    }
    var clientQuality: ClientStreamQualityConfig = .default {
        didSet {
            guard clientQuality != oldValue else { return }
            for engine in engines.values {
                engine.setClientQuality(clientQuality)
            }
        }
    }
    private var entitlementRelayCap: EntitlementRelayCap?
    private var highFPSAllowed: Bool = true

    func setEntitlementRelayCap(_ cap: EntitlementRelayCap?) {
        entitlementRelayCap = cap
        for engine in engines.values {
            engine.setEntitlementRelayCap(cap)
        }
    }

    func setHighFPSAllowed(_ allowed: Bool) {
        highFPSAllowed = allowed
        for engine in engines.values {
            engine.setHighFPSAllowed(allowed)
        }
    }

    func notifyInputActivity(windowID: UInt32) {
        if windowID != 0, let engine = engines[windowID] {
            engine.scheduleInputWakeupProbe()
            return
        }
        if let active = mobileFocusWindowID, let engine = engines[active] {
            engine.scheduleInputWakeupProbe()
            return
        }
        if let first = engines.values.first {
            first.scheduleInputWakeupProbe()
        }
    }

    func setMobileFocusWindow(_ windowID: UInt32?) {
        let focusedID = windowID == 0 ? nil : windowID
        guard focusedID != mobileFocusWindowID else { return }
        cancelWindowFollow()
        mobileFocusWindowID = focusedID
        for (id, engine) in engines {
            engine.setRemoteEncodingPaused(shouldPauseEncoding(id))
        }
    }

    private func shouldPauseEncoding(_ id: UInt32) -> Bool {
        if displaySleeping { return true }
        guard let active = mobileFocusWindowID else { return false }
        return id != active && !popoverEngines.contains(id)
    }

    func displayDidSleep(reason: String = "display_asleep") {
        guard !displaySleeping else { return }
        cancelWindowFollow()
        displaySleeping = true
        syncGeneration &+= 1
        desktopGeneration &+= 1
        cancelRecovery()
        for (id, engine) in engines {
            engine.retire()
            engine.setRemoteEncodingPaused(true)
            onCaptureState?(id, reason == "screen_locked" ? "failed" : "recovering", reason)
        }
    }

    func displayDidWake() {
        let wasSleeping = displaySleeping
        displaySleeping = false
        if isScreenLockedProvider?() == true {
            return
        }
        if !engines.isEmpty {
            for (id, engine) in engines { recover(id, replacing: engine) }
        }
        if !sharedBundleIDs.isEmpty {
            ensurePolling()
            if wasSleeping || engines.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.sharedBundleIDs.contains(Self.fullDesktopBundleID) {
                        await self.startFullDesktopSharing()
                    } else {
                        await self.syncAppWindows(forcePublish: true)
                    }
                }
            }
        }
    }

    private func cancelRecovery() {
        for task in recoveryTasks.values { task.cancel() }
        recoveryTasks.removeAll()
    }

    private func removeEngine(_ id: UInt32) -> ScreenCaptureEngine? {
        recoveryTasks.removeValue(forKey: id)?.cancel()
        let engine = engines.removeValue(forKey: id)
        engine?.retire()
        windowContentInsets[id] = nil
        windowCroppedSizes[id] = nil
        onWindowContentInset?(id, .zero, nil)
        return engine
    }

    // Keep the old engine as the target's identity until a replacement is ready.
    // An idle screen is healthy: only a real error or sleep can enter this path.
    private func recover(_ id: UInt32, replacing old: ScreenCaptureEngine) {
        guard !displaySleeping, engines[id] === old, recoveryTasks[id] == nil else { return }
        let originalPID = lastAppWindows.first { $0.windowID == id }?.owningApplication?.processID
        old.retire()
        onCaptureState?(id, "recovering", nil)
        recoveryTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.recoveryTasks[id] = nil } }
            await old.stopCapture() // Only releases this subscriber's token for shared windows.
            for delay in [350, 900, 1800] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard !self.displaySleeping, self.engines[id] === old else { return }
                let next = self.configuredEngine(id)
                next.setRemoteEncodingPaused(true)
                do {
                    // A shared app can be on another Space when the Mac wakes.
                    let content = try await SCShareableContent.excludingDesktopWindows(
                        false, onScreenWindowsOnly: id == Self.fullDesktopWindowID
                    )
                    guard !Task.isCancelled, self.engines[id] === old, !self.displaySleeping else { return }
                    if id == Self.fullDesktopWindowID {
                        guard self.isSharingFullDesktop,
                              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { continue }
                        try await next.startDesktopCapture(display: display, windowID: id)
                        guard self.engines[id] === old, !Task.isCancelled else {
                            next.retire()
                            await next.stopCapture()
                            return
                        }
                        self.fullDesktopSize = CGSize(width: display.width, height: display.height)
                    } else {
                        guard let originalPID, let win = content.windows.first(where: { $0.windowID == id }),
                              win.owningApplication?.processID == originalPID else { continue }
                        try await next.startCapture(window: win, treatAsFloatingPopover: self.popoverEngines.contains(id))
                    }
                    guard !Task.isCancelled, !self.displaySleeping, self.engines[id] === old, next.activate() else {
                        next.retire()
                        await next.stopCapture()
                        continue
                    }
                    self.engines[id] = next
                    self.windowContentInsets[id] = nil
                    self.windowCroppedSizes[id] = nil
                    self.onWindowContentInset?(id, .zero, nil)
                    // Changes during recovery were delivered to the retired engine.
                    next.setEntitlementRelayCap(self.entitlementRelayCap)
                    next.setHighFPSAllowed(self.highFPSAllowed)
                    next.setNetworkTier(self.networkTier, rttMs: self.linkRTTMs)
                    next.setClientQuality(self.clientQuality)
                    next.setRemoteEncodingPaused(self.shouldPauseEncoding(id))
                    next.beginStreamBudget()
                    next.requestKeyframe()
                    self.publishTopology(from: self.lastAppWindows, force: true)
                    return
                } catch {
                    next.retire()
                    await next.stopCapture()
                    OpenUULogger.shared.warn("CAPTURE", "recovery win=\(id) error=\(error.localizedDescription)")
                }
            }
            if !Task.isCancelled, self.engines[id] === old {
                let failReason = (self.isScreenLockedProvider?() == true)
                    ? "screen_locked"
                    : (CGDisplayIsAsleep(CGMainDisplayID()) != 0 ? "display_asleep" : "capture_failed")
                self.onCaptureState?(id, "failed", failReason)
            }
        }
    }

    func takeVideoMetrics(windowID: UInt32) -> (captureFPS: Int, encodedFPS: Int, encodeMs: Int, encoderRebuilds: Int, keyframesSent: Int)? {
        guard !popoverEngines.contains(windowID), !shouldPauseEncoding(windowID),
              let engine = engines[windowID], engine.canPublish else { return nil }
        return engine.takeMetrics()
    }

    func handleCongestion(windowID: UInt32) {
        if windowID != 0, let engine = engines[windowID] {
            engine.handleCongestion()
        } else {
            for engine in engines.values {
                engine.handleCongestion()
            }
        }
    }

    init() {}

    /// Start (or add) sharing an app by its bundle ID (requested by Client or selected on Host).
    func addSharedApp(bundleID: String, requestedWindowID: UInt32 = 0) async {
        guard !bundleID.isEmpty, !Task.isCancelled else { return }
        cancelWindowFollow()
        if bundleID == Self.fullDesktopBundleID {
            await startFullDesktopSharing()
            return
        }
        isRelocationPaused = false
        suppressedWindows = suppressedWindows.filter { !$0.value.bundleID.isEmpty && $0.value.bundleID != bundleID }
        minimizedWindows = minimizedWindows.filter { $0.value.bundleID != bundleID }
        sharedBundleIDs.insert(bundleID)
        // Do not encode every sibling while the phone waits for the first topology.
        if requestedWindowID != 0 { setMobileFocusWindow(requestedWindowID) }
        // Before enumerating or capturing windows, wake a sleeping display and fast-fail if locked.
        let targetForStatus = requestedWindowID
        if displaySleeping || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            onCaptureState?(targetForStatus, "recovering", "waking_display")
            let awake = await (ensureDisplayAwakeProvider?() ?? (CGDisplayIsAsleep(CGMainDisplayID()) == 0))
            guard !Task.isCancelled else { return }
            if !awake {
                displaySleeping = true
                OpenUULogger.shared.warn("CAPTURE", "addSharedApp deferred: display still asleep bundle_id=\(bundleID)")
                onCaptureState?(targetForStatus, "failed", "display_asleep")
                return
            }
            displaySleeping = false
        }
        if isScreenLockedProvider?() == true {
            OpenUULogger.shared.warn("CAPTURE", "addSharedApp blocked: host screen locked bundle_id=\(bundleID)")
            onCaptureState?(targetForStatus, "failed", "screen_locked")
            return
        }
        // In Virtual Display mode, keep main desktop untouched (avoid foreground activation or window raising on host)
        // and prepare the virtual display BEFORE capturing/syncing windows.
        let isolateOnVD = useVirtualDisplayMode && !isRelocationPaused
        if isolateOnVD {
            _ = await virtualDisplayManager?.ensureVirtualDisplayReady()
        }
        guard !Task.isCancelled else { return }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            if app.isHidden {
                app.unhide()
            }
            if !isolateOnVD {
                AXWindowLookup.activateProcess(app.processIdentifier, windowID: requestedWindowID)
            }
            // Restore any minimized windows of this app (and its helper processes, such as a minimized WeChat
            // singleton Image Viewer stuck in the Host Dock) so they have an active backing store & can surface.
            if AXIsProcessTrusted() {
                let pidMap = resolveSharedPIDToBundleMap()
                var unminimizedAny = false
                for (candidatePID, mappedBid) in pidMap where mappedBid == bundleID {
                    for axWin in AXWindowLookup.allWindows(pid: candidatePID) where AXWindowLookup.isMinimized(axWin) {
                        guard requestedWindowID == 0 || AXWindowLookup.windowID(of: axWin) == requestedWindowID else { continue }
                        AXWindowLookup.unminimize(axWin)
                        if !isolateOnVD {
                            AXWindowLookup.raise(axWin)
                        }
                        unminimizedAny = true
                    }
                }
                if unminimizedAny {
                    try? await Task.sleep(for: .milliseconds(160))
                }
            }
            // If the app has no on-screen normal window (e.g. its main window was closed with ⌘W), send a
            // "reopen" via NSWorkspace so apps like WeChat bring their main window back.
            let pid = app.processIdentifier
            let hasWindow = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).contains { info in
                (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid &&
                ((info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 1) == 0
            }
            if requestedWindowID == 0, !Task.isCancelled, !hasWindow, let url = app.bundleURL {
                OpenUULogger.shared.warn("CAPTURE", "app has no on-screen window, sending reopen bundle_id=\(bundleID) pid=\(pid)")
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = !isolateOnVD
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                try? await Task.sleep(for: .milliseconds(450))
            }
        } else {
            OpenUULogger.shared.warn("CAPTURE", "addSharedApp: app not running bundle_id=\(bundleID)")
        }
        guard !Task.isCancelled else { return }
        await syncAppWindows(forcePublish: true)
        guard !Task.isCancelled, sharedBundleIDs.contains(bundleID) else { return }
        // Only an explicit reopen starts another retry budget after a failure.
        let target = requestedWindowID == 0 ? primaryWindowByBundle[bundleID] : requestedWindowID
        if let target, let engine = engines[target], !engine.canPublish {
            recover(target, replacing: engine)
        }
        ensurePolling()
    }

    private func startFullDesktopSharing() async {
        desktopGeneration &+= 1
        let generation = desktopGeneration
        if mobileFocusWindowID != nil { setMobileFocusWindow(Self.fullDesktopWindowID) }
        if displaySleeping && CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            displaySleeping = false
        }
        if displaySleeping {
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, generation == desktopGeneration else { return }
                if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
                    displaySleeping = false
                    break
                }
            }
        }
        guard !Task.isCancelled, generation == desktopGeneration else { return }
        if displaySleeping {
            OpenUULogger.shared.warn("CAPTURE", "startFullDesktopSharing deferred: display still asleep")
            onCaptureState?(Self.fullDesktopWindowID, "failed", "display_asleep")
            return
        }
        if isScreenLockedProvider?() == true {
            OpenUULogger.shared.warn("CAPTURE", "startFullDesktopSharing blocked: host screen locked")
            onCaptureState?(Self.fullDesktopWindowID, "failed", "screen_locked")
            return
        }
        do {
            var content: SCShareableContent?
            var lastError: Error?
            for attempt in 0..<2 {
                do {
                    content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    break
                } catch {
                    lastError = error
                    if attempt == 0 {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled, generation == desktopGeneration else { return }
                    }
                }
            }
            guard let content else {
                throw lastError ?? NSError(domain: "MultiWindowCaptureManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to query shareable displays"])
            }
            guard !Task.isCancelled, generation == desktopGeneration, !displaySleeping else { return }
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
                onStatus?(OpenUUL10n.t("log.host_no_main_display"))
                onCaptureState?(Self.fullDesktopWindowID, "failed", isScreenLockedProvider?() == true ? "screen_locked" : "capture_failed")
                return
            }
            if let existing = removeEngine(Self.fullDesktopWindowID) {
                await existing.stopCapture()
            }
            guard !Task.isCancelled, generation == desktopGeneration else { return }
            let engine = configuredEngine(Self.fullDesktopWindowID)
            fullDesktopSize = CGSize(width: CGFloat(display.width), height: CGFloat(display.height))
            isSharingFullDesktop = true
            engines[Self.fullDesktopWindowID] = engine
            engine.activate()
            engine.setRemoteEncodingPaused(shouldPauseEncoding(Self.fullDesktopWindowID))
            publishTopology(from: lastAppWindows, force: true)
            startingEngines.insert(ObjectIdentifier(engine))
            defer { startingEngines.remove(ObjectIdentifier(engine)) }
            do {
                try await engine.startDesktopCapture(display: display, windowID: Self.fullDesktopWindowID)
            } catch {
                // stopAll leaves an in-progress start responsible for its own cleanup.
                if engines[Self.fullDesktopWindowID] !== engine { await engine.stopCapture() }
                throw error
            }
            guard !Task.isCancelled, generation == desktopGeneration, engines[Self.fullDesktopWindowID] === engine else {
                engine.retire()
                await engine.stopCapture()
                return
            }
            engine.beginStreamBudget()
            OpenUULogger.shared.info("CAPTURE", "started full_desktop display=\(display.displayID) res=\(display.width)x\(display.height) fps=\(targetFPS)")
            onStatus?(OpenUUL10n.f("log.host_desktop_started", display.width, display.height))
        } catch {
            guard generation == desktopGeneration else { return }
            if let engine = engines[Self.fullDesktopWindowID] {
                recover(Self.fullDesktopWindowID, replacing: engine)
            } else {
                isSharingFullDesktop = false
                onCaptureState?(Self.fullDesktopWindowID, "failed", isScreenLockedProvider?() == true ? "screen_locked" : "capture_failed")
            }
            OpenUULogger.shared.error("CAPTURE", "startFullDesktopSharing failed error=\(error.localizedDescription)")
            onStatus?(OpenUUL10n.f("log.host_desktop_failed", error.localizedDescription))
        }
    }

    /// Start sharing a specific window (and its owning app's child windows).
    func startSharing(primaryWindow: SCWindow) async throws {
        cancelWindowFollow()
        isRelocationPaused = false
        if let bid = primaryWindow.owningApplication?.bundleIdentifier, !bid.isEmpty {
            sharedBundleIDs.insert(bid)
            primaryWindowByBundle[bid] = primaryWindow.windowID
        }
        await syncAppWindows(forcePublish: true)
        ensurePolling()
    }

    func syncNow() async {
        let generation = syncGeneration
        await syncAppWindows(forcePublish: true)
        // A poll already in flight coalesces this request. Wait for its forced pass.
        for _ in 0..<150 {
            guard syncingGeneration == generation, !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func restartNormalEnginesForDisplayMove() async {
        for win in lastAppWindows where isNormalAppWindow(win) {
            if let existing = removeEngine(win.windowID) {
                await existing.stopCapture()
                try? await startEngine(for: win, isNormalWindow: true)
            }
        }
        await syncAppWindows(forcePublish: true)
    }

    private static func backingScaleFactor(for frame: CGRect, virtualDisplayManager: VirtualDisplayManager?) -> CGFloat? {
        if let vdm = virtualDisplayManager, vdm.isActive, vdm.isWindowOnVirtualDisplay(frame) {
            return 2.0
        }
        let mainHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let center = CGPoint(x: frame.midX, y: frame.midY)
        for screen in NSScreen.screens {
            let sf = screen.frame
            let cgRect = CGRect(x: sf.minX, y: mainHeight - sf.maxY, width: sf.width, height: sf.height)
            if cgRect.contains(center) {
                return min(2.0, max(1.0, screen.backingScaleFactor))
            }
        }
        return nil
    }

    private func canonicalSharedBundleID(for rawBundleID: String?) -> String? {
        Self.canonicalSharedBundleID(rawBundleID: rawBundleID, sharedBundleIDs: sharedBundleIDs)
    }

    nonisolated private static func canonicalSharedBundleID(rawBundleID: String?, sharedBundleIDs: Set<String>) -> String? {
        guard let bid = rawBundleID, !bid.isEmpty else { return nil }
        if bid.localizedCaseInsensitiveContains(".inputmethod.") { return nil }
        if sharedBundleIDs.contains(bid) { return bid }
        if sharedBundleIDs.contains(WindowCatalog.weChatBundleID) {
            let lower = bid.lowercased()
            if lower.contains("wechatappex") ||
               lower.contains("weixinappex") ||
               lower.contains("wechatplayer") ||
               lower.contains("radiumwmpf") ||
               lower.hasPrefix("com.tencent.weixin") {
                return WindowCatalog.weChatBundleID
            }
        }
        // Match helper / extension child processes (e.g. `com.tencent.xinWeChat.WeChatAppEx`)
        return sharedBundleIDs.first { shared in
            !shared.isEmpty && bid.hasPrefix(shared + ".")
        }
    }

    /// Returns `true` if `win` is a genuine primary/secondary application window rather than a transient menu/emoji popover.
    /// Includes pinned Always-on-Top windows at `0 < windowLayer <= 25` (e.g. WeChat 4.0's pinned Image Viewer or Browser
    /// running at `kCGFloatingWindowLevel == 3` or `kCGModalPanelWindowLevel == 8`) when verified as an AX standard/dialog
    /// window, an off-Space Managed Space window, or a large (`>= 520x480`) frameless preview window.
    private func isNormalAppWindow(
        _ win: SCWindow,
        standardAXIDs: Set<UInt32>? = nil,
        offSpaceIDs: Set<UInt32>? = nil
    ) -> Bool {
        guard win.frame.width >= 200, win.frame.height >= 180 else { return false }
        if win.windowLayer == 0 { return true }
        if win.windowLayer > 0 && win.windowLayer <= 25 {
            let axSet = standardAXIDs ?? knownStandardAXWindowIDs
            if axSet.contains(win.windowID) { return true }
            let cgsSet = offSpaceIDs ?? knownOffSpaceCGWindowIDs
            if cgsSet.contains(win.windowID),
               win.frame.width >= 260,
               win.frame.height >= 200 {
                return true
            }
            if win.frame.width >= 520 && win.frame.height >= 480 {
                return true
            }
        }
        return false
    }

    private func resolvedSharedBundleID(for win: SCWindow, pidToSharedBundle: [pid_t: String] = [:]) -> String? {
        if let bid = canonicalSharedBundleID(for: win.owningApplication?.bundleIdentifier) {
            return bid
        }
        if let pid = win.owningApplication?.processID {
            return pidToSharedBundle[pid]
        }
        return nil
    }

    private func isMainBundleProcessWindow(_ win: SCWindow, canonicalBundleID: String) -> Bool {
        let rawBid = win.owningApplication?.bundleIdentifier ?? ""
        guard !rawBid.isEmpty, !rawBid.localizedCaseInsensitiveContains("AppEx") else {
            return false
        }
        return rawBid == canonicalBundleID
    }

    private func pickPreferredPrimaryWindow(candidates: [SCWindow], canonicalBundleID: String) -> SCWindow? {
        guard !candidates.isEmpty else { return nil }
        let appName = NSRunningApplication.runningApplications(withBundleIdentifier: canonicalBundleID).first?.localizedName ?? ""
        return candidates.max { a, b in
            let aMainProc = isMainBundleProcessWindow(a, canonicalBundleID: canonicalBundleID)
            let bMainProc = isMainBundleProcessWindow(b, canonicalBundleID: canonicalBundleID)
            if aMainProc != bMainProc { return !aMainProc && bMainProc }

            if !appName.isEmpty {
                let aTitle = (a.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let bTitle = (b.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let aExact = aTitle == appName
                let bExact = bTitle == appName
                if aExact != bExact { return !aExact && bExact }
                let aPrefix = aTitle.hasPrefix(appName)
                let bPrefix = bTitle.hasPrefix(appName)
                if aPrefix != bPrefix { return !aPrefix && bPrefix }
            }

            let aArea = a.frame.width * a.frame.height
            let bArea = b.frame.width * b.frame.height
            return aArea < bArea
        }
    }

    func stopWindow(windowID: UInt32) async {
        if windowID == mobileFocusWindowID { cancelWindowFollow() }
        if windowID == Self.fullDesktopWindowID {
            desktopGeneration &+= 1
            isSharingFullDesktop = false
            if let engine = removeEngine(Self.fullDesktopWindowID) {
                releaseRetired(engine, id: windowID)
            }
            publishTopology(from: lastAppWindows, force: true)
            onStatus?(OpenUUL10n.t("log.host_desktop_stopped"))
            return
        }
        let pidMapSnapshot = resolveSharedPIDToBundleMap()
        let stoppedWin = lastAppWindows.first(where: { $0.windowID == windowID })
        guard stoppedWin != nil || engines[windowID] != nil else { return }
        syncGeneration &+= 1
        let stoppedBundle = stoppedWin.flatMap { resolvedSharedBundleID(for: $0, pidToSharedBundle: pidMapSnapshot) } ?? ""
        let stoppedMem = ((CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first?[kCGWindowMemoryUsage as String] as? NSNumber)?.intValue ?? 0
        suppressedWindows[windowID] = SuppressedWindowState(
            bundleID: stoppedBundle,
            seenBehindActiveWindow: false,
            lastFrame: stoppedWin?.frame ?? .zero,
            lastTitle: stoppedWin?.title ?? "",
            lastMemoryUsage: stoppedMem,
            suppressedAtInteractionSeq: interactionSeq,
            suppressedAtContentClickSeq: contentClickSeqByBundle[stoppedBundle] ?? 0
        )
        if let engine = removeEngine(windowID) {
            releaseRetired(engine, id: windowID)
        }
        popoverEngines.remove(windowID)
        windowContentInsets.removeValue(forKey: windowID)
        windowCroppedSizes.removeValue(forKey: windowID)
        windowIconStates.removeValue(forKey: windowID)

        // Keep the other windows of this app shareable when stopping a single window.
        var stoppedBundles: Set<String> = []
        if let win = stoppedWin, isNormalAppWindow(win), !stoppedBundle.isEmpty {
            let hasOtherNormalWindow = lastAppWindows.contains {
                $0.windowID != windowID &&
                suppressedWindows[$0.windowID] == nil &&
                isNormalAppWindow($0) &&
                resolvedSharedBundleID(for: $0, pidToSharedBundle: pidMapSnapshot) == stoppedBundle
            }
            if primaryWindowByBundle[stoppedBundle] == windowID {
                primaryWindowByBundle.removeValue(forKey: stoppedBundle)
            }
            if !hasOtherNormalWindow {
                stoppedBundles.insert(stoppedBundle)
            }
        }
        for bid in stoppedBundles {
            primaryWindowByBundle.removeValue(forKey: bid)
            sharedBundleIDs.remove(bid)
            suppressedWindows = suppressedWindows.filter { $0.value.bundleID != bid }
            for win in lastAppWindows where resolvedSharedBundleID(for: win, pidToSharedBundle: pidMapSnapshot) == bid {
                if let eng = removeEngine(win.windowID) {
                    releaseRetired(eng, id: win.windowID)
                }
                popoverEngines.remove(win.windowID)
                windowContentInsets.removeValue(forKey: win.windowID)
                windowCroppedSizes.removeValue(forKey: win.windowID)
                windowIconStates.removeValue(forKey: win.windowID)
            }
        }

        if sharedBundleIDs.isEmpty {
            pollTask?.cancel()
            pollTask = nil
            lastAppWindows.removeAll()
            minimizedWindows.removeAll()
            knownOpenAXWindowIDs.removeAll()
            knownStandardAXWindowIDs.removeAll()
            knownDialogAXWindowIDs.removeAll()
            knownOffSpaceCGWindowIDs.removeAll()
            // Keep the Full Remote Desktop entry alive if it is still being shared.
            publishTopology(from: [], force: false)
        } else {
            await syncAppWindows(forcePublish: true)
        }
    }

    func requestAllKeyframes() {
        for engine in engines.values {
            engine.requestKeyframe()
        }
        if !lastTopology.isEmpty {
            onTopologyChanged?(lastTopology)
        } else if isSharingFullDesktop {
            publishTopology(from: lastAppWindows, force: true)
        }
    }

    func requestKeyframe(windowID: UInt32) {
        if windowID == 0, let focus = mobileFocusWindowID, let engine = engines[focus] {
            if !lastTopology.isEmpty {
                onTopologyChanged?(lastTopology)
            } else if isSharingFullDesktop {
                publishTopology(from: lastAppWindows, force: true)
            }
            engine.requestKeyframe()
        } else if windowID != 0, let engine = engines[windowID] {
            engine.requestKeyframe()
        } else {
            requestAllKeyframes()
        }
    }

    func notifyWindowResized(windowID: UInt32) {
        engines[windowID]?.checkWindowSizeNow()
        schedulePostInteractionSync()
    }

    func cancelWindowFollow() {
        pendingWindowFollow = nil
        followedWindowID = nil
    }

    func noteMobileClick(windowID: UInt32, bundleID: String, uptime: TimeInterval) {
        guard !displaySleeping, windowID == mobileFocusWindowID, sharedBundleIDs.contains(bundleID),
              lastTopology.contains(where: { $0.window_id == windowID && $0.bundle_id == bundleID && $0.kind != 2 }) else { return }
        // Inspect what the app actually opened. A click alone must not restore any minimized previews.
        let known = Set(lastTopology.map(\.window_id)).union(minimizedWindows.keys).union(suppressedWindows.keys)
        pendingWindowFollow = RemoteWindowFollow(sourceID: windowID, bundleID: bundleID, knownIDs: known, clickedAt: uptime)
        schedulePostInteractionSync()
    }

    private func resolveWindowFollow(in windows: [SCWindow], pidMap: [pid_t: String], ax: OpenAXSnapshot) async {
        guard let click = pendingWindowFollow else { return }
        guard click.isCurrent(activeID: mobileFocusWindowID, now: ProcessInfo.processInfo.systemUptime),
              windows.contains(where: { $0.windowID == click.sourceID && isNormalAppWindow($0) }) else {
            pendingWindowFollow = nil
            return
        }
        let publishedIDs = Set(lastTopology.map(\.window_id))
        var candidates: [UInt32: pid_t] = [:]
        for win in windows where isNormalAppWindow(win) && !publishedIDs.contains(win.windowID) {
            guard let bundle = resolvedSharedBundleID(for: win, pidToSharedBundle: pidMap),
                  let pid = win.owningApplication?.processID else { continue }
            // A save/confirmation dialog already has priority on both clients.
            if bundle == click.bundleID && ax.dialogIDs.contains(win.windowID) {
                pendingWindowFollow = nil
                return
            }
            // Both clients treat compact kind-1 windows as overlays.
            if win.frame.height >= 200 && click.isCandidate(windowID: win.windowID, bundleID: bundle,
                visible: win.isOnScreen, closable: ax.closableIDs?.contains(win.windowID) == true) {
                candidates[win.windowID] = pid
            }
        }
        guard !candidates.isEmpty else { return }
        // macOS can publish the window before assigning focus. Hold its first listing briefly:
        // clients only consider a window for automatic navigation the first time they see its ID.
        for attempt in 0...1 {
            if attempt == 1 { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled, pendingWindowFollow == click else { return }
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  candidates.values.contains(pid) else { continue }
            let focused = await Task.detached(priority: .userInitiated) { AXWindowLookup.focusedWindowID(pid: pid) }.value
            guard pendingWindowFollow == click, !Task.isCancelled,
                  click.isCurrent(activeID: mobileFocusWindowID, now: ProcessInfo.processInfo.systemUptime) else { return }
            if let focused, candidates[focused] == pid,
               NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                followedWindowID = focused
                pendingWindowFollow = nil
                return
            }
        }
    }

    func notifyNormalWindowInteracted(windowID: UInt32) {
        if windowID != 0 {
            lastInteractedWindowID = windowID
            interactionSeq &+= 1
        }
        schedulePostInteractionSync()
    }

    /// Records a left-click release inside a shared window's content area (excluding WeChat's left conversation rail
    /// and bottom text composer on its main window) so minimized/suppressed singleton preview windows (such as WeChat's
    /// untitled `PreviewWindow` image/video viewer, which freezes AX frame/title/memory while miniaturized in the Dock)
    /// deterministically deminiaturize & surface right after clicking an image/video bubble.
    func notifyWindowLeftClickReleased(windowID: UInt32, relX: CGFloat, relY: CGFloat, winSize: CGSize) {
        guard windowID != 0 else { return }
        let pidMap = resolveSharedPIDToBundleMap()
        let bid: String? = {
            if let win = lastAppWindows.first(where: { $0.windowID == windowID }),
               let resolved = resolvedSharedBundleID(for: win, pidToSharedBundle: pidMap) {
                return resolved
            }
            if let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
               let rawPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value {
                return pidMap[pid_t(rawPID)]
            }
            return nil
        }()
        guard let bid, !bid.isEmpty else { return }

        let isPrimary = (primaryWindowByBundle[bid] == windowID)
        let isContentAreaClick: Bool
        if bid == WindowCatalog.weChatBundleID && isPrimary && winSize.width >= 680 {
            isContentAreaClick = relX >= 285 && relY >= 48 && relY <= max(120, winSize.height - 175)
        } else {
            isContentAreaClick = relY >= 40
        }
        if isContentAreaClick {
            contentClickSeqByBundle[bid, default: 0] &+= 1
            schedulePostInteractionSync()
        }
    }

    private func schedulePostInteractionSync() {
        interactionSyncTask?.cancel()
        interactionSyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled, let self else { return }
            await self.syncAppWindows(forcePublish: false)
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            await self.syncAppWindows(forcePublish: false)
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            await self.syncAppWindows(forcePublish: false)
        }
    }

    // Retiring cuts publication immediately. A slow system stop must not hold the
    // session queue or another subscriber to the same window hostage.
    private func releaseRetired(_ engine: ScreenCaptureEngine, id: UInt32) {
        guard !startingEngines.contains(ObjectIdentifier(engine)) else { return }
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            OpenUULogger.shared.warn("CAPTURE", "slow capture release win=\(id)")
        }
        Task {
            defer { watchdog.cancel() }
            await engine.stopCapture()
        }
    }

    func stopAll() {
        cancelWindowFollow()
        syncGeneration &+= 1
        desktopGeneration &+= 1
        displaySleeping = false
        cancelRecovery()
        for (id, engine) in engines {
            engine.retire()
            onWindowContentInset?(id, .zero, nil)
        }
        needsResyncAppWindows = false
        pendingResyncForcePublish = false
        pollTask?.cancel()
        pollTask = nil
        axObserver.stopAll()
        interactionSyncTask?.cancel()
        interactionSyncTask = nil
        let stoppedEngines = engines
        engines.removeAll()
        mobileFocusWindowID = nil
        lastInteractedWindowID = 0
        popoverEngines.removeAll()
        windowContentInsets.removeAll()
        windowCroppedSizes.removeAll()
        lastAppWindows.removeAll()
        sharedBundleIDs.removeAll()
        primaryWindowByBundle.removeAll()
        suppressedWindows.removeAll()
        minimizedWindows.removeAll()
        pidExecPathCache.removeAll()
        contentClickSeqByBundle.removeAll()
        knownOpenAXWindowIDs.removeAll()
        knownStandardAXWindowIDs.removeAll()
        knownDialogAXWindowIDs.removeAll()
        onBackdropWindowsChanged?([])
        knownOffSpaceCGWindowIDs.removeAll()
        isSharingFullDesktop = false
        windowIconStates.removeAll()
        lastTopology = []
        for (id, engine) in stoppedEngines { releaseRetired(engine, id: id) }
    }

    private func ensurePolling() {
        axObserver.onTopologyHint = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.syncAppWindows(forcePublish: false)
            }
        }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(3000))
                guard !Task.isCancelled, let self else { break }
                await self.syncAppWindows(forcePublish: false)
            }
        }
    }

    private func configuredEngine(_ id: UInt32) -> ScreenCaptureEngine {
        let engine = ScreenCaptureEngine()
        engine.dynamicResolutionEnabled = dynamicResolutionEnabled
        engine.networkTier = networkTier
        engine.linkRTTMs = linkRTTMs
        engine.clientQuality = clientQuality
        engine.setRemoteEncodingPaused(shouldPauseEncoding(id))
        engine.onInterrupted = { [weak self, weak engine] in
            Task { @MainActor in
                guard let self, let engine else { return }
                self.recover(id, replacing: engine)
            }
        }
        engine.onFirstFrame = { [weak self, weak engine] in
            Task { @MainActor in
                guard let self, let engine, self.engines[id] === engine, engine.canPublish else { return }
                self.onCaptureState?(id, "streaming", nil)
            }
        }
        engine.setEntitlementRelayCap(entitlementRelayCap)
        engine.setHighFPSAllowed(highFPSAllowed)
        engine.videoEncodeBudget = videoEncodeBudget
        engine.onEncodedFrame = onEncodedFrame
        engine.onContentInsetDetected = { [weak self, weak engine] winID, inset, croppedSize in
            Task { @MainActor [weak self, weak engine] in
                guard let self, let engine, self.engines[winID] === engine, engine.canPublish else { return }
                self.windowContentInsets[winID] = inset
                self.windowCroppedSizes[winID] = croppedSize
                self.onWindowContentInset?(winID, inset, croppedSize)
                if !self.lastAppWindows.isEmpty {
                    self.publishTopology(from: self.lastAppWindows, force: true)
                }
            }
        }
        return engine
    }

    private func startEngine(for window: SCWindow, isNormalWindow: Bool) async throws {
        let generation = syncGeneration
        if let oldEngine = removeEngine(window.windowID) {
            await oldEngine.stopCapture()
        }
        guard generation == syncGeneration, !displaySleeping, !Task.isCancelled else { throw CancellationError() }
        if isNormalWindow { popoverEngines.remove(window.windowID) }
        else { popoverEngines.insert(window.windowID) }
        let id = window.windowID
        let engine = configuredEngine(id)
        engines[id] = engine
        engine.activate()
        startingEngines.insert(ObjectIdentifier(engine))
        defer { startingEngines.remove(ObjectIdentifier(engine)) }
        do {
            try await engine.startCapture(window: window, treatAsFloatingPopover: !isNormalWindow)
        } catch {
            if engines[id] !== engine { await engine.stopCapture() }
            recover(id, replacing: engine)
            throw error
        }
        guard engines[id] === engine, !displaySleeping, !Task.isCancelled else {
            engine.retire()
            await engine.stopCapture()
            throw CancellationError()
        }
        engine.setRemoteEncodingPaused(shouldPauseEncoding(id))
        engine.beginStreamBudget()
    }

    /// Maximum `windowLayer` captured as an interactive popover/menu (`NSMenu` is `101`); excludes macOS
    /// `kCGDraggingWindowLevel` (`500`) drag-preview overlays that would otherwise render as opaque white boxes.
    nonisolated private static let maxCapturablePopoverLayer: Int = min(400, Int(CGWindowLevelForKey(.draggingWindow)))

    /// Filters out tiny transient system overlays while always capturing compact context menus (including single-item Copy/Paste ~52x26pt).
    nonisolated private static func isCapturablePopoverFrame(_ frame: CGRect) -> Bool {
        frame.width >= 42 && frame.height >= 22 && (frame.width >= 50 || frame.height >= 36)
    }

    private func currentOnScreenWindowSnapshot() -> OnScreenSnapshot {
        Self.collectOnScreenWindowSnapshot()
    }

    nonisolated private static func collectOnScreenWindowSnapshot() -> OnScreenSnapshot {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return OnScreenSnapshot(signature: [], visibleIDs: [])
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        var sig: [Int] = []
        var visibleIDs: Set<UInt32> = []
        sig.reserveCapacity(list.count * 6)
        visibleIDs.reserveCapacity(list.count)
        for info in list {
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            if pid == myPID { continue }
            // Skip invisible windows kept on-screen with alpha == 0 (e.g. WeChat hidden floating panels/toasts
            // that otherwise encode as solid black rectangles because H.264 has no alpha channel).
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                continue
            }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer >= 0 && layer < maxCapturablePopoverLayer else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            if layer == 0 {
                guard rect.width >= 140, rect.height >= 120 else { continue }
            } else {
                guard isCapturablePopoverFrame(rect) else { continue }
            }
            let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            guard wid != 0 else { continue }
            let winName = (info[kCGWindowName as String] as? String) ?? ""
            visibleIDs.insert(wid)
            sig.append(Int(wid))
            sig.append(layer)
            sig.append(Int(rect.origin.x))
            sig.append(Int(rect.origin.y))
            sig.append(Int(rect.size.width))
            sig.append(Int(rect.size.height))
            sig.append(winName.hashValue)
        }
        return OnScreenSnapshot(signature: sig, visibleIDs: visibleIDs)
    }

    private struct OpenAXWindowItem: Sendable {
        let windowID: UInt32
        let pid: pid_t
        let bundleID: String
        let sendableElement: SendableAXElement
        let frame: CGRect
        let isStandardWindow: Bool
        var element: AXUIElement { sendableElement.element }
    }

    nonisolated private static func executablePath(for pid: pid_t) -> String? {
        guard pid > 1 else { return nil }
        var buf = [UInt8](repeating: 0, count: 4096)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        return String(decoding: buf.prefix(Int(len)), as: UTF8.self)
    }

    private func captureRunningAppInfos() -> [RunningAppInfo] {
        NSWorkspace.shared.runningApplications.map { app in
            let path = app.bundleURL?.standardizedFileURL.path
            let prefix = (path != nil && path!.hasSuffix(".app")) ? (path! + "/") : nil
            return RunningAppInfo(
                pid: app.processIdentifier,
                bundleID: app.bundleIdentifier,
                bundlePrefix: prefix,
                isHidden: app.isHidden,
                localizedName: app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        }
    }

    private func resolveSharedPIDToBundleMap() -> [pid_t: String] {
        var cache = pidExecPathCache
        let map = Self.resolveSharedPIDToBundleMapImpl(
            sharedBundleIDs: sharedBundleIDs,
            runningApps: captureRunningAppInfos(),
            execPathCache: &cache
        )
        pidExecPathCache = cache
        return map
    }

    /// Maps all running processes (including up to 8 levels of descendant child helper processes via `sysctl KERN_PROC_ALL`
    /// AND `launchd`-spawned `ppid == 1` helpers residing inside a shared `.app` bundle via cached `proc_pidpath`) back to their
    /// canonical shared bundle ID so helper windows (such as WeChat's `WeChatAppEx`, `WeixinAppEx`, `RadiumWMPF`,
    /// `WeChatPlayer`, Channels 视频号, Mini Programs, and WebView helpers) are never missed.
    nonisolated private static func resolveSharedPIDToBundleMapImpl(
        sharedBundleIDs: Set<String>,
        runningApps: [RunningAppInfo],
        execPathCache: inout [PIDExecCacheKey: String]
    ) -> [pid_t: String] {
        guard !sharedBundleIDs.isEmpty else { return [:] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        var rootMap: [pid_t: String] = [:]
        var sharedBundlePaths: [(prefix: String, bundleID: String)] = []
        for app in runningApps {
            let pid = app.pid
            guard pid > 1, pid != myPID,
                  let bid = canonicalSharedBundleID(rawBundleID: app.bundleID, sharedBundleIDs: sharedBundleIDs) else {
                continue
            }
            rootMap[pid] = bid
            if app.bundleID == bid, let prefix = app.bundlePrefix {
                if !sharedBundlePaths.contains(where: { $0.prefix == prefix }) {
                    sharedBundlePaths.append((prefix, bid))
                }
            }
        }
        guard !rootMap.isEmpty else { return [:] }

        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return rootMap }
        let stride = MemoryLayout<kinfo_proc>.stride
        let capacity = (size / stride) + 32
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = capacity * stride
        guard sysctl(&mib, 4, &procs, &actualSize, nil, 0) == 0 else { return rootMap }
        let count = actualSize / stride
        var ppidMap: [pid_t: pid_t] = [:]
        var keyByPID: [pid_t: PIDExecCacheKey] = [:]
        ppidMap.reserveCapacity(count)
        keyByPID.reserveCapacity(count)
        var liveCacheKeys: Set<PIDExecCacheKey> = []
        liveCacheKeys.reserveCapacity(count)
        for i in 0..<count {
            let p = procs[i].kp_proc.p_pid
            let pp = procs[i].kp_eproc.e_ppid
            if p > 0 {
                ppidMap[p] = pp
                let key = PIDExecCacheKey(pid: p, startSec: procs[i].kp_proc.p_starttime.tv_sec)
                keyByPID[p] = key
                liveCacheKeys.insert(key)
            }
        }
        execPathCache = execPathCache.filter { liveCacheKeys.contains($0.key) }

        var fullMap = rootMap
        let sharesWeChat = sharedBundleIDs.contains(WindowCatalog.weChatBundleID)
        for candidatePID in ppidMap.keys where candidatePID > 1 && candidatePID != myPID && fullMap[candidatePID] == nil {
            var cur = candidatePID
            var matched = false
            for _ in 0..<8 {
                if let matchedBid = fullMap[cur] {
                    fullMap[candidatePID] = matchedBid
                    matched = true
                    break
                }
                guard let parent = ppidMap[cur], parent > 1, parent != cur else { break }
                cur = parent
            }
            if !matched, (!sharedBundlePaths.isEmpty || sharesWeChat), let cacheKey = keyByPID[candidatePID] {
                let execPath: String?
                if let cachedPath = execPathCache[cacheKey] {
                    execPath = cachedPath.isEmpty ? nil : cachedPath
                } else {
                    let probed = executablePath(for: candidatePID) ?? ""
                    execPathCache[cacheKey] = probed
                    execPath = probed.isEmpty ? nil : probed
                }
                if let execPath {
                    if let hit = sharedBundlePaths.first(where: { execPath.hasPrefix($0.prefix) }) {
                        fullMap[candidatePID] = hit.bundleID
                    } else if sharesWeChat {
                        let lower = execPath.lowercased()
                        if lower.contains("/wechat.app/") ||
                           lower.contains("wechatappex") ||
                           lower.contains("weixinappex") ||
                           lower.contains("radiumwmpf") ||
                           lower.contains("wechatplayer") {
                            fullMap[candidatePID] = WindowCatalog.weChatBundleID
                        }
                    }
                }
            }
        }
        return fullMap
    }

    private struct CGAllSpacesWindowCandidate: Sendable {
        let windowID: UInt32
        let pid: pid_t
        let bundleID: String
        let frame: CGRect
        let isFullScreenSpaceOnly: Bool
    }

    private struct CGAllSpacesSnapshot: Sendable {
        let nonZeroAlphaAllIDs: Set<UInt32>
        let memoryUsageByID: [UInt32: Int]
        let offSpaceOpenIDs: Set<UInt32>
        let offSpaceCandidates: [CGAllSpacesWindowCandidate]
        let offScreenActiveSpaceCandidates: [CGAllSpacesWindowCandidate]
        let signature: [Int]
    }

    nonisolated private static func snapshotSharedCGAllSpacesWindows(
        pidToSharedBundle: [pid_t: String],
        visibleOnScreenIDs: Set<UInt32>,
        hiddenByPID: [pid_t: Bool]
    ) -> CGAllSpacesSnapshot {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return CGAllSpacesSnapshot(
                nonZeroAlphaAllIDs: [],
                memoryUsageByID: [:],
                offSpaceOpenIDs: [],
                offSpaceCandidates: [],
                offScreenActiveSpaceCandidates: [],
                signature: []
            )
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let spaceSnap = CGSWindowSpaceInspector.currentSpaceSnapshot()
        var nonZeroAlphaAllIDs: Set<UInt32> = []
        var memoryUsageByID: [UInt32: Int] = [:]
        var offSpaceOpenIDs: Set<UInt32> = []
        var offSpaceCandidates: [CGAllSpacesWindowCandidate] = []
        var offScreenActiveSpaceCandidates: [CGAllSpacesWindowCandidate] = []
        var sig: [Int] = []

        nonZeroAlphaAllIDs.reserveCapacity(list.count)
        for info in list {
            let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            guard wid != 0 else { continue }
            let rawPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            if rawPID <= 1 || rawPID == myPID { continue }
            let pid = pid_t(rawPID)
            let mem = (info[kCGWindowMemoryUsage as String] as? NSNumber)?.intValue ?? 0
            if pidToSharedBundle[pid] != nil, mem > 0 {
                memoryUsageByID[wid] = mem
            }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                continue
            }
            nonZeroAlphaAllIDs.insert(wid)

            guard let bid = pidToSharedBundle[pid] else { continue }
            if visibleOnScreenIDs.contains(wid) { continue }

            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer >= 0 && layer <= 25 else { continue }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict),
                  rect.width >= 140, rect.height >= 120 else {
                continue
            }

            if hiddenByPID[pid] == true { continue }

            guard let spaceSnap else { continue }
            let spaces = CGSWindowSpaceInspector.spaceIDs(for: wid, connectionID: spaceSnap.connectionID)
            guard !spaces.isEmpty else {
                // `spaces == []` indicates an ordered-out / closed / internal AppKit backing window — ignore!
                continue
            }

            let winName = (info[kCGWindowName as String] as? String) ?? ""
            if spaceSnap.isOnOtherSpace(spaces) {
                let fsOnly = spaces.isSubset(of: spaceSnap.fullScreenSpaceIDs)
                offSpaceOpenIDs.insert(wid)
                offSpaceCandidates.append(CGAllSpacesWindowCandidate(
                    windowID: wid,
                    pid: pid,
                    bundleID: bid,
                    frame: rect,
                    isFullScreenSpaceOnly: fsOnly
                ))
                sig.append(Int(wid))
                sig.append(layer)
                sig.append(Int(rect.origin.x))
                sig.append(Int(rect.origin.y))
                sig.append(Int(rect.size.width))
                sig.append(Int(rect.size.height))
                sig.append(winName.hashValue)
                sig.append(mem / 4096)
            } else if !spaces.intersection(spaceSnap.activeSpaceIDs).isEmpty {
                // On an active Space yet omitted from `.optionOnScreenOnly`: either minimized in Dock or off-screen!
                offScreenActiveSpaceCandidates.append(CGAllSpacesWindowCandidate(
                    windowID: wid,
                    pid: pid,
                    bundleID: bid,
                    frame: rect,
                    isFullScreenSpaceOnly: false
                ))
                sig.append(Int(wid))
                sig.append(Int(rect.origin.x))
                sig.append(Int(rect.origin.y))
                sig.append(Int(rect.size.width))
                sig.append(Int(rect.size.height))
                sig.append(winName.hashValue)
                sig.append(mem / 4096)
            }
        }

        return CGAllSpacesSnapshot(
            nonZeroAlphaAllIDs: nonZeroAlphaAllIDs,
            memoryUsageByID: memoryUsageByID,
            offSpaceOpenIDs: offSpaceOpenIDs,
            offSpaceCandidates: offSpaceCandidates,
            offScreenActiveSpaceCandidates: offScreenActiveSpaceCandidates,
            signature: sig
        )
    }

    nonisolated private static func isUntitledOrPreviewSingletonTitle(_ rawTitle: String, appName: String) -> Bool {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if !appName.isEmpty && trimmed == appName { return true }
        let lower = trimmed.lowercased()
        return lower == "wechat" || trimmed == "微信" || trimmed == "预览" || trimmed == "图片查看" || trimmed == "图片查看器"
    }

    /// Queries Accessibility windows (`kAXWindows` + `kAXChildren` + `kAXMainWindow` + `kAXFocusedWindow`) across all shared PIDs
    /// (and their child helpers) off `@MainActor` with a hard 80ms per-PID messaging timeout.
    nonisolated private static func snapshotOpenSharedAXWindows(
        pidToSharedBundle: [pid_t: String],
        memoryUsageByID: [UInt32: Int],
        appInfoByPID: [pid_t: RunningAppInfo],
        primaryWindowByBundle: [String: UInt32],
        interactionSeq: UInt64,
        contentClickSeqByBundle: [String: UInt64],
        minimizedWindows: inout [UInt32: MinimizedWindowState],
        isAXTrusted: Bool
    ) -> OpenAXSnapshot {
        guard isAXTrusted, !pidToSharedBundle.isEmpty else {
            return OpenAXSnapshot(items: [], openIDs: [], standardIDs: [], dialogIDs: [], closableIDs: nil, unminimizedAny: false, signature: [])
        }
        var items: [OpenAXWindowItem] = []
        var openIDs: Set<UInt32> = []
        var standardIDs: Set<UInt32> = []
        var dialogIDs: Set<UInt32> = []
        var backdropIDs: Set<UInt32> = []
        var closableIDs: Set<UInt32> = []
        var seenMinimizedIDs: Set<UInt32> = []
        var unminimizedAny = false
        var sig: [Int] = [1] // distinguish a trusted snapshot with no AX windows from read-only mode
        var fallbackMinIndex: UInt32 = 0x7F00_0000
        for pid in pidToSharedBundle.keys.sorted() {
            guard let bid = pidToSharedBundle[pid] else { continue }
            if appInfoByPID[pid]?.isHidden == true {
                continue
            }
            let appAX = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appAX, 0.08)

            let appName = appInfoByPID[pid]?.localizedName ?? ""
            let primaryID = primaryWindowByBundle[bid]
            let bundleContentClickSeq = contentClickSeqByBundle[bid] ?? 0
            var cachedFocusedOrMain: CGWindowID?
            for axWin in AXWindowLookup.allWindows(pid: pid) {
                if AXWindowLookup.isMinimized(axWin) {
                    let realWID = AXWindowLookup.windowID(of: axWin) ?? 0
                    let wid: UInt32
                    if realWID != 0 {
                        wid = realWID
                    } else {
                        fallbackMinIndex &+= 1
                        wid = fallbackMinIndex
                    }
                    let curFrame = AXWindowLookup.frame(of: axWin) ?? .zero
                    let curTitle = AXWindowLookup.title(of: axWin) ?? ""
                    let curMem = realWID != 0 ? (memoryUsageByID[realWID] ?? 0) : 0
                    if var prev = minimizedWindows[wid] {
                        let frameChanged = !prev.lastFrame.isEmpty && !curFrame.isEmpty && (
                            abs(curFrame.width - prev.lastFrame.width) > 2 ||
                            abs(curFrame.height - prev.lastFrame.height) > 2 ||
                            abs(curFrame.origin.x - prev.lastFrame.origin.x) > 2 ||
                            abs(curFrame.origin.y - prev.lastFrame.origin.y) > 2
                        )
                        let titleChanged = !curTitle.isEmpty && curTitle != prev.lastTitle
                        let memChanged = curMem > 0 && prev.lastMemoryUsage > 0 && abs(curMem - prev.lastMemoryUsage) > 4096
                        var becameFocusedOrMain = false
                        if interactionSeq > prev.minimizedAtInteractionSeq && realWID != 0 {
                            if cachedFocusedOrMain == nil {
                                cachedFocusedOrMain = AXWindowLookup.focusedOrMainWindowID(pid: pid) ?? 0
                            }
                            becameFocusedOrMain = (cachedFocusedOrMain == realWID)
                        }
                        let isSecondary = (primaryID != nil && realWID != primaryID)
                        let contentClickedForPreviewSingleton =
                            isSecondary &&
                            isUntitledOrPreviewSingletonTitle(curTitle, appName: appName) &&
                            bundleContentClickSeq > prev.minimizedAtContentClickSeq

                        if (interactionSeq > prev.minimizedAtInteractionSeq &&
                            (frameChanged || titleChanged || memChanged || becameFocusedOrMain)) ||
                            contentClickedForPreviewSingleton {
                            AXWindowLookup.activateProcess(pid, windowID: realWID)
                            AXWindowLookup.unminimize(axWin)
                            AXWindowLookup.raise(axWin)
                            minimizedWindows.removeValue(forKey: wid)
                            unminimizedAny = true
                            OpenUULogger.shared.info("CAPTURE", "unminimized re-presented singleton window win=\(realWID) pid=\(pid) previewClick=\(contentClickedForPreviewSingleton)")
                        } else {
                            if curMem > 0 && prev.lastMemoryUsage == 0 {
                                prev.lastMemoryUsage = curMem
                                minimizedWindows[wid] = prev
                            }
                            seenMinimizedIDs.insert(wid)
                            sig.append(-Int(wid))
                            sig.append(curTitle.hashValue)
                            sig.append(curMem / 4096)
                            continue
                        }
                    } else {
                        minimizedWindows[wid] = MinimizedWindowState(
                            bundleID: bid,
                            lastFrame: curFrame,
                            lastTitle: curTitle,
                            lastMemoryUsage: curMem,
                            minimizedAtInteractionSeq: interactionSeq,
                            minimizedAtContentClickSeq: bundleContentClickSeq
                        )
                        seenMinimizedIDs.insert(wid)
                        sig.append(-Int(wid))
                        sig.append(curTitle.hashValue)
                        sig.append(curMem / 4096)
                        continue
                    }
                }
                guard let wid = AXWindowLookup.windowID(of: axWin), wid != 0,
                      let frame = AXWindowLookup.frame(of: axWin),
                      frame.width >= 200, frame.height >= 180 else {
                    continue
                }
                let isDialog = AXWindowLookup.isDialogWindow(axWin)
                if AXWindowLookup.isCodexBackdrop(axWin, bundleID: bid, windowID: wid, size: frame.size, isDialog: isDialog) {
                    // Don't move, publish, or auto-follow the transparent panel.
                    backdropIDs.insert(wid)
                    sig.append(Int(wid)); sig.append(0)
                    continue
                }
                if isDialog { dialogIDs.insert(wid) }
                let canClose = AXWindowLookup.enabledCloseButton(of: axWin) != nil
                if canClose { closableIDs.insert(wid) }
                let isStd = canClose || AXWindowLookup.isStandardOrDialogWindow(axWin, isDialog: isDialog)
                if isStd {
                    standardIDs.insert(wid)
                }
                if openIDs.insert(wid).inserted {
                    items.append(OpenAXWindowItem(
                        windowID: wid,
                        pid: pid,
                        bundleID: bid,
                        sendableElement: SendableAXElement(element: axWin),
                        frame: frame,
                        isStandardWindow: isStd
                    ))
                    sig.append(Int(wid))
                    sig.append(Int(frame.origin.x))
                    sig.append(Int(frame.origin.y))
                    sig.append(Int(frame.size.width))
                    sig.append(Int(frame.size.height))
                    sig.append(isDialog ? 2 : (canClose ? 3 : (isStd ? 1 : 0)))
                }
            }
        }
        minimizedWindows = minimizedWindows.filter { seenMinimizedIDs.contains($0.key) }
        return OpenAXSnapshot(items: items, openIDs: openIDs, standardIDs: standardIDs, dialogIDs: dialogIDs, backdropIDs: backdropIDs, closableIDs: closableIDs, unminimizedAny: unminimizedAny, signature: sig)
    }

    nonisolated private static func collectPreSyncProbe(
        sharedBundleIDs: Set<String>,
        runningApps: [RunningAppInfo],
        initialExecPathCache: [PIDExecCacheKey: String],
        primaryWindowByBundle: [String: UInt32],
        interactionSeq: UInt64,
        contentClickSeqByBundle: [String: UInt64],
        initialMinimizedWindows: [UInt32: MinimizedWindowState],
        isAXTrusted: Bool,
        forcePublish: Bool,
        hasPendingIconRefresh: Bool,
        lastAppWindowsEmpty: Bool,
        lastCGWindowSignature: [Int]
    ) -> PreSyncProbeResult {
        var execCache = initialExecPathCache
        var minWindows = initialMinimizedWindows
        var hiddenByPID: [pid_t: Bool] = [:]
        var appInfoByPID: [pid_t: RunningAppInfo] = [:]
        for app in runningApps {
            hiddenByPID[app.pid] = app.isHidden
            appInfoByPID[app.pid] = app
        }
        let pidToSharedBundle = resolveSharedPIDToBundleMapImpl(
            sharedBundleIDs: sharedBundleIDs,
            runningApps: runningApps,
            execPathCache: &execCache
        )
        let cgSnap = collectOnScreenWindowSnapshot()
        let cgsPreSnap = snapshotSharedCGAllSpacesWindows(
            pidToSharedBundle: pidToSharedBundle,
            visibleOnScreenIDs: cgSnap.visibleIDs,
            hiddenByPID: hiddenByPID
        )
        let axPreSnap = snapshotOpenSharedAXWindows(
            pidToSharedBundle: pidToSharedBundle,
            memoryUsageByID: cgsPreSnap.memoryUsageByID,
            appInfoByPID: appInfoByPID,
            primaryWindowByBundle: primaryWindowByBundle,
            interactionSeq: interactionSeq,
            contentClickSeqByBundle: contentClickSeqByBundle,
            minimizedWindows: &minWindows,
            isAXTrusted: isAXTrusted
        )

        let combinedPreSig = cgSnap.signature + [-999_999] + axPreSnap.signature + [-888_888] + cgsPreSnap.signature
        let fastPathHit = !forcePublish &&
            !axPreSnap.unminimizedAny &&
            !hasPendingIconRefresh &&
            !lastAppWindowsEmpty &&
            !cgSnap.signature.isEmpty &&
            combinedPreSig == lastCGWindowSignature

        return PreSyncProbeResult(
            fastPathHit: fastPathHit,
            pidToSharedBundle: pidToSharedBundle,
            updatedExecPathCache: execCache,
            updatedMinimizedWindows: minWindows,
            cgSnap: cgSnap,
            cgsPreSnap: cgsPreSnap,
            axPreSnap: axPreSnap
        )
    }

    private func syncAppWindows(forcePublish: Bool) async {
        if displaySleeping && CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            displaySleeping = false
        }
        guard !displaySleeping else {
            onCaptureState?(mobileFocusWindowID ?? 0, "failed", "display_asleep")
            return
        }
        if isScreenLockedProvider?() == true {
            onCaptureState?(mobileFocusWindowID ?? 0, "failed", "screen_locked")
            return
        }
        let generation = syncGeneration
        if syncingGeneration == generation {
            needsResyncAppWindows = true
            pendingResyncForcePublish = pendingResyncForcePublish || forcePublish
            return
        }
        syncingGeneration = generation
        defer {
            if syncingGeneration == generation {
                syncingGeneration = nil
                let retry = needsResyncAppWindows && pendingResyncForcePublish
                needsResyncAppWindows = false
                pendingResyncForcePublish = false
                if retry {
                    Task { [weak self] in
                        guard let self, self.syncGeneration == generation else { return }
                        await self.syncAppWindows(forcePublish: true)
                    }
                }
            }
        }

        var currentForce = forcePublish
        while true {
            needsResyncAppWindows = false
            pendingResyncForcePublish = false
            await performSyncAppWindows(forcePublish: currentForce)
            if generation != syncGeneration || !needsResyncAppWindows || Task.isCancelled {
                break
            }
            currentForce = pendingResyncForcePublish
        }
    }

    private func refreshPostChangeSnapshots(pidToSharedBundle: [pid_t: String]) async -> (
        postSnap: OnScreenSnapshot,
        cgsPostSnap: CGAllSpacesSnapshot,
        axPostSnap: OpenAXSnapshot,
        updatedMin: [UInt32: MinimizedWindowState]
    ) {
        let runningApps = captureRunningAppInfos()
        let hiddenByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.pid, $0.isHidden) })
        let appInfoByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.pid, $0) })
        let primaryCopy = primaryWindowByBundle
        let interCopy = interactionSeq
        let clickCopy = contentClickSeqByBundle
        let initialMin = minimizedWindows
        let axTrustedCopy = AXIsProcessTrusted()
        return await Task.detached(priority: .userInitiated) {
            var localMin = initialMin
            let p = Self.collectOnScreenWindowSnapshot()
            let c = Self.snapshotSharedCGAllSpacesWindows(
                pidToSharedBundle: pidToSharedBundle,
                visibleOnScreenIDs: p.visibleIDs,
                hiddenByPID: hiddenByPID
            )
            let a = Self.snapshotOpenSharedAXWindows(
                pidToSharedBundle: pidToSharedBundle,
                memoryUsageByID: c.memoryUsageByID,
                appInfoByPID: appInfoByPID,
                primaryWindowByBundle: primaryCopy,
                interactionSeq: interCopy,
                contentClickSeqByBundle: clickCopy,
                minimizedWindows: &localMin,
                isAXTrusted: axTrustedCopy
            )
            return (p, c, a, localMin)
        }.value
    }

    private func performSyncAppWindows(forcePublish: Bool) async {
        guard !sharedBundleIDs.isEmpty else {
            axObserver.updateObservedPIDs([])
            minimizedWindows.removeAll()
            knownOpenAXWindowIDs.removeAll()
            knownStandardAXWindowIDs.removeAll()
            knownDialogAXWindowIDs.removeAll()
            knownOffSpaceCGWindowIDs.removeAll()
            publishTopology(from: [], force: false)
            return
        }

        let gen = syncGeneration
        let sharedSnap = sharedBundleIDs
        let runningAppsSnap = captureRunningAppInfos()
        let execCacheSnap = pidExecPathCache
        let primarySnap = primaryWindowByBundle
        let interactionSnap = interactionSeq
        let contentClickSnap = contentClickSeqByBundle
        let minWinSnap = minimizedWindows
        let axTrustedSnap = AXIsProcessTrusted()
        let now = CFAbsoluteTimeGetCurrent()
        let hasPendingIconRefresh = windowIconStates.values.contains { $0.attempts < 4 && now >= $0.nextRetryAt }
        let lastEmptySnap = lastAppWindows.isEmpty
        let lastSigSnap = lastCGWindowSignature

        let probe = await Task.detached(priority: .userInitiated) {
            Self.collectPreSyncProbe(
                sharedBundleIDs: sharedSnap,
                runningApps: runningAppsSnap,
                initialExecPathCache: execCacheSnap,
                primaryWindowByBundle: primarySnap,
                interactionSeq: interactionSnap,
                contentClickSeqByBundle: contentClickSnap,
                initialMinimizedWindows: minWinSnap,
                isAXTrusted: axTrustedSnap,
                forcePublish: forcePublish,
                hasPendingIconRefresh: hasPendingIconRefresh,
                lastAppWindowsEmpty: lastEmptySnap,
                lastCGWindowSignature: lastSigSnap
            )
        }.value

        guard gen == syncGeneration, !sharedBundleIDs.isEmpty else {
            return
        }

        pidExecPathCache = probe.updatedExecPathCache
        minimizedWindows = probe.updatedMinimizedWindows
        axObserver.updateObservedPIDs(Set(probe.pidToSharedBundle.keys))
        if probe.fastPathHit {
            return
        }

        var pidToSharedBundle = probe.pidToSharedBundle
        let cgSnap = probe.cgSnap
        let cgsPreSnap = probe.cgsPreSnap
        let axPreSnap = probe.axPreSnap

        // During a layout switch the VD is still live. Its restore pass owns those
        // windows until teardown; off-screen rescue would race it with a different target.
        let activelyIsolatingOnVD = useVirtualDisplayMode && !isRelocationPaused
        var rescuedOrSurfacedAny = axPreSnap.unminimizedAny
        if !activelyIsolatingOnVD, virtualDisplayManager?.isActive != true,
           (!axPreSnap.items.isEmpty || !cgsPreSnap.offScreenActiveSpaceCandidates.isEmpty || !cgsPreSnap.offSpaceCandidates.isEmpty) {
            let physicalBounds = VirtualDisplayManager.physicalDisplayBounds(excluding: virtualDisplayManager?.displayID ?? 0)
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            let suppressedIDs = Set(suppressedWindows.keys).union(axPreSnap.backdropIDs)
            let minimizedIDs = Set(minimizedWindows.keys)
            let knownOpenIDsSnap = knownOpenAXWindowIDs
            let knownOffSpaceIDsSnap = knownOffSpaceCGWindowIDs
            let primaryMapSnap = primaryWindowByBundle
            let axSnap = axPreSnap
            let cgsSnap = cgsPreSnap
            let visibleIDsSnap = cgSnap.visibleIDs

            let rescueOutcome = await Task.detached(priority: .userInitiated) {
                Self.performOffScreenAndSpaceRescue(
                    axPreSnap: axSnap,
                    cgsPreSnap: cgsSnap,
                    visibleIDs: visibleIDsSnap,
                    minimizedIDs: minimizedIDs,
                    suppressedIDs: suppressedIDs,
                    knownOpenAXWindowIDs: knownOpenIDsSnap,
                    knownOffSpaceCGWindowIDs: knownOffSpaceIDsSnap,
                    primaryWindowByBundle: primaryMapSnap,
                    physicalBounds: physicalBounds,
                    mainBounds: mainBounds
                )
            }.value
            guard gen == syncGeneration, !sharedBundleIDs.isEmpty else { return }
            if rescueOutcome.rescuedOrSurfacedAny {
                rescuedOrSurfacedAny = true
            }
            for pid in rescueOutcome.pidsToActivate {
                AXWindowLookup.activateRunningApplication(pid)
            }
            for line in rescueOutcome.logMessages {
                OpenUULogger.shared.info("CAPTURE", line)
            }
        }

        var postSnap = cgSnap
        var cgsPostSnap = cgsPreSnap
        var axPostSnap = axPreSnap
        if rescuedOrSurfacedAny {
            try? await Task.sleep(for: .milliseconds(120))
            let snap = await refreshPostChangeSnapshots(pidToSharedBundle: pidToSharedBundle)
            guard gen == syncGeneration, !sharedBundleIDs.isEmpty else { return }
            minimizedWindows = snap.updatedMin
            postSnap = snap.postSnap
            cgsPostSnap = snap.cgsPostSnap
            axPostSnap = snap.axPostSnap
        }
        knownOpenAXWindowIDs = axPostSnap.openIDs
        knownStandardAXWindowIDs = axPostSnap.standardIDs
        knownDialogAXWindowIDs = axPostSnap.dialogIDs
        knownOffSpaceCGWindowIDs = cgsPostSnap.offSpaceOpenIDs
        let hasOffSpaceOpenWindows =
            axPostSnap.openIDs.contains { wid in suppressedWindows[wid] == nil && !postSnap.visibleIDs.contains(wid) } ||
            cgsPostSnap.offSpaceOpenIDs.contains { wid in suppressedWindows[wid] == nil && !postSnap.visibleIDs.contains(wid) }

        var content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                true,
                onScreenWindowsOnly: !hasOffSpaceOpenWindows
            )
        } catch {
            let reason = (isScreenLockedProvider?() == true)
                ? "screen_locked"
                : (CGDisplayIsAsleep(CGMainDisplayID()) != 0 ? "display_asleep" : "capture_failed")
            OpenUULogger.shared.warn("CAPTURE", "SCShareableContent failed reason=\(reason) err=\(error.localizedDescription)")
            onCaptureState?(mobileFocusWindowID ?? 0, "failed", reason)
            return
        }
        guard gen == syncGeneration, !Task.isCancelled else { return }
        for win in content.windows {
            if let pid = win.owningApplication?.processID, pid != 0,
               let bid = canonicalSharedBundleID(for: win.owningApplication?.bundleIdentifier) {
                pidToSharedBundle[pid] = bid
            }
        }
        lastCGWindowSignature = postSnap.signature + [-999_999] + axPostSnap.signature + [-888_888] + cgsPostSnap.signature

        // In Virtual Display mode (Scheme C), ensure the virtual display is online with a valid mode and relocate
        // normal windows onto the virtual display — UNLESS the app's primary window could not be moved onto the
        // virtual display (e.g. WeChat is in macOS Full Screen on the Host's physical monitor, where snatching child
        // windows onto an invisible virtual display would hide newly opened images/links/videos from the Host user).
        if activelyIsolatingOnVD,
           let vdm = virtualDisplayManager,
           vdm.isActive, useVirtualDisplayMode, !isRelocationPaused {
            guard gen == syncGeneration, !Task.isCancelled else { return }
            var movedAny = false
            let candidateNormalWins = content.windows.filter { win in
                guard isNormalAppWindow(win), suppressedWindows[win.windowID] == nil else { return false }
                guard postSnap.visibleIDs.contains(win.windowID) || cgsPostSnap.offSpaceOpenIDs.contains(win.windowID),
                      axPostSnap.allowsNormalWindow(win, alreadyShared: engines[win.windowID] != nil) else { return false }
                return resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle) != nil
            }
            let groupedByBundle = Dictionary(grouping: candidateNormalWins) { win in
                resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle) ?? ""
            }
            for (bid, wins) in groupedByBundle where !bid.isEmpty {
                let electedPrimary = wins.first(where: { $0.windowID == primaryWindowByBundle[bid] })
                    ?? pickPreferredPrimaryWindow(candidates: wins, canonicalBundleID: bid)
                var primaryOnVD = true
                if let prim = electedPrimary, let primPID = prim.owningApplication?.processID {
                    primaryOnVD = vdm.moveWindowToVirtualDisplay(pid: primPID, windowID: prim.windowID, moved: &movedAny)
                }
                guard primaryOnVD else { continue }
                for win in wins where win.windowID != electedPrimary?.windowID {
                    guard let pid = win.owningApplication?.processID else { continue }
                    vdm.moveWindowToVirtualDisplay(pid: pid, windowID: win.windowID, moved: &movedAny)
                }
            }
            if movedAny {
                try? await Task.sleep(for: .milliseconds(150))
                if let refreshed = try? await SCShareableContent.excludingDesktopWindows(
                    true,
                    onScreenWindowsOnly: !hasOffSpaceOpenWindows
                ) {
                    content = refreshed
                    let snap = await refreshPostChangeSnapshots(pidToSharedBundle: pidToSharedBundle)
                    guard gen == syncGeneration, !sharedBundleIDs.isEmpty else { return }
                    minimizedWindows = snap.updatedMin
                    postSnap = snap.postSnap
                    cgsPostSnap = snap.cgsPostSnap
                    axPostSnap = snap.axPostSnap
                    knownOpenAXWindowIDs = snap.axPostSnap.openIDs
                    knownStandardAXWindowIDs = snap.axPostSnap.standardIDs
                    knownDialogAXWindowIDs = snap.axPostSnap.dialogIDs
                    knownOffSpaceCGWindowIDs = cgsPostSnap.offSpaceOpenIDs
                    lastCGWindowSignature = postSnap.signature + [-999_999] + snap.axPostSnap.signature + [-888_888] + cgsPostSnap.signature
                }
            }
        }
        let visibleOnScreenIDs = postSnap.visibleIDs
        let openAXWindowIDs = knownOpenAXWindowIDs
        let offSpaceCGWindowIDs = knownOffSpaceCGWindowIDs
        let nonZeroAlphaAllIDs = hasOffSpaceOpenWindows ? cgsPostSnap.nonZeroAlphaAllIDs : visibleOnScreenIDs

        // Include all normal windows (layer == 0 or pinned standard windows at layer <= 25) PLUS all floating
        // popovers / emoji pickers / animated sticker hover previews / context menus (layer 1..400).
        let existingIDsOnHost = Set(content.windows.map(\.windowID)).union(openAXWindowIDs).union(offSpaceCGWindowIDs)
        suppressedWindows = suppressedWindows.filter { existingIDsOnHost.contains($0.key) }

        if !suppressedWindows.isEmpty {
            let zOrderRank = currentNormalWindowZOrder()
            var minActiveRankByBundle: [String: Int] = [:]
            for win in content.windows where isNormalAppWindow(win) {
                guard suppressedWindows[win.windowID] == nil,
                      let bid = resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle),
                      let rank = zOrderRank[win.windowID] else { continue }
                if let cur = minActiveRankByBundle[bid] {
                    if rank < cur { minActiveRankByBundle[bid] = rank }
                } else {
                    minActiveRankByBundle[bid] = rank
                }
            }

            var focusedWinByPID: [pid_t: CGWindowID] = [:]
            var unsuppressedIDs: [UInt32] = []
            for win in content.windows {
                guard var state = suppressedWindows[win.windowID] else { continue }
                let bid = resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle) ?? state.bundleID
                let winPID = win.owningApplication?.processID ?? 0
                let curTitle = win.title ?? ""
                let curMem = cgsPostSnap.memoryUsageByID[win.windowID] ?? 0
                let frameChanged = !state.lastFrame.isEmpty && (
                    abs(win.frame.width - state.lastFrame.width) > 2 ||
                    abs(win.frame.height - state.lastFrame.height) > 2 ||
                    abs(win.frame.origin.x - state.lastFrame.origin.x) > 2 ||
                    abs(win.frame.origin.y - state.lastFrame.origin.y) > 2
                )
                let titleChanged = !curTitle.isEmpty && curTitle != state.lastTitle
                let memChangedAfterClick = interactionSeq > state.suppressedAtInteractionSeq &&
                    curMem > 0 && state.lastMemoryUsage > 0 && abs(curMem - state.lastMemoryUsage) > 4096

                let appName = win.owningApplication?.applicationName ?? ""
                let isSecondary = primaryWindowByBundle[bid] != nil && win.windowID != primaryWindowByBundle[bid]
                let bundleContentClickSeq = contentClickSeqByBundle[bid] ?? 0
                let previewContentClicked = isSecondary &&
                    Self.isUntitledOrPreviewSingletonTitle(curTitle, appName: appName) &&
                    bundleContentClickSeq > state.suppressedAtContentClickSeq

                if (bundleContentClickSeq > state.suppressedAtContentClickSeq &&
                    (frameChanged || titleChanged || memChangedAfterClick)) || previewContentClicked {
                    unsuppressedIDs.append(win.windowID)
                    continue
                }

                // If the user clicked inside an active window AFTER this window was suppressed (e.g. clicked another
                // image or link in WeChat) and macOS Accessibility reports this reused window as now focused/main,
                // unsuppress immediately — even for pinned `windowLayer == 3` panels or cross-Space windows!
                if interactionSeq > state.suppressedAtInteractionSeq, winPID != 0 {
                    let focusedID: CGWindowID
                    if let cached = focusedWinByPID[winPID] {
                        focusedID = cached
                    } else {
                        let queried = AXWindowLookup.focusedOrMainWindowID(pid: winPID) ?? 0
                        focusedWinByPID[winPID] = queried
                        focusedID = queried
                    }
                    if focusedID == win.windowID {
                        unsuppressedIDs.append(win.windowID)
                        continue
                    }
                }

                if isNormalAppWindow(win),
                   let myRank = zOrderRank[win.windowID],
                   let activeRank = minActiveRankByBundle[bid] {
                    if myRank > activeRank {
                        state.seenBehindActiveWindow = true
                        state.lastFrame = win.frame
                        state.lastTitle = curTitle
                        if curMem > 0 { state.lastMemoryUsage = curMem }
                        suppressedWindows[win.windowID] = state
                    } else if state.seenBehindActiveWindow {
                        unsuppressedIDs.append(win.windowID)
                    }
                }
            }
            for id in unsuppressedIDs {
                suppressedWindows.removeValue(forKey: id)
                OpenUULogger.shared.info("CAPTURE", "unsuppressed re-presented win=\(id)")
            }
        }

        onBackdropWindowsChanged?(axPostSnap.backdropIDs)
        let appWindows = content.windows.filter { win in
            guard suppressedWindows[win.windowID] == nil, !axPostSnap.backdropIDs.contains(win.windowID) else { return false }
            let isNormal = isNormalAppWindow(win)
            let isOnCurrentSpace = visibleOnScreenIDs.isEmpty ? win.isOnScreen : visibleOnScreenIDs.contains(win.windowID)
            // AX can still enumerate ordered-out windows. Only a confirmed other Space justifies
            // streaming an off-screen window; minimized windows rejoin after being restored.
            let isOpenOnAnotherSpace = isNormal && offSpaceCGWindowIDs.contains(win.windowID) &&
                minimizedWindows[win.windowID] == nil && nonZeroAlphaAllIDs.contains(win.windowID)
            guard isOnCurrentSpace || isOpenOnAnotherSpace else { return false }
            guard resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle) != nil else { return false }
            if isNormal {
                return axPostSnap.allowsNormalWindow(win, alreadyShared: engines[win.windowID] != nil)
            }
            if win.windowLayer > 0 && win.windowLayer < Self.maxCapturablePopoverLayer {
                return Self.isCapturablePopoverFrame(win.frame)
            }
            return false
        }

        let normalWindowsByBundle = Dictionary(grouping: appWindows.filter { isNormalAppWindow($0) }) { win in
            resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle)
                ?? (win.owningApplication?.bundleIdentifier ?? "")
        }
        for existingBid in Array(primaryWindowByBundle.keys) {
            if (normalWindowsByBundle[existingBid] ?? []).isEmpty {
                primaryWindowByBundle.removeValue(forKey: existingBid)
            }
        }
        for (bid, candidates) in normalWindowsByBundle where !bid.isEmpty {
            if let curPrimaryID = primaryWindowByBundle[bid],
               let curWin = candidates.first(where: { $0.windowID == curPrimaryID }) {
                if !isMainBundleProcessWindow(curWin, canonicalBundleID: bid),
                   candidates.contains(where: { isMainBundleProcessWindow($0, canonicalBundleID: bid) }),
                   let promoted = pickPreferredPrimaryWindow(candidates: candidates, canonicalBundleID: bid) {
                    primaryWindowByBundle[bid] = promoted.windowID
                }
            } else if let elected = pickPreferredPrimaryWindow(candidates: candidates, canonicalBundleID: bid) {
                primaryWindowByBundle[bid] = elected.windowID
            }
        }

        let currentIDs = Set(appWindows.map(\.windowID))
        let trackedIDs = Set(engines.keys).subtracting([Self.fullDesktopWindowID])

        // A closed popup must not hold the sync pass while ScreenCaptureKit stops it.
        for id in trackedIDs.subtracting(currentIDs) {
            if let engine = removeEngine(id) {
                releaseRetired(engine, id: id)
            }
            popoverEngines.remove(id)
            windowIconStates.removeValue(forKey: id)
        }
        windowIconStates = windowIconStates.filter { currentIDs.contains($0.key) }

        let prevSizesByID: [UInt32: CGSize] = Dictionary(uniqueKeysWithValues: lastAppWindows.map { ($0.windowID, $0.frame.size) })
        for win in appWindows where !isNormalAppWindow(win) && trackedIDs.contains(win.windowID) {
            if let prevSize = prevSizesByID[win.windowID],
               (abs(win.frame.width - prevSize.width) > 2 || abs(win.frame.height - prevSize.height) > 2) {
                windowCroppedSizes.removeValue(forKey: win.windowID)
                windowContentInsets.removeValue(forKey: win.windowID)
                onWindowContentInset?(win.windowID, .zero, nil)
            }
        }

        await refreshHelperWindowIcons(for: appWindows, pidToSharedBundle: pidToSharedBundle)
        await refreshHelperWindowTitles(for: appWindows)
        guard gen == syncGeneration, !sharedBundleIDs.isEmpty else { return }
        await resolveWindowFollow(in: appWindows, pidMap: pidToSharedBundle, ax: axPostSnap)
        guard gen == syncGeneration, !sharedBundleIDs.isEmpty else { return }

        lastAppWindows = appWindows
        // Publish topology BEFORE starting new engines so the Client knows each window's `kind` (floating popover vs
        // normal window), live Dock icon, original title, and relative offset `(rel_x, rel_y)` before its first video frame arrives.
        publishTopology(from: appWindows, pidToSharedBundle: pidToSharedBundle, force: forcePublish)

        // 2. Start engines for newly opened windows across all shared apps, and sync size for existing windows
        //    (including floating popovers such as WeChat's search dropdown, which expands dynamically while typing).
        var startedAny = false
        let ordered = appWindows.sorted { $0.windowID == mobileFocusWindowID && $1.windowID != mobileFocusWindowID }
        for win in ordered {
            guard gen == syncGeneration, !Task.isCancelled else { return }
            if trackedIDs.contains(win.windowID) {
                let scaleHint = Self.backingScaleFactor(for: win.frame, virtualDisplayManager: virtualDisplayManager)
                engines[win.windowID]?.updateWindowLogicalSize(win.frame.size, backingScaleHint: scaleHint)
                continue
            }
            let isNormal = isNormalAppWindow(win)
            if isNormal {
                let bid = resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle)
                    ?? (win.owningApplication?.bundleIdentifier ?? "")
                if !bid.isEmpty, primaryWindowByBundle[bid] == nil {
                    primaryWindowByBundle[bid] = win.windowID
                }
            }
            do {
                try await startEngine(for: win, isNormalWindow: isNormal)
                startedAny = true
                let appName = win.owningApplication?.applicationName ?? "App"
                OpenUULogger.shared.info("CAPTURE", "started win=\(win.windowID) app=\(appName) layer=\(win.windowLayer) normal=\(isNormal) frame=\(Int(win.frame.origin.x)),\(Int(win.frame.origin.y)) \(Int(win.frame.width))x\(Int(win.frame.height))")
                onStatus?(OpenUUL10n.f("log.host_window_started", appName, win.title ?? appName))
            } catch is CancellationError {
                return
            } catch {
                OpenUULogger.shared.warn("CAPTURE", "startEngine failed win=\(win.windowID) error=\(error.localizedDescription)")
            }
        }

        // A topology refresh alone is not a decoder reset. New WAN encoders
        // already start with an IDR and the client can request one per surface.
        guard gen == syncGeneration, !Task.isCancelled else { return }
        if forcePublish && networkTier == .lan {
            for (id, engine) in engines where !shouldPauseEncoding(id) {
                engine.requestKeyframe()
            }
        }

        if startedAny || forcePublish {
            publishTopology(from: appWindows, pidToSharedBundle: pidToSharedBundle, force: forcePublish)
        }
    }

    private func publishTopology(from windows: [SCWindow], pidToSharedBundle: [pid_t: String] = [:], force: Bool) {
        let frameByID: [UInt32: CGRect] = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0.frame) })
        if let id = followedWindowID, frameByID[id] == nil { followedWindowID = nil }
        let normalWindowsByBundle = Dictionary(grouping: windows.filter { isNormalAppWindow($0) }) { win in
            resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle)
                ?? (win.owningApplication?.bundleIdentifier ?? "")
        }
        let hasPopover = windows.contains { !isNormalAppWindow($0) }
        let zOrderRank = hasPopover ? currentNormalWindowZOrder() : [:]

        var items: [WindowTopologyItem] = windows.map { win in
            let bid = resolvedSharedBundleID(for: win, pidToSharedBundle: pidToSharedBundle)
                ?? (win.owningApplication?.bundleIdentifier ?? "")
            let appName = win.owningApplication?.applicationName ?? "App"
            let primaryID = primaryWindowByBundle[bid] ?? win.windowID
            let isPopover = !isNormalAppWindow(win)
            let isMain = !isPopover && win.windowID == primaryID
            let shouldFollow = win.windowID == followedWindowID || (!isMain && knownDialogAXWindowIDs.contains(win.windowID))
            let anchorID: UInt32
            if isMain {
                anchorID = 0
            } else if isPopover {
                anchorID = resolvePopoverAnchorID(
                    popover: win,
                    candidates: normalWindowsByBundle[bid] ?? [],
                    fallbackPrimaryID: primaryID,
                    zOrderRank: zOrderRank
                )
            } else {
                anchorID = primaryID
            }
            let anchorFrame = frameByID[anchorID] ?? frameByID[primaryID] ?? win.frame
            let inset = windowContentInsets[win.windowID] ?? .zero
            let size = windowCroppedSizes[win.windowID] ?? win.frame.size
            let relX = isMain ? Float(0) : Float((win.frame.origin.x + inset.x) - anchorFrame.origin.x)
            let relY = isMain ? Float(0) : Float((win.frame.origin.y + inset.y) - anchorFrame.origin.y)
            let iconState = windowIconStates[win.windowID]
            let rawTitle = resolveOriginalTitle(for: win, appName: appName, dockTitle: iconState?.dockTitle)
            let windowIconB64: String? = isPopover ? nil : iconState?.iconB64
            return WindowTopologyItem(
                window_id: win.windowID,
                bundle_id: bid,
                parent_window_id: anchorID,
                // kind 1 tells the phone to offer a return to the source on first appearance.
                kind: isPopover ? 2 : (shouldFollow ? 1 : 0),
                rel_x: relX,
                rel_y: relY,
                width: Float(size.width),
                height: Float(size.height),
                title: rawTitle,
                icon_png_b64: windowIconB64
            )
        }

        if isSharingFullDesktop {
            let hostName = Host.current().localizedName ?? "Mac"
            items.append(
                WindowTopologyItem(
                    window_id: Self.fullDesktopWindowID,
                    bundle_id: Self.fullDesktopBundleID,
                    parent_window_id: 0,
                    kind: 0,
                    rel_x: 0,
                    rel_y: 0,
                    width: Float(fullDesktopSize.width),
                    height: Float(fullDesktopSize.height),
                    title: OpenUUL10n.f("device.remote_desktop_title", hostName),
                    icon_png_b64: nil
                )
            )
        }

        items.sort { $0.window_id < $1.window_id }

        if force || items != lastTopology {
            lastTopology = items
            onTopologyChanged?(items)
        }
    }

    private func isHelperOrDistinctIconWindow(_ win: SCWindow, canonicalBundleID: String, primaryPID: pid_t) -> Bool {
        guard isNormalAppWindow(win) else { return false }
        let rawBid = win.owningApplication?.bundleIdentifier ?? ""
        let winPID = win.owningApplication?.processID ?? 0
        if !rawBid.isEmpty && rawBid != canonicalBundleID {
            return true
        }
        if rawBid.localizedCaseInsensitiveContains("AppEx") {
            return true
        }
        if winPID != 0 && primaryPID != 0 && winPID != primaryPID {
            return true
        }
        return false
    }

    private func refreshHelperWindowIcons(for windows: [SCWindow], pidToSharedBundle: [pid_t: String]) async {
        // Live Dock icon extraction omitted in DingPin host; window metadata uses NSRunningApplication/AppKit fallback.
        _ = windows
        _ = pidToSharedBundle
    }

    private nonisolated static func performOffScreenAndSpaceRescue(
        axPreSnap: OpenAXSnapshot,
        cgsPreSnap: CGAllSpacesSnapshot,
        visibleIDs: Set<UInt32>,
        minimizedIDs: Set<UInt32>,
        suppressedIDs: Set<UInt32>,
        knownOpenAXWindowIDs: Set<UInt32>,
        knownOffSpaceCGWindowIDs: Set<UInt32>,
        primaryWindowByBundle: [String: UInt32],
        physicalBounds: [CGRect],
        mainBounds: CGRect
    ) -> (rescuedOrSurfacedAny: Bool, pidsToActivate: [pid_t], logMessages: [String]) {
        var rescuedOrSurfacedAny = false
        var pidsToActivate: [pid_t] = []
        var logs: [String] = []
        var cascadeIdx = 0

        var rescueItems = axPreSnap.items
        for cand in cgsPreSnap.offScreenActiveSpaceCandidates where !axPreSnap.openIDs.contains(cand.windowID) && !minimizedIDs.contains(cand.windowID) {
            if let el = AXWindowLookup.find(pid: cand.pid, windowID: cand.windowID, frame: cand.frame) {
                rescueItems.append(OpenAXWindowItem(
                    windowID: cand.windowID,
                    pid: cand.pid,
                    bundleID: cand.bundleID,
                    sendableElement: SendableAXElement(element: el),
                    frame: cand.frame,
                    isStandardWindow: AXWindowLookup.isStandardOrDialogWindow(el)
                ))
            }
        }

        for item in rescueItems where !suppressedIDs.contains(item.windowID) {
            let winArea = max(1.0, item.frame.width * item.frame.height)
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
            let isOnPhysical = physicalBounds.contains { disp in
                if disp.contains(center) { return true }
                let inter = disp.intersection(item.frame)
                guard !inter.isNull && !inter.isEmpty else { return false }
                return (inter.width * inter.height) / winArea >= 0.25
            }

            if !isOnPhysical {
                let anchorDisp: CGRect = {
                    if let primID = primaryWindowByBundle[item.bundleID],
                       let primBounds = AXWindowLookup.cgBounds(of: primID),
                       let matched = physicalBounds.first(where: { $0.contains(CGPoint(x: primBounds.midX, y: primBounds.midY)) }) {
                        return matched
                    }
                    return physicalBounds.first ?? mainBounds
                }()
                let safeArea = CGRect(
                    x: anchorDisp.minX + 24,
                    y: anchorDisp.minY + 44,
                    width: max(200, anchorDisp.width - 48),
                    height: max(160, anchorDisp.height - 68)
                )
                var targetSize = item.frame.size
                if targetSize.width > safeArea.width || targetSize.height > safeArea.height {
                    targetSize = CGSize(
                        width: min(targetSize.width, safeArea.width),
                        height: min(targetSize.height, safeArea.height)
                    )
                    AXWindowLookup.setSize(item.element, targetSize)
                    if let updated = AXWindowLookup.frame(of: item.element)?.size {
                        targetSize = updated
                    }
                }
                let cascade = CGFloat(cascadeIdx % 8) * 28
                cascadeIdx += 1
                let targetOrigin = CGPoint(
                    x: min(max(safeArea.minX + 60 + cascade, safeArea.minX), max(safeArea.minX, safeArea.maxX - targetSize.width)),
                    y: min(max(safeArea.minY + 40 + cascade, safeArea.minY), max(safeArea.minY, safeArea.maxY - targetSize.height))
                )
                AXWindowLookup.setPosition(item.element, targetOrigin)
                rescuedOrSurfacedAny = true
                logs.append("rescued off-screen window win=\(item.windowID) pid=\(item.pid) from=\(Int(item.frame.minX)),\(Int(item.frame.minY)) to=\(Int(targetOrigin.x)),\(Int(targetOrigin.y))")
            } else if !visibleIDs.contains(item.windowID) && !knownOpenAXWindowIDs.contains(item.windowID) {
                AXWindowLookup.activateProcessIPC(item.pid)
                pidsToActivate.append(item.pid)
                AXWindowLookup.raise(item.element)
                rescuedOrSurfacedAny = true
                logs.append("surfaced cross-space window win=\(item.windowID) pid=\(item.pid)")
            }
        }

        for cand in cgsPreSnap.offSpaceCandidates where !cand.isFullScreenSpaceOnly &&
            !suppressedIDs.contains(cand.windowID) &&
            !knownOffSpaceCGWindowIDs.contains(cand.windowID) &&
            !axPreSnap.openIDs.contains(cand.windowID) {
            AXWindowLookup.activateProcessIPC(cand.pid)
            pidsToActivate.append(cand.pid)
            if let el = AXWindowLookup.find(pid: cand.pid, windowID: cand.windowID, frame: cand.frame) {
                AXWindowLookup.raise(el)
            }
            rescuedOrSurfacedAny = true
            logs.append("surfaced CGS off-space window win=\(cand.windowID) pid=\(cand.pid)")
        }

        return (rescuedOrSurfacedAny, pidsToActivate, logs)
    }

    private func refreshHelperWindowTitles(for windows: [SCWindow]) async {
        let activeIDs = Set(windows.map(\.windowID))
        cachedAXHelperTitles = cachedAXHelperTitles.filter { activeIDs.contains($0.key) }

        var queries: [(windowID: UInt32, pid: pid_t, frame: CGRect)] = []
        for win in windows {
            let scTitle = (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dockTitle = windowIconStates[win.windowID]?.dockTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let lower = scTitle.lowercased()
            let needsAX = lower.isEmpty || lower == "wechatappex" || lower == "wechatappex helper"
            let dockLower = dockTitle.lowercased()
            let hasDock = !(dockLower.isEmpty || dockLower == "wechatappex" || dockLower == "wechatappex helper")
            guard needsAX, !hasDock, let pid = win.owningApplication?.processID else { continue }
            queries.append((win.windowID, pid, win.frame))
        }
        guard !queries.isEmpty else { return }

        let resolved = await Task.detached(priority: .utility) { () -> [UInt32: String] in
            var result: [UInt32: String] = [:]
            for q in queries {
                if let axWin = AXWindowLookup.find(pid: q.pid, windowID: q.windowID, frame: q.frame) {
                    var ref: CFTypeRef?
                    if AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &ref) == .success,
                       let axTitle = (ref as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                        let axLower = axTitle.lowercased()
                        if !axLower.isEmpty && axLower != "wechatappex" && axLower != "wechatappex helper" {
                            result[q.windowID] = axTitle
                        }
                    }
                }
            }
            return result
        }.value

        for (wid, title) in resolved {
            cachedAXHelperTitles[wid] = title
        }
    }

    private func resolveOriginalTitle(for win: SCWindow, appName: String, dockTitle: String?) -> String {
        let scTitle = (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isGenericHelperTitle: (String) -> Bool = { s in
            let lower = s.lowercased()
            return lower.isEmpty || lower == "wechatappex" || lower == "wechatappex helper"
        }

        if !isGenericHelperTitle(scTitle) {
            return scTitle
        }
        if let dt = dockTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !isGenericHelperTitle(dt) {
            return dt
        }
        if let cached = cachedAXHelperTitles[win.windowID], !isGenericHelperTitle(cached) {
            return cached
        }
        if let pid = win.owningApplication?.processID,
           let locName = NSRunningApplication(processIdentifier: pid)?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !isGenericHelperTitle(locName) {
            return locName
        }
        return !scTitle.isEmpty ? scTitle : (appName.isEmpty ? OpenUUL10n.t("device.remote_window") : appName)
    }

    private func currentNormalWindowZOrder() -> [UInt32: Int] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var rank: [UInt32: Int] = [:]
        for (idx, info) in list.enumerated() {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer >= 0 && layer <= 25,
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else {
                continue
            }
            rank[wid] = idx
        }
        return rank
    }

    private func resolvePopoverAnchorID(
        popover: SCWindow,
        candidates: [SCWindow],
        fallbackPrimaryID: UInt32,
        zOrderRank: [UInt32: Int]
    ) -> UInt32 {
        guard !candidates.isEmpty else { return fallbackPrimaryID }
        let popOrigin = popover.frame.origin
        let popCenter = CGPoint(x: popover.frame.midX, y: popover.frame.midY)

        // 1. Prefer the exact normal window the user most recently clicked/right-clicked,
        //    as long as the popover spawned within or near its bounds.
        if lastInteractedWindowID != 0,
           let interacted = candidates.first(where: { $0.windowID == lastInteractedWindowID }) {
            let expanded = interacted.frame.insetBy(dx: -140, dy: -140)
            if expanded.contains(popOrigin) || expanded.contains(popCenter) {
                return interacted.windowID
            }
        }

        // 2. Otherwise pick the frontmost (lowest zOrderRank) normal window containing the popover.
        let sortedByZ = candidates.sorted { (zOrderRank[$0.windowID] ?? Int.max) < (zOrderRank[$1.windowID] ?? Int.max) }
        if let containing = sortedByZ.first(where: {
            let expanded = $0.frame.insetBy(dx: -80, dy: -80)
            return expanded.contains(popOrigin) || expanded.contains(popCenter)
        }) {
            return containing.windowID
        }

        // 3. Fallback to lastInteractedWindowID if still open, else primary window.
        if lastInteractedWindowID != 0, candidates.contains(where: { $0.windowID == lastInteractedWindowID }) {
            return lastInteractedWindowID
        }
        return fallbackPrimaryID
    }
}
