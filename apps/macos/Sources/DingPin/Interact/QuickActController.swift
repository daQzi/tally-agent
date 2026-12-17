import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation

public enum PassthroughOutcome: Sendable, Equatable {
    case delivered(SilentDeliveryChannel)
    case needsAccessibility
    case sourceOnOtherSpace
    case sourceMinimized
    case sourceUnavailable
    case silentAXUnsupported
}

/// Orchestrates zero-focus M3.5 dual-channel delivery & WindowServer passthrough:
/// - Tier 3 Safety Guard blocks destructive commands (`rm -rf`, `DROP TABLE`, `git reset --hard`) before dispatch
/// - Tier 1 Direct Terminal IPC (iTerm2 / Terminal.app AppleScript `argv`, WezTerm / Kitty CLI, tmux) with 0 focus loss
/// - Tier 1 Silent Dual-Channel (`AXUIElement` app-scoped actions + `CGEvent.postToPid`) for background clicks, scroll & input
/// - Tier 2 Peek-and-Return fallback only when Shift-clicking to focus or when Chromium/Electron needs foreground shortcut routing.
@MainActor
public final class QuickActController {
    public static let syntheticEventTag: Int64 = MacPrivacyCurtainPolicy.syntheticEventTag

    private let windowMover: AccessibilityWindowMover
    private let permissionManager: PermissionManager
    private let silentAX = SilentAccessibilityInteractor()
    public var passthroughMode: SilentPassthroughMode = .silentFirst

    private var scrollRestoreTask: Task<Void, Never>?
    private var scrollCursorRestoreTask: Task<Void, Never>?
    private var popoverCursorRestoreTask: Task<Void, Never>?
    private var savedCursorBeforeScrollBurst: CGPoint?
    private var scrollSuppressedWindows: [NSWindow] = []
    private weak var previousAppBeforeCoveredScroll: NSRunningApplication?
    private var isCoveredScrollActive = false
    private var lastMouseActionTask: Task<PassthroughOutcome, Never>?

    private struct RemoteTakeoverInputState {
        var activePinID: UUID?
        var savedCursorAtSessionStart: CGPoint?
        var currentPointerCG: CGPoint?
        var pressedButtons: Set<CompanionMouseButton> = []
        var pressedKeyCodes: Set<CGKeyCode> = []
        var activeModifierFlags: CGEventFlags = []
    }
    private var remoteTakeoverState = RemoteTakeoverInputState()

    public init(windowMover: AccessibilityWindowMover, permissionManager: PermissionManager) {
        self.windowMover = windowMover
        self.permissionManager = permissionManager
    }

    public func deliver(
        command: QuickActCommand,
        spec: PinSourceSpec,
        targetPID: Int32?,
        visibleOCRContext: String,
        bypassSafetyCheck: Bool = false,
        appProfile: PerAppProfileConfig? = nil,
        submitHotkeyOverride: SendSubmitHotkey? = nil,
        sourceFrameCG: CGRect? = nil
    ) async -> QuickActDeliveryResult {
        if !bypassSafetyCheck {
            let safety = CommandSafetyGuard.evaluate(command: command, visibleOCRContext: visibleOCRContext)
            if safety.level == .highRisk {
                DiagnosticLogger.ui.warning("Tier 3 Safety Guard intercepted command: \(safety.reasonSummary)")
                return .blockedHighRisk(safety, pendingCommand: command)
            }
        }

        let classification = AppContextClassifier.resolve(spec: spec, perAppProfile: appProfile)
        let effectiveSendHotkey: SendSubmitHotkey = {
            if let override = submitHotkeyOverride {
                return override
            }
            if case .sendText(_, let pressReturn) = command {
                return pressReturn ? (appProfile?.defaultSubmitHotkey ?? .returnKey) : .none
            }
            return .returnKey
        }()

        // Zero-popup Tier 1 browser refresh before Accessibility gate
        if case .browserRefresh = command {
            return await deliverBrowserRefresh(
                spec: spec,
                targetPID: targetPID,
                appProfile: appProfile
            )
        }

        // Tier 1 reliable terminal channels (no Accessibility or focus switch required when supported)
        if classification.profile == .terminal,
           effectiveSendHotkey == .returnKey || effectiveSendHotkey == .none {
            let ipcCommand: QuickActCommand
            if case .sendText(let text, _) = command {
                ipcCommand = .sendText(text, pressReturn: effectiveSendHotkey != .none)
            } else {
                ipcCommand = command
            }
            if let tier1Result = await tryTier1TerminalDelivery(
                command: ipcCommand,
                flavor: classification.terminalFlavor ?? .other,
                windowTitle: spec.windowTitle
            ) {
                return tier1Result
            }
        }

        // Tier 2 / AX operations require Accessibility permission
        guard permissionManager.hasAccessibilityAccess() else {
            return .needsAccessibilityPermission(actionSummary: describeCommand(command))
        }

        if spec.kind == .display || spec.kind == .pinnedDesktop {
            let ok = dispatchSyntheticEvent(for: command)
            return ok
                ? .delivered(tier: .tier2WindowRaise, message: "已在整屏模式发送操作")
                : .failed("整屏模式发送失败")
        }

        guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
            return .failed("未找到运行中的 \(spec.appName)")
        }

        if case .axClickButton(let buttonTitle) = command {
            let trimmed = buttonTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failed("按钮匹配文字不能为空")
            }
            let clicked = silentAX.trySilentAXClickButton(
                pid: pid,
                matchingText: trimmed,
                capability: SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
            )
            return clicked
                ? .delivered(tier: .tier1SilentAX, message: "已在后台静默点击「\(trimmed)」")
                : .failed("未在后台找到可点击按钮「\(trimmed)」，请尝试定位原窗确认")
        }

        if case .pullToCurrentSpace = command {
            let visible = (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
                ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let primaryHeight = NSScreen.screens.first?.frame.height ?? visible.height
            let pulled = windowMover.pullWindowToCurrentSpace(
                pid: pid,
                matchingTitle: spec.windowTitle,
                targetVisibleFrameAppKit: visible,
                primaryScreenHeight: primaryHeight
            )
            return pulled
                ? .delivered(tier: .tier2WindowRaise, message: "已将 \(spec.appName) 拉到当前桌面")
                : .failed("无法通过辅助功能移动 \(spec.appName) 窗口")
        }

        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)

        if case .sendText(let text, _) = command {
            return await deliverPerAppSendText(
                text: text,
                submitHotkey: effectiveSendHotkey,
                spec: spec,
                pid: pid,
                capability: capability,
                appProfile: appProfile,
                fallbackSourceFrameCG: sourceFrameCG
            )
        }

        let route = SilentPassthroughRouter.decideKeyboardCommandStrategy(
            mode: passthroughMode,
            capability: capability,
            command: command
        )

        if route == .axTextOrPIDThenFallback || route == .axTextOrPIDOnly {
            if await dispatchSilentPIDCommand(command, toPID: pid) {
                return .delivered(tier: .tier1BackgroundEvent, message: "已后台静默发送到 \(spec.appName)（不抢焦点）")
            }

            if route == .axTextOrPIDOnly || appProfile?.silentPolicy == .strictSilentOnly {
                return .failed("后台静默投递失败（当前为严格不弹窗模式）")
            }
        }

        return await executePeekAndReturn(
            command: command,
            targetPID: pid,
            spec: spec
        )
    }

    private func deliverBrowserRefresh(
        spec: PinSourceSpec,
        targetPID: Int32?,
        appProfile: PerAppProfileConfig?
    ) async -> QuickActDeliveryResult {
        let silentPreferred = appProfile?.browserSilentRefreshEnabled ?? true
        let policy = appProfile?.silentPolicy ?? .followGlobal

        // 1. Native Browser AppleScript Reload (true 0-popup background tab reload)
        if await trySilentBrowserRefreshScript(spec: spec) {
            return .delivered(tier: .tier1AppleScript, message: "已在后台静默刷新 \(spec.appName)（未弹窗）")
        }

        let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)

        // 2. Background AX Toolbar / MenuBar reload press
        if permissionManager.hasAccessibilityAccess(), let pid {
            if silentAX.trySilentAXBrowserRefresh(pid: pid, capability: capability) {
                return .delivered(tier: .tier1SilentAX, message: "已在后台触发 \(spec.appName) 刷新（未弹窗）")
            }
            if postSilentKeyToPid(keyCode: 15, flags: .maskCommand, pid: pid) {
                return .delivered(tier: .tier1BackgroundEvent, message: "已后台发送刷新快捷键到 \(spec.appName)")
            }
        }

        if silentPreferred || policy == .strictSilentOnly || passthroughMode == .silentStrict {
            return .failed("未能无弹窗后台刷新 \(spec.appName)：请在系统设置「自动化」允许控制浏览器，或点「定位原窗」")
        }

        guard permissionManager.hasAccessibilityAccess() else {
            return .needsAccessibilityPermission(actionSummary: describeCommand(.browserRefresh))
        }
        guard let pid else {
            return .failed("未找到运行中的 \(spec.appName)")
        }
        return await executePeekAndReturn(command: .browserRefresh, targetPID: pid, spec: spec)
    }

    private func deliverPerAppSendText(
        text: String,
        submitHotkey: SendSubmitHotkey,
        spec: PinSourceSpec,
        pid: Int32,
        capability: AppSilentCapability,
        appProfile: PerAppProfileConfig?,
        fallbackSourceFrameCG: CGRect?
    ) async -> QuickActDeliveryResult {
        let sendRoute = SilentPassthroughRouter.decidePerAppSendRoute(
            globalMode: passthroughMode,
            perAppPolicy: appProfile?.silentPolicy ?? .followGlobal,
            capability: capability
        )

        let anchorCGPoint: CGPoint? = {
            guard let anchor = appProfile?.normalizedInputAnchor else { return nil }
            let frame = liveWindowInspection(
                windowID: spec.windowID,
                targetPoint: nil,
                fallbackFrame: fallbackSourceFrameCG
            ).frameCG ?? fallbackSourceFrameCG
            guard let frame, frame.width > 10, frame.height > 10 else { return nil }
            return CGPoint(
                x: frame.minX + frame.width * anchor.x,
                y: frame.minY + frame.height * anchor.y
            )
        }()

        if sendRoute != .calibratedPeekOnly {
            let axOutcome = silentAX.trySilentAXSendText(
                pid: pid,
                text: text,
                submitHotkey: submitHotkey,
                anchorCGPoint: anchorCGPoint,
                capability: capability
            )
            switch axOutcome {
            case .insertedAndSubmitted:
                return .delivered(tier: .tier1SilentAX, message: "已后台静默发送到 \(spec.appName)（零弹窗）")
            case .insertedNeedsSubmitKey:
                if capability.supportsSilentPIDKeyboard,
                   postSilentSubmitKey(submitHotkey, pid: pid) {
                    return .delivered(tier: .tier1BackgroundEvent, message: "已后台静默注入并提交到 \(spec.appName)")
                }
                if submitHotkey != .none && (
                    silentAX.trySilentAXClickButton(pid: pid, matchingText: "发送", capability: capability) ||
                    silentAX.trySilentAXClickButton(pid: pid, matchingText: "Send", capability: capability)
                ) {
                    return .delivered(tier: .tier1SilentAX, message: "已后台注入并静默点击发送")
                }
            case .failed:
                break
            }

            if capability.supportsSilentPIDKeyboard {
                let typed = await postSilentUnicodeTextToPid(text, pressReturn: false, pid: pid)
                if typed && (submitHotkey == .none || postSilentSubmitKey(submitHotkey, pid: pid)) {
                    return .delivered(tier: .tier1BackgroundEvent, message: "已后台静默发送到 \(spec.appName)（不抢焦点）")
                }
            }

            if sendRoute == .strictSilentOnly {
                return .failed("「\(spec.appName)」不支持无弹窗后台直发，可在顶部 ⚙️「静默与窗参」切为智能静默或先标定输入框")
            }
        }

        return await executeCalibratedPeekAndReturn(
            text: text,
            submitHotkey: submitHotkey,
            anchorCGPoint: anchorCGPoint,
            targetPID: pid,
            spec: spec
        )
    }

    private func trySilentBrowserRefreshScript(spec: PinSourceSpec) async -> Bool {
        let family = SilentPassthroughRouter.browserScriptFamily(
            bundleID: spec.bundleID,
            appName: spec.appName
        )
        let titleNeedle = spec.windowTitle
            .split(separator: "-")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needleArg = titleNeedle.count >= 3 ? String(titleNeedle.prefix(40)) : ""

        switch family {
        case .safari:
            let script = """
            on run argv
              set needle to item 1 of argv
              tell application "Safari"
                if (count of windows) is 0 then error "no window"
                repeat with w in windows
                  set winName to ""
                  try
                    set winName to (name of w as text)
                  end try
                  if needle is "" or winName contains needle then
                    set t to current tab of w
                    set URL of t to (URL of t)
                    return "ok"
                  end if
                end repeat
                set t to current tab of window 1
                set URL of t to (URL of t)
              end tell
            end run
            """
            return await runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script, needleArg])

        case .chromium(let appName):
            let script = """
            on run argv
              set targetApp to item 1 of argv
              set needle to item 2 of argv
              tell application targetApp
                if (count of windows) is 0 then error "no window"
                repeat with w in windows
                  set winTitle to ""
                  try
                    set winTitle to (title of w as text)
                  end try
                  if needle is "" or winTitle contains needle then
                    reload active tab of w
                    return "ok"
                  end if
                end repeat
                reload active tab of window 1
              end tell
            end run
            """
            return await runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script, appName, needleArg])

        case .firefox, .other:
            return false
        }
    }

    public func forwardScroll(
        deltaY: CGFloat,
        deltaX: CGFloat,
        isPrecise: Bool,
        localPointAppKit: CGPoint,
        canvasBounds: CGRect,
        normalizedCrop: NormalizedRect,
        fallbackSourceFrameCG: CGRect,
        targetPID: Int32?,
        spec: PinSourceSpec,
        pinPanel: NSPanel?
    ) -> PassthroughOutcome {
        guard permissionManager.hasEventPassthroughAccess() else { return .needsAccessibility }

        let initialInspection = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: nil,
            fallbackFrame: fallbackSourceFrameCG
        )
        if !initialInspection.isOnCurrentSpace {
            if spec.windowID != nil,
               let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID),
               (NSRunningApplication(processIdentifier: pid)?.isHidden == true ||
                windowMover.isWindowMinimized(pid: pid, matchingTitle: spec.windowTitle)) {
                return .sourceMinimized
            }
            return .sourceOnOtherSpace
        }
        guard let liveFrame = initialInspection.frameCG else { return .sourceUnavailable }

        let dy: Int32
        let dx: Int32
        if isPrecise {
            dy = Int32(deltaY.rounded())
            dx = Int32(deltaX.rounded())
        } else {
            var lineY = Int32((deltaY * 3.0).rounded())
            var lineX = Int32((deltaX * 3.0).rounded())
            if deltaY != 0 && lineY == 0 { lineY = deltaY > 0 ? 1 : -1 }
            if deltaX != 0 && lineX == 0 { lineX = deltaX > 0 ? 1 : -1 }
            dy = lineY
            dx = lineX
        }
        guard dy != 0 || dx != 0 else { return .delivered(.hidScrollZeroFocus) }

        let targetCGPoint = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: localPointAppKit,
            canvasBounds: canvasBounds,
            sourceFrameCG: liveFrame,
            normalizedCrop: normalizedCrop
        )

        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
        let coveredCheck = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: targetCGPoint,
            fallbackFrame: liveFrame
        )
        let scrollRoute = SilentPassthroughRouter.decideScrollStrategy(
            mode: passthroughMode,
            capability: capability,
            isCovered: coveredCheck.isCoveredAtPoint
        )

        if scrollRoute == .silentAXOnly {
            guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
                return .sourceUnavailable
            }
            if silentAX.trySilentAXScrollFallback(pid: pid, atCGPoint: targetCGPoint, deltaY: dy, isPrecise: isPrecise) {
                return .delivered(.axScroll)
            }
            return .silentAXUnsupported
        }

        if scrollRoute == .axThenPeekAndReturnHID,
           !capability.isChromiumOrElectron,
           let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID),
           silentAX.trySilentAXScrollFallback(pid: pid, atCGPoint: targetCGPoint, deltaY: dy, isPrecise: isPrecise) {
            return .delivered(.axScroll)
        }

        if scrollRoute == .axThenPeekAndReturnHID || scrollRoute == .foregroundRaiseThenHID,
           let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) {
            if !isCoveredScrollActive {
                previousAppBeforeCoveredScroll = NSWorkspace.shared.frontmostApplication
                isCoveredScrollActive = true
            }
            _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)

            scrollRestoreTask?.cancel()
            scrollRestoreTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                let ownPID = ProcessInfo.processInfo.processIdentifier
                if let prev = self.previousAppBeforeCoveredScroll,
                   prev.processIdentifier != pid,
                   prev.processIdentifier != ownPID {
                    _ = self.windowMover.activateAndRaiseWindow(pid: prev.processIdentifier, matchingTitle: nil)
                }
                self.previousAppBeforeCoveredScroll = nil
                self.isCoveredScrollActive = false
            }
        }

        let source = makeHIDEventSource()
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: isPrecise ? .pixel : .line,
            wheelCount: 2,
            wheel1: dy,
            wheel2: dx,
            wheel3: 0
        ) else {
            return .delivered(scrollRoute == .directHIDWithoutRaise ? .hidScrollZeroFocus : .peekAndReturnFallback)
        }
        if isPrecise {
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
            event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Int64(dy) << 16)
            event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Int64(dx) << 16)
        }
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)

        let savedCursor = CGEvent(source: nil)?.location
        let resolvedScrollPID = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        let suppressed = suppressOverlappingOwnWindows(at: [targetCGPoint])

        if suppressed.isEmpty {
            CGWarpMouseCursorPosition(targetCGPoint)
            event.location = targetCGPoint
            event.post(tap: .cghidEventTap)
            if let savedCursor {
                restoreHostCursorSafely(savedCursor, targetPID: resolvedScrollPID)
            }
        } else {
            if savedCursorBeforeScrollBurst == nil {
                savedCursorBeforeScrollBurst = savedCursor
            }
            for win in suppressed where !scrollSuppressedWindows.contains(where: { $0 === win }) {
                scrollSuppressedWindows.append(win)
            }
            CGWarpMouseCursorPosition(targetCGPoint)
            event.location = targetCGPoint
            event.post(tap: .cghidEventTap)

            scrollCursorRestoreTask?.cancel()
            scrollCursorRestoreTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(35))
                guard let self, !Task.isCancelled else { return }
                self.restoreSuppressedWindows(self.scrollSuppressedWindows)
                self.scrollSuppressedWindows.removeAll()
                if let saved = self.savedCursorBeforeScrollBurst {
                    self.savedCursorBeforeScrollBurst = nil
                    self.restoreHostCursorSafely(saved, targetPID: resolvedScrollPID)
                }
            }
        }

        return .delivered(scrollRoute == .directHIDWithoutRaise ? .hidScrollZeroFocus : .peekAndReturnFallback)
    }

    public func forwardMouseClickAndFocus(
        localPointAppKit: CGPoint,
        canvasBounds: CGRect,
        clickCount: Int,
        isRightClick: Bool,
        forceForegroundFocus: Bool = false,
        modifiers: NSEvent.ModifierFlags = [],
        normalizedCrop: NormalizedRect,
        fallbackSourceFrameCG: CGRect,
        targetPID: Int32?,
        spec: PinSourceSpec,
        pinPanel: NSPanel?
    ) async -> PassthroughOutcome {
        guard permissionManager.hasEventPassthroughAccess() else { return .needsAccessibility }

        return await enqueueMouseAction { [weak self] in
            guard let self else { return .sourceUnavailable }
            return await self.performSerializedMouseClick(
                localPointAppKit: localPointAppKit,
                canvasBounds: canvasBounds,
                clickCount: clickCount,
                isRightClick: isRightClick,
                forceForegroundFocus: forceForegroundFocus,
                modifiers: modifiers,
                normalizedCrop: normalizedCrop,
                fallbackSourceFrameCG: fallbackSourceFrameCG,
                targetPID: targetPID,
                spec: spec,
                pinPanel: pinPanel
            )
        }
    }

    public func forwardMouseDrag(
        fromAppKit: CGPoint,
        toAppKit: CGPoint,
        canvasBounds: CGRect,
        modifiers: NSEvent.ModifierFlags = [],
        normalizedCrop: NormalizedRect,
        fallbackSourceFrameCG: CGRect,
        targetPID: Int32?,
        spec: PinSourceSpec,
        pinPanel: NSPanel?
    ) async -> PassthroughOutcome {
        guard permissionManager.hasEventPassthroughAccess() else { return .needsAccessibility }

        return await enqueueMouseAction { [weak self] in
            guard let self else { return .sourceUnavailable }
            return await self.performSerializedMouseDrag(
                fromAppKit: fromAppKit,
                toAppKit: toAppKit,
                canvasBounds: canvasBounds,
                modifiers: modifiers,
                normalizedCrop: normalizedCrop,
                fallbackSourceFrameCG: fallbackSourceFrameCG,
                targetPID: targetPID,
                spec: spec,
                pinPanel: pinPanel
            )
        }
    }

    private func enqueueMouseAction(
        _ work: @escaping @MainActor () async -> PassthroughOutcome
    ) async -> PassthroughOutcome {
        let previous = lastMouseActionTask
        let task = Task { @MainActor in
            _ = await previous?.value
            return await work()
        }
        lastMouseActionTask = task
        let outcome = await task.value
        if lastMouseActionTask == task {
            lastMouseActionTask = nil
        }
        return outcome
    }

    private func cancelPendingScrollBurst() {
        scrollRestoreTask?.cancel()
        scrollRestoreTask = nil
        scrollCursorRestoreTask?.cancel()
        scrollCursorRestoreTask = nil
        restoreSuppressedWindows(scrollSuppressedWindows)
        scrollSuppressedWindows.removeAll()
        savedCursorBeforeScrollBurst = nil
        previousAppBeforeCoveredScroll = nil
        isCoveredScrollActive = false
    }

    private func prepareWindowForPointerAction(
        targetPID: Int32?,
        spec: PinSourceSpec,
        fallbackSourceFrameCG: CGRect,
        allowUnminimize: Bool
    ) async -> Result<(pid: Int32?, frameCG: CGRect), PassthroughOutcomeError> {
        let resolvedPID = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        if spec.windowID != nil && resolvedPID == nil {
            return .failure(.unavailable)
        }

        var inspection = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: nil,
            fallbackFrame: fallbackSourceFrameCG
        )

        if !inspection.isOnCurrentSpace {
            if let pid = resolvedPID,
               (NSRunningApplication(processIdentifier: pid)?.isHidden == true ||
                windowMover.isWindowMinimized(pid: pid, matchingTitle: spec.windowTitle)) {
                guard allowUnminimize else {
                    return .failure(.minimized)
                }
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(60))
                inspection = liveWindowInspection(
                    windowID: spec.windowID,
                    targetPoint: nil,
                    fallbackFrame: fallbackSourceFrameCG
                )
                if !inspection.isOnCurrentSpace {
                    return .failure(.minimized)
                }
            } else {
                return .failure(.otherSpace)
            }
        }

        guard let frameCG = inspection.frameCG else {
            return .failure(.unavailable)
        }
        return .success((resolvedPID, frameCG))
    }

    private enum PassthroughOutcomeError: Error {
        case unavailable
        case minimized
        case otherSpace

        var outcome: PassthroughOutcome {
            switch self {
            case .unavailable: return .sourceUnavailable
            case .minimized: return .sourceMinimized
            case .otherSpace: return .sourceOnOtherSpace
            }
        }
    }

    private func performSerializedMouseClick(
        localPointAppKit: CGPoint,
        canvasBounds: CGRect,
        clickCount: Int,
        isRightClick: Bool,
        forceForegroundFocus: Bool,
        modifiers: NSEvent.ModifierFlags,
        normalizedCrop: NormalizedRect,
        fallbackSourceFrameCG: CGRect,
        targetPID: Int32?,
        spec: PinSourceSpec,
        pinPanel: NSPanel?
    ) async -> PassthroughOutcome {
        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
        let clickRoute = SilentPassthroughRouter.decideClickStrategy(
            mode: passthroughMode,
            capability: capability,
            forceForegroundFocus: forceForegroundFocus,
            clickCount: clickCount,
            isRightClick: isRightClick
        )

        let prep = await prepareWindowForPointerAction(
            targetPID: targetPID,
            spec: spec,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            allowUnminimize: clickRoute == .foregroundFocusAndClick || clickRoute == .peekAndReturnHIDClick
        )
        let resolvedPID: Int32?
        let initialFrame: CGRect
        switch prep {
        case .success(let value):
            resolvedPID = value.pid
            initialFrame = value.frameCG
        case .failure(let err):
            return err.outcome
        }

        if clickRoute == .axPressOnly || clickRoute == .axShowMenuOnly {
            guard let pid = resolvedPID else { return .sourceUnavailable }
            let targetCGPoint = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
                pointInCanvasAppKit: localPointAppKit,
                canvasBounds: canvasBounds,
                sourceFrameCG: initialFrame,
                normalizedCrop: normalizedCrop
            )
            if let axChannel = silentAX.trySilentAXClick(
                pid: pid,
                atCGPoint: targetCGPoint,
                isRightClick: isRightClick,
                capability: capability
            ) {
                return .delivered(axChannel)
            }
            return .silentAXUnsupported
        }

        if clickRoute == .axUnsupported {
            return .silentAXUnsupported
        }

        cancelPendingScrollBurst()

        let previousApp = NSWorkspace.shared.frontmostApplication
        let savedCursor = CGEvent(source: nil)?.location

        let initialTargetCG = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: localPointAppKit,
            canvasBounds: canvasBounds,
            sourceFrameCG: initialFrame,
            normalizedCrop: normalizedCrop
        )
        let coveredCheck = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: initialTargetCG,
            fallbackFrame: initialFrame
        )

        if let pid = resolvedPID {
            let needsActivate = (previousApp?.processIdentifier != pid) || coveredCheck.isCoveredAtPoint
            if needsActivate {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }

        let liveFrame = liveWindowInspection(windowID: spec.windowID, targetPoint: nil, fallbackFrame: initialFrame).frameCG
            ?? initialFrame
        let targetCGPoint = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: localPointAppKit,
            canvasBounds: canvasBounds,
            sourceFrameCG: liveFrame,
            normalizedCrop: normalizedCrop
        )

        let suppressed = suppressOverlappingOwnWindows(at: [targetCGPoint])
        if !suppressed.isEmpty {
            try? await Task.sleep(for: .milliseconds(8))
        }

        let source = makeHIDEventSource()
        let cgFlags = cleanCGEventFlags(from: modifiers, stripShift: forceForegroundFocus)
        let downType: CGEventType = isRightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRightClick ? .rightMouseUp : .leftMouseUp
        let btn: CGMouseButton = isRightClick ? .right : .left
        let clicks = Int64(max(1, clickCount))

        CGWarpMouseCursorPosition(targetCGPoint)
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: targetCGPoint, mouseButton: .left) {
            move.flags = cgFlags
            move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            move.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(6))
        }

        if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: targetCGPoint, mouseButton: btn),
           let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: targetCGPoint, mouseButton: btn) {
            down.flags = cgFlags
            up.flags = cgFlags
            down.setIntegerValueField(.mouseEventClickState, value: clicks)
            up.setIntegerValueField(.mouseEventClickState, value: clicks)
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(14))
            up.post(tap: .cghidEventTap)
        }

        try? await Task.sleep(for: .milliseconds(16))
        restoreSuppressedWindows(suppressed)
        if let savedCursor {
            restoreHostCursorSafely(savedCursor, targetPID: resolvedPID)
        }

        if clickRoute == .peekAndReturnHIDClick {
            try? await Task.sleep(for: .milliseconds(30))
            let ownPID = ProcessInfo.processInfo.processIdentifier
            if let prev = previousApp,
               prev.processIdentifier != resolvedPID,
               prev.processIdentifier != ownPID {
                _ = windowMover.activateAndRaiseWindow(pid: prev.processIdentifier, matchingTitle: nil)
            }
            return .delivered(.peekAndReturnClick)
        }

        return .delivered(.foregroundFocus)
    }

    private func performSerializedMouseDrag(
        fromAppKit: CGPoint,
        toAppKit: CGPoint,
        canvasBounds: CGRect,
        modifiers: NSEvent.ModifierFlags,
        normalizedCrop: NormalizedRect,
        fallbackSourceFrameCG: CGRect,
        targetPID: Int32?,
        spec: PinSourceSpec,
        pinPanel: NSPanel?
    ) async -> PassthroughOutcome {
        let forceFocus = modifiers.contains(.shift)
        if passthroughMode == .silentStrict && !forceFocus {
            return .silentAXUnsupported
        }

        let prep = await prepareWindowForPointerAction(
            targetPID: targetPID,
            spec: spec,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            allowUnminimize: true
        )
        let resolvedPID: Int32?
        let initialFrame: CGRect
        switch prep {
        case .success(let value):
            resolvedPID = value.pid
            initialFrame = value.frameCG
        case .failure(let err):
            return err.outcome
        }

        cancelPendingScrollBurst()

        let previousApp = NSWorkspace.shared.frontmostApplication
        let savedCursor = CGEvent(source: nil)?.location

        let initialStartCG = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: fromAppKit,
            canvasBounds: canvasBounds,
            sourceFrameCG: initialFrame,
            normalizedCrop: normalizedCrop
        )
        let coveredCheck = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: initialStartCG,
            fallbackFrame: initialFrame
        )

        if let pid = resolvedPID {
            let needsActivate = (previousApp?.processIdentifier != pid) || coveredCheck.isCoveredAtPoint
            if needsActivate {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }

        let liveFrame = liveWindowInspection(windowID: spec.windowID, targetPoint: nil, fallbackFrame: initialFrame).frameCG
            ?? initialFrame
        let startCG = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: fromAppKit,
            canvasBounds: canvasBounds,
            sourceFrameCG: liveFrame,
            normalizedCrop: normalizedCrop
        )
        let endCG = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: toAppKit,
            canvasBounds: canvasBounds,
            sourceFrameCG: liveFrame,
            normalizedCrop: normalizedCrop
        )
        let midCG = CGPoint(x: (startCG.x + endCG.x) * 0.5, y: (startCG.y + endCG.y) * 0.5)

        let suppressed = suppressOverlappingOwnWindows(at: [startCG, midCG, endCG])
        if !suppressed.isEmpty {
            try? await Task.sleep(for: .milliseconds(8))
        }

        let source = makeHIDEventSource()
        let cgFlags = cleanCGEventFlags(from: modifiers, stripShift: forceFocus)

        CGWarpMouseCursorPosition(startCG)
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: startCG, mouseButton: .left) {
            move.flags = cgFlags
            move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            move.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(6))
        }

        if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: startCG, mouseButton: .left) {
            down.flags = cgFlags
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(10))
        }

        let steps = 6
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let pt = CGPoint(
                x: startCG.x + (endCG.x - startCG.x) * t,
                y: startCG.y + (endCG.y - startCG.y) * t
            )
            CGWarpMouseCursorPosition(pt)
            if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                drag.flags = cgFlags
                drag.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                drag.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(6))
        }

        if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: endCG, mouseButton: .left) {
            up.flags = cgFlags
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            up.post(tap: .cghidEventTap)
        }

        try? await Task.sleep(for: .milliseconds(16))
        restoreSuppressedWindows(suppressed)
        if let savedCursor {
            restoreHostCursorSafely(savedCursor, targetPID: resolvedPID)
        }

        if passthroughMode == .legacyPeekAndReturn {
            try? await Task.sleep(for: .milliseconds(30))
            let ownPID = ProcessInfo.processInfo.processIdentifier
            if let prev = previousApp,
               prev.processIdentifier != resolvedPID,
               prev.processIdentifier != ownPID {
                _ = windowMover.activateAndRaiseWindow(pid: prev.processIdentifier, matchingTitle: nil)
            }
        }

        return .delivered(.hidDrag)
    }

    public func trySilentAXClickButton(
        matchingText: String,
        targetPID: Int32?,
        spec: PinSourceSpec
    ) -> Bool {
        guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
            return false
        }
        let capability = SilentPassthroughRouter.classifyCapability(
            bundleID: spec.bundleID,
            appName: spec.appName
        )
        return silentAX.trySilentAXClickButton(
            pid: pid,
            matchingText: matchingText,
            capability: capability
        )
    }

    private func makeHIDEventSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0.0
        return source
    }

    private func suppressOverlappingOwnWindows(at pointsCG: [CGPoint]) -> [NSWindow] {
        guard !pointsCG.isEmpty else { return [] }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900
        var suppressed: [NSWindow] = []
        for win in NSApp?.windows ?? [] {
            guard win.isVisible, !win.ignoresMouseEvents else { continue }
            let f = win.frame
            let winCG = CGRect(
                x: f.minX,
                y: primaryHeight - f.maxY,
                width: f.width,
                height: f.height
            ).insetBy(dx: -4, dy: -4)
            if pointsCG.contains(where: { winCG.contains($0) }) {
                win.ignoresMouseEvents = true
                suppressed.append(win)
            }
        }
        return suppressed
    }

    private func restoreSuppressedWindows(_ windows: [NSWindow]) {
        for win in windows {
            win.ignoresMouseEvents = false
        }
    }

    private func cleanCGEventFlags(from modifiers: NSEvent.ModifierFlags, stripShift: Bool) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if !stripShift && modifiers.contains(.shift) { flags.insert(.maskShift) }
        return flags
    }

    private func liveWindowInspection(
        windowID: UInt32?,
        targetPoint: CGPoint?,
        fallbackFrame: CGRect?
    ) -> (frameCG: CGRect?, isOnCurrentSpace: Bool, isCoveredAtPoint: Bool) {
        guard let windowID else {
            return (fallbackFrame, true, false)
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let onScreenList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []

        if let targetIdx = onScreenList.firstIndex(where: { ($0[kCGWindowNumber as String] as? UInt32) == windowID }) {
            let entry = onScreenList[targetIdx]
            let frameCG: CGRect?
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary {
                frameCG = CGRect(dictionaryRepresentation: boundsDict)
            } else {
                frameCG = fallbackFrame
            }

            var covered = false
            if let pt = targetPoint {
                for aboveEntry in onScreenList[..<targetIdx] {
                    let layer = (aboveEntry[kCGWindowLayer as String] as? Int) ?? 0
                    let ownerPID = (aboveEntry[kCGWindowOwnerPID as String] as? Int32) ?? 0
                    let alpha = (aboveEntry[kCGWindowAlpha as String] as? Double) ?? 1.0
                    guard layer == 0, ownerPID != ownPID, alpha > 0.05 else { continue }
                    if let boundsDict = aboveEntry[kCGWindowBounds as String] as? NSDictionary,
                       let rect = CGRect(dictionaryRepresentation: boundsDict),
                       rect.contains(pt) {
                        covered = true
                        break
                    }
                }
            }
            return (frameCG, true, covered)
        }

        // Not visible in current Space's on-screen list; inspect full list to still provide bounds if needed
        let anyList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] ?? []
        let frameCG: CGRect?
        if let entry = anyList.first,
           let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary {
            frameCG = CGRect(dictionaryRepresentation: boundsDict)
        } else {
            frameCG = fallbackFrame
        }
        return (frameCG, false, true)
    }

    // MARK: - Tier 1 Terminal Channels

    private func tryTier1TerminalDelivery(
        command: QuickActCommand,
        flavor: TerminalFlavor,
        windowTitle: String
    ) async -> QuickActDeliveryResult? {
        if windowTitle.lowercased().contains("tmux"),
           let tmuxPath = findExecutable(["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]),
           let payload = terminalStringPayload(for: command),
           await runProcess(executable: tmuxPath, arguments: tmuxArguments(for: payload, command: command)) {
            return .delivered(tier: .tier1CLI, message: "已通过 tmux 发送")
        }

        switch flavor {
        case .iterm2:
            if await deliverToITerm2(command: command) {
                return .delivered(tier: .tier1AppleScript, message: "已通过 iTerm2 发送")
            }
            return nil

        case .appleTerminal:
            if await deliverToAppleTerminal(command: command) {
                return .delivered(tier: .tier1AppleScript, message: "已通过终端发送")
            }
            return nil

        case .wezterm:
            if let wezPath = findExecutable(["/opt/homebrew/bin/wezterm", "/usr/local/bin/wezterm"]),
               let text = rawCommandBytes(for: command),
               await runProcess(executable: wezPath, arguments: ["cli", "send-text", "--no-paste", text]) {
                return .delivered(tier: .tier1CLI, message: "已通过 WezTerm 发送")
            }
            return nil

        case .kitty:
            if let kittyPath = findExecutable(["/opt/homebrew/bin/kitty", "/usr/local/bin/kitty"]),
               let text = rawCommandBytes(for: command),
               await runProcess(executable: kittyPath, arguments: ["@", "send-text", "--", text]) {
                return .delivered(tier: .tier1CLI, message: "已通过 Kitty 静默发送")
            }
            return nil

        default:
            return nil
        }
    }

    // MARK: - Silent PID-Scoped Input Channel (M3.5)

    private func dispatchSilentPIDCommand(_ command: QuickActCommand, toPID pid: Int32) async -> Bool {
        switch command {
        case .approveYes:
            return await postSilentUnicodeTextToPid("y", pressReturn: true, pid: pid)
        case .rejectNo:
            return await postSilentUnicodeTextToPid("n", pressReturn: true, pid: pid)
        case .interruptCtrlC:
            return postSilentKeyToPid(keyCode: 8, flags: .maskControl, pid: pid)
        case .sendText(let text, let pressReturn):
            return await postSilentUnicodeTextToPid(text, pressReturn: pressReturn, pid: pid)
        case .mediaPlayPause:
            return postSilentKeyToPid(keyCode: 49, flags: [], pid: pid)
        case .mediaRewind5s:
            return postSilentKeyToPid(keyCode: 123, flags: [], pid: pid)
        case .mediaMute:
            return postSilentKeyToPid(keyCode: 46, flags: [], pid: pid)
        case .mediaSpeedUp:
            return postSilentKeyToPid(keyCode: 47, flags: .maskShift, pid: pid)
        case .browserRefresh:
            return postSilentKeyToPid(keyCode: 15, flags: .maskCommand, pid: pid)
        case .axClickButton, .aiSilentAction, .openQuickInput, .dockToEdge, .toggleWindowZoom,
             .aiDiagnose, .openReplay, .toggleScrollPassthrough, .ocrFullFrame,
             .ocrEyedropper, .locateSource, .pullToCurrentSpace:
            return true
        }
    }

    private func postSilentSubmitKey(_ hotkey: SendSubmitHotkey, pid: Int32) -> Bool {
        switch hotkey {
        case .returnKey:
            return postSilentKeyToPid(keyCode: 36, flags: [], pid: pid)
        case .cmdReturn:
            return postSilentKeyToPid(keyCode: 36, flags: .maskCommand, pid: pid)
        case .shiftReturn:
            return postSilentKeyToPid(keyCode: 36, flags: .maskShift, pid: pid)
        case .none:
            return true
        }
    }

    private func postSilentUnicodeTextToPid(_ text: String, pressReturn: Bool, pid: Int32) async -> Bool {
        let chunks = SilentPassthroughRouter.chunkUTF16Units(for: text, maxUnitsPerChunk: 16)
        for (index, chunk) in chunks.enumerated() {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
            else {
                return false
            }
            var buffer = chunk
            down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
            up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            down.postToPid(pid)
            up.postToPid(pid)
            if index + 1 < chunks.count {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        if pressReturn {
            return postSilentKeyToPid(keyCode: 36, flags: [], pid: pid)
        }
        return true
    }

    private func postSilentKeyToPid(keyCode: CGKeyCode, flags: CGEventFlags, pid: Int32) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
        else {
            return false
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    // MARK: - Mobile Companion Remote Control (Window-Fenced)

    public func forwardRemoteClick(
        nx: Double,
        ny: Double,
        clickCount: Int = 1,
        isRightClick: Bool = false,
        allowPullFromOtherSpace: Bool = true,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect
    ) async -> RemotePointerOutcome {
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }

        let result = await enqueueMouseAction { [weak self] () -> PassthroughOutcome in
            guard let self else { return .sourceUnavailable }
            return await self.performRemoteClickInternal(
                nx: nx,
                ny: ny,
                clickCount: clickCount,
                isRightClick: isRightClick,
                allowPullFromOtherSpace: allowPullFromOtherSpace,
                spec: spec,
                targetPID: targetPID,
                fallbackSourceFrameCG: fallbackSourceFrameCG
            )
        }

        return mapToRemoteOutcome(result)
    }

    public func forwardRemoteDrag(
        fromNx: Double,
        fromNy: Double,
        toNx: Double,
        toNy: Double,
        allowPullFromOtherSpace: Bool = true,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect
    ) async -> RemotePointerOutcome {
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }

        let result = await enqueueMouseAction { [weak self] () -> PassthroughOutcome in
            guard let self else { return .sourceUnavailable }
            return await self.performRemoteDragInternal(
                fromNx: fromNx,
                fromNy: fromNy,
                toNx: toNx,
                toNy: toNy,
                allowPullFromOtherSpace: allowPullFromOtherSpace,
                spec: spec,
                targetPID: targetPID,
                fallbackSourceFrameCG: fallbackSourceFrameCG
            )
        }

        return mapToRemoteOutcome(result)
    }

    private func mapToRemoteOutcome(_ outcome: PassthroughOutcome) -> RemotePointerOutcome {
        switch outcome {
        case .delivered(let channel):
            return .delivered(channel.feedbackLabel)
        case .needsAccessibility:
            return .needsAccessibility
        case .sourceOnOtherSpace:
            return .sourceOnOtherSpace
        case .sourceMinimized:
            return .sourceMinimized
        case .sourceUnavailable:
            return .sourceUnavailable
        case .silentAXUnsupported:
            return .blockedByCoveringWindow
        }
    }

    private func prepareRemoteWindowLiveFrame(
        anchorNx: Double,
        anchorNy: Double,
        allowPullFromOtherSpace: Bool,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect
    ) async -> Result<CGRect, PassthroughOutcomeError> {
        let resolvedPID = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        if spec.windowID != nil && resolvedPID == nil {
            return .failure(.unavailable)
        }

        var inspection = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: nil,
            fallbackFrame: fallbackSourceFrameCG
        )

        if !inspection.isOnCurrentSpace {
            if let pid = resolvedPID,
               (NSRunningApplication(processIdentifier: pid)?.isHidden == true ||
                windowMover.isWindowMinimized(pid: pid, matchingTitle: spec.windowTitle)) {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(70))
                inspection = liveWindowInspection(
                    windowID: spec.windowID,
                    targetPoint: nil,
                    fallbackFrame: fallbackSourceFrameCG
                )
            } else if allowPullFromOtherSpace, let pid = resolvedPID {
                let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                    ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
                let primaryHeight = NSScreen.screens.first?.frame.height ?? visible.height
                _ = windowMover.pullWindowToCurrentSpace(
                    pid: pid,
                    matchingTitle: spec.windowTitle,
                    targetVisibleFrameAppKit: visible,
                    primaryScreenHeight: primaryHeight
                )
                try? await Task.sleep(for: .milliseconds(90))
                inspection = liveWindowInspection(
                    windowID: spec.windowID,
                    targetPoint: nil,
                    fallbackFrame: fallbackSourceFrameCG
                )
            }
            if !inspection.isOnCurrentSpace {
                return .failure(.otherSpace)
            }
        }

        guard let initialFrame = inspection.frameCG else {
            return .failure(.unavailable)
        }

        cancelPendingScrollBurst()

        if let pid = resolvedPID {
            let previousApp = NSWorkspace.shared.frontmostApplication
            let initialTargetCG = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
                nx: anchorNx,
                ny: anchorNy,
                sourceFrameCG: initialFrame,
                normalizedCrop: spec.normalizedCrop
            )
            let coveredCheck = liveWindowInspection(
                windowID: spec.windowID,
                targetPoint: initialTargetCG,
                fallbackFrame: initialFrame
            )
            if (previousApp?.processIdentifier != pid) || coveredCheck.isCoveredAtPoint {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(55))
            }
        }

        let liveFrame = liveWindowInspection(
            windowID: spec.windowID,
            targetPoint: nil,
            fallbackFrame: initialFrame
        ).frameCG ?? initialFrame
        return .success(liveFrame)
    }

    private func performRemoteClickInternal(
        nx: Double,
        ny: Double,
        clickCount: Int,
        isRightClick: Bool,
        allowPullFromOtherSpace: Bool,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect
    ) async -> PassthroughOutcome {
        let liveFrame: CGRect
        if spec.kind == .display || spec.kind == .pinnedDesktop {
            liveFrame = CGDisplayBounds(spec.displayID ?? CGMainDisplayID())
        } else {
            switch await prepareRemoteWindowLiveFrame(
                anchorNx: nx,
                anchorNy: ny,
                allowPullFromOtherSpace: allowPullFromOtherSpace,
                spec: spec,
                targetPID: targetPID,
                fallbackSourceFrameCG: fallbackSourceFrameCG
            ) {
            case .success(let frame): liveFrame = frame
            case .failure(let err): return err.outcome
            }
        }

        let targetCGPoint = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: nx,
            ny: ny,
            sourceFrameCG: liveFrame,
            normalizedCrop: spec.normalizedCrop
        )

        let resolvedPID = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        if !isFullDesktop {
            guard isPointWithinAppOrPopupFence(targetCGPoint, primaryFrameCG: liveFrame, pid: resolvedPID) else {
                return .silentAXUnsupported
            }
        }

        if !isFullDesktop && spec.windowID != nil {
            let postRaiseCover = liveWindowInspection(
                windowID: spec.windowID,
                targetPoint: targetCGPoint,
                fallbackFrame: liveFrame
            )
            if postRaiseCover.isCoveredAtPoint && !isPointInsideSamePIDFloatingWindow(targetCGPoint, pid: resolvedPID) {
                DiagnosticLogger.ui.warning("Remote click blocked by covering window/system modal at \(NSStringFromPoint(targetCGPoint))")
                return .silentAXUnsupported
            }
        }

        let suppressed = suppressOverlappingOwnWindows(at: [targetCGPoint])
        if !suppressed.isEmpty {
            try? await Task.sleep(for: .milliseconds(8))
        }

        let savedCursor = CGEvent(source: nil)?.location
        let source = makeHIDEventSource()
        let downType: CGEventType = isRightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRightClick ? .rightMouseUp : .leftMouseUp
        let btn: CGMouseButton = isRightClick ? .right : .left
        let clicks = Int64(max(1, min(clickCount, 3)))

        CGWarpMouseCursorPosition(targetCGPoint)
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: targetCGPoint, mouseButton: .left) {
            move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            move.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(6))
        }

        if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: targetCGPoint, mouseButton: btn),
           let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: targetCGPoint, mouseButton: btn) {
            down.setIntegerValueField(.mouseEventClickState, value: clicks)
            up.setIntegerValueField(.mouseEventClickState, value: clicks)
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
            up.post(tap: .cghidEventTap)
        }

        try? await Task.sleep(for: .milliseconds(14))
        restoreSuppressedWindows(suppressed)
        if let savedCursor {
            restoreHostCursorSafely(savedCursor, targetPID: isFullDesktop ? nil : resolvedPID)
        }

        return .delivered(.foregroundFocus)
    }

    private func performRemoteDragInternal(
        fromNx: Double,
        fromNy: Double,
        toNx: Double,
        toNy: Double,
        allowPullFromOtherSpace: Bool,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect
    ) async -> PassthroughOutcome {
        let liveFrame: CGRect
        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        if isFullDesktop {
            liveFrame = CGDisplayBounds(spec.displayID ?? CGMainDisplayID())
        } else {
            switch await prepareRemoteWindowLiveFrame(
                anchorNx: fromNx,
                anchorNy: fromNy,
                allowPullFromOtherSpace: allowPullFromOtherSpace,
                spec: spec,
                targetPID: targetPID,
                fallbackSourceFrameCG: fallbackSourceFrameCG
            ) {
            case .success(let frame): liveFrame = frame
            case .failure(let err): return err.outcome
            }
        }

        let startCG = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: fromNx,
            ny: fromNy,
            sourceFrameCG: liveFrame,
            normalizedCrop: spec.normalizedCrop
        )
        let endCG = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: toNx,
            ny: toNy,
            sourceFrameCG: liveFrame,
            normalizedCrop: spec.normalizedCrop
        )

        let resolvedDragPID = isFullDesktop ? nil : resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        if !isFullDesktop {
            guard isPointWithinAppOrPopupFence(startCG, primaryFrameCG: liveFrame, pid: resolvedDragPID),
                  isPointWithinAppOrPopupFence(endCG, primaryFrameCG: liveFrame, pid: resolvedDragPID)
            else {
                return .silentAXUnsupported
            }
            if spec.windowID != nil {
                let postRaiseCover = liveWindowInspection(
                    windowID: spec.windowID,
                    targetPoint: startCG,
                    fallbackFrame: liveFrame
                )
                if postRaiseCover.isCoveredAtPoint && !isPointInsideSamePIDFloatingWindow(startCG, pid: resolvedDragPID) {
                    return .silentAXUnsupported
                }
            }
        }

        let midCG = CGPoint(x: (startCG.x + endCG.x) * 0.5, y: (startCG.y + endCG.y) * 0.5)
        let suppressed = suppressOverlappingOwnWindows(at: [startCG, midCG, endCG])
        if !suppressed.isEmpty {
            try? await Task.sleep(for: .milliseconds(8))
        }

        let savedCursor = CGEvent(source: nil)?.location
        let source = makeHIDEventSource()

        CGWarpMouseCursorPosition(startCG)
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: startCG, mouseButton: .left) {
            move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            move.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(6))
        }

        if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: startCG, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            down.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(12))
        }

        let steps = 8
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let pt = CGPoint(
                x: startCG.x + (endCG.x - startCG.x) * t,
                y: startCG.y + (endCG.y - startCG.y) * t
            )
            CGWarpMouseCursorPosition(pt)
            if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                drag.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                drag.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(6))
        }

        if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: endCG, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            up.post(tap: .cghidEventTap)
        }

        try? await Task.sleep(for: .milliseconds(14))
        restoreSuppressedWindows(suppressed)
        if let savedCursor {
            restoreHostCursorSafely(savedCursor, targetPID: resolvedDragPID)
        }

        return .delivered(.hidDrag)
    }

    public func forwardRemoteScroll(
        nx: Double,
        ny: Double,
        deltaX: Int32,
        deltaY: Int32,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect
    ) -> RemotePointerOutcome {
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }
        guard deltaX != 0 || deltaY != 0 else {
            return .delivered("无滚动位移")
        }

        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        let liveFrame: CGRect
        if isFullDesktop {
            liveFrame = CGDisplayBounds(spec.displayID ?? CGMainDisplayID())
        } else {
            let inspection = liveWindowInspection(
                windowID: spec.windowID,
                targetPoint: nil,
                fallbackFrame: fallbackSourceFrameCG
            )
            guard inspection.isOnCurrentSpace else {
                return .sourceOnOtherSpace
            }
            guard let frame = inspection.frameCG else {
                return .sourceUnavailable
            }
            liveFrame = frame
        }

        let targetCGPoint = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: nx,
            ny: ny,
            sourceFrameCG: liveFrame,
            normalizedCrop: spec.normalizedCrop
        )
        let resolvedScrollPID = isFullDesktop ? nil : resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        if !isFullDesktop {
            guard isPointWithinAppOrPopupFence(targetCGPoint, primaryFrameCG: liveFrame, pid: resolvedScrollPID) else {
                return .outOfWindowFence
            }

            let covered = liveWindowInspection(
                windowID: spec.windowID,
                targetPoint: targetCGPoint,
                fallbackFrame: liveFrame
            ).isCoveredAtPoint

            if covered, let pid = resolvedScrollPID {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
            }
        }

        let source = makeHIDEventSource()
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) else {
            return .sourceUnavailable
        }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(deltaY))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(deltaX))
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Int64(deltaY) << 16)
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Int64(deltaX) << 16)
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)

        let savedCursor = CGEvent(source: nil)?.location
        let suppressed = suppressOverlappingOwnWindows(at: [targetCGPoint])
        CGWarpMouseCursorPosition(targetCGPoint)
        event.location = targetCGPoint
        event.post(tap: .cghidEventTap)
        restoreSuppressedWindows(suppressed)
        if let savedCursor {
            restoreHostCursorSafely(savedCursor, targetPID: resolvedScrollPID)
        }
        return .delivered("已滚动目标窗")
    }

    public func deliverRemoteSpecialKey(
        _ key: RemoteSpecialKey,
        spec: PinSourceSpec,
        targetPID: Int32?
    ) async -> QuickActDeliveryResult {
        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        if key == .ctrlC && !isFullDesktop {
            return await deliver(
                command: .interruptCtrlC,
                spec: spec,
                targetPID: targetPID,
                visibleOCRContext: "",
                bypassSafetyCheck: true
            )
        }

        guard permissionManager.hasAccessibilityAccess() else {
            return .needsAccessibilityPermission(actionSummary: "发送按键 \(key.rawValue)")
        }

        let keySpec: (code: CGKeyCode, flags: CGEventFlags) = {
            switch key {
            case .escape: return (53, [])
            case .tab: return (48, [])
            case .up: return (126, [])
            case .down: return (125, [])
            case .left: return (123, [])
            case .right: return (124, [])
            case .returnKey: return (36, [])
            case .backspace: return (51, [])
            case .space: return (49, [])
            case .ctrlC: return (8, .maskControl)
            case .ctrlL: return (37, .maskControl)
            case .cmdA: return (0, .maskCommand)
            case .cmdC: return (8, .maskCommand)
            case .cmdV: return (9, .maskCommand)
            case .cmdZ: return (6, .maskCommand)
            case .browserBack: return (123, .maskCommand)
            }
        }()

        if isFullDesktop {
            let ok = postKey(keyCode: keySpec.code, flags: keySpec.flags)
            return ok
                ? .delivered(tier: .tier2WindowRaise, message: "已在整屏模式发送按键 \(key.rawValue)")
                : .failed("整屏模式发送按键 \(key.rawValue) 失败")
        }

        guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
            return .failed("未找到运行中的 \(spec.appName)")
        }

        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
        if capability.supportsSilentPIDKeyboard,
           postSilentKeyToPid(keyCode: keySpec.code, flags: keySpec.flags, pid: pid) {
            return .delivered(tier: .tier1BackgroundEvent, message: "已后台发送按键 \(key.rawValue)")
        }

        _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
        try? await Task.sleep(for: .milliseconds(60))
        let ok = postKey(keyCode: keySpec.code, flags: keySpec.flags)
        return ok
            ? .delivered(tier: .tier2WindowRaise, message: "已置前发送按键 \(key.rawValue)")
            : .failed("发送按键 \(key.rawValue) 失败")
    }

    // MARK: - Popover-Aware Cursor Restore (Clean-Room MIT reference: OpenUU)

    private static func hasOpenFloatingPopover(forPID pid: Int32) -> Bool {
        guard pid > 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid else { return false }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { return false }
            return FloatingPopoverHeuristic.isBlockingPopoverWindow(
                layer: layer,
                alpha: alpha,
                width: Double(rect.width),
                height: Double(rect.height)
            )
        }
    }

    private func restoreHostCursorSafely(
        _ savedCursor: CGPoint,
        targetPID: Int32?,
        forceImmediate: Bool = false
    ) {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil

        guard !forceImmediate, let pid = targetPID, Self.hasOpenFloatingPopover(forPID: pid) else {
            CGWarpMouseCursorPosition(savedCursor)
            return
        }

        popoverCursorRestoreTask = Task { @MainActor [weak self] in
            defer { self?.popoverCursorRestoreTask = nil }
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled else { return }
                guard self.remoteTakeoverState.pressedButtons.isEmpty else { continue }
                if !Self.hasOpenFloatingPopover(forPID: pid) {
                    CGWarpMouseCursorPosition(savedCursor)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            CGWarpMouseCursorPosition(savedCursor)
        }
    }

    // MARK: - v1.0 Real-Time Streaming WebSocket Takeover Inputs

    public func beginRemoteTakeoverSession(pinID: UUID) {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil
        if remoteTakeoverState.activePinID != nil && remoteTakeoverState.activePinID != pinID {
            releaseAllHeldRemoteInputs()
            remoteTakeoverState.currentPointerCG = nil
        }
        if remoteTakeoverState.savedCursorAtSessionStart == nil {
            remoteTakeoverState.savedCursorAtSessionStart = CGEvent(source: nil)?.location
        }
        remoteTakeoverState.activePinID = pinID
    }

    public func endRemoteTakeoverSession(restoreCursor: Bool) {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil
        releaseAllHeldRemoteInputs()
        if restoreCursor, let saved = remoteTakeoverState.savedCursorAtSessionStart {
            restoreHostCursorSafely(saved, targetPID: nil, forceImmediate: true)
        }
        remoteTakeoverState.activePinID = nil
        remoteTakeoverState.savedCursorAtSessionStart = nil
        remoteTakeoverState.currentPointerCG = nil
    }

    public func releaseAllHeldRemoteInputs() {
        let source = makeHIDEventSource()
        let releasePt = remoteTakeoverState.currentPointerCG
            ?? CGEvent(source: nil)?.location
            ?? remoteTakeoverState.savedCursorAtSessionStart
            ?? .zero

        for button in remoteTakeoverState.pressedButtons {
            let (eventType, cgBtn) = mouseEventMapping(button: button, phase: .up)
            if let ev = CGEvent(mouseEventSource: source, mouseType: eventType, mouseCursorPosition: releasePt, mouseButton: cgBtn) {
                ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                ev.post(tap: .cghidEventTap)
            }
        }
        remoteTakeoverState.pressedButtons.removeAll()

        for keyCode in remoteTakeoverState.pressedKeyCodes {
            if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                up.post(tap: .cghidEventTap)
            }
        }
        remoteTakeoverState.pressedKeyCodes.removeAll()

        if !remoteTakeoverState.activeModifierFlags.isEmpty {
            if let resetFlags = CGEvent(source: source) {
                resetFlags.type = .flagsChanged
                resetFlags.flags = []
                resetFlags.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                resetFlags.post(tap: .cghidEventTap)
            }
            remoteTakeoverState.activeModifierFlags = []
        }
    }

    public func handleRemotePointerMove(
        nx: Double?,
        ny: Double?,
        dx: Double?,
        dy: Double?,
        isRelative: Bool,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect,
        stageDisplayID: CGDirectDisplayID?
    ) -> RemotePointerOutcome {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }
        guard let ctx = resolveStreamingTargetContext(
            spec: spec,
            targetPID: targetPID,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            stageDisplayID: stageDisplayID
        ) else {
            return .sourceUnavailable
        }

        let targetPoint = resolveStreamingPointerPoint(
            nx: nx,
            ny: ny,
            dx: dx,
            dy: dy,
            isRelative: isRelative,
            targetFrameCG: ctx.frameCG,
            crop: ctx.effectiveCrop,
            enforceFenceInset: !ctx.isFullDesktop && stageDisplayID == nil
        )
        if !ctx.isFullDesktop && stageDisplayID == nil {
            guard isPointWithinAppOrPopupFence(targetPoint, primaryFrameCG: ctx.frameCG, pid: ctx.resolvedPID) else {
                return .outOfWindowFence
            }
        }

        remoteTakeoverState.currentPointerCG = targetPoint
        let suppressed = suppressOverlappingOwnWindows(at: [targetPoint])
        CGWarpMouseCursorPosition(targetPoint)
        if let activeBtn = remoteTakeoverState.pressedButtons.first {
            postMouseEvent(
                button: activeBtn,
                phase: .drag,
                point: targetPoint,
                clickCount: 1,
                flags: remoteTakeoverState.activeModifierFlags
            )
        } else {
            postMouseEvent(
                button: .left,
                phase: .move,
                point: targetPoint,
                clickCount: 0,
                flags: remoteTakeoverState.activeModifierFlags
            )
        }
        restoreSuppressedWindows(suppressed)
        return .delivered("指针已移动")
    }

    public func handleRemotePointerDown(
        nx: Double?,
        ny: Double?,
        button: CompanionMouseButton,
        clickCount: Int,
        modifiers: CompanionKeyModifiers?,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect,
        stageDisplayID: CGDirectDisplayID?
    ) async -> RemotePointerOutcome {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }
        guard var ctx = resolveStreamingTargetContext(
            spec: spec,
            targetPID: targetPID,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            stageDisplayID: stageDisplayID
        ) else {
            return .sourceUnavailable
        }

        if !ctx.isFullDesktop, let pid = ctx.resolvedPID {
            let needsRaise = (NSWorkspace.shared.frontmostApplication?.processIdentifier != pid)
            if stageDisplayID == nil {
                let probe = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
                    nx: nx ?? 0.5,
                    ny: ny ?? 0.5,
                    sourceFrameCG: ctx.frameCG,
                    normalizedCrop: ctx.effectiveCrop
                )
                let inspect = liveWindowInspection(windowID: spec.windowID, targetPoint: probe, fallbackFrame: ctx.frameCG)
                if needsRaise || inspect.isCoveredAtPoint {
                    _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                    try? await Task.sleep(for: .milliseconds(45))
                    ctx.frameCG = liveWindowInspection(windowID: spec.windowID, targetPoint: nil, fallbackFrame: ctx.frameCG).frameCG ?? ctx.frameCG
                }
            } else if needsRaise {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(45))
            }
        }

        let targetPoint = resolveStreamingPointerPoint(
            nx: nx,
            ny: ny,
            dx: nil,
            dy: nil,
            isRelative: false,
            targetFrameCG: ctx.frameCG,
            crop: ctx.effectiveCrop,
            enforceFenceInset: false
        )

        if !ctx.isFullDesktop && stageDisplayID == nil {
            guard isPointWithinAppOrPopupFence(targetPoint, primaryFrameCG: ctx.frameCG, pid: ctx.resolvedPID) else {
                return .outOfWindowFence
            }
        }

        let suppressed = suppressOverlappingOwnWindows(at: [targetPoint])
        remoteTakeoverState.currentPointerCG = targetPoint
        remoteTakeoverState.pressedButtons.insert(button)
        let flags = cgFlags(from: modifiers)
        CGWarpMouseCursorPosition(targetPoint)
        postMouseEvent(button: button, phase: .move, point: targetPoint, clickCount: 0, flags: flags)
        postMouseEvent(
            button: button,
            phase: .down,
            point: targetPoint,
            clickCount: max(1, min(clickCount, 3)),
            flags: flags
        )
        restoreSuppressedWindows(suppressed)
        return .delivered("按下完成")
    }

    public func handleRemotePointerDrag(
        nx: Double?,
        ny: Double?,
        dx: Double?,
        dy: Double?,
        isRelative: Bool,
        button: CompanionMouseButton,
        modifiers: CompanionKeyModifiers?,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect,
        stageDisplayID: CGDirectDisplayID?
    ) -> RemotePointerOutcome {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }
        guard let ctx = resolveStreamingTargetContext(
            spec: spec,
            targetPID: targetPID,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            stageDisplayID: stageDisplayID
        ) else {
            return .sourceUnavailable
        }

        let targetPoint = resolveStreamingPointerPoint(
            nx: nx,
            ny: ny,
            dx: dx,
            dy: dy,
            isRelative: isRelative,
            targetFrameCG: ctx.frameCG,
            crop: ctx.effectiveCrop,
            enforceFenceInset: !ctx.isFullDesktop && stageDisplayID == nil
        )
        if !ctx.isFullDesktop && stageDisplayID == nil {
            guard isPointWithinAppOrPopupFence(targetPoint, primaryFrameCG: ctx.frameCG, pid: ctx.resolvedPID) else {
                return .outOfWindowFence
            }
        }

        remoteTakeoverState.currentPointerCG = targetPoint
        let suppressed = suppressOverlappingOwnWindows(at: [targetPoint])
        CGWarpMouseCursorPosition(targetPoint)
        let flags = cgFlags(from: modifiers)
        if !remoteTakeoverState.pressedButtons.contains(button) {
            remoteTakeoverState.pressedButtons.insert(button)
            postMouseEvent(button: button, phase: .down, point: targetPoint, clickCount: 1, flags: flags)
        }
        postMouseEvent(button: button, phase: .drag, point: targetPoint, clickCount: 1, flags: flags)
        restoreSuppressedWindows(suppressed)
        return .delivered("拖拽中")
    }

    public func handleRemotePointerUp(
        nx: Double?,
        ny: Double?,
        button: CompanionMouseButton,
        modifiers: CompanionKeyModifiers?,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect,
        stageDisplayID: CGDirectDisplayID?
    ) -> RemotePointerOutcome {
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }
        guard let ctx = resolveStreamingTargetContext(
            spec: spec,
            targetPID: targetPID,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            stageDisplayID: stageDisplayID
        ) else {
            return .sourceUnavailable
        }

        let rawPoint = resolveStreamingPointerPoint(
            nx: nx,
            ny: ny,
            dx: nil,
            dy: nil,
            isRelative: false,
            targetFrameCG: ctx.frameCG,
            crop: ctx.effectiveCrop,
            enforceFenceInset: true
        )
        let targetPoint = (nx == nil && ny == nil) ? (remoteTakeoverState.currentPointerCG ?? rawPoint) : rawPoint
        remoteTakeoverState.currentPointerCG = targetPoint
        remoteTakeoverState.pressedButtons.remove(button)

        let suppressed = suppressOverlappingOwnWindows(at: [targetPoint])
        CGWarpMouseCursorPosition(targetPoint)
        postMouseEvent(button: button, phase: .up, point: targetPoint, clickCount: 1, flags: cgFlags(from: modifiers))
        restoreSuppressedWindows(suppressed)
        return .delivered("已释放")
    }

    public func handleRemoteContinuousScroll(
        nx: Double?,
        ny: Double?,
        deltaX: Double,
        deltaY: Double,
        isPinchZoom: Bool,
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect,
        stageDisplayID: CGDirectDisplayID?
    ) -> RemotePointerOutcome {
        popoverCursorRestoreTask?.cancel()
        popoverCursorRestoreTask = nil
        guard permissionManager.hasEventPassthroughAccess() else {
            return .needsAccessibility
        }
        let dX = Int32(deltaX.rounded())
        let dY = Int32(deltaY.rounded())
        guard dX != 0 || dY != 0 else {
            return .delivered("无滚动位移")
        }
        guard let ctx = resolveStreamingTargetContext(
            spec: spec,
            targetPID: targetPID,
            fallbackSourceFrameCG: fallbackSourceFrameCG,
            stageDisplayID: stageDisplayID
        ) else {
            return .sourceUnavailable
        }

        let targetPoint = resolveStreamingPointerPoint(
            nx: nx,
            ny: ny,
            dx: nil,
            dy: nil,
            isRelative: false,
            targetFrameCG: ctx.frameCG,
            crop: ctx.effectiveCrop,
            enforceFenceInset: false
        )
        if !ctx.isFullDesktop && stageDisplayID == nil {
            guard isPointWithinAppOrPopupFence(targetPoint, primaryFrameCG: ctx.frameCG, pid: ctx.resolvedPID) else {
                return .outOfWindowFence
            }
        }

        let source = makeHIDEventSource()
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: dY,
            wheel2: dX,
            wheel3: 0
        ) else {
            return .sourceUnavailable
        }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dY))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dX))
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Int64(dY) << 16)
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Int64(dX) << 16)
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        if isPinchZoom {
            event.flags = .maskCommand
        }

        remoteTakeoverState.currentPointerCG = targetPoint
        let suppressed = suppressOverlappingOwnWindows(at: [targetPoint])
        CGWarpMouseCursorPosition(targetPoint)
        event.location = targetPoint
        event.post(tap: .cghidEventTap)
        restoreSuppressedWindows(suppressed)
        return .delivered(isPinchZoom ? "已缩放远端画布" : "已滚动目标画布")
    }

    public func handleRemoteKeyEvent(
        keyCode: UInt16,
        isDown: Bool,
        modifiers: CompanionKeyModifiers?,
        spec: PinSourceSpec,
        targetPID: Int32?
    ) async -> (ok: Bool, message: String) {
        guard permissionManager.hasAccessibilityAccess() else {
            return (false, "Mac 缺少「辅助功能」权限")
        }
        let mods = modifiers ?? CompanionKeyModifiers()
        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        if CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(
            keyCode: keyCode,
            modifiers: mods,
            isFullDesktop: isFullDesktop
        ) {
            return (false, "单 App 安全围栏已拦截切屏快捷键")
        }

        let flags = cgFlags(from: mods)
        let cgCode = CGKeyCode(keyCode)

        if !isFullDesktop {
            guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
                return (false, "未找到运行中的 \(spec.appName)")
            }
            if isDown && NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(45))
            }
        }

        let source = makeHIDEventSource()
        guard let keyEv = CGEvent(keyboardEventSource: source, virtualKey: cgCode, keyDown: isDown) else {
            return (false, "构造键盘事件失败")
        }
        keyEv.flags = flags
        keyEv.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        keyEv.post(tap: .cghidEventTap)

        if isDown {
            remoteTakeoverState.pressedKeyCodes.insert(cgCode)
            remoteTakeoverState.activeModifierFlags = flags
        } else {
            remoteTakeoverState.pressedKeyCodes.remove(cgCode)
            remoteTakeoverState.activeModifierFlags = flags
        }
        return (true, isDown ? "已发送按键" : "已释放按键")
    }

    public func commitRemoteText(
        _ text: String,
        pressReturn: Bool,
        spec: PinSourceSpec,
        targetPID: Int32?
    ) async -> QuickActDeliveryResult {
        guard !text.isEmpty else {
            return .delivered(tier: .tier1BackgroundEvent, message: "空文本已忽略")
        }
        guard permissionManager.hasAccessibilityAccess() else {
            return .needsAccessibilityPermission(actionSummary: "发送远程文本")
        }
        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        if !isFullDesktop {
            guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
                return .failed("未找到运行中的 \(spec.appName)")
            }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                _ = windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
                try? await Task.sleep(for: .milliseconds(55))
            }
        }

        if pasteAndSubmit(text: text, submitHotkey: pressReturn ? .returnKey : .none) {
            return .delivered(tier: .tier2WindowRaise, message: "已无损发送文本")
        }
        return .failed("粘贴文本失败")
    }

    public func detectFocusDrift(expectedPID: Int32?, spec: PinSourceSpec) async -> (appName: String, bundleID: String)? {
        guard spec.kind != .display, spec.kind != .pinnedDesktop, let expectedPID else {
            return nil
        }
        try? await Task.sleep(for: .milliseconds(150))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != expectedPID,
              front.processIdentifier != ownPID
        else {
            return nil
        }
        let name = front.localizedName ?? front.bundleIdentifier ?? "外部应用"
        return (name, front.bundleIdentifier ?? "")
    }

    public func returnFocusToTargetApp(spec: PinSourceSpec, targetPID: Int32?) -> Bool {
        guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
            return false
        }
        return windowMover.activateAndRaiseWindow(pid: pid, matchingTitle: spec.windowTitle)
    }

    // MARK: - Streaming Pointer Helpers

    private enum MousePhase {
        case move, down, drag, up
    }

    private func resolveStreamingTargetContext(
        spec: PinSourceSpec,
        targetPID: Int32?,
        fallbackSourceFrameCG: CGRect,
        stageDisplayID: CGDirectDisplayID?
    ) -> (frameCG: CGRect, effectiveCrop: NormalizedRect, isFullDesktop: Bool, resolvedPID: Int32?)? {
        let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
        if isFullDesktop {
            let bounds = CGDisplayBounds(spec.displayID ?? CGMainDisplayID())
            return bounds.width > 1 ? (bounds, spec.normalizedCrop, true, nil) : nil
        }
        let resolvedPID = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        if let stageID = stageDisplayID {
            let bounds = CGDisplayBounds(stageID)
            if bounds.width > 10 && bounds.height > 10 {
                return (bounds, .full, false, resolvedPID)
            }
        }
        let inspect = liveWindowInspection(windowID: spec.windowID, targetPoint: nil, fallbackFrame: fallbackSourceFrameCG)
        guard inspect.isOnCurrentSpace, let frame = inspect.frameCG, frame.width > 1, frame.height > 1 else {
            return nil
        }
        return (frame, spec.normalizedCrop, false, resolvedPID)
    }

    private func resolveStreamingPointerPoint(
        nx: Double?,
        ny: Double?,
        dx: Double?,
        dy: Double?,
        isRelative: Bool,
        targetFrameCG: CGRect,
        crop: NormalizedRect,
        enforceFenceInset: Bool
    ) -> CGPoint {
        let inset: CGFloat = enforceFenceInset ? 1.5 : 0.5
        let clampedBounds = targetFrameCG.insetBy(dx: min(inset, targetFrameCG.width * 0.2), dy: min(inset, targetFrameCG.height * 0.2))
        if isRelative {
            let anchor = remoteTakeoverState.currentPointerCG ?? CGPoint(x: targetFrameCG.midX, y: targetFrameCG.midY)
            let moved = CGPoint(x: anchor.x + CGFloat(dx ?? 0), y: anchor.y + CGFloat(dy ?? 0))
            return CGPoint(
                x: min(max(moved.x, clampedBounds.minX), clampedBounds.maxX),
                y: min(max(moved.y, clampedBounds.minY), clampedBounds.maxY)
            )
        }
        let mapped = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: nx ?? 0.5,
            ny: ny ?? 0.5,
            sourceFrameCG: targetFrameCG,
            normalizedCrop: crop
        )
        return CGPoint(
            x: min(max(mapped.x, clampedBounds.minX), clampedBounds.maxX),
            y: min(max(mapped.y, clampedBounds.minY), clampedBounds.maxY)
        )
    }

    private func isPointWithinAppOrPopupFence(_ point: CGPoint, primaryFrameCG: CGRect, pid: Int32?) -> Bool {
        if PinInteractionGeometry.isPointWithinWindowFence(point, windowFrameCG: primaryFrameCG, inset: 1.0) {
            return true
        }
        return isPointInsideSamePIDFloatingWindow(point, pid: pid)
    }

    private func isPointInsideSamePIDFloatingWindow(_ point: CGPoint, pid: Int32?) -> Bool {
        guard let pid else { return false }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in list {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32, ownerPID == pid else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.contains(point) else { continue }
            return true
        }
        return false
    }

    private func mouseEventMapping(button: CompanionMouseButton, phase: MousePhase) -> (CGEventType, CGMouseButton) {
        switch (button, phase) {
        case (_, .move): return (.mouseMoved, .left)
        case (.left, .down): return (.leftMouseDown, .left)
        case (.left, .drag): return (.leftMouseDragged, .left)
        case (.left, .up): return (.leftMouseUp, .left)
        case (.right, .down): return (.rightMouseDown, .right)
        case (.right, .drag): return (.rightMouseDragged, .right)
        case (.right, .up): return (.rightMouseUp, .right)
        case (.middle, .down): return (.otherMouseDown, .center)
        case (.middle, .drag): return (.otherMouseDragged, .center)
        case (.middle, .up): return (.otherMouseUp, .center)
        }
    }

    private func postMouseEvent(
        button: CompanionMouseButton,
        phase: MousePhase,
        point: CGPoint,
        clickCount: Int,
        flags: CGEventFlags
    ) {
        let source = makeHIDEventSource()
        let (evType, cgBtn) = mouseEventMapping(button: button, phase: phase)
        guard let ev = CGEvent(mouseEventSource: source, mouseType: evType, mouseCursorPosition: point, mouseButton: cgBtn) else {
            return
        }
        if clickCount > 0 {
            ev.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        }
        ev.flags = flags
        ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        ev.post(tap: .cghidEventTap)
    }

    private func cgFlags(from modifiers: CompanionKeyModifiers?) -> CGEventFlags {
        guard let modifiers else { return [] }
        var flags: CGEventFlags = []
        if modifiers.cmd { flags.insert(.maskCommand) }
        if modifiers.ctrl { flags.insert(.maskControl) }
        if modifiers.opt { flags.insert(.maskAlternate) }
        if modifiers.shift { flags.insert(.maskShift) }
        return flags
    }

    private func deliverToITerm2(command: QuickActCommand) async -> Bool {
        let script: String
        let args: [String]
        switch command {
        case .approveYes:
            script = "on run argv\ntell application \"iTerm2\" to tell current session of current window to write text (item 1 of argv) newline YES\nend run"
            args = ["y"]
        case .rejectNo:
            script = "on run argv\ntell application \"iTerm2\" to tell current session of current window to write text (item 1 of argv) newline YES\nend run"
            args = ["n"]
        case .interruptCtrlC:
            script = "tell application \"iTerm2\" to tell current session of current window to write text (ASCII character 3) newline NO"
            args = []
        case .sendText(let text, let pressReturn):
            let nl = pressReturn ? "YES" : "NO"
            script = "on run argv\ntell application \"iTerm2\" to tell current session of current window to write text (item 1 of argv) newline \(nl)\nend run"
            args = [text]
        default:
            return false
        }
        return await runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script] + args)
    }

    private func deliverToAppleTerminal(command: QuickActCommand) async -> Bool {
        let cmdString: String
        switch command {
        case .approveYes:
            cmdString = "y"
        case .rejectNo:
            cmdString = "n"
        case .sendText(let text, let pressReturn) where pressReturn:
            cmdString = text
        default:
            // Terminal `do script` always appends Return and cannot emit Ctrl+C cleanly; delegate to Tier 2
            return false
        }
        let script = "on run argv\ntell application \"Terminal\" to do script (item 1 of argv) in selected tab of front window\nend run"
        return await runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script, cmdString])
    }

    // MARK: - Tier 2 Peek-and-Return Delivery

    private func executeCalibratedPeekAndReturn(
        text: String,
        submitHotkey: SendSubmitHotkey,
        anchorCGPoint: CGPoint?,
        targetPID: Int32,
        spec: PinSourceSpec
    ) async -> QuickActDeliveryResult {
        let previousApp = NSWorkspace.shared.frontmostApplication
        let savedCursor = CGEvent(source: nil)?.location
        guard NSRunningApplication(processIdentifier: targetPID) != nil else {
            return .failed("未找到运行中的 \(spec.appName)")
        }

        let needsAppRestore = previousApp?.processIdentifier != targetPID
        _ = windowMover.activateAndRaiseWindow(pid: targetPID, matchingTitle: spec.windowTitle)
        try? await Task.sleep(for: .milliseconds(75))

        if let anchorCGPoint {
            let suppressed = suppressOverlappingOwnWindows(at: [anchorCGPoint])
            CGWarpMouseCursorPosition(anchorCGPoint)
            let source = makeHIDEventSource()
            if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: anchorCGPoint, mouseButton: .left),
               let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: anchorCGPoint, mouseButton: .left) {
                down.setIntegerValueField(.mouseEventClickState, value: 1)
                up.setIntegerValueField(.mouseEventClickState, value: 1)
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                down.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(10))
                up.post(tap: .cghidEventTap)
            }
            restoreSuppressedWindows(suppressed)
            try? await Task.sleep(for: .milliseconds(22))
        }

        let posted = pasteAndSubmit(text: text, submitHotkey: submitHotkey)
        try? await Task.sleep(for: .milliseconds(65))
        if let savedCursor {
            CGWarpMouseCursorPosition(savedCursor)
        }
        if needsAppRestore, let previousApp {
            _ = windowMover.activateAndRaiseWindow(pid: previousApp.processIdentifier, matchingTitle: nil)
        }
        if posted {
            return .delivered(
                tier: .tier2PeekAndReturn,
                message: anchorCGPoint != nil ? "已按输入锚点秒切发送到 \(spec.appName) 并返回" : "已秒切发送到 \(spec.appName) 并返回"
            )
        }
        return .failed("发送文本到 \(spec.appName) 失败")
    }

    private func executePeekAndReturn(
        command: QuickActCommand,
        targetPID: Int32,
        spec: PinSourceSpec
    ) async -> QuickActDeliveryResult {
        let previousApp = NSWorkspace.shared.frontmostApplication
        guard NSRunningApplication(processIdentifier: targetPID) != nil else {
            return .failed("未找到运行中的 \(spec.appName)")
        }

        let needsAppRestore = previousApp?.processIdentifier != targetPID
        _ = windowMover.activateAndRaiseWindow(pid: targetPID, matchingTitle: spec.windowTitle)

        try? await Task.sleep(for: .milliseconds(80))

        let posted = dispatchSyntheticEvent(for: command)

        try? await Task.sleep(for: .milliseconds(65))
        if needsAppRestore, let previousApp {
            _ = windowMover.activateAndRaiseWindow(pid: previousApp.processIdentifier, matchingTitle: nil)
        }

        if posted {
            return .delivered(tier: .tier2PeekAndReturn, message: "已闪切秒回发送到 \(spec.appName)")
        } else {
            return .failed("发送按键到 \(spec.appName) 失败")
        }
    }

    private func dispatchSyntheticEvent(for command: QuickActCommand) -> Bool {
        switch command {
        case .approveYes:
            return pasteOrTypeText("y", pressReturn: true)
        case .rejectNo:
            return pasteOrTypeText("n", pressReturn: true)
        case .interruptCtrlC:
            return postKey(keyCode: 8, flags: .maskControl) // Ctrl+C
        case .sendText(let text, let pressReturn):
            return pasteOrTypeText(text, pressReturn: pressReturn)
        case .mediaPlayPause:
            return postKey(keyCode: 49, flags: []) // Space
        case .mediaRewind5s:
            return postKey(keyCode: 123, flags: []) // Left Arrow
        case .mediaMute:
            return postKey(keyCode: 46, flags: []) // M
        case .mediaSpeedUp:
            return postKey(keyCode: 47, flags: .maskShift) // >
        case .browserRefresh:
            return postKey(keyCode: 15, flags: .maskCommand) // Cmd+R
        case .axClickButton, .aiSilentAction, .openQuickInput, .dockToEdge, .toggleWindowZoom,
             .aiDiagnose, .openReplay, .toggleScrollPassthrough, .ocrFullFrame,
             .ocrEyedropper, .locateSource, .pullToCurrentSpace:
            return true
        }
    }

    private func pasteOrTypeText(_ text: String, pressReturn: Bool) -> Bool {
        pasteAndSubmit(text: text, submitHotkey: pressReturn ? .returnKey : .none)
    }

    private func pasteAndSubmit(text: String, submitHotkey: SendSubmitHotkey) -> Bool {
        let pasteboard = NSPasteboard.general
        let savedItems: [[(String, Data)]] = (pasteboard.pasteboardItems ?? []).compactMap { item in
            let entries: [(String, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type.rawValue, data)
            }
            return entries.isEmpty ? nil : entries
        }

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let expectedChangeCount = pasteboard.changeCount
        let pasted = postKey(keyCode: 9, flags: .maskCommand) // Cmd+V
        switch submitHotkey {
        case .returnKey:
            _ = postKey(keyCode: 36, flags: [])
        case .cmdReturn:
            _ = postKey(keyCode: 36, flags: .maskCommand)
        case .shiftReturn:
            _ = postKey(keyCode: 36, flags: .maskShift)
        case .none:
            break
        }

        // Restore prior multi-UTI clipboard asynchronously only if clipboard wasn't modified externally.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard pasteboard.changeCount == expectedChangeCount else { return }
            pasteboard.clearContents()
            guard !savedItems.isEmpty else { return }
            let restoredObjects: [NSPasteboardItem] = savedItems.map { pairs in
                let newItem = NSPasteboardItem()
                for (rawType, data) in pairs {
                    newItem.setData(data, forType: NSPasteboard.PasteboardType(rawType))
                }
                return newItem
            }
            _ = pasteboard.writeObjects(restoredObjects)
        }
        return pasted
    }

    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        let source = makeHIDEventSource()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return false
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Helpers

    private func resolveProcessID(preferredPID: Int32?, bundleID: String) -> Int32? {
        if let preferredPID, NSRunningApplication(processIdentifier: preferredPID) != nil {
            return preferredPID
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
    }

    private func terminalStringPayload(for command: QuickActCommand) -> String? {
        switch command {
        case .approveYes: return "y"
        case .rejectNo: return "n"
        case .interruptCtrlC: return "C-c"
        case .sendText(let text, _): return text
        default: return nil
        }
    }

    private func tmuxArguments(for payload: String, command: QuickActCommand) -> [String] {
        switch command {
        case .interruptCtrlC:
            return ["send-keys", "C-c"]
        case .approveYes, .rejectNo:
            return ["send-keys", "-l", payload, ";", "send-keys", "Enter"]
        case .sendText(_, let pressReturn):
            return pressReturn ? ["send-keys", "-l", payload, ";", "send-keys", "Enter"] : ["send-keys", "-l", payload]
        default:
            return ["send-keys", "-l", payload]
        }
    }

    private func rawCommandBytes(for command: QuickActCommand) -> String? {
        switch command {
        case .approveYes: return "y\r"
        case .rejectNo: return "n\r"
        case .interruptCtrlC: return "\u{03}"
        case .sendText(let text, let pressReturn): return pressReturn ? "\(text)\r" : text
        default: return nil
        }
    }

    private func describeCommand(_ command: QuickActCommand) -> String {
        switch command {
        case .approveYes: return "向后台发送「允许 y」"
        case .rejectNo: return "向后台发送「拒绝 n」"
        case .interruptCtrlC: return "向后台发送 Ctrl+C 中断"
        case .sendText: return "向后台发送快捷文本"
        case .mediaPlayPause: return "控制后台媒体播放/暂停"
        case .mediaRewind5s: return "控制后台媒体后退 5 秒"
        case .mediaMute: return "控制后台媒体静音"
        case .mediaSpeedUp: return "提高后台播放倍速"
        case .browserRefresh: return "刷新后台网页"
        case .axClickButton(let title): return "后台静默点击「\(title)」"
        case .aiSilentAction(let goal): return "AI 静默执行「\(goal)」"
        case .pullToCurrentSpace: return "将窗口拉到当前桌面"
        case .openQuickInput, .dockToEdge, .toggleWindowZoom, .aiDiagnose, .openReplay,
             .toggleScrollPassthrough, .ocrFullFrame, .ocrEyedropper, .locateSource:
            return "快捷交互"
        }
    }

    public func captureAXSnapshot(targetPID: Int32?, spec: PinSourceSpec) -> CapturedAXSnapshot? {
        guard permissionManager.hasAccessibilityAccess(),
              let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        else {
            return nil
        }
        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
        return silentAX.captureIndexedSnapshot(
            pid: pid,
            matchingWindowTitle: spec.windowTitle,
            capability: capability
        )
    }

    public func readMinimizedWindowAXText(targetPID: Int32?, spec: PinSourceSpec) -> String? {
        guard permissionManager.hasAccessibilityAccess(),
              let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID)
        else {
            return nil
        }
        let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
        return silentAX.readWindowTextForMinimizedWatch(
            pid: pid,
            matchingWindowTitle: spec.windowTitle,
            capability: capability
        )
    }

    public func executeSilentPlanStep(
        _ step: AISilentStepAction,
        snapshot: CapturedAXSnapshot,
        targetPID: Int32?,
        spec: PinSourceSpec,
        appProfile: PerAppProfileConfig?,
        sourceFrameCG: CGRect?
    ) async -> QuickActDeliveryResult {
        switch step {
        case .browserRefresh:
            return await deliverBrowserRefresh(spec: spec, targetPID: targetPID, appProfile: appProfile)

        case .sendTextToWindow(let text, let pressReturn):
            let hotkey = pressReturn ? (appProfile?.defaultSubmitHotkey ?? .returnKey) : .none
            return await deliver(
                command: .sendText(text, pressReturn: pressReturn),
                spec: spec,
                targetPID: targetPID,
                visibleOCRContext: snapshot.textDigest,
                bypassSafetyCheck: false,
                appProfile: appProfile,
                submitHotkeyOverride: hotkey,
                sourceFrameCG: sourceFrameCG
            )

        case .click(let index):
            let res = silentAX.executeIndexedClick(index: index, in: snapshot)
            return res.ok
                ? .delivered(tier: .tier1SilentAX, message: "🤖 已在后台静默点击「\(res.label)」")
                : .failed("未能在后台点击控件 #\(index)「\(res.label)」")

        case .setText(let index, let text, let submit):
            let safety = CommandSafetyGuard.evaluate(
                command: .sendText(text, pressReturn: submit),
                visibleOCRContext: snapshot.textDigest
            )
            if safety.level == .highRisk {
                return .blockedHighRisk(safety, pendingCommand: .sendText(text, pressReturn: submit))
            }
            guard let pid = resolveProcessID(preferredPID: targetPID, bundleID: spec.bundleID) else {
                return .failed("未找到运行中的 \(spec.appName)")
            }
            let hotkey: SendSubmitHotkey = submit ? (appProfile?.defaultSubmitHotkey ?? .returnKey) : .none
            let outcome = silentAX.executeIndexedSetText(
                index: index,
                text: text,
                submitHotkey: hotkey,
                in: snapshot
            )
            switch outcome {
            case .insertedAndSubmitted:
                return .delivered(tier: .tier1SilentAX, message: "🤖 已在后台输入框填入并提交")
            case .insertedNeedsSubmitKey:
                let capability = SilentPassthroughRouter.classifyCapability(bundleID: spec.bundleID, appName: spec.appName)
                if capability.supportsSilentPIDKeyboard, postSilentSubmitKey(hotkey, pid: pid) {
                    return .delivered(tier: .tier1BackgroundEvent, message: "🤖 已在后台填入并提交到 \(spec.appName)")
                }
                return .delivered(tier: .tier1SilentAX, message: "🤖 已在后台填入文字（已校验写入）")
            case .failed:
                return await deliver(
                    command: .sendText(text, pressReturn: submit),
                    spec: spec,
                    targetPID: pid,
                    visibleOCRContext: snapshot.textDigest,
                    bypassSafetyCheck: false,
                    appProfile: appProfile,
                    submitHotkeyOverride: hotkey,
                    sourceFrameCG: sourceFrameCG
                )
            }

        case .done(let summary):
            return .delivered(tier: .tier1SilentAX, message: "🤖 \(summary)")
        }
    }

    private func findExecutable(_ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func runProcess(executable: String, arguments: [String]) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }
}
