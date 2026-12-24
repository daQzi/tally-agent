import TallySharedUI
import AppKit
import Carbon
import CoreGraphics
import Darwin
import DingPinCore
import Foundation
import IOKit.pwr_mgt
import SwiftUI

@Observable
@MainActor
private final class PrivacyCurtainHUDState {
    var isHintVisible: Bool = true
    var escapePressCount: Int = 0
}

private final class PrivacyCurtainOverlayWindow: NSWindow {
    var onEscapePressed: (() -> Void)?
    var onUserActivity: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscapePressed?()
        } else {
            onUserActivity?()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        onUserActivity?()
    }

    override func mouseDown(with event: NSEvent) {
        onUserActivity?()
        super.mouseDown(with: event)
    }
}

private struct PrivacyCurtainOverlayView: View {
    @Bindable var hudState: PrivacyCurtainHUDState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onUserActivity: () -> Void
    let onExit: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
                .ignoresSafeArea()
                .onContinuousHover { phase in
                    switch phase {
                    case .active:
                        onUserActivity()
                    case .ended:
                        break
                    }
                }
                .onTapGesture {
                    onUserActivity()
                }

            if hudState.isHintVisible {
                HStack(spacing: 12) {
                    Circle()
                        .fill(Color(red: 0.188, green: 0.820, blue: 0.345))
                        .frame(width: 7, height: 7)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("纯黑防窥中")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.961, green: 0.961, blue: 0.969))
                        Text(
                            hudState.escapePressCount > 0
                                ? "再按 \(max(1, 3 - hudState.escapePressCount)) 次 Esc 立即解除防窥"
                                : "连按 3 次 Esc、按 ⌃⌥Esc 或点击右侧按钮即可退出"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.596, green: 0.627, blue: 0.698))
                    }

                    Button("解除防窥", action: onExit)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.961, green: 0.961, blue: 0.969))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5))
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(white: 0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                .padding(.bottom, 36)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hudState.isHintVisible)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: hudState.escapePressCount)
    }
}

/// Manages Mac physical pure-black anti-peeping curtain without interrupting offscreen virtual stage capture.
/// Always provides 4 independent fail-safe local escape paths (no Accessibility permission required):
/// 1. Interactive overlay exit pill revealed when hovering/moving mouse or pressing keys (`解除防窥`)
/// 2. Triple-press `Esc` within 2s (via overlay window, local `NSEvent` monitor, global `NSEvent` monitor, and optional tap)
/// 3. Carbon global hotkeys `⌃⌥Esc` and `⌃⌥⌘Esc` (`RegisterEventHotKey`)
/// 4. Physical brightness increase (`F2`) watchdog when optional hardware dimming is requested
@MainActor
public final class MacPrivacyCurtainManager {
    private static let hotKeySignature: OSType = 0x44504354 // 'DPCT'

    private final class TapSharedState: @unchecked Sendable {
        private let lock = NSLock()
        private var tap: CFMachPort?
        private var source: CFRunLoopSource?
        private var enabled: Bool = false
        private var emergencyHandler: (@Sendable () -> Void)?
        private var tripleEscTracker = PrivacyCurtainTripleEscTracker()

        var isEnabled: Bool {
            lock.withLock { enabled }
        }

        func install(
            tap: CFMachPort,
            source: CFRunLoopSource,
            onEmergencyEscape: @escaping @Sendable () -> Void
        ) {
            lock.withLock {
                self.tap = tap
                self.source = source
                self.enabled = true
                self.emergencyHandler = onEmergencyEscape
                self.tripleEscTracker.reset()
            }
        }

        func currentTapIfEnabled() -> CFMachPort? {
            lock.withLock { enabled ? tap : nil }
        }

        func recordEscapePressAndCheckTrigger() -> Bool {
            let now = ProcessInfo.processInfo.systemUptime
            let (triggered, handler) = lock.withLock { () -> (Bool, (@Sendable () -> Void)?) in
                guard enabled else { return (false, nil) }
                let hit = tripleEscTracker.recordEscapePress(at: now).triggered
                return (hit, hit ? emergencyHandler : nil)
            }
            if triggered {
                handler?()
            }
            return triggered
        }

        func triggerEmergencyEscape() {
            let handler = lock.withLock { () -> (@Sendable () -> Void)? in
                guard enabled else { return nil }
                return emergencyHandler
            }
            handler?()
        }

        func teardown() {
            let (oldTap, oldSource) = lock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
                let t = tap
                let s = source
                tap = nil
                source = nil
                enabled = false
                emergencyHandler = nil
                tripleEscTracker.reset()
                return (t, s)
            }
            if let oldTap {
                CGEvent.tapEnable(tap: oldTap, enable: false)
                CFMachPortInvalidate(oldTap)
            }
            if let oldSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource, .commonModes)
            }
        }
    }

    private final class SystemResourceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var savedBrightness: [CGDirectDisplayID: Float] = [:]
        private var sleepAssertionID: IOPMAssertionID = 0
        private var hasSleepAssertion: Bool = false

        func recordOriginalBrightnessIfAbsent(_ value: Float, for displayID: CGDirectDisplayID) {
            lock.withLock {
                if savedBrightness[displayID] == nil {
                    savedBrightness[displayID] = value
                }
            }
        }

        func takeSavedBrightnessSnapshot() -> [CGDirectDisplayID: Float] {
            lock.withLock {
                let snap = savedBrightness
                savedBrightness.removeAll()
                return snap
            }
        }

        func readSavedDisplayIDs() -> Set<CGDirectDisplayID> {
            lock.withLock { Set(savedBrightness.keys) }
        }

        func acquireSleepAssertion() {
            lock.withLock {
                guard !hasSleepAssertion else { return }
                var id: IOPMAssertionID = 0
                let result = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Tally Remote Single-App Privacy Session" as CFString,
                    &id
                )
                if result == kIOReturnSuccess {
                    sleepAssertionID = id
                    hasSleepAssertion = true
                }
            }
        }

        func releaseSleepAssertion() {
            let idToRelease = lock.withLock { () -> IOPMAssertionID? in
                guard hasSleepAssertion else { return nil }
                hasSleepAssertion = false
                let id = sleepAssertionID
                sleepAssertionID = 0
                return id
            }
            if let idToRelease {
                IOPMAssertionRelease(idToRelease)
            }
        }
    }

    private final class DisplayServicesBridge: @unchecked Sendable {
        static let shared = DisplayServicesBridge()

        typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

        private let handle: UnsafeMutableRawPointer?
        private let getFn: GetBrightnessFn?
        private let setFn: SetBrightnessFn?

        private init() {
            let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
            let h = dlopen(path, RTLD_LAZY)
            self.handle = h
            if let h,
               let getSym = dlsym(h, "DisplayServicesGetBrightness"),
               let setSym = dlsym(h, "DisplayServicesSetBrightness") {
                self.getFn = unsafeBitCast(getSym, to: GetBrightnessFn.self)
                self.setFn = unsafeBitCast(setSym, to: SetBrightnessFn.self)
            } else {
                self.getFn = nil
                self.setFn = nil
            }
        }

        func getBrightness(displayID: CGDirectDisplayID) -> Float? {
            guard let getFn else { return nil }
            var val: Float = -1
            let rc = getFn(displayID, &val)
            guard rc == 0, val >= 0.0, val <= 1.0 else { return nil }
            return val
        }

        @discardableResult
        func setBrightness(_ value: Float, displayID: CGDirectDisplayID) -> Bool {
            guard let setFn else { return false }
            let clamped = min(max(value, 0.0), 1.0)
            return setFn(displayID, clamped) == 0
        }
    }

    private final class LoginLockBridge: @unchecked Sendable {
        static let shared = LoginLockBridge()
        typealias LockImmediateFn = @convention(c) () -> Int32

        private let handle: UnsafeMutableRawPointer?
        private let lockFn: LockImmediateFn?

        private init() {
            let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
            let h = dlopen(path, RTLD_LAZY)
            self.handle = h
            if let h, let sym = dlsym(h, "SACLockScreenImmediate") {
                self.lockFn = unsafeBitCast(sym, to: LockImmediateFn.self)
            } else {
                self.lockFn = nil
            }
        }

        func lockImmediatelyOrSleepDisplay() {
            if let lockFn, lockFn() == 0 {
                return
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            proc.arguments = ["displaysleepnow"]
            try? proc.run()
        }
    }

    public private(set) var isActive: Bool = false
    public private(set) var lockOnDisconnect: Bool = true
    public var onStateChanged: ((_ active: Bool, _ message: String) -> Void)?

    private var excludedVirtualDisplayID: CGDirectDisplayID?
    private var dimBuiltInBacklightEnabled: Bool = false
    private var blockLocalInputEnabled: Bool = false
    private var overlayWindows: [PrivacyCurtainOverlayWindow] = []
    private let hudState = PrivacyCurtainHUDState()
    private var tripleEscTracker = PrivacyCurtainTripleEscTracker()
    private var hintHideTask: Task<Void, Never>?
    private var lastActivityBumpAt: TimeInterval = 0
    private var backlightWatchdogTask: Task<Void, Never>?
    private var backlightBoostedForHint: Bool = false

    nonisolated(unsafe) private var screenChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var localEventMonitor: Any?
    nonisolated(unsafe) private var globalEventMonitor: Any?
    nonisolated(unsafe) private var escapeHotKeyRefs: [EventHotKeyRef] = []
    nonisolated(unsafe) private var escapeEventHandlerRef: EventHandlerRef?

    private let tapState = TapSharedState()
    private let resourceBox = SystemResourceBox()

    public init() {}

    deinit {
        for ref in escapeHotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        escapeHotKeyRefs.removeAll()
        if let handler = escapeEventHandlerRef {
            RemoveEventHandler(handler)
            escapeEventHandlerRef = nil
        }
        if let local = localEventMonitor {
            NSEvent.removeMonitor(local)
            localEventMonitor = nil
        }
        if let global = globalEventMonitor {
            NSEvent.removeMonitor(global)
            globalEventMonitor = nil
        }
        tapState.teardown()
        resourceBox.releaseSleepAssertion()
        let saved = resourceBox.takeSavedBrightnessSnapshot()
        for (displayID, original) in saved {
            let restored = original <= 0.01 ? Float(0.35) : original
            _ = DisplayServicesBridge.shared.setBrightness(restored, displayID: displayID)
        }
    }

    @discardableResult
    public func enable(
        excludingVirtualDisplayID: CGDirectDisplayID?,
        lockOnDisconnect: Bool,
        dimBuiltInBacklight: Bool = false,
        blockLocalInput: Bool = false
    ) -> (ok: Bool, message: String) {
        self.excludedVirtualDisplayID = excludingVirtualDisplayID
        self.lockOnDisconnect = lockOnDisconnect
        self.dimBuiltInBacklightEnabled = dimBuiltInBacklight
        self.blockLocalInputEnabled = blockLocalInput
        self.tripleEscTracker.reset()
        self.hudState.escapePressCount = 0

        rebuildPhysicalOverlaysAndOptionalBacklight()
        installCarbonEscapeHotKeysIfNeeded()
        installEventMonitorsIfNeeded()

        var tapReady = false
        if blockLocalInput {
            tapReady = installLocalInputBlockerIfNeeded()
        } else {
            tapState.teardown()
        }

        if dimBuiltInBacklight {
            startBacklightWatchdog()
        } else {
            stopBacklightWatchdog()
        }

        resourceBox.acquireSleepAssertion()
        registerScreenObserverIfNeeded()
        isActive = true
        revealHintTemporarily(force: true)

        let msg: String
        if overlayWindows.isEmpty {
            msg = "已开启防窥状态（未检测到需遮罩的物理显示器 · 连按 3 次 Esc 或按 ⌃⌥Esc 可退出）"
        } else {
            msg = "已开启 Mac 纯黑熄屏防窥（已遮罩 \(overlayWindows.count) 块物理屏 · 连按 3 次 Esc、按 ⌃⌥Esc 或动鼠标点「解除防窥」退出）"
        }

        DiagnosticLogger.ui.info("MacPrivacyCurtain enabled overlays=\(self.overlayWindows.count) dim=\(dimBuiltInBacklight) tap=\(tapReady) lockOnDisconnect=\(lockOnDisconnect)")
        onStateChanged?(true, msg)
        return (true, msg)
    }

    public func updateExcludedVirtualDisplay(_ displayID: CGDirectDisplayID?) {
        excludedVirtualDisplayID = displayID
        guard isActive else { return }
        rebuildPhysicalOverlaysAndOptionalBacklight()
    }

    public func disable(reason: MacPrivacyDisableReason) {
        let wasActive = isActive
        let shouldLock = MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: wasActive,
            lockOnDisconnect: lockOnDisconnect,
            reason: reason
        )

        isActive = false
        hintHideTask?.cancel()
        hintHideTask = nil
        stopBacklightWatchdog()
        removeEventMonitors()
        removeCarbonEscapeHotKeys()
        tapState.teardown()
        unregisterScreenObserver()
        closeAllOverlayWindows()
        restoreBuiltInBrightness()
        resourceBox.releaseSleepAssertion()
        tripleEscTracker.reset()
        hudState.escapePressCount = 0
        hudState.isHintVisible = false
        backlightBoostedForHint = false

        guard wasActive else { return }

        let msg: String
        switch reason {
        case .explicitToggleOff:
            msg = "已关闭 Mac 纯黑防窥，恢复正常显示"
        case .disconnectTimeout:
            msg = shouldLock ? "远控超时断开：已解除幕布并锁定 Mac" : "远控超时断开：已解除 Mac 纯黑防窥"
        case .companionStopped, .appShutdown:
            msg = "远控服务已停止，已关闭 Mac 纯黑防窥"
        case .emergencyEscape:
            msg = "已本地解除 Mac 纯黑防窥"
        }

        DiagnosticLogger.ui.info("MacPrivacyCurtain disabled reason=\(String(describing: reason)) shouldLock=\(shouldLock)")
        onStateChanged?(false, msg)

        if shouldLock {
            LoginLockBridge.shared.lockImmediatelyOrSleepDisplay()
        }
    }

    // MARK: - Overlay Windows & Optional Backlight

    private func rebuildPhysicalOverlaysAndOptionalBacklight() {
        closeAllOverlayWindows()

        var nextWindows: [PrivacyCurtainOverlayWindow] = []
        for screen in NSScreen.screens {
            guard let displayNum = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(displayNum.uint32Value)
            let vendorID = CGDisplayVendorNumber(displayID)
            guard MacPrivacyCurtainPolicy.shouldCoverDisplay(
                displayID: displayID,
                vendorID: vendorID,
                excludedVirtualDisplayID: excludedVirtualDisplayID
            ) else {
                continue
            }

            if dimBuiltInBacklightEnabled && CGDisplayIsBuiltin(displayID) != 0 {
                if let currentBrightness = DisplayServicesBridge.shared.getBrightness(displayID: displayID) {
                    resourceBox.recordOriginalBrightnessIfAbsent(currentBrightness, for: displayID)
                }
                _ = DisplayServicesBridge.shared.setBrightness(0.0, displayID: displayID)
            }

            let window = PrivacyCurtainOverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.setFrame(screen.frame, display: true)
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.sharingType = .none
            window.ignoresMouseEvents = false
            window.isReleasedWhenClosed = false
            window.onEscapePressed = { [weak self] in
                self?.handleEscapeKeyPressed()
            }
            window.onUserActivity = { [weak self] in
                self?.revealHintTemporarily()
            }

            let rootView = PrivacyCurtainOverlayView(
                hudState: hudState,
                onUserActivity: { [weak self] in
                    self?.revealHintTemporarily()
                },
                onExit: { [weak self] in
                    self?.disable(reason: .emergencyEscape)
                }
            )
            let hosting = FirstMouseHostingView(rootView: rootView, sizingOptions: [])
            hosting.frame = NSRect(origin: .zero, size: screen.frame.size)
            window.contentView = hosting
            window.orderFrontRegardless()
            nextWindows.append(window)
        }

        if let firstWin = nextWindows.first {
            NSApp.activate(ignoringOtherApps: true)
            firstWin.makeKeyAndOrderFront(nil)
        }
        overlayWindows = nextWindows
    }

    private func closeAllOverlayWindows() {
        for win in overlayWindows {
            win.onEscapePressed = nil
            win.onUserActivity = nil
            win.orderOut(nil)
            win.contentView = nil
            win.close()
        }
        overlayWindows.removeAll()
    }

    private func restoreBuiltInBrightness() {
        let saved = resourceBox.takeSavedBrightnessSnapshot()
        for (displayID, original) in saved {
            let safeLevel = original <= 0.01 ? Float(0.35) : original
            _ = DisplayServicesBridge.shared.setBrightness(safeLevel, displayID: displayID)
        }
    }

    // MARK: - Interactive Exit Pill & Triple-Esc Tracker

    private func handleEscapeKeyPressed() {
        guard isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let result = tripleEscTracker.recordEscapePress(at: now)
        if result.triggered {
            disable(reason: .emergencyEscape)
        } else {
            hudState.escapePressCount = result.countInWindow
            revealHintTemporarily(force: true)
        }
    }

    private func revealHintTemporarily(force: Bool = false) {
        guard isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force && hudState.isHintVisible && (now - lastActivityBumpAt) < 0.25 {
            return
        }
        lastActivityBumpAt = now
        if !hudState.isHintVisible {
            hudState.isHintVisible = true
        }

        if dimBuiltInBacklightEnabled && !backlightBoostedForHint {
            backlightBoostedForHint = true
            for displayID in resourceBox.readSavedDisplayIDs() {
                _ = DisplayServicesBridge.shared.setBrightness(0.16, displayID: displayID)
            }
        }

        hintHideTask?.cancel()
        hintHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.hudState.isHintVisible = false
            self.hudState.escapePressCount = 0
            if self.dimBuiltInBacklightEnabled && self.backlightBoostedForHint {
                self.backlightBoostedForHint = false
                for displayID in self.resourceBox.readSavedDisplayIDs() {
                    _ = DisplayServicesBridge.shared.setBrightness(0.0, displayID: displayID)
                }
            }
        }
    }

    // MARK: - Escape Channel 2: Carbon Global Hotkeys (Zero Permissions)

    private func installCarbonEscapeHotKeysIfNeeded() {
        removeCarbonEscapeHotKeys()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard paramStatus == noErr else { return OSStatus(eventNotHandledErr) }
                guard hotKeyID.signature == MacPrivacyCurtainManager.hotKeySignature,
                      hotKeyID.id == 1 || hotKeyID.id == 2
                else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<MacPrivacyCurtainManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor [weak manager] in
                    manager?.disable(reason: .emergencyEscape)
                }
                return noErr
            },
            1,
            &eventSpec,
            userData,
            &escapeEventHandlerRef
        )
        if installStatus != noErr {
            DiagnosticLogger.ui.warning("MacPrivacyCurtain InstallEventHandler failed OSStatus=\(installStatus)")
        }

        let specs: [(id: UInt32, mods: UInt32)] = [
            (1, UInt32(controlKey | optionKey)),             // ⌃⌥Esc (reliable & conflict-free)
            (2, UInt32(controlKey | optionKey | cmdKey))     // ⌃⌥⌘Esc (legacy fallback)
        ]
        for spec in specs {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: Self.hotKeySignature, id: spec.id)
            let status = RegisterEventHotKey(UInt32(kVK_Escape), spec.mods, hkID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                escapeHotKeyRefs.append(ref)
            }
        }
    }

    private func removeCarbonEscapeHotKeys() {
        for ref in escapeHotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        escapeHotKeyRefs.removeAll()
        if let handler = escapeEventHandlerRef {
            RemoveEventHandler(handler)
            escapeEventHandlerRef = nil
        }
    }

    // MARK: - Escape Channel 3: Local + Global NSEvent Monitors (Zero Permissions)

    private func installEventMonitorsIfNeeded() {
        removeEventMonitors()
        let mask: NSEvent.EventTypeMask = [.keyDown, .mouseMoved, .leftMouseDown]

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, self.isActive else { return event }
            if event.type == .keyDown {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if MacPrivacyCurtainPolicy.isEmergencyEscapeChord(
                    keyCode: Int64(event.keyCode),
                    hasControl: flags.contains(.control),
                    hasOption: flags.contains(.option),
                    hasCommand: flags.contains(.command)
                ) {
                    self.disable(reason: .emergencyEscape)
                    return nil
                }
                if event.keyCode == 53 {
                    self.handleEscapeKeyPressed()
                    return nil
                }
            }
            self.revealHintTemporarily()
            return event
        }

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            let isChord: Bool
            let isEsc: Bool
            if eventType == .keyDown {
                let keyCode = Int64(event.keyCode)
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                isChord = MacPrivacyCurtainPolicy.isEmergencyEscapeChord(
                    keyCode: keyCode,
                    hasControl: flags.contains(.control),
                    hasOption: flags.contains(.option),
                    hasCommand: flags.contains(.command)
                )
                isEsc = keyCode == 53
            } else {
                isChord = false
                isEsc = false
            }
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                if isChord {
                    self.disable(reason: .emergencyEscape)
                } else if isEsc {
                    self.handleEscapeKeyPressed()
                } else {
                    self.revealHintTemporarily()
                }
            }
        }
    }

    private func removeEventMonitors() {
        if let local = localEventMonitor {
            NSEvent.removeMonitor(local)
            localEventMonitor = nil
        }
        if let global = globalEventMonitor {
            NSEvent.removeMonitor(global)
            globalEventMonitor = nil
        }
    }

    // MARK: - Escape Channel 4: Optional Backlight Watchdog (F2 Brighten Exits Curtain)

    private func startBacklightWatchdog() {
        backlightWatchdogTask?.cancel()
        backlightWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.isActive, self.dimBuiltInBacklightEnabled else { break }
                if !self.backlightBoostedForHint {
                    for displayID in self.resourceBox.readSavedDisplayIDs() {
                        if let current = DisplayServicesBridge.shared.getBrightness(displayID: displayID), current > 0.08 {
                            self.disable(reason: .emergencyEscape)
                            return
                        }
                    }
                }
            }
        }
    }

    private func stopBacklightWatchdog() {
        backlightWatchdogTask?.cancel()
        backlightWatchdogTask = nil
    }

    // MARK: - Optional Local Input Blocking (Safe CGEventTap)

    private func installLocalInputBlockerIfNeeded() -> Bool {
        if tapState.isEnabled {
            return true
        }

        // Deliberately exclude `.flagsChanged`, `.mouseMoved`, and primary clicks so modifier keys
        // never desync and the local user can ALWAYS see and click the exit pill or triple-press Esc.
        let maskTypes: [CGEventType] = [
            .keyDown,
            .keyUp,
            .rightMouseDown,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseUp,
            .rightMouseDragged,
            .otherMouseDragged,
            .scrollWheel
        ]
        var eventMask: CGEventMask = 0
        for type in maskTypes {
            eventMask |= (1 << CGEventMask(type.rawValue))
        }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let state = Unmanaged<TapSharedState>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let activeTap = state.currentTapIfEnabled() {
                    CGEvent.tapEnable(tap: activeTap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            guard state.isEnabled else {
                return Unmanaged.passUnretained(event)
            }

            if MacPrivacyCurtainPolicy.isSyntheticEvent(userData: event.getIntegerValueField(.eventSourceUserData)) {
                return Unmanaged.passUnretained(event)
            }

            if type == .keyDown {
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags
                if MacPrivacyCurtainPolicy.isEmergencyEscapeChord(
                    keyCode: keyCode,
                    hasControl: flags.contains(.maskControl),
                    hasOption: flags.contains(.maskAlternate),
                    hasCommand: flags.contains(.maskCommand)
                ) {
                    state.triggerEmergencyEscape()
                    return nil
                }
                if keyCode == 53 {
                    _ = state.recordEscapePressAndCheckTrigger()
                    return Unmanaged.passUnretained(event)
                }
            }

            return nil
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(tapState).toOpaque()
        ),
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }

        tapState.install(tap: tap, source: source) { [weak self] in
            Task { @MainActor [weak self] in
                self?.disable(reason: .emergencyEscape)
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    // MARK: - Screen Topology Observer

    private func registerScreenObserverIfNeeded() {
        guard screenChangeObserver == nil else { return }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.rebuildPhysicalOverlaysAndOptionalBacklight()
            }
        }
    }

    private func unregisterScreenObserver() {
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            screenChangeObserver = nil
        }
    }
}
