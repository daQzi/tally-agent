import AppKit
import ApplicationServices
import DingPinCore
import Foundation

/// Level 2 Accessibility helper raising background windows cleanly and pulling windows
/// from other Spaces onto the current visible screen without swipe animations.
@MainActor
public final class AccessibilityWindowMover {
    public init() {}

    @discardableResult
    public func raiseWindow(pid: Int32, matchingTitle: String?) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) else {
            return false
        }
        AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
        let err = AXUIElementPerformAction(target, "AXRaise" as CFString)
        return err == .success
    }

    /// Reliably activates a background application and unminimizes/raises its target window
    /// on macOS 14/15/26, bypassing Cooperative Activation silently dropping `.activate()`.
    @discardableResult
    public func activateAndRaiseWindow(pid: Int32, matchingTitle: String?) -> Bool {
        if AXIsProcessTrusted() {
            let appElement = AXUIElementCreateApplication(pid)
            if let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) {
                if readBoolAttribute(target, attribute: "AXMinimized") == true {
                    AXUIElementSetAttributeValue(target, "AXMinimized" as CFString, kCFBooleanFalse)
                }
                AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(target, "AXRaise" as CFString)
            }
            AXUIElementSetAttributeValue(appElement, "AXFrontmost" as CFString, kCFBooleanTrue)
        }

        if let targetApp = NSRunningApplication(processIdentifier: pid) {
            if targetApp.isHidden {
                _ = targetApp.unhide()
            }
            if NSApp?.isActive == true {
                NSApp.yieldActivation(to: targetApp)
            }
            _ = targetApp.activate(options: [.activateAllWindows])
            return true
        }
        return false
    }

    public func isWindowMinimized(pid: Int32, matchingTitle: String?) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) else {
            return false
        }
        return readBoolAttribute(target, attribute: "AXMinimized") == true
    }

    public func isAppHidden(pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.isHidden == true
    }

    @discardableResult
    public func unhideAppIfNeeded(pid: Int32) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if app.isHidden {
            return app.unhide()
        }
        return true
    }

    public func hideApp(pid: Int32) {
        NSRunningApplication(processIdentifier: pid)?.hide()
    }

    @discardableResult
    public func setWindowMinimized(_ minimized: Bool, pid: Int32, matchingTitle: String?) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) else {
            return false
        }
        let err = AXUIElementSetAttributeValue(
            target,
            "AXMinimized" as CFString,
            minimized ? kCFBooleanTrue : kCFBooleanFalse
        )
        return err == .success
    }

    @discardableResult
    public func setWindowFrameOnDisplayCG(
        _ targetFrameCG: CGRect,
        displayBoundsCG: CGRect,
        pid: Int32,
        matchingTitle: String?,
        raiseWindow: Bool = true
    ) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) else {
            return nil
        }

        if readBoolAttribute(target, attribute: "AXMinimized") == true {
            AXUIElementSetAttributeValue(target, "AXMinimized" as CFString, kCFBooleanFalse)
        }

        let clampedW = min(max(targetFrameCG.width, 320), max(320, displayBoundsCG.width))
        let clampedH = min(max(targetFrameCG.height, 320), max(320, displayBoundsCG.height))
        let maxX = max(displayBoundsCG.minX, displayBoundsCG.maxX - clampedW)
        let maxY = max(displayBoundsCG.minY, displayBoundsCG.maxY - clampedH)
        let clampedX = min(max(targetFrameCG.origin.x, displayBoundsCG.minX), maxX)
        let clampedY = min(max(targetFrameCG.origin.y, displayBoundsCG.minY), maxY)

        var newOrigin = CGPoint(x: clampedX, y: clampedY)
        var newSize = CGSize(width: clampedW, height: clampedH)
        if let posVal = AXValueCreate(.cgPoint, &newOrigin) {
            AXUIElementSetAttributeValue(target, "AXPosition" as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &newSize) {
            AXUIElementSetAttributeValue(target, "AXSize" as CFString, sizeVal)
        }
        if raiseWindow {
            AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(target, "AXRaise" as CFString)
        }

        if let actualOrigin = readWindowPosition(target), let actualSize = readWindowSize(target) {
            return CGRect(origin: actualOrigin, size: actualSize)
        }
        return CGRect(origin: newOrigin, size: newSize)
    }

    @discardableResult
    public func pullWindowToCurrentSpace(
        pid: Int32,
        matchingTitle: String?,
        targetVisibleFrameAppKit: CGRect,
        primaryScreenHeight: CGFloat
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) else {
            if let running = NSRunningApplication(processIdentifier: pid) {
                running.activate(options: [.activateAllWindows])
                return true
            }
            return false
        }

        // Convert AppKit bottom-left screen origin into AX/CG top-left coordinates
        let currentSize = readWindowSize(target) ?? CGSize(width: 900, height: 640)
        let clampedW = min(currentSize.width, max(400, targetVisibleFrameAppKit.width - 40))
        let clampedH = min(currentSize.height, max(320, targetVisibleFrameAppKit.height - 40))
        let centeredAppKit = CGRect(
            x: targetVisibleFrameAppKit.midX - clampedW / 2.0,
            y: targetVisibleFrameAppKit.midY - clampedH / 2.0,
            width: clampedW,
            height: clampedH
        )
        let targetCG = CoordinateTransform.appKitRectToCGTopLeft(
            centeredAppKit,
            primaryScreenHeight: primaryScreenHeight
        )

        var newOrigin = targetCG.origin
        if let posValue = AXValueCreate(.cgPoint, &newOrigin) {
            AXUIElementSetAttributeValue(target, "AXPosition" as CFString, posValue)
        }
        AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(target, "AXRaise" as CFString)

        if let running = NSRunningApplication(processIdentifier: pid) {
            running.activate(options: [.activateAllWindows])
        }
        return true
    }

    private func findWindowElement(in appElement: AXUIElement, matchingTitle: String?) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, "AXWindows" as CFString, &value) == .success,
              let windows = value as? [AXUIElement],
              !windows.isEmpty
        else {
            return nil
        }

        let needle = (matchingTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            if let exact = windows.first(where: { readWindowTitle($0)?.lowercased() == needle }) {
                return exact
            }
            if let partial = windows.first(where: {
                guard let title = readWindowTitle($0)?.lowercased(), !title.isEmpty else { return false }
                return title.contains(needle) || needle.contains(title)
            }) {
                return partial
            }
        }
        return windows.first
    }

    private func readWindowTitle(_ window: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXTitle" as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func readBoolAttribute(_ element: AXUIElement, attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let num = value as? NSNumber
        else {
            return nil
        }
        return num.boolValue
    }

    private func readWindowSize(_ window: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXSize" as CFString, &value) == .success,
              let cfVal = value,
              CFGetTypeID(cfVal) == AXValueGetTypeID()
        else {
            return nil
        }
        var size = CGSize.zero
        let axVal = unsafeDowncast(cfVal, to: AXValue.self)
        guard AXValueGetValue(axVal, .cgSize, &size) else { return nil }
        return size
    }

    private func readWindowPosition(_ window: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXPosition" as CFString, &value) == .success,
              let cfVal = value,
              CFGetTypeID(cfVal) == AXValueGetTypeID()
        else {
            return nil
        }
        var origin = CGPoint.zero
        let axVal = unsafeDowncast(cfVal, to: AXValue.self)
        guard AXValueGetValue(axVal, .cgPoint, &origin) else { return nil }
        return origin
    }

    public func readWindowFrameCG(pid: Int32, matchingTitle: String?) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle),
              let origin = readWindowPosition(target),
              let size = readWindowSize(target)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    @discardableResult
    public func setWindowFrameCG(
        _ targetFrameCG: CGRect,
        pid: Int32,
        matchingTitle: String?,
        unminimize: Bool = true,
        raiseWindow: Bool = true
    ) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        guard let target = findWindowElement(in: appElement, matchingTitle: matchingTitle) else {
            return nil
        }

        if unminimize, readBoolAttribute(target, attribute: "AXMinimized") == true {
            AXUIElementSetAttributeValue(target, "AXMinimized" as CFString, kCFBooleanFalse)
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        let targetAppKit = CoordinateTransform.cgTopLeftRectToAppKit(targetFrameCG, primaryScreenHeight: primaryHeight)
        let screenVisibleAppKit = (NSScreen.screens.first(where: { $0.frame.intersects(targetAppKit) }) ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let screenCG = CoordinateTransform.appKitRectToCGTopLeft(screenVisibleAppKit, primaryScreenHeight: primaryHeight)

        let clampedW = min(max(targetFrameCG.width, 320), max(320, screenCG.width - 16))
        let clampedH = min(max(targetFrameCG.height, 360), max(360, screenCG.height - 16))
        let clampedX = min(max(targetFrameCG.origin.x, screenCG.minX + 8), screenCG.maxX - clampedW - 8)
        let clampedY = min(max(targetFrameCG.origin.y, screenCG.minY + 8), screenCG.maxY - clampedH - 8)

        var newOrigin = CGPoint(x: clampedX, y: clampedY)
        var newSize = CGSize(width: clampedW, height: clampedH)
        if let posVal = AXValueCreate(.cgPoint, &newOrigin) {
            AXUIElementSetAttributeValue(target, "AXPosition" as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &newSize) {
            AXUIElementSetAttributeValue(target, "AXSize" as CFString, sizeVal)
        }
        if raiseWindow {
            AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(target, "AXRaise" as CFString)
        }

        if let actualOrigin = readWindowPosition(target), let actualSize = readWindowSize(target) {
            return CGRect(origin: actualOrigin, size: actualSize)
        }
        return CGRect(origin: newOrigin, size: newSize)
    }
}
