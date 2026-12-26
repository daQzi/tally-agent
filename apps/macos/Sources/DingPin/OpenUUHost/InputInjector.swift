import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import DingPinCore
import Foundation
@preconcurrency import ScreenCaptureKit

/// Injects remote mouse, scroll, keyboard, and Unicode IME text events into the target macOS window.
final class InputInjector: @unchecked Sendable {
    private let keyboardSource = CGEventSource(stateID: .privateState)
    private var targetWindowID: CGWindowID = 0
    private var targetPID: pid_t = 0
    private var fallbackFrame: CGRect = .zero
    private var virtualDisplayID: CGDirectDisplayID = 0
    private var croppedSizes: [CGWindowID: CGSize] = [:]
    private var windowContentInsets: [CGWindowID: CGPoint] = [:]
    private var backdropWindowIDs: Set<CGWindowID> = []
    private let injectQueue = DispatchQueue(label: "app.tally.remote.input", qos: .userInteractive)
    private let inputLock = NSLock()
    private var inputGeneration: UInt64 = 0
    private var pendingFocusProbe: Task<Void, Never>?
    private var bundleIDCache: [pid_t: String] = [:]
    private var lastScrollWarpAt: CFAbsoluteTime = 0
    private var lastScrollWarpPoint: CGPoint?
    private var cachedAXTrusted: Bool = false
    private var cachedAXTrustedAt: CFAbsoluteTime = 0
    private struct ScrollSessionTarget {
        let windowID: CGWindowID
        let pid: pid_t
        let frame: CGRect
        let layer: Int
        let vBounds: CGRect?
        let resolvedAt: CFAbsoluteTime
    }
    private var scrollTargetCache: ScrollSessionTarget?
    private var savedHostCursorPosition: CGPoint?
    private var lastKnownHostCursorPosition: CGPoint?
    private var pendingCursorRestore: DispatchWorkItem?
    private var isRemoteMouseButtonDown: Bool = false
    private var heldMouseButton: CGMouseButton?
    private var pendingLeftClickWindowID: CGWindowID?
    private var pendingFullDesktopLeftClick: Bool = false
    private var heldKeys: [CGKeyCode: pid_t] = [:]
    private var lastMouseDownPostedAt: CFAbsoluteTime = 0
    private var lastMouseEventPoint: CGPoint?
    private var dragPasteboardBaselineCount: Int = 0
    private var dragOutEmittedForCurrentDrag: Bool = false
    private var suppressedCmdWKeyUpWindowID: CGWindowID = 0
    private var lastHoverTime: CFAbsoluteTime = 0
    private var lastCursorKind: String = ""
    private var scrollRemainderX: Double = 0
    private var scrollRemainderY: Double = 0
    private var snappedMouseDownPoint: CGPoint?
    private var enhancedUIBootstrappedPIDs: Set<pid_t> = []
    private let clipboardBarrier = ClipboardSyncBarrier()
    var silentMode: Bool = true
    var hoverCursorSync: Bool = true
    var magneticSnapEnabled: Bool = true
    var macNativeGesturesEnabled: Bool = false
    var onDebugLog: (@Sendable (String) -> Void)?
    var onCursorKindChanged: (@Sendable (String) -> Void)?
    var onWindowResized: (@Sendable (UInt32) -> Void)?
    var onNormalWindowInteracted: (@Sendable (UInt32) -> Void)?
    var onInputActivity: (@Sendable (UInt32) -> Void)?
    var onWindowLeftClickReleased: (@Sendable (_ windowID: UInt32, _ uptime: TimeInterval) -> Void)?
    var onDragOutFilesDetected: (@Sendable ([URL]) -> Void)?
    var onSmartTouchFeedback: (@MainActor @Sendable (_ windowID: UInt32, _ snapped: Bool, _ label: String, _ role: String, _ normX: Float, _ normY: Float, _ imeFocused: Bool, _ isSecure: Bool) -> Void)?

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    private func isAXTrustedCached() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        if cachedAXTrusted && (now - cachedAXTrustedAt) < 2.0 {
            return true
        }
        let trusted = AXIsProcessTrusted()
        cachedAXTrusted = trusted
        cachedAXTrustedAt = now
        return trusted
    }

    func setVirtualDisplayID(_ displayID: CGDirectDisplayID) {
        injectQueue.async { [weak self] in
            guard let self else { return }
            self.virtualDisplayID = displayID
            self.scrollTargetCache = nil
        }
    }

    func setBackdropWindows(_ ids: Set<CGWindowID>) {
        inputLock.withLock { backdropWindowIDs = ids }
    }

    func setContentInset(for windowID: CGWindowID, inset: CGPoint, croppedSize: CGSize?) {
        injectQueue.async { [weak self] in
            self?.windowContentInsets[windowID] = inset
            self?.croppedSizes[windowID] = croppedSize
        }
    }

    func setTargetWindow(_ window: SCWindow?) {
        injectQueue.async { [weak self] in
            guard let self else { return }
            self.scrollTargetCache = nil
            guard let window else {
                self.targetWindowID = 0
                self.targetPID = 0
                self.fallbackFrame = .zero
                return
            }
            self.targetWindowID = window.windowID
            self.targetPID = window.owningApplication?.processID ?? 0
            self.fallbackFrame = window.frame
        }
    }

    /// Dynamically resolve the owning PID, live screen-space frame, and window layer for ANY windowID.
    private func resolveWindowTarget(for windowID: CGWindowID) -> (pid: pid_t, frame: CGRect, layer: Int)? {
        let lookupID = windowID != 0 ? windowID : targetWindowID
        guard lookupID != 0,
              let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], lookupID) as? [[String: Any]],
              let info = infoList.first,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict) else {
            if targetPID != 0 {
                return (targetPID, fallbackFrame, 0)
            }
            return nil
        }
        let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? targetPID
        if ownerPID == 0 { return nil }
        let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        return (pid_t(ownerPID), rect, layer)
    }

    private func activeVirtualDisplayBounds() -> CGRect? {
        guard virtualDisplayID != 0 else { return nil }
        let bounds = CGDisplayBounds(virtualDisplayID)
        guard bounds.width > 0, bounds.height > 0, CGDisplayCopyDisplayMode(virtualDisplayID) != nil else {
            return nil
        }
        return bounds
    }

    private func isPointOnVirtualDisplay(_ point: CGPoint) -> Bool {
        guard let vBounds = activeVirtualDisplayBounds() else { return false }
        return vBounds.contains(point)
    }

    private func captureHostCursorBeforeWarp() {
        pendingCursorRestore?.cancel()
        pendingCursorRestore = nil

        if let cur = CGEvent(source: nil)?.location, !isPointOnVirtualDisplay(cur) {
            lastKnownHostCursorPosition = cur
            if savedHostCursorPosition == nil {
                savedHostCursorPosition = cur
            }
        } else if savedHostCursorPosition == nil {
            let main = CGDisplayBounds(CGMainDisplayID())
            savedHostCursorPosition = lastKnownHostCursorPosition ?? CGPoint(x: main.midX, y: main.midY)
        }
    }

    private func targetAppHasOpenFloatingPopover() -> Bool {
        guard targetPID != 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let backdrops = inputLock.withLock { backdropWindowIDs }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == targetPID else { return false }
            if let id = info[kCGWindowNumber as String] as? UInt32, backdrops.contains(id) { return false }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer > 0 && layer <= 1000 else { return false }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                return false
            }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { return false }
            if layer >= 100 {
                // Native NSMenu context menus (including single-item Copy/Paste ~52x26pt)
                return rect.width >= 42 && rect.height >= 22 && (rect.width >= 50 || rect.height >= 36)
            }
            // Custom app popovers (e.g. WeChat emoji picker / sticker hover preview); exclude tiny idle
            // placeholder overlays (~50x24pt) kept permanently on-screen at layer 3 by WeChat!
            return rect.width >= 84 && rect.height >= 48
        }
    }

    private func scheduleHostCursorRestore(delayMs: Int = 25, forceEvenIfPopoverOpen: Bool = false) {
        guard silentMode || activeVirtualDisplayBounds() != nil else {
            savedHostCursorPosition = nil
            return
        }
        pendingCursorRestore?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingCursorRestore = nil
            guard !self.isRemoteMouseButtonDown, let target = self.savedHostCursorPosition else { return }
            // If a floating popover (e.g. WeChat emoji picker / sticker hover preview) is currently open,
            // do NOT warp the cursor away yet — warping off the virtual display sends `mouseExited` to the
            // popover and prevents or dismisses the sticker hover preview! Re-check until the popover closes.
            if !forceEvenIfPopoverOpen && self.targetAppHasOpenFloatingPopover() {
                self.scheduleHostCursorRestore(delayMs: 350, forceEvenIfPopoverOpen: false)
                return
            }
            self.savedHostCursorPosition = nil
            CGWarpMouseCursorPosition(target)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        pendingCursorRestore = item
        injectQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
    }

    // Drop pending input immediately. Release only keys already pressed, on the same serial queue.
    func releaseRemoteInput() {
        inputLock.withLock { inputGeneration &+= 1 }
        injectQueue.async { [weak self] in
            guard let self else { return }
            self.pendingFocusProbe?.cancel()
            self.releaseMouseOnQueue()
            for (key, pid) in self.heldKeys {
                guard let up = CGEvent(keyboardEventSource: self.keyboardSource, virtualKey: key, keyDown: false) else { continue }
                up.flags = []
                if pid == 0 { up.post(tap: .cghidEventTap) } else { up.postToPid(pid) }
            }
            self.heldKeys.removeAll()
            self.suppressedCmdWKeyUpWindowID = 0
            self.scrollRemainderX = 0
            self.scrollRemainderY = 0
            self.lastScrollWarpPoint = nil
            self.scrollTargetCache = nil
            self.lastHoverTime = 0
        }
    }

    private func releaseMouseOnQueue() {
        pendingLeftClickWindowID = nil
        pendingFullDesktopLeftClick = false
        guard let button = heldMouseButton else { return }
        let type: CGEventType = button == .right ? .rightMouseUp : (button == .center ? .otherMouseUp : .leftMouseUp)
        if let point = lastMouseEventPoint ?? CGEvent(source: nil)?.location {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)?
                .post(tap: .cghidEventTap)
        }
        heldMouseButton = nil
        isRemoteMouseButtonDown = false
        lastMouseEventPoint = nil
        snappedMouseDownPoint = nil
        scheduleHostCursorRestore(forceEvenIfPopoverOpen: true)
    }

    private func postRemoteKey(_ event: CGEvent, code: CGKeyCode, down: Bool, pid: pid_t = 0) {
        let destination = down ? pid : (heldKeys[code] ?? pid)
        heldKeys[code] = down ? destination : nil
        if destination == 0 { event.post(tap: .cghidEventTap) } else { event.postToPid(destination) }
    }

    func beginPendingClipboardSync() -> UInt64 {
        clipboardBarrier.beginSync()
    }

    func endPendingClipboardSync(_ token: UInt64) {
        clipboardBarrier.endSync(token)
    }

    func handleControlEvent(_ msg: ControlEventMessage) {
        let generation = inputLock.withLock { inputGeneration }
        injectQueue.async { [weak self] in
            guard let self, self.inputLock.withLock({ self.inputGeneration == generation }) else { return }
            self.processControlEvent(msg)
        }
    }

    /// Pastes one or more received dropped files into the target window via NSPasteboard + Cmd+V.
    func pasteDroppedFiles(windowID: CGWindowID, fileURLs: [URL]) {
        guard !fileURLs.isEmpty else { return }
        let generation = inputLock.withLock { inputGeneration }
        injectQueue.async { [weak self] in
            guard let self, self.inputLock.withLock({ self.inputGeneration == generation }), AXIsProcessTrusted() else { return }
            guard let resolved = self.resolveWindowTarget(for: windowID) else { return }
            self.targetWindowID = windowID
            self.targetPID = resolved.pid
            self.fallbackFrame = resolved.frame

            let switched = self.bringTargetWindowToFront(
                windowID: windowID,
                rawFrame: resolved.frame,
                windowLayer: resolved.layer,
                clickPoint: nil
            )
            if switched {
                usleep(70_000)
            } else {
                usleep(20_000)
            }

            guard self.inputLock.withLock({ self.inputGeneration == generation }) else { return }
            if let down = CGEvent(keyboardEventSource: self.keyboardSource, virtualKey: 9 /* V */, keyDown: true),
               let up = CGEvent(keyboardEventSource: self.keyboardSource, virtualKey: 9 /* V */, keyDown: false) {
                down.flags = .maskCommand
                up.flags = .maskCommand
                if self.silentMode {
                    down.postToPid(resolved.pid)
                    usleep(12_000)
                    up.postToPid(resolved.pid)
                } else {
                    down.post(tap: .cghidEventTap)
                    usleep(12_000)
                    up.post(tap: .cghidEventTap)
                }
            }
            let names = fileURLs.map(\.lastPathComponent).joined(separator: ", ")
            self.onDebugLog?(OpenUUL10n.f("log.input_pasted_files", names))
        }
    }

    private func processControlEvent(_ msg: ControlEventMessage) {
        let trusted = isAXTrustedCached()
        if !trusted {
            onDebugLog?(OpenUUL10n.t("log.input_no_ax"))
            return
        }

        let effectiveWinID = CGWindowID(msg.window_id ?? targetWindowID)
        if effectiveWinID != targetWindowID || (msg.type == "mouse" && msg.event_type == 1) {
            pendingFocusProbe?.cancel()
        }
        if effectiveWinID == MultiWindowCaptureManager.fullDesktopWindowID {
            scrollTargetCache = nil
            processFullDesktopControlEvent(msg)
            return
        }
        if msg.type != "scroll" {
            scrollTargetCache = nil
        }

        let now = CFAbsoluteTimeGetCurrent()
        let scrollPhase = msg.scroll_phase ?? 0
        let momentumPhase = msg.momentum_phase ?? 0
        let isScrollEvent = msg.type == "scroll"
        var refreshedScrollTarget = false
        let resolved: (pid: pid_t, frame: CGRect, layer: Int)
        var cachedVBounds: CGRect? = nil

        if isScrollEvent,
           scrollPhase != 1,
           let cache = scrollTargetCache,
           cache.windowID == effectiveWinID,
           (now - cache.resolvedAt) < 0.5 {
            resolved = (cache.pid, cache.frame, cache.layer)
            cachedVBounds = cache.vBounds
        } else {
            guard let live = resolveWindowTarget(for: effectiveWinID) else {
                scrollTargetCache = nil
                if msg.type == "mouse" && msg.event_type == 2 { releaseMouseOnQueue() }
                onDebugLog?(OpenUUL10n.f("log.input_window_missing", effectiveWinID))
                return
            }
            resolved = live
            if isScrollEvent {
                cachedVBounds = activeVirtualDisplayBounds()
                scrollTargetCache = ScrollSessionTarget(
                    windowID: effectiveWinID,
                    pid: live.pid,
                    frame: live.frame,
                    layer: live.layer,
                    vBounds: cachedVBounds,
                    resolvedAt: now
                )
                refreshedScrollTarget = true
            }
        }
        self.targetWindowID = effectiveWinID
        self.targetPID = resolved.pid
        self.fallbackFrame = resolved.frame
        if (msg.type == "mouse" && (msg.event_type == 1 || msg.event_type == 2)) ||
            (msg.type == "key" && (msg.is_down ?? false)) ||
            msg.type == "text_commit" {
            let isInteractiveWindow = resolved.layer == 0 ||
                (resolved.layer <= 25 && resolved.frame.width >= 200 && resolved.frame.height >= 180)
            onNormalWindowInteracted?(isInteractiveWindow ? effectiveWinID : 0)
        }
        if msg.type == "mouse" || msg.type == "scroll" || msg.type == "key" || msg.type == "text_commit" {
            onInputActivity?(effectiveWinID)
        }
        let inset = windowContentInsets[effectiveWinID] ?? .zero
        let relative = RemotePointerGeometry.relativePoint(
            x: msg.x ?? 0, y: msg.y ?? 0, normalized: msg.normalized == true,
            size: croppedSizes[effectiveWinID] ?? resolved.frame.size
        )

        switch msg.type {
        case "mouse":
            let relX = relative.x
            let relY = relative.y
            let eventType = msg.event_type ?? 0
            let button = msg.button ?? 0
            let clickCount = Int64(msg.click_count ?? 1)
            let flags = cgFlags(from: msg.modifiers ?? 0)
            injectMouse(
                windowID: effectiveWinID,
                rawFrame: resolved.frame,
                inset: inset,
                windowLayer: resolved.layer,
                relX: relX,
                relY: relY,
                type: eventType,
                button: button,
                clickCount: clickCount,
                flags: flags
            )

        case "scroll":
            let relX = relative.x
            let relY = relative.y
            let isMidScroll = (scrollPhase == 2 || momentumPhase == 1 || momentumPhase == 2) && !refreshedScrollTarget
            let point: CGPoint
            if isMidScroll {
                var rawPoint = CGPoint(
                    x: resolved.frame.origin.x + inset.x + relX,
                    y: resolved.frame.origin.y + inset.y + relY
                )
                if let vBounds = cachedVBounds {
                    let safe = vBounds.insetBy(dx: 2, dy: 2)
                    rawPoint.x = min(max(rawPoint.x, safe.minX), safe.maxX)
                    rawPoint.y = min(max(rawPoint.y, safe.minY), safe.maxY)
                }
                point = rawPoint
            } else {
                let prepared = prepareWindowAndClickPoint(
                    windowID: effectiveWinID,
                    rawFrame: resolved.frame,
                    inset: inset,
                    windowLayer: resolved.layer,
                    relX: relX,
                    relY: relY,
                    allowRelocate: true
                )
                point = prepared.point
            }
            let movedEnough = lastScrollWarpPoint.map { hypot(point.x - $0.x, point.y - $0.y) > 24.0 } ?? true
            if scrollPhase == 1 || lastScrollWarpPoint == nil || movedEnough {
                captureHostCursorBeforeWarp()
                CGWarpMouseCursorPosition(point)
                CGAssociateMouseAndMouseCursorPosition(1)
                lastScrollWarpPoint = point
                lastScrollWarpAt = now
            }
            postPhasedScrollEvent(at: point, msg: msg)
            if scrollPhase == 1 || scrollPhase == 2 || momentumPhase == 1 || momentumPhase == 2 {
                pendingCursorRestore?.cancel()
                pendingCursorRestore = nil
            } else if momentumPhase == 3 {
                scheduleHostCursorRestore(delayMs: 350)
            } else if scrollPhase == 4 {
                scheduleHostCursorRestore(delayMs: 600)
            } else if scrollPhase == 0 && momentumPhase == 0 {
                scheduleHostCursorRestore(delayMs: 350)
            }

        case "key":
            let rawModifiers = msg.modifiers ?? 0
            let rawFlags = cgFlags(from: rawModifiers)
            let keyCode = Self.normalizedInjectedKeyCode(CGKeyCode(msg.key_code ?? 0), flags: rawFlags)
            let flags = CGEventFlags(
                rawValue: RemoteInputModifierPolicy.sanitizedEventFlagsRaw(
                    keyCode: keyCode,
                    modifierMask: rawModifiers
                )
            )
            let isDown = msg.is_down ?? true
            let isRepeat = msg.is_repeat ?? false

            // 1. Explicit "Close Remote Window" button (HoverBar 「关对端窗」 / Dock / mobile tab close -> bit 256):
            //    Close ONLY `effectiveWinID` via its own AX Close button (never blindly sending ⌘W to WeChat's main window).
            if (rawModifiers & 256) != 0 && keyCode == 13 /* W */ {
                if isDown {
                    closeSpecificRemoteWindow(
                        windowID: effectiveWinID,
                        pid: resolved.pid,
                        rawFrame: resolved.frame,
                        windowLayer: resolved.layer
                    )
                }
                return
            }

            // 2. Keyboard `⌘W` (`keyCode == 13`, `.maskCommand` without Ctrl/Opt/Shift):
            //    Posting `⌘W` via `postToPid` while an app is inactive (`keyWindow == nil`) or while another window of
            //    the same app is focused causes AppKit/WeChat to route `performClose:` to `mainWindow` (closing WeChat's
            //    main window instead of the image viewer!). Ensure `effectiveWinID` is active & focused first; if a
            //    sibling window still holds focus, close `effectiveWinID` directly via AX Close / Esc instead of `⌘W`.
            let isPlainCmdW = keyCode == 13 /* W */ &&
                flags.contains(.maskCommand) &&
                !flags.contains(.maskShift) &&
                !flags.contains(.maskAlternate) &&
                !flags.contains(.maskControl)
            if isPlainCmdW {
                if !isDown {
                    if suppressedCmdWKeyUpWindowID == effectiveWinID {
                        suppressedCmdWKeyUpWindowID = 0
                        return
                    }
                } else {
                    let hasSibling = AXWindowLookup.hasOtherNormalOnScreenWindow(pid: resolved.pid, excluding: effectiveWinID)
                    if hasSibling && isWeChatFramelessPreviewWindow(windowID: effectiveWinID, pid: resolved.pid, rawFrame: resolved.frame) {
                        suppressedCmdWKeyUpWindowID = effectiveWinID
                        closeSpecificRemoteWindow(
                            windowID: effectiveWinID,
                            pid: resolved.pid,
                            rawFrame: resolved.frame,
                            windowLayer: resolved.layer
                        )
                        return
                    }
                    let focusedOK = activateAndFocusSpecificWindow(
                        windowID: effectiveWinID,
                        pid: resolved.pid,
                        rawFrame: resolved.frame,
                        windowLayer: resolved.layer
                    )
                    if hasSibling && !focusedOK {
                        suppressedCmdWKeyUpWindowID = effectiveWinID
                        closeSpecificRemoteWindow(
                            windowID: effectiveWinID,
                            pid: resolved.pid,
                            rawFrame: resolved.frame,
                            windowLayer: resolved.layer
                        )
                        return
                    }
                }
                if let ev = CGEvent(keyboardEventSource: keyboardSource, virtualKey: keyCode, keyDown: isDown) {
                    ev.flags = flags
                    postRemoteKey(ev, code: keyCode, down: isDown)
                }
                return
            }

            // Wait deterministically for any in-flight ClipboardSync to commit to NSPasteboard on main thread.
            if isDown && keyCode == 9 /* V */ && flags.contains(.maskCommand) {
                _ = clipboardBarrier.waitForPending(timeoutMs: 500)
            }
            if let ev = CGEvent(keyboardEventSource: keyboardSource, virtualKey: keyCode, keyDown: isDown) {
                ev.flags = flags
                if isRepeat {
                    ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
                }
                let isSystemGlobalShortcut =
                    (flags.contains(.maskCommand) && (keyCode == 49 /* Space */ || keyCode == 48 /* Tab */)) ||
                    (flags.contains(.maskControl) && (keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126)) ||
                    (flags.contains(.maskCommand) && flags.contains(.maskShift) && (keyCode == 20 || keyCode == 21 || keyCode == 23))
                let requiresHIDTap =
                    isSystemGlobalShortcut ||
                    (keyCode == 53 && (isRemoteMouseButtonDown || targetAppHasOpenFloatingPopover()))
                if silentMode && !requiresHIDTap {
                    if isDown && !isRepeat {
                        ensureWindowFocusedInsideApp(
                            windowID: effectiveWinID,
                            pid: resolved.pid,
                            rawFrame: resolved.frame,
                            windowLayer: resolved.layer
                        )
                    }
                    postRemoteKey(ev, code: keyCode, down: isDown, pid: targetPID)
                } else {
                    if !isRemoteMouseButtonDown && !isSystemGlobalShortcut {
                        let changed = bringTargetWindowToFront(windowID: effectiveWinID, rawFrame: resolved.frame, windowLayer: resolved.layer, clickPoint: nil)
                        if changed && isDown {
                            usleep(35_000)
                        }
                    }
                    postRemoteKey(ev, code: keyCode, down: isDown)
                }
            }

        case "text_commit":
            guard let text = msg.text, !text.isEmpty else { return }
            onDebugLog?(OpenUUL10n.f("log.input_injected_text", text))
            ensureWindowFocusedInsideApp(
                windowID: effectiveWinID,
                pid: resolved.pid,
                rawFrame: resolved.frame,
                windowLayer: resolved.layer
            )
            injectUnicodeText(text)

        default:
            break
        }
    }

    private func postPhasedScrollEvent(at point: CGPoint, msg: ControlEventMessage) {
        let isContinuous = msg.is_continuous ?? true
        let scrollPhase = msg.scroll_phase ?? 0
        let momentumPhase = msg.momentum_phase ?? 0
        let units: CGScrollEventUnit = isContinuous ? .pixel : .line
        let rawDx = Double(msg.delta_x ?? 0)
        let rawDy = Double(msg.delta_y ?? 0)

        if !isContinuous || scrollPhase == 1 {
            scrollRemainderX = 0
            scrollRemainderY = 0
        }

        let accX = rawDx + scrollRemainderX
        let accY = rawDy + scrollRemainderY
        let sendDx = Int32(accX.rounded(.towardZero))
        let sendDy = Int32(accY.rounded(.towardZero))
        scrollRemainderX = isContinuous ? (accX - Double(sendDx)) : 0
        scrollRemainderY = isContinuous ? (accY - Double(sendDy)) : 0

        if sendDx == 0 && sendDy == 0 && scrollPhase == 0 && momentumPhase == 0 {
            return
        }

        if let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: units,
            wheelCount: 2,
            wheel1: sendDy,
            wheel2: sendDx,
            wheel3: 0
        ) {
            ev.location = point
            if isContinuous {
                ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                if scrollPhase != 0 {
                    ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(scrollPhase))
                }
                if momentumPhase != 0 {
                    ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentumPhase))
                }
            }
            ev.post(tap: .cghidEventTap)
        }
    }

    /// Direct full-screen desktop input injection (mouse, scroll, keyboard, Unicode IME) onto the Host main display.
    private func processFullDesktopControlEvent(_ msg: ControlEventMessage) {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let relative = RemotePointerGeometry.relativePoint(x: msg.x ?? 0, y: msg.y ?? 0, normalized: msg.normalized == true, size: mainBounds.size)
        let flags = cgFlags(from: msg.modifiers ?? 0)
        let desktopWinID: UInt32 = 0xFFFF_FFFF

        switch msg.type {
        case "mouse":
            let type = msg.event_type ?? 0
            guard type != 4 else { return }
            var point = CGPoint(
                x: mainBounds.origin.x + relative.x,
                y: mainBounds.origin.y + relative.y
            )
            let button = msg.button ?? 0
            let clickCount = Int64(msg.click_count ?? 1)
            let cgButton: CGMouseButton = button == 1 ? .right : (button == 2 ? .center : .left)
            if macNativeGesturesEnabled && cgButton == .left && clickCount == 1 {
                if type == 1 {
                    snappedMouseDownPoint = nil
                    if isAXTrustedCached(), let top = topmostWindowAtPoint(point), top.pid > 0 {
                        bootstrapEnhancedUIIfNeeded(pid: top.pid)
                        if let snap = probeMagneticAXControl(at: point, pid: top.pid) {
                            point = snap.center
                            snappedMouseDownPoint = snap.center
                            let nx = Float((snap.center.x - mainBounds.minX) / max(1, mainBounds.width))
                            let ny = Float((snap.center.y - mainBounds.minY) / max(1, mainBounds.height))
                            if let feedback = onSmartTouchFeedback {
                                Task { @MainActor in
                                    feedback(desktopWinID, snap.isCompactSnap, snap.label, snap.role, nx, ny, snap.isTextInput, false)
                                }
                            }
                        }
                    }
                } else if type == 2, let savedSnap = snappedMouseDownPoint {
                    point = savedSnap
                    snappedMouseDownPoint = nil
                }
            }
            let cgType: CGEventType
            switch (type, cgButton) {
            case (0, _): cgType = .mouseMoved
            case (1, .right): cgType = .rightMouseDown
            case (2, .right): cgType = .rightMouseUp
            case (3, .right): cgType = .rightMouseDragged
            case (1, .center): cgType = .otherMouseDown
            case (2, .center): cgType = .otherMouseUp
            case (3, .center): cgType = .otherMouseDragged
            case (1, _): cgType = .leftMouseDown
            case (2, _): cgType = .leftMouseUp
            case (3, _): cgType = .leftMouseDragged
            default: cgType = .mouseMoved
            }
            var dx: Int64 = 0
            var dy: Int64 = 0
            if type == 1 {
                releaseMouseOnQueue()
                heldMouseButton = cgButton
                isRemoteMouseButtonDown = true
                lastMouseEventPoint = point
                pendingFullDesktopLeftClick = (cgButton == .left)
            } else if type == 3 {
                pendingFullDesktopLeftClick = false
                if let prev = lastMouseEventPoint {
                    dx = Int64((point.x - prev.x).rounded())
                    dy = Int64((point.y - prev.y).rounded())
                }
                lastMouseEventPoint = point
            } else if type == 2 {
                heldMouseButton = nil
                isRemoteMouseButtonDown = false
                lastMouseEventPoint = nil
                if cgButton == .left, let top = topmostWindowAtPoint(point), top.windowID != 0 {
                    if top.layer == 0 || top.layer <= 25 {
                        onNormalWindowInteracted?(top.windowID)
                    }
                }
            }
            if let ev = CGEvent(mouseEventSource: nil, mouseType: cgType, mouseCursorPosition: point, mouseButton: cgButton) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickCount)
                if type == 3 {
                    ev.setIntegerValueField(.mouseEventDeltaX, value: dx)
                    ev.setIntegerValueField(.mouseEventDeltaY, value: dy)
                }
                ev.flags = flags
                ev.post(tap: .cghidEventTap)
                if type == 2, cgButton == .left, pendingFullDesktopLeftClick {
                    pendingFullDesktopLeftClick = false
                    if isAXTrustedCached() {
                        scheduleFullDesktopFocusProbe(point: point, displayBounds: mainBounds)
                    }
                }
            }
            if type == 0 || type == 1 || type == 2 {
                inspectAndEmitCursorShape()
            }
            onInputActivity?(desktopWinID)

        case "scroll":
            let point = CGPoint(
                x: mainBounds.origin.x + relative.x,
                y: mainBounds.origin.y + relative.y
            )
            postPhasedScrollEvent(at: point, msg: msg)
            onInputActivity?(desktopWinID)

        case "key":
            let rawModifiers = msg.modifiers ?? 0
            let keyCode = Self.normalizedInjectedKeyCode(CGKeyCode(msg.key_code ?? 0), flags: flags)
            let keyFlags = CGEventFlags(
                rawValue: RemoteInputModifierPolicy.sanitizedEventFlagsRaw(
                    keyCode: keyCode,
                    modifierMask: rawModifiers
                )
            )
            let isDown = msg.is_down ?? true
            let isRepeat = msg.is_repeat ?? false
            if isDown && keyCode == 9 && keyFlags.contains(.maskCommand) {
                _ = clipboardBarrier.waitForPending(timeoutMs: 500)
            }
            if let ev = CGEvent(keyboardEventSource: keyboardSource, virtualKey: keyCode, keyDown: isDown) {
                ev.flags = keyFlags
                if isRepeat {
                    ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
                }
                postRemoteKey(ev, code: keyCode, down: isDown)
            }
            onInputActivity?(desktopWinID)

        case "text_commit":
            guard let text = msg.text, !text.isEmpty else { return }
            let utf16 = Array(text.utf16)
            var idx = 0
            while idx < utf16.count {
                let end = min(idx + 16, utf16.count)
                var slice = Array(utf16[idx..<end])
                if let down = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 0, keyDown: false) {
                    down.flags = []
                    up.flags = []
                    down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
                idx = end
            }
            onInputActivity?(desktopWinID)

        default:
            break
        }
    }

    private func containingDisplayBounds(for frame: CGRect) -> CGRect {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let vBounds = activeVirtualDisplayBounds(), vBounds.contains(center) {
            return vBounds
        }
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        if displayCount > 0 {
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            CGGetActiveDisplayList(displayCount, &displays, &displayCount)
            for id in displays.prefix(Int(displayCount)) {
                let b = CGDisplayBounds(id)
                if b.contains(center) {
                    return b
                }
            }
        }
        return CGDisplayBounds(CGMainDisplayID())
    }

    /// Ensures the target window lies inside the active Virtual Display (in Scheme C) or inside a reachable physical
    /// display (in Scheme A), then computes the global click point.
    private func prepareWindowAndClickPoint(
        windowID: CGWindowID,
        rawFrame: CGRect,
        inset: CGPoint,
        windowLayer: Int,
        relX: CGFloat,
        relY: CGFloat,
        allowRelocate: Bool
    ) -> (rawFrame: CGRect, contentFrame: CGRect, point: CGPoint) {
        var currentRaw = rawFrame

        let isRelocatableWindow = windowLayer == 0 || (windowLayer <= 25 && currentRaw.width >= 140 && currentRaw.height >= 120)
        if allowRelocate, let vBounds = activeVirtualDisplayBounds() {
            // Scheme C: normal windows MUST stay completely inside the virtual display so no part of the window
            // overflows onto the adjacent main display (where WindowServer clips it and clicks hit main-screen apps).
            if isRelocatableWindow && !vBounds.insetBy(dx: -2, dy: -2).contains(currentRaw) {
                currentRaw = relocateWindowIntoVirtualDisplay(windowID: windowID, currentRaw: currentRaw, vBounds: vBounds)
            }
        }

        var contentFrame = CGRect(
            x: currentRaw.origin.x + inset.x,
            y: currentRaw.origin.y + inset.y,
            width: currentRaw.width - inset.x,
            height: currentRaw.height - inset.y
        )
        var clickPoint = CGPoint(x: contentFrame.origin.x + relX, y: contentFrame.origin.y + relY)

        if let vBounds = activeVirtualDisplayBounds() {
            // Strictly clamp clickPoint inside the virtual display so a click in Scheme C never leaks onto the main screen.
            let safe = vBounds.insetBy(dx: 2, dy: 2)
            clickPoint.x = min(max(clickPoint.x, safe.minX), safe.maxX)
            clickPoint.y = min(max(clickPoint.y, safe.minY), safe.maxY)
        } else if allowRelocate && isRelocatableWindow && !isPointOnAnyDisplay(clickPoint) {
            let nudged = nudgeWindowIntoDisplayBounds(windowID: windowID, for: clickPoint, rawFrame: currentRaw)
            currentRaw = nudged.rawFrame
            contentFrame = CGRect(
                x: currentRaw.origin.x + inset.x,
                y: currentRaw.origin.y + inset.y,
                width: currentRaw.width - inset.x,
                height: currentRaw.height - inset.y
            )
            clickPoint = CGPoint(x: contentFrame.origin.x + relX, y: contentFrame.origin.y + relY)
        }

        return (currentRaw, contentFrame, clickPoint)
    }

    /// Clamps (and if necessary shrinks) a normal window so it lies completely inside the virtual display.
    private func relocateWindowIntoVirtualDisplay(windowID: CGWindowID, currentRaw: CGRect, vBounds: CGRect) -> CGRect {
        let topMargin: CGFloat = 40
        let sideMargin: CGFloat = 16
        let area = CGRect(
            x: vBounds.minX + sideMargin,
            y: vBounds.minY + topMargin,
            width: vBounds.width - sideMargin * 2,
            height: vBounds.height - topMargin - sideMargin
        )
        guard let axWin = AXWindowLookup.find(pid: targetPID, windowID: windowID, frame: currentRaw) else {
            return currentRaw
        }
        var size = currentRaw.size
        if size.width > area.width || size.height > area.height {
            size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
            AXWindowLookup.setSize(axWin, size)
            if let actual = AXWindowLookup.frame(of: axWin)?.size {
                size = actual
            }
        }
        var origin = currentRaw.origin
        if !vBounds.contains(CGPoint(x: currentRaw.midX, y: currentRaw.midY)) {
            origin = CGPoint(x: area.minX + 44, y: area.minY + 20)
        }
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
        AXWindowLookup.setPosition(axWin, origin)
        usleep(35_000)
        return AXWindowLookup.cgBounds(of: windowID) ?? AXWindowLookup.frame(of: axWin) ?? CGRect(origin: origin, size: size)
    }

    /// Returns the topmost on-screen normal/popover window at `point` (front-to-back WindowServer Z-order).
    private func topmostWindowAtPoint(_ point: CGPoint) -> (windowID: CGWindowID, pid: pid_t, layer: Int)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let backdrops = inputLock.withLock { backdropWindowIDs }
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer >= 0 && layer <= 105 else { continue }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                continue
            }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.contains(point) else {
                continue
            }
            if layer >= 20, let owner = info[kCGWindowOwnerName as String] as? String {
                var display: CGDirectDisplayID = 0
                var count: UInt32 = 0
                CGGetDisplaysWithPoint(point, 1, &display, &count)
                let screen = CGDisplayBounds(display)
                let screenSized = count > 0 && bounds.width >= screen.width - 4 && bounds.height >= screen.height - 4
                if screenSized && ["Notification Center", "Control Center", "Window Server", "Dock"].contains(owner) {
                    continue
                }
            }
            let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            if wid != 0 && pid != 0 && !backdrops.contains(wid) {
                return (wid, pid_t(pid), layer)
            }
        }
        return nil
    }

    /// Brings the target app and specific captured window (`windowID`) to the front using Accessibility API.
    /// Returns `true` if WindowServer focus / Z-order was changed (so caller can wait briefly before clicking).
    @discardableResult
    private func bringTargetWindowToFront(windowID: CGWindowID, rawFrame: CGRect, windowLayer: Int, clickPoint: CGPoint?) -> Bool {
        let pid = targetPID
        let wasActive = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
        let topAtPoint = clickPoint.flatMap { topmostWindowAtPoint($0) }

        // If the click point lands on an already-open floating popover/menu (layer > 0) of the target app,
        // NEVER raise a layer-0 main window (doing so would dismiss the popover right before the click lands!).
        if let top = topAtPoint, top.pid == pid, top.layer > 0 {
            if !wasActive {
                AXWindowLookup.activateProcess(pid, windowID: top.windowID)
                return true
            }
            return false
        }

        // If the target app is already active AND the exact target window is already the topmost window at `clickPoint`,
        // do not re-raise (avoids dismissing open popovers/menus when clicking back inside the window).
        if wasActive, let top = topAtPoint, top.windowID == windowID {
            return false
        }

        if !wasActive {
            AXWindowLookup.activateProcess(pid, windowID: windowID)
        }

        // Raise the exact AXWindow matching `windowID` (never blindly raising `windows[0]` when another windowID was clicked).
        var raisedWindow = false
        if windowLayer <= 25,
           let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame),
           (windowLayer == 0 || AXWindowLookup.isStandardOrDialogWindow(matched)) {
            AXUIElementSetAttributeValue(matched, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementSetAttributeValue(matched, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(matched, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(matched, kAXRaiseAction as CFString)
            raisedWindow = true
        }

        return !wasActive || raisedWindow
    }

    /// Ensures `windowID` is the focused AX window inside `pid` (without stealing global foreground focus in `silentMode`)
    /// so `postToPid` keyboard events (`Esc`, `←/→`, `⌘C`, IME text) hit the right child/chat window rather than `windows[0]`.
    private func ensureWindowFocusedInsideApp(windowID: CGWindowID, pid: pid_t, rawFrame: CGRect, windowLayer: Int) {
        guard windowID != 0, windowLayer <= 25 else { return }
        if AXWindowLookup.focusedWindowID(pid: pid) == windowID {
            return
        }
        if let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame),
           (windowLayer == 0 || AXWindowLookup.isStandardOrDialogWindow(matched)) {
            AXWindowLookup.raise(matched)
            usleep(25_000)
        }
    }

    /// Activates `pid`, raises `windowID`, and polls up to ~90ms to verify `kAXFocusedWindowAttribute == windowID`.
    private func activateAndFocusSpecificWindow(windowID: CGWindowID, pid: pid_t, rawFrame: CGRect, windowLayer: Int) -> Bool {
        let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame)
        let wasActive = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
        if !wasActive {
            AXWindowLookup.activateProcess(pid)
        }
        if let matched {
            AXWindowLookup.raise(matched)
        }
        for _ in 0..<6 {
            let activeNow = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
            if activeNow && AXWindowLookup.focusedWindowID(pid: pid) == windowID {
                return true
            }
            usleep(15_000)
        }
        let activeNow = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
        return activeNow && AXWindowLookup.focusedWindowID(pid: pid) == windowID
    }

    /// Detects WeChat 4.0's frameless Qt singleton Image/Video Preview window (`PreviewWindow`), where invoking
    /// AppKit's hidden `NSWindowCloseButton` (`kAXCloseButtonAttribute`) or `⌘W` tears down the Cocoa `NSWindow`
    /// without running WeChat's C++ `PreviewController` close lifecycle (wedging all future image opens until WeChat restarts).
    private func isWeChatFramelessPreviewWindow(windowID: CGWindowID, pid: pid_t, rawFrame: CGRect) -> Bool {
        guard let running = NSRunningApplication(processIdentifier: pid),
              running.bundleIdentifier == WindowCatalog.weChatBundleID else {
            return false
        }
        let cgTitle = ((CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first?[kCGWindowName as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let axTitle = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame)
            .flatMap { AXWindowLookup.title(of: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = !axTitle.isEmpty ? axTitle : cgTitle
        if title.isEmpty { return true }
        return title == "预览" || title == "图片查看" || title == "图片查看器"
    }

    /// Deterministically closes ONLY `windowID` without ever sending an unfocused `⌘W` that could close a sibling main window.
    private func closeSpecificRemoteWindow(windowID: CGWindowID, pid: pid_t, rawFrame: CGRect, windowLayer: Int) {
        let hasSibling = AXWindowLookup.hasOtherNormalOnScreenWindow(pid: pid, excluding: windowID)

        // For WeChat 4.0's frameless Qt Image/Video Viewer, ALWAYS dispatch `Esc` first so WeChat's C++
        // `PreviewController` runs its own close animation and resets its singleton state cleanly.
        if hasSibling && isWeChatFramelessPreviewWindow(windowID: windowID, pid: pid, rawFrame: rawFrame) {
            _ = activateAndFocusSpecificWindow(windowID: windowID, pid: pid, rawFrame: rawFrame, windowLayer: windowLayer)
            if let down = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 53 /* Esc */, keyDown: true),
               let up = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 53 /* Esc */, keyDown: false) {
                down.flags = []
                up.flags = []
                if NSRunningApplication(processIdentifier: pid)?.isActive == true {
                    down.post(tap: .cghidEventTap)
                    usleep(12_000)
                    up.post(tap: .cghidEventTap)
                } else {
                    down.postToPid(pid)
                    usleep(12_000)
                    up.postToPid(pid)
                }
            }
            usleep(160_000)
            if !AXWindowLookup.isWindowOnScreen(windowID) {
                onDebugLog?(OpenUUL10n.f("log.input_closed_preview_esc", windowID))
                return
            }
        }

        if let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame),
           AXWindowLookup.pressCloseButton(of: matched) {
            usleep(65_000)
            if !AXWindowLookup.isWindowOnScreen(windowID) {
                onDebugLog?(OpenUUL10n.f("log.input_closed_win", windowID))
                return
            }
        }

        let focusedOK = activateAndFocusSpecificWindow(windowID: windowID, pid: pid, rawFrame: rawFrame, windowLayer: windowLayer)

        if focusedOK || !hasSibling {
            if let down = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 13 /* W */, keyDown: true),
               let up = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 13 /* W */, keyDown: false) {
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.post(tap: .cghidEventTap)
                usleep(12_000)
                up.post(tap: .cghidEventTap)
            }
            usleep(65_000)
            if !AXWindowLookup.isWindowOnScreen(windowID) {
                onDebugLog?(OpenUUL10n.f("log.input_closed_cmdw", windowID))
                return
            }
        }

        // Safe fallback (e.g. borderless/non-focusable image viewer or preview panel while WeChat main window is open):
        // send `Esc` (NEVER `⌘W`!), which dismisses image viewers/previews without ever closing WeChat's main window.
        if let down = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 53 /* Esc */, keyDown: true),
           let up = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 53 /* Esc */, keyDown: false) {
            down.flags = []
            up.flags = []
            if NSRunningApplication(processIdentifier: pid)?.isActive == true {
                down.post(tap: .cghidEventTap)
                usleep(12_000)
                up.post(tap: .cghidEventTap)
            } else {
                down.postToPid(pid)
                usleep(12_000)
                up.postToPid(pid)
            }
            onDebugLog?(OpenUUL10n.f("log.input_closed_preview_safe", windowID))
        }
    }

    private func isPointOnAnyDisplay(_ point: CGPoint) -> Bool {
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return true }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)
        return displays.prefix(Int(displayCount)).contains { id in
            CGDisplayBounds(id).contains(point)
        }
    }

    /// Shifts a partially off-screen window minimally into its display so the requested click point becomes reachable.
    private func nudgeWindowIntoDisplayBounds(windowID: CGWindowID, for point: CGPoint, rawFrame: CGRect) -> (rawFrame: CGRect, point: CGPoint) {
        let mainBounds = CGDisplayBounds(CGMainDisplayID()).insetBy(dx: 8, dy: 28)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if point.x < mainBounds.minX { dx = mainBounds.minX - point.x }
        else if point.x > mainBounds.maxX { dx = mainBounds.maxX - point.x }
        if point.y < mainBounds.minY { dy = mainBounds.minY - point.y }
        else if point.y > mainBounds.maxY { dy = mainBounds.maxY - point.y }

        let newOrigin = CGPoint(x: rawFrame.origin.x + dx, y: rawFrame.origin.y + dy)
        if let matched = AXWindowLookup.find(pid: targetPID, windowID: windowID, frame: rawFrame) {
            AXWindowLookup.setPosition(matched, newOrigin)
            usleep(25_000)
        }
        let updated = AXWindowLookup.cgBounds(of: windowID) ?? CGRect(origin: newOrigin, size: rawFrame.size)
        return (updated, CGPoint(x: point.x + dx, y: point.y + dy))
    }

    private func injectMouse(
        windowID: CGWindowID,
        rawFrame: CGRect,
        inset: CGPoint,
        windowLayer: Int,
        relX: CGFloat,
        relY: CGFloat,
        type: Int32,
        button: UInt32,
        clickCount: Int64,
        flags: CGEventFlags
    ) {
        // Remote cursor exited the Client proxy window (type == 4).
        if type == 4 {
            if !targetAppHasOpenFloatingPopover() {
                scheduleHostCursorRestore(delayMs: 15, forceEvenIfPopoverOpen: true)
            }
            return
        }

        // Handle hover moves (type == 0) for live cursor-shape sync AND floating popover hover tracking
        // (e.g., hovering a sticker inside WeChat's emoji picker to pop up the animated sticker preview).
        if type == 0 {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastHoverTime < 0.03 { return } // throttle to ~33Hz
            lastHoverTime = now

            let hasOpenPopover = (windowLayer > 0) || targetAppHasOpenFloatingPopover()
            // When no floating popover is open, respect silentMode / Virtual Display cursor isolation so normal
            // mouse movements over the main window never pull the host user's physical cursor away.
            // As soon as a floating popover (like WeChat's emoji panel) IS open, we MUST warp & post `.mouseMoved`
            // so AppKit's `NSTrackingArea` delivers `mouseEntered`/`mouseMoved` to each sticker cell!
            guard hasOpenPopover || (hoverCursorSync && !silentMode && activeVirtualDisplayBounds() == nil) else {
                return
            }

            let isTargetActive = NSRunningApplication(processIdentifier: targetPID)?.isActive ?? false
            if !isTargetActive && hasOpenPopover {
                let appAX = AXUIElementCreateApplication(targetPID)
                AXUIElementSetAttributeValue(appAX, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                NSRunningApplication(processIdentifier: targetPID)?.activate()
            } else if !isTargetActive {
                return
            }

            let prepared = prepareWindowAndClickPoint(
                windowID: windowID,
                rawFrame: rawFrame,
                inset: inset,
                windowLayer: windowLayer,
                relX: relX,
                relY: relY,
                allowRelocate: false
            )
            if hasOpenPopover {
                captureHostCursorBeforeWarp()
            }
            CGWarpMouseCursorPosition(prepared.point)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: prepared.point, mouseButton: .left) {
                move.post(tap: .cghidEventTap)
            }
            inspectAndEmitCursorShape()
            if hasOpenPopover {
                scheduleHostCursorRestore(delayMs: 350, forceEvenIfPopoverOpen: false)
            }
            return
        }

        let cgButton: CGMouseButton = button == 1 ? .right : (button == 2 ? .center : .left)
        let cgType: CGEventType
        switch (type, cgButton) {
        case (0, _): cgType = .mouseMoved
        case (1, .right): cgType = .rightMouseDown
        case (2, .right): cgType = .rightMouseUp
        case (3, .right): cgType = .rightMouseDragged
        case (1, .center): cgType = .otherMouseDown
        case (2, .center): cgType = .otherMouseUp
        case (3, .center): cgType = .otherMouseDragged
        case (1, _): cgType = .leftMouseDown
        case (2, _): cgType = .leftMouseUp
        case (3, _): cgType = .leftMouseDragged
        default: cgType = .mouseMoved
        }

        let prepared = prepareWindowAndClickPoint(
            windowID: windowID,
            rawFrame: rawFrame,
            inset: inset,
            windowLayer: windowLayer,
            relX: relX,
            relY: relY,
            allowRelocate: type == 1
        )
        var clickPoint = prepared.point

        let resolvedTapPID = targetPID != 0 ? targetPID : (topmostWindowAtPoint(clickPoint)?.pid ?? 0)
        if type == 1 && cgButton == .left && clickCount == 1 {
            snappedMouseDownPoint = nil
            if magneticSnapEnabled && windowLayer <= 25 && resolvedTapPID != 0 && AXIsProcessTrusted() {
                bootstrapEnhancedUIIfNeeded(pid: resolvedTapPID)
                if let snap = probeMagneticAXControl(at: clickPoint, pid: resolvedTapPID) {
                    clickPoint = snap.center
                    snappedMouseDownPoint = snap.center
                    let nx = Float((snap.center.x - prepared.contentFrame.minX) / max(1, prepared.contentFrame.width))
                    let ny = Float((snap.center.y - prepared.contentFrame.minY) / max(1, prepared.contentFrame.height))
                    if let feedback = onSmartTouchFeedback {
                        Task { @MainActor in
                            feedback(windowID, snap.isCompactSnap, snap.label, snap.role, nx, ny, snap.isTextInput, false)
                        }
                    }
                }
            }
        } else if type == 2 && cgButton == .left, let savedSnap = snappedMouseDownPoint {
            clickPoint = savedSnap
            snappedMouseDownPoint = nil
        }

        var dragDeltaX: Int64 = 0
        var dragDeltaY: Int64 = 0

        if type == 1 {
            // Auto-heal if a previous drag's mouseUp was swallowed so WindowServer/WeChat never stays stuck.
            if isRemoteMouseButtonDown {
                OpenUULogger.shared.warn("INPUT", "auto_heal stuck mouseDown before new click win=\(windowID)")
                releaseMouseOnQueue()
                usleep(10_000)
            }
            heldMouseButton = cgButton
            isRemoteMouseButtonDown = true
            lastMouseEventPoint = clickPoint
            dragPasteboardBaselineCount = NSPasteboard(name: .drag).changeCount
            dragOutEmittedForCurrentDrag = false
            captureHostCursorBeforeWarp()

            let changedZOrder = bringTargetWindowToFront(
                windowID: windowID,
                rawFrame: prepared.rawFrame,
                windowLayer: windowLayer,
                clickPoint: clickPoint
            )
            onDebugLog?(OpenUUL10n.f("log.input_injected_click", clickPoint.x, clickPoint.y, windowID))
            if changedZOrder {
                // Give WindowServer 55ms to commit frontmost activation / window raise before hit-testing the click.
                usleep(55_000)
            }
            if let topAfter = topmostWindowAtPoint(clickPoint), topAfter.pid != targetPID {
                AXWindowLookup.activateProcess(targetPID, windowID: windowID)
                if windowLayer <= 25,
                   let matched = AXWindowLookup.find(pid: targetPID, windowID: windowID, frame: prepared.rawFrame) {
                    AXWindowLookup.raise(matched)
                }
                usleep(35_000)
                if let stillTop = topmostWindowAtPoint(clickPoint), stillTop.pid != targetPID {
                    OpenUULogger.shared.warn(
                        "INPUT",
                        "click (\(Int(clickPoint.x)),\(Int(clickPoint.y))) win=\(windowID) pid=\(targetPID) occluded by win=\(stillTop.windowID) pid=\(stillTop.pid) layer=\(stillTop.layer)"
                    )
                }
            }
            // Teleport cursor across display boundaries (required on macOS for secondary/virtual displays!)
            CGWarpMouseCursorPosition(clickPoint)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: clickPoint, mouseButton: cgButton) {
                move.post(tap: .cghidEventTap)
            }
            usleep(activeVirtualDisplayBounds() != nil ? 15_000 : 8_000)
        } else if type == 3 {
            pendingLeftClickWindowID = nil
            snappedMouseDownPoint = nil
            pendingCursorRestore?.cancel()
            pendingCursorRestore = nil
            if let prev = lastMouseEventPoint {
                dragDeltaX = Int64((clickPoint.x - prev.x).rounded())
                dragDeltaY = Int64((clickPoint.y - prev.y).rounded())
            }
            lastMouseEventPoint = clickPoint
            // Do NOT call CGWarpMouseCursorPosition on every drag tick (it suppresses drag deltas and breaks
            // AppKit/WeChat drag initiation on Virtual Displays!). Only warp if the cursor drifted off-display.
            if isPointOnVirtualDisplay(clickPoint),
               let cur = CGEvent(source: nil)?.location,
               !isPointOnVirtualDisplay(cur) {
                CGWarpMouseCursorPosition(clickPoint)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        } else if type == 2 {
            heldMouseButton = nil
            isRemoteMouseButtonDown = false
            lastMouseEventPoint = nil
            pendingCursorRestore?.cancel()
            pendingCursorRestore = nil
            // When `mouseDown` slept 55ms+ to activate/raise the window, `mouseUp` is often already queued on
            // `injectQueue` <0.1ms behind it; enforce at least one 16ms runloop turn between down and up so
            // draggable items (such as WeChat image bubbles and web link cards) reliably complete click hit-testing.
            let elapsedSinceDown = CFAbsoluteTimeGetCurrent() - lastMouseDownPostedAt
            if elapsedSinceDown >= 0 && elapsedSinceDown < 0.016 {
                let remainUS = useconds_t(((0.016 - elapsedSinceDown) * 1_000_000).rounded())
                if remainUS > 0 {
                    usleep(remainUS)
                }
            }
            // Only re-warp before mouseUp if the host physical mouse actually drifted away from clickPoint.
            if let cur = CGEvent(source: nil)?.location,
               hypot(cur.x - clickPoint.x, cur.y - clickPoint.y) > 2.0 {
                CGWarpMouseCursorPosition(clickPoint)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }

        if let ev = CGEvent(mouseEventSource: nil, mouseType: cgType, mouseCursorPosition: clickPoint, mouseButton: cgButton) {
            ev.setIntegerValueField(.mouseEventClickState, value: clickCount)
            if type == 3 {
                ev.setIntegerValueField(.mouseEventDeltaX, value: dragDeltaX)
                ev.setIntegerValueField(.mouseEventDeltaY, value: dragDeltaY)
            }
            ev.flags = flags
            ev.post(tap: .cghidEventTap)
            if type == 1 {
                lastMouseDownPostedAt = CFAbsoluteTimeGetCurrent()
                pendingLeftClickWindowID = cgButton == .left ? windowID : nil
            } else if type == 2, cgButton == .left, pendingLeftClickWindowID == windowID {
                onWindowLeftClickReleased?(windowID, ProcessInfo.processInfo.systemUptime)
                scheduleFocusProbe(windowID: windowID, pid: resolvedTapPID, point: clickPoint, frame: prepared.contentFrame)
            }
        }

        // Detect when the remote app (e.g. WeChat) begins dragging file(s) or an image onto macOS's `.drag`
        // pasteboard so we can proactively stream them to the Client for native drag-out to Client Desktop/Finder!
        if type == 3, !dragOutEmittedForCurrentDrag {
            checkDragPasteboardForDragOut()
            // WeChat often populates `.drag` 15-150ms AFTER receiving `leftMouseDragged`; re-check shortly after
            // so fast drags to the window edge never miss the pasteboard write!
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(35)) { [weak self] in
                self?.checkDragPasteboardForDragOut()
            }
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(90)) { [weak self] in
                self?.checkDragPasteboardForDragOut()
            }
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
                self?.checkDragPasteboardForDragOut()
            }
        } else if type == 2 {
            pendingLeftClickWindowID = nil
            dragOutEmittedForCurrentDrag = false
        }

        if type == 1 || type == 2 {
            inspectAndEmitCursorShape()
        }

        if type == 2 {
            // Wait 180ms AFTER mouseUp so the target app finishes click/double-click dispatch and spawning any
            // child window or popover before checking `targetAppHasOpenFloatingPopover()` and restoring the cursor.
            scheduleHostCursorRestore(delayMs: 180)
        }
    }

    private func scheduleFocusProbe(windowID: UInt32, pid: pid_t, point: CGPoint, frame: CGRect) {
        guard let feedback = onSmartTouchFeedback, pid > 0 else { return }
        bootstrapEnhancedUIIfNeeded(pid: pid)
        let composer = RemoteTextInput.isChatComposer(bundleID: resolvedBundleID(for: pid), point: point, frame: frame)
        pendingFocusProbe?.cancel()
        pendingFocusProbe = Task.detached(priority: .userInitiated) { [weak self] in
            // Check twice before reporting a miss: web/Qt focus can lag mouseUp by several frames.
            for delay in [45, 95] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                let checkCursor = composer && self?.topmostWindowAtPoint(point)?.windowID == windowID
                let iBeam = await MainActor.run {
                    guard checkCursor, let cursor = CGEvent(source: nil)?.location,
                          NSRunningApplication(processIdentifier: pid)?.isActive == true,
                          hypot(cursor.x - point.x, cursor.y - point.y) <= 2 else { return false }
                    return Self.hasInsertionCursor()
                }
                let match = Self.probeFocusedTextInputInfo(pid: pid, windowID: windowID, at: point,
                                                            windowFrame: frame, iBeam: iBeam)
                guard !Task.isCancelled else { return }
                if match == nil && delay == 45 { continue }
                let anchor = match?.center ?? point
                let nx = Float(max(0, min(1, (anchor.x - frame.minX) / max(1, frame.width))))
                let ny = Float(max(0, min(1, (anchor.y - frame.minY) / max(1, frame.height))))
                let isSecure = match != nil && (match!.isSecure || IsSecureEventInputEnabled())
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    feedback(windowID, false, match?.label ?? "", match?.role ?? "", nx, ny, match != nil, isSecure)
                }
                return
            }
        }
    }

    private func scheduleFullDesktopFocusProbe(point: CGPoint, displayBounds: CGRect) {
        guard let feedback = onSmartTouchFeedback else { return }
        let desktopWinID: UInt32 = 0xFFFF_FFFF
        let hitWin = topmostWindowAtPoint(point)
        if let pid = hitWin?.pid, pid > 0 {
            bootstrapEnhancedUIIfNeeded(pid: pid)
        }
        pendingFocusProbe?.cancel()
        pendingFocusProbe = Task.detached(priority: .userInitiated) {
            for delay in [45, 95] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                let match = Self.probeSystemFocusedTextInput(at: point, fallbackPID: hitWin?.pid ?? 0)
                guard !Task.isCancelled else { return }
                if match == nil && delay == 45 { continue }
                let anchor = match?.center ?? point
                let nx = Float(max(0, min(1, (anchor.x - displayBounds.minX) / max(1, displayBounds.width))))
                let ny = Float(max(0, min(1, (anchor.y - displayBounds.minY) / max(1, displayBounds.height))))
                let isSecure = match != nil && (match!.isSecure || IsSecureEventInputEnabled())
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    feedback(desktopWinID, false, match?.label ?? "", match?.role ?? "", nx, ny, match != nil, isSecure)
                }
                return
            }
        }
    }

    private struct AXControlSnapMatch {
        let center: CGPoint
        let label: String
        let role: String
        let isCompactSnap: Bool
        let isTextInput: Bool
    }

    private static let snapCompactRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuItem", "AXTab"
    ]

    private static let snapTextInputRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"
    ]

    private static let editableGroupRoles: Set<String> = [
        "AXGroup", "AXGenericElement", "AXUnknown"
    ]

    private static let stopTraversalRoles: Set<String> = [
        "AXWebArea", "AXScrollArea", "AXWindow", "AXApplication",
        "AXButton", "AXLink", "AXMenuItem", "AXTab",
        "AXImage", "AXTable", "AXToolbar", "AXSplitGroup"
    ]

    private static let nonTextControlRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXTab",
        "AXToolbar", "AXImage", "AXPopUpButton", "AXCheckBox", "AXRadioButton"
    ]

    private func resolvedBundleID(for pid: pid_t) -> String {
        guard pid > 1 else { return "" }
        if let cached = bundleIDCache[pid] {
            return cached
        }
        let bid = (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "").lowercased()
        if bundleIDCache.count > 128 {
            bundleIDCache.removeAll(keepingCapacity: true)
        }
        bundleIDCache[pid] = bid
        return bid
    }

    private func isHeavyAXApp(pid: pid_t) -> Bool {
        let low = resolvedBundleID(for: pid)
        guard !low.isEmpty else { return false }
        return low.contains("xinwechat") ||
            low.contains("weworkmac") ||
            low.contains("com.tencent.qq") ||
            low.contains("wechatappex") ||
            low.contains("weixinappex") ||
            low.contains("wechatplayer") ||
            low.contains("radiumwmpf")
    }

    private static let fastBypassMagneticRoles: Set<String> = [
        "AXTextArea", "AXTextField", "AXStaticText", "AXImage"
    ]

    private func bootstrapEnhancedUIIfNeeded(pid: pid_t) {
        guard pid != 0, !enhancedUIBootstrappedPIDs.contains(pid) else { return }
        enhancedUIBootstrappedPIDs.insert(pid)
        guard !isHeavyAXApp(pid: pid) else { return }
        let appAX = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appAX, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private func probeMagneticAXControl(at point: CGPoint, pid: pid_t) -> AXControlSnapMatch? {
        guard !isHeavyAXApp(pid: pid) else { return nil }
        let appAX = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appAX, 0.04)

        func makeCompactMatch(element: AXUIElement, role: String) -> (match: AXControlSnapMatch, dist: CGFloat)? {
            guard Self.snapCompactRoles.contains(role),
                  let frame = AXWindowLookup.frame(of: element),
                  frame.width > 4, frame.height > 4,
                  frame.width <= 260, frame.height <= 96 else {
                return nil
            }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let dist = hypot(center.x - point.x, center.y - point.y)
            guard dist <= 16.0 else { return nil }
            let rawLabel = Self.axStringAttribute(element, attribute: kAXTitleAttribute as CFString)
                ?? Self.axStringAttribute(element, attribute: kAXDescriptionAttribute as CFString)
                ?? ""
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let match = AXControlSnapMatch(
                center: center,
                label: label.isEmpty ? role.replacingOccurrences(of: "AX", with: "") : String(label.prefix(24)),
                role: role,
                isCompactSnap: true,
                isTextInput: false
            )
            return (match, dist)
        }

        // Fast path: inspect center sample first so direct taps return or bypass without sampling neighbors.
        var centerHit: AXUIElement?
        if AXUIElementCopyElementAtPosition(appAX, Float(point.x), Float(point.y), &centerHit) == .success,
           let element = centerHit,
           let role = Self.axStringAttribute(element, attribute: kAXRoleAttribute as CFString) {
            if let hitMatch = makeCompactMatch(element: element, role: role) {
                return hitMatch.match
            }
            if Self.fastBypassMagneticRoles.contains(role) {
                return nil
            }
        }

        let ringRadius: CGFloat = 12.0
        let cardinalPoints: [CGPoint] = [
            CGPoint(x: point.x + ringRadius, y: point.y),
            CGPoint(x: point.x - ringRadius, y: point.y),
            CGPoint(x: point.x, y: point.y + ringRadius),
            CGPoint(x: point.x, y: point.y - ringRadius)
        ]

        var bestMatch: (match: AXControlSnapMatch, dist: CGFloat)?
        for sample in cardinalPoints {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(appAX, Float(sample.x), Float(sample.y), &hit) == .success,
                  let element = hit,
                  let role = Self.axStringAttribute(element, attribute: kAXRoleAttribute as CFString),
                  let candidate = makeCompactMatch(element: element, role: role)
            else { continue }

            if bestMatch == nil || candidate.dist < bestMatch!.dist {
                bestMatch = candidate
            }
            if candidate.dist <= 1.0 { break }
        }
        return bestMatch?.match
    }

    private static func axBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success,
              let flag = ref as? Bool else {
            return nil
        }
        return flag
    }

    private static func isGenuinelyEditable(_ element: AXUIElement, role: String) -> Bool {
        guard snapTextInputRoles.contains(role) || editableGroupRoles.contains(role) else { return false }
        var settable = DarwinBoolean(false)
        let writable = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
        var names: CFArray?
        let supportsSelection = writable && editableGroupRoles.contains(role)
            && AXUIElementCopyAttributeNames(element, &names) == .success
            && (names as? [String])?.contains(kAXSelectedTextRangeAttribute as String) == true
        return RemoteTextInput.isEditable(
            role: role, enabled: axBoolAttribute(element, attribute: kAXEnabledAttribute as CFString),
            editable: axBoolAttribute(element, attribute: "AXEditable" as CFString),
            valueSettable: writable, supportsSelection: supportsSelection
        )
    }

    private struct TextFocusMatch: Sendable {
        let label: String
        let role: String
        let isSecure: Bool
        let center: CGPoint?
    }

    private static func findEditableAncestor(_ start: AXUIElement, maxDepth: Int = 3) -> (element: AXUIElement, label: String, role: String, isSecure: Bool)? {
        var current: AXUIElement? = start
        for _ in 0...maxDepth {
            guard let el = current else { break }
            let role = axStringAttribute(el, attribute: kAXRoleAttribute as CFString) ?? ""
            if stopTraversalRoles.contains(role) {
                break
            }
            if isGenuinelyEditable(el, role: role) {
                let subrole = axStringAttribute(el, attribute: kAXSubroleAttribute as CFString)
                let isSecure = RemoteTextInput.isSecureField(role: role, subrole: subrole)
                let rawLabel = isSecure
                    ? "密码框"
                    : (axStringAttribute(el, attribute: kAXPlaceholderValueAttribute as CFString)
                        ?? axStringAttribute(el, attribute: kAXTitleAttribute as CFString)
                        ?? axStringAttribute(el, attribute: kAXDescriptionAttribute as CFString)
                        ?? "输入框")
                let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                return (el, label.isEmpty ? "输入框" : String(label.prefix(24)), role, isSecure)
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = (parent as! AXUIElement)
        }
        return nil
    }

    private static func probeSystemFocusedTextInput(at point: CGPoint, fallbackPID: pid_t) -> TextFocusMatch? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.08)

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            let el = focusedRef as! AXUIElement
            if let field = findEditableAncestor(el) {
                let frame = AXWindowLookup.frame(of: field.element)
                let center: CGPoint? = frame.flatMap {
                    ($0.width > 4 && $0.height > 4) ? CGPoint(x: $0.midX, y: $0.midY) : nil
                }
                return TextFocusMatch(label: field.label, role: field.role, isSecure: field.isSecure, center: center)
            }
        }

        guard fallbackPID > 0 else { return nil }
        let app = AXUIElementCreateApplication(fallbackPID)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
           let hit,
           let field = findEditableAncestor(hit),
           axBoolAttribute(field.element, attribute: kAXFocusedAttribute as CFString) != false {
            let frame = AXWindowLookup.frame(of: field.element)
            let center: CGPoint? = frame.flatMap {
                ($0.width > 4 && $0.height > 4) ? CGPoint(x: $0.midX, y: $0.midY) : nil
            }
            return TextFocusMatch(label: field.label, role: field.role, isSecure: field.isSecure, center: center)
        }
        return nil
    }

    private static func probeFocusedTextInputInfo(pid: pid_t, windowID: UInt32, at point: CGPoint,
                                                  windowFrame: CGRect, iBeam: Bool) -> TextFocusMatch? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        if let focusedID = AXWindowLookup.focusedWindowID(pid: pid), focusedID != windowID { return nil }
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
        let hitRole = hit.flatMap { axStringAttribute($0, attribute: kAXRoleAttribute as CFString) } ?? ""
        if nonTextControlRoles.contains(hitRole) { return nil }
        if let hit, let hitID = AXWindowLookup.windowID(of: hit), hitID != windowID { return nil }

        func match(_ element: AXUIElement, fromFocus: Bool) -> TextFocusMatch? {
            guard let field = findEditableAncestor(element) else { return nil }
            if let id = AXWindowLookup.windowID(of: field.element), id != windowID { return nil }
            if !fromFocus && axBoolAttribute(field.element, attribute: kAXFocusedAttribute as CFString) == false {
                return nil
            }
            var center: CGPoint?
            if let frame = AXWindowLookup.frame(of: field.element), frame.width > 4, frame.height > 4 {
                if field.role != "AXTextArea" && frame.width >= windowFrame.width * 0.96 &&
                    frame.height >= windowFrame.height * 0.85 { return nil }
                guard frame.insetBy(dx: -3, dy: -3).contains(point) else { return nil }
                center = CGPoint(x: frame.midX, y: frame.midY)
            } else {
                // Monaco and xterm may focus a hidden, zero-size textarea.
                guard fromFocus, field.role == "AXTextArea" else { return nil }
            }
            return TextFocusMatch(label: field.label, role: field.role, isSecure: field.isSecure, center: center)
        }

        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
           let field = match(focused as! AXUIElement, fromFocus: true) { return field }
        if let hit, let field = match(hit, fromFocus: false) { return field }
        // Qt WeChat can return AXNotImplemented for hit testing and no focused element.
        // Require the text cursor at this exact point, never a selectable message or disabled field.
        if iBeam, ["", "AXWindow", "AXGroup", "AXUnknown", "AXGenericElement"].contains(hitRole) {
            return TextFocusMatch(label: "输入框", role: "chatComposer", isSecure: false, center: nil)
        }
        return nil
    }

    /// WeChat draws an I-beam on a 23×22 transparent canvas. Compare the visible
    /// stem, not the canvas aspect ratio (and never sample the underlying screen).
    @MainActor
    static func hasInsertionCursor() -> Bool {
        guard let cursor = NSCursor.currentSystem, let data = cursor.image.tiffRepresentation else { return false }
        if data == NSCursor.iBeam.image.tiffRepresentation { return true }
        let size = cursor.image.size
        guard abs(cursor.hotSpot.x - size.width / 2) < 3, abs(cursor.hotSpot.y - size.height / 2) < 3,
              let bitmap = NSBitmapImageRep(data: data) else { return false }
        return RemoteTextInput.hasInsertionStem(width: bitmap.pixelsWide, height: bitmap.pixelsHigh) { x, y in
            (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.45
        }
    }

    private static func axStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success,
              let str = ref as? String else {
            return nil
        }
        return str
    }

    private func inspectAndEmitCursorShape() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let kind = Self.classifySystemCursor()
            if kind != self.lastCursorKind {
                self.lastCursorKind = kind
                self.onCursorKindChanged?(kind)
            }
        }
    }

    @MainActor
    private static func classifySystemCursor() -> String {
        guard let current = NSCursor.currentSystem,
              let curData = current.image.tiffRepresentation else {
            return "arrow"
        }
        let candidates: [(String, NSCursor)] = [
            ("ibeam", .iBeam),
            ("pointing_hand", .pointingHand),
            ("resize_lr", .resizeLeftRight),
            ("resize_ud", .resizeUpDown),
            ("resize_left", .resizeLeft),
            ("resize_right", .resizeRight),
            ("resize_up", .resizeUp),
            ("resize_down", .resizeDown),
            ("open_hand", .openHand),
            ("closed_hand", .closedHand),
            ("crosshair", .crosshair),
            ("arrow", .arrow),
        ]
        for (name, cursor) in candidates {
            if cursor.image.tiffRepresentation == curData {
                return name
            }
        }
        // Heuristic fallback for custom app I-beam/hand cursors based on hotspot geometry
        let hs = current.hotSpot
        let sz = current.image.size
        if sz.width > 0 && sz.height > 0 {
            if abs(hs.x - sz.width / 2) < 3 && abs(hs.y - sz.height / 2) < 3 && sz.height >= sz.width {
                return "ibeam"
            }
        }
        return "arrow"
    }

    private func injectUnicodeText(_ text: String) {
        let targetIsFrontmost = (NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID)
        let useHidTap = !silentMode || targetIsFrontmost

        func postSpecialKey(_ keyCode: CGKeyCode) {
            guard let down = CGEvent(keyboardEventSource: keyboardSource, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: keyboardSource, virtualKey: keyCode, keyDown: false) else { return }
            down.flags = []
            up.flags = []
            if useHidTap {
                if !silentMode {
                    bringTargetWindowToFront(windowID: targetWindowID, rawFrame: fallbackFrame, windowLayer: 0, clickPoint: nil)
                }
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            } else {
                down.postToPid(targetPID)
                up.postToPid(targetPID)
            }
            usleep(3_000)
        }

        func postPlainSegment(_ segment: String) {
            let utf16 = Array(segment.utf16)
            let chunkSize = 16
            var idx = 0
            while idx < utf16.count {
                var end = min(idx + chunkSize, utf16.count)
                // Never split a UTF-16 surrogate pair (Emoji / CJK Ext-B) across CGEvent chunks.
                if end < utf16.count, (0xD800...0xDBFF).contains(utf16[end - 1]), end > idx + 1 {
                    end -= 1
                }
                var slice = Array(utf16[idx..<end])
                if let down = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: keyboardSource, virtualKey: 0, keyDown: false) {
                    down.flags = []
                    up.flags = []
                    down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    if useHidTap {
                        if !silentMode {
                            bringTargetWindowToFront(windowID: targetWindowID, rawFrame: fallbackFrame, windowLayer: 0, clickPoint: nil)
                        }
                        down.post(tap: .cghidEventTap)
                        up.post(tap: .cghidEventTap)
                    } else {
                        down.postToPid(targetPID)
                        up.postToPid(targetPID)
                    }
                }
                idx = end
                if idx < utf16.count {
                    usleep(3_000)
                }
            }
        }

        var segment = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\r" || ch == "\n" {
                if !segment.isEmpty {
                    postPlainSegment(segment)
                    segment = ""
                }
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                postSpecialKey(36)
            } else if ch == "\t" {
                if !segment.isEmpty {
                    postPlainSegment(segment)
                    segment = ""
                }
                postSpecialKey(48)
            } else {
                segment.append(ch)
            }
            i += 1
        }
        if !segment.isEmpty {
            postPlainSegment(segment)
        }
    }

    private static func normalizedInjectedKeyCode(_ raw: CGKeyCode, flags: CGEventFlags) -> CGKeyCode {
        if raw == 76 /* Keypad Enter */ {
            return 36 /* Return */
        }
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            switch raw {
            case 69, 81: return 24 // Keypad + / = -> = (+)
            case 78: return 27     // Keypad -     -> -
            case 75: return 44     // Keypad /     -> /
            case 65: return 47     // Keypad .     -> .
            case 82: return 29     // Keypad 0     -> 0
            case 83: return 18     // Keypad 1     -> 1
            case 84: return 19     // Keypad 2     -> 2
            case 85: return 20     // Keypad 3     -> 3
            case 86: return 21     // Keypad 4     -> 4
            case 87: return 23     // Keypad 5     -> 5
            case 88: return 22     // Keypad 6     -> 6
            case 89: return 26     // Keypad 7     -> 7
            case 91: return 28     // Keypad 8     -> 8
            case 92: return 25     // Keypad 9     -> 9
            default: break
            }
        }
        return raw
    }

    private func cgFlags(from mask: UInt32) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (mask & 1) != 0 { flags.insert(.maskShift) }
        if (mask & 2) != 0 { flags.insert(.maskControl) }
        if (mask & 4) != 0 { flags.insert(.maskAlternate) }
        if (mask & 8) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    private func checkDragPasteboardForDragOut() {
        guard isRemoteMouseButtonDown, !dragOutEmittedForCurrentDrag else { return }
        let dragPB = NSPasteboard(name: .drag)
        guard dragPB.changeCount != dragPasteboardBaselineCount else { return }

        let regularFiles = Self.extractRegularFileURLs(from: dragPB)
        if !regularFiles.isEmpty {
            dragOutEmittedForCurrentDrag = true
            let names = regularFiles.map(\.lastPathComponent).joined(separator: ", ")
            OpenUULogger.shared.info("DRAG", "detected files count=\(regularFiles.count) names=[\(names)]")
            onDragOutFilesDetected?(regularFiles)
            return
        }
        // Fallback: some apps (e.g. WeChat image bubbles) put raw PNG/TIFF image bytes on `.drag` instead of a fileURL.
        if let tempImgURL = Self.extractDraggedImageToTempFile(from: dragPB) {
            dragOutEmittedForCurrentDrag = true
            OpenUULogger.shared.info("DRAG", "detected raw image -> temp=\(tempImgURL.lastPathComponent)")
            onDragOutFilesDetected?([tempImgURL])
            return
        }
        let typeNames = (dragPB.types ?? []).map(\.rawValue).joined(separator: ", ")
        OpenUULogger.shared.debug("DRAG", "dragPB changed count=\(dragPB.changeCount) no file/img types=[\(typeNames)]")
    }

    private static func extractDraggedImageToTempFile(from pb: NSPasteboard) -> URL? {
        var pngData: Data?
        if let rawPNG = pb.data(forType: .png), !rawPNG.isEmpty {
            pngData = rawPNG
        } else if let rawTIFF = pb.data(forType: .tiff), !rawTIFF.isEmpty,
                  let rep = NSBitmapImageRep(data: rawTIFF),
                  let converted = rep.representation(using: .png, properties: [:]) {
            pngData = converted
        }
        guard let data = pngData, data.count <= 32 * 1024 * 1024 else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dingpin-dragout", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let url = dir.appendingPathComponent("image-\(ts).png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private static func extractRegularFileURLs(from pb: NSPasteboard) -> [URL] {
        var collected: [URL] = []
        var seen: Set<String> = []
        func appendIfValid(_ url: URL) {
            guard url.isFileURL else { return }
            let path = url.path
            guard seen.insert(path).inserted else { return }
            var isDir: ObjCBool = false
            let fm = FileManager.default
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return }
            let maxBytes: Int64 = 512 * 1024 * 1024
            let size = (try? fm.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            if size > 0 && size <= maxBytes {
                collected.append(url)
            }
        }

        if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            for p in paths {
                appendIfValid(URL(fileURLWithPath: p))
            }
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for u in urls {
                appendIfValid(u)
            }
        }
        if let items = pb.pasteboardItems {
            for item in items {
                if let str = item.string(forType: .fileURL), let u = URL(string: str) {
                    appendIfValid(u)
                }
            }
        }
        return collected
    }
}
