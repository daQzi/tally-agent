import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation

/// Manages an optional software Virtual Display on macOS using Apple's `CGVirtualDisplay` SPI
/// loaded dynamically via Objective-C runtime (zero private headers, safe graceful fallback).
@MainActor
final class VirtualDisplayManager {
    private var virtualDisplayObject: AnyObject?
    private let retirement = VirtualDisplayRetirement<AnyObject>()
    private(set) var displayID: CGDirectDisplayID = 0 {
        didSet {
            if displayID != oldValue {
                onDisplayIDChanged?(displayID)
                onLifecycleStateChanged?()
            }
        }
    }
    var onLifecycleStateChanged: (@MainActor () -> Void)?
    private var displayObservers: [NSObjectProtocol] = []

    init() {
        retirement.onParkedStateChanged = { [weak self] in
            self?.onLifecycleStateChanged?()
        }
        // Snug v2.16.3 clamshell & wake recovery: re-verify virtual display mode and non-overlapping
        // placement whenever display parameters change or Mac wakes from sleep/lid close.
        let screenObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDisplayTopologyChanged()
            }
        }
        let wakeObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.handleDisplayTopologyChanged()
            }
        }
        displayObservers = [screenObs, wakeObs]
    }

    private func handleDisplayTopologyChanged() {
        guard isActive, displayID != 0 else { return }
        if CGDisplayIsOnline(displayID) == 0 || CGDisplayCopyDisplayMode(displayID) == nil {
            OpenUULogger.shared.warn("VD", "virtual display id=\(displayID) offline after screen/clamshell event; re-applying settings")
            let size = CGSize(width: CGFloat(configuredLogicalSize.width), height: CGFloat(configuredLogicalSize.height))
            _ = reconfigureIfNeeded(preferredLogicalSize: size)
        } else {
            _ = VirtualDisplayTopology.placeVirtualDisplaySafely(id: displayID)
        }
        onLifecycleStateChanged?()
    }

    var effectiveVirtualDisplayID: CGDirectDisplayID {
        displayID != 0 ? displayID : (retirement.parkedID ?? 0)
    }

    var hasActiveOrParkedVirtualDisplay: Bool {
        isActive || retirement.parkedID != nil
    }

    var hasTrackedMovedWindows: Bool {
        _ = loadLedgerIfNeeded()
        return !movedWindows.isEmpty
    }
    private struct MovedWindow: Equatable {
        let pid: pid_t
        var originalFrame: CGRect
        var placedOrigin: CGPoint
        var processLaunchDate: Date? = nil
        var revision = UUID()
    }
    private struct PersistedMovedWindow: Codable {
        let windowID: UInt32
        let pid: Int32
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        let processLaunchDate: Date?
    }
    private var movedWindows: [CGWindowID: MovedWindow] = [:]
    private var ledgerLoaded = false
    private var restoringWindows: Set<CGWindowID> = []
    // A previously confirmed window back on a physical display belongs to the user again.
    private var placedOnVirtual = Set<CGWindowID>()
    private var knownSharedPIDs: Set<pid_t> = []
    private let displayQueue = DispatchQueue(label: "app.tally.remote.virtual-display")
    private(set) var configuredLogicalSize: (width: UInt32, height: UInt32) = (
        VirtualDisplayLayoutPolicy.defaultWidth,
        VirtualDisplayLayoutPolicy.defaultHeight
    )

    private static var ledgerURL: URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Tally", isDirectory: true)
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/DingPin", isDirectory: true)
        return appSupport.appendingPathComponent("virtual-display-ledger.json")
    }

    private func loadLedgerIfNeeded() -> Bool {
        if ledgerLoaded { return true }
        do {
            let data = try Data(contentsOf: Self.ledgerURL)
            for item in try JSONDecoder().decode([PersistedMovedWindow].self, from: data) {
                let frame = CGRect(x: item.x, y: item.y, width: item.width, height: item.height)
                guard frame.width >= 60, frame.height >= 60 else { continue }
                movedWindows[item.windowID] = MovedWindow(
                    pid: item.pid, originalFrame: frame, placedOrigin: frame.origin,
                    processLaunchDate: item.processLaunchDate
                )
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // No virtual-display moves have been recorded.
        } catch {
            OpenUULogger.shared.warn("VD", "Could not load virtual-display ledger: \(error.localizedDescription)")
            return false
        }
        ledgerLoaded = true
        return true
    }

    private func persistLedger() -> Bool {
        let url = Self.ledgerURL
        let items = movedWindows.map { winID, entry in
            PersistedMovedWindow(
                windowID: winID, pid: entry.pid,
                x: entry.originalFrame.origin.x, y: entry.originalFrame.origin.y,
                width: entry.originalFrame.width, height: entry.originalFrame.height,
                processLaunchDate: entry.processLaunchDate
            )
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: url, options: .atomic)
            return true
        } catch {
            OpenUULogger.shared.warn("VD", "persistLedger failed error=\(error.localizedDescription)")
            return false
        }
    }

    private func checkpoint(_ entry: MovedWindow?, windowID: CGWindowID) -> Bool {
        let previous = movedWindows[windowID]
        movedWindows[windowID] = entry
        if persistLedger() {
            if entry == nil { placedOnVirtual.remove(windowID) }
            return true
        }
        movedWindows[windowID] = previous
        return false
    }

    func returnedByUser(_ id: CGWindowID) -> Bool {
        guard placedOnVirtual.contains(id), let entry = movedWindows[id],
              let element = Self.trackedWindow(id, entry: entry), let frame = AXWindowLookup.frame(of: element),
              !isWindowOnVirtualDisplay(frame) else { return false }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return Self.physicalDisplayBounds(excluding: effectiveVirtualDisplayID).contains { $0.contains(center) }
    }

    func originalPhysicalFrame(for windowID: CGWindowID) -> CGRect? {
        movedWindows[windowID]?.originalFrame
    }

    func syncOriginalPhysicalFrame(for windowID: CGWindowID, pid: pid_t, frame: CGRect) {
        guard windowID != 0, frame.width >= 60, frame.height >= 60,
              !isWindowOnVirtualDisplay(frame), loadLedgerIfNeeded() else { return }
        let launchDate = NSRunningApplication(processIdentifier: pid)?.launchDate
        let origin = movedWindows[windowID]?.placedOrigin ?? frame.origin
        _ = checkpoint(
            MovedWindow(pid: pid, originalFrame: frame, placedOrigin: origin, processLaunchDate: launchDate),
            windowID: windowID
        )
    }

    /// Notified (on the main actor) whenever the virtual display is created (id) or destroyed (0).
    var onDisplayIDChanged: (@MainActor (CGDirectDisplayID) -> Void)?

    /// Top margin reserved for the virtual display's own menu bar ("Displays have separate Spaces" ON).
    static let placementTopMargin: CGFloat = 40
    static let placementSideMargin: CGFloat = 16

    var isActive: Bool {
        displayID != 0 && virtualDisplayObject != nil
    }

    /// Bounds are only reported once WindowServer has actually brought the display online WITH a valid mode.
    /// Measured on macOS 27: right after `applySettings:` returns, `CGDisplayBounds` is still empty for
    /// ~100-200 ms and `CGDisplayCopyDisplayMode` stays nil for up to ~1.5 s. AX moves issued in that window
    /// are silently ignored (the window simply stays on the main display).
    var displayBounds: CGRect? {
        guard displayID != 0 else { return nil }
        let bounds = CGDisplayBounds(displayID)
        guard bounds.width > 0, bounds.height > 0, CGDisplayCopyDisplayMode(displayID) != nil else { return nil }
        return bounds
    }

    /// Region of the virtual display where windows may be placed (below its menu bar, with small margins).
    var placementArea: CGRect? {
        guard let vb = displayBounds else { return nil }
        return CGRect(
            x: vb.minX + Self.placementSideMargin,
            y: vb.minY + Self.placementTopMargin,
            width: vb.width - Self.placementSideMargin * 2,
            height: vb.height - Self.placementTopMargin - Self.placementSideMargin
        )
    }

    func isWindowOnVirtualDisplay(_ frame: CGRect) -> Bool {
        let vid = effectiveVirtualDisplayID
        guard vid != 0 else { return false }
        let vb = CGDisplayBounds(vid)
        guard vb.width > 0, vb.height > 0 else { return false }
        return vb.insetBy(dx: -2, dy: -2).contains(frame)
    }

    /// Creates the display if needed and waits (WITHOUT blocking the main thread) until it is fully usable.
    func ensureVirtualDisplayReady(preferredLogicalSize: CGSize? = nil, timeout: TimeInterval = 3.0) async -> Bool {
        guard !Task.isCancelled, ensureVirtualDisplay(preferredLogicalSize: preferredLogicalSize) else { return false }
        let expectedDisplayID = displayID
        let deadline = Date().addingTimeInterval(timeout)
        while displayID == expectedDisplayID, displayBounds == nil, Date() < deadline {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        guard !Task.isCancelled, displayID == expectedDisplayID, displayBounds != nil else { return false }
        _ = VirtualDisplayTopology.placeVirtualDisplaySafely(id: expectedDisplayID)
        await VirtualDisplayTopology.shared.waitForSettlement()
        return !Task.isCancelled && displayID == expectedDisplayID && displayBounds != nil
    }

    /// Create a persistent virtual display sized for the active mobile viewport (default 1920x1280 2x HiDPI).
    /// NOTE: returns as soon as the display object exists; use `ensureVirtualDisplayReady()` before moving windows.
    @discardableResult
    func ensureVirtualDisplay(preferredLogicalSize: CGSize? = nil) -> Bool {
        if isActive {
            if let preferred = preferredLogicalSize {
                _ = reconfigureIfNeeded(preferredLogicalSize: preferred)
            }
            return true
        }

        if let parked = retirement.reuse() {
            virtualDisplayObject = parked.handle
            displayID = parked.id
            OpenUULogger.shared.info("VD", "reused parked virtual display id=\(parked.id)")
            if let preferredLogicalSize { _ = reconfigureIfNeeded(preferredLogicalSize: preferredLogicalSize) }
            return true
        }

        guard let descClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let displayClass = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type else {
            return false
        }

        let desc = descClass.init()
        desc.setValue("Tally Virtual Display", forKey: "name")
        desc.setValue(NSNumber(value: 5120), forKey: "maxPixelsWide")
        desc.setValue(NSNumber(value: 3840), forKey: "maxPixelsHigh")
        desc.setValue(NSValue(size: NSSize(width: 600, height: 400)), forKey: "sizeInMillimeters")
        desc.setValue(NSNumber(value: 0x0001), forKey: "productID")
        desc.setValue(NSNumber(value: 0xC4A3), forKey: "vendorID")
        desc.setValue(NSNumber(value: 0x0001), forKey: "serialNum")
        // Required sRGB color primaries for CGVirtualDisplayDescriptor on macOS 14-27
        desc.setValue(NSValue(point: NSPoint(x: 0.3127, y: 0.3290)), forKey: "whitePoint")
        desc.setValue(NSValue(point: NSPoint(x: 0.64, y: 0.33)), forKey: "redPrimary")
        desc.setValue(NSValue(point: NSPoint(x: 0.30, y: 0.60)), forKey: "greenPrimary")
        desc.setValue(NSValue(point: NSPoint(x: 0.15, y: 0.06)), forKey: "bluePrimary")
        desc.setValue(displayQueue, forKey: "queue")

        let initSel = NSSelectorFromString("initWithDescriptor:")
        guard let allocUnmanaged = displayClass.perform(NSSelectorFromString("alloc")) else {
            return false
        }
        guard displayClass.instancesRespond(to: initSel),
              let initIMP = class_getMethodImplementation(displayClass, initSel) else {
            allocUnmanaged.release()
            return false
        }
        // ObjC ARC ownership: `alloc` returns +1 (`allocUnmanaged`), `initWithDescriptor:`
        // consumes that +1 on `self` and returns a +1 object (or nil). Take retained ONCE.
        typealias InitDescFunc = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject) -> Unmanaged<AnyObject>?
        let initFn = unsafeBitCast(initIMP, to: InitDescFunc.self)
        let topology = VirtualDisplayTopology.shared
        topology.willChange()
        var newDisplayID: CGDirectDisplayID = 0
        defer { topology.didChange(newDisplayID, online: true) }
        guard let createdUnmanaged = initFn(allocUnmanaged.toOpaque(), initSel, desc),
              let created = createdUnmanaged.takeRetainedValue() as? NSObject else {
            return false
        }

        let target = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: preferredLogicalSize)
        _ = applyVirtualDisplaySettings(
            to: created,
            settingsClass: settingsClass,
            modeClass: modeClass,
            target: target
        )

        if let idNum = created.value(forKey: "displayID") as? NSNumber, idNum.uint32Value != 0 {
            let vid = CGDirectDisplayID(idNum.uint32Value)
            self.virtualDisplayObject = created
            self.configuredLogicalSize = target
            newDisplayID = vid
            self.displayID = vid
            OpenUULogger.shared.info("VD", "created virtual display id=\(vid) size=\(target.width)x\(target.height)")
            // Do NOT Thread.sleep here (this runs on the main actor): readiness is awaited asynchronously
            // by `ensureVirtualDisplayReady()`.
            return true
        }
        return false
    }

    @discardableResult
    func reconfigureIfNeeded(preferredLogicalSize: CGSize) -> Bool {
        guard isActive,
              let display = virtualDisplayObject as? NSObject,
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type else {
            return false
        }

        let target = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: preferredLogicalSize)
        let dx = abs(Int(target.width) - Int(configuredLogicalSize.width))
        let dy = abs(Int(target.height) - Int(configuredLogicalSize.height))
        if dx < 32 && dy < 32 {
            return false
        }

        let applied = applyVirtualDisplaySettings(
            to: display,
            settingsClass: settingsClass,
            modeClass: modeClass,
            target: target
        )
        if applied {
            configuredLogicalSize = target
        }
        return applied
    }

    @discardableResult
    func reconfigureIfNeededAndWait(preferredLogicalSize: CGSize, timeout: TimeInterval = 0.8) async -> Bool {
        let target = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: preferredLogicalSize)
        guard reconfigureIfNeeded(preferredLogicalSize: preferredLogicalSize) else {
            return isActive && abs(Int(target.width) - Int(configuredLogicalSize.width)) < 32 &&
                abs(Int(target.height) - Int(configuredLogicalSize.height)) < 32
        }
        let expectedW = CGFloat(configuredLogicalSize.width)
        let expectedH = CGFloat(configuredLogicalSize.height)
        let deadline = Date().addingTimeInterval(timeout)
        while !Task.isCancelled && Date() < deadline {
            if let bounds = displayBounds,
               abs(bounds.width - expectedW) <= 4,
               abs(bounds.height - expectedH) <= 4 {
                try? await Task.sleep(for: .milliseconds(60))
                return true
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return false
    }

    func destroyVirtualDisplay(forceImmediate: Bool = false) {
        let ledgerAvailable = loadLedgerIfNeeded()
        let snapshot = movedWindows.filter { !returnedByUser($0.key) }
        let pidsSnapshot = knownSharedPIDs
        knownSharedPIDs.removeAll()
        let oldID = effectiveVirtualDisplayID
        OpenUULogger.shared.info(
            "VD",
            "destroyVirtualDisplay oldID=\(oldID) forceImmediate=\(forceImmediate) tracked=\(snapshot.count)"
        )
        if ledgerAvailable && AXIsProcessTrusted() {
            Self.restoreWindows(snapshot, extraPIDs: pidsSnapshot, virtualDisplayID: oldID)
        }
        let restoreAfterRemoval: @MainActor () async -> Void = { [weak self] in
            guard let self, self.displayID == 0, ledgerAvailable else { return }
            await self.restoreWindowsVerified(snapshot, extraPIDs: pidsSnapshot, virtualDisplayID: oldID)
        }
        if forceImmediate {
            let hadDisplay = virtualDisplayObject != nil || retirement.parkedID != nil
            if hadDisplay {
                let topology = VirtualDisplayTopology.shared
                topology.willChange()
                virtualDisplayObject = nil
                displayID = 0
                retirement.retireImmediately(invalidate: { _ in })
                if oldID != 0 { topology.didChange(oldID, online: false) }
                onLifecycleStateChanged?()
            }
        } else if let handle = virtualDisplayObject {
            virtualDisplayObject = nil
            displayID = 0
            retirement.retire(handle, id: oldID, invalidate: { _ in }, afterRemoval: restoreAfterRemoval)
        } else if oldID == 0, ledgerAvailable, !snapshot.isEmpty {
            Task { await restoreAfterRemoval() }
        }
    }

    /// Move (and if necessary shrink) a target window so it lies FULLY inside the virtual display.
    ///
    /// - Windows of the same app keep their original relative layout instead of all being stacked at the same
    ///   origin (stacked windows cover each other, so clicks meant for the main window hit a child window).
    /// - Windows larger than the virtual display are resized, otherwise the overflow lands on the neighbouring
    ///   physical display and clicks on that part go to whatever app is on the user's main screen.
    /// - Returns `true` only if the window is verified (read back via AX) to be fully on the virtual display.
    @discardableResult
    func moveWindowToVirtualDisplay(pid: pid_t, windowID: CGWindowID, moved: inout Bool) -> Bool {
        // Stage Manager can report a thumbnail on a different screen. Only the
        // exact AX window can tell us what geometry to save and where it lives.
        guard let area = placementArea, loadLedgerIfNeeded(),
              let axWin = AXWindowLookup.find(pid: pid, windowID: windowID, frame: nil),
              !AXWindowLookup.isMinimized(axWin),
              let currentFrame = AXWindowLookup.frame(of: axWin), !currentFrame.isEmpty else { return false }
        let launchDate = NSRunningApplication(processIdentifier: pid)?.launchDate
        let existing = movedWindows[windowID]
        guard existing == nil || (existing?.pid == pid &&
            (existing?.processLaunchDate == nil || existing?.processLaunchDate == launchDate)) else { return false }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        knownSharedPIDs.insert(pid)

        if isWindowOnVirtualDisplay(currentFrame) {
            // Even if WindowServer auto-migrated this window onto the virtual display when it came online,
            // track it so it can be returned to the main screen.
            if movedWindows[windowID] == nil {
                let cascade = CGFloat(movedWindows.count % 8) * 32
                let fallbackOriginal = CGRect(
                    x: mainBounds.minX + 120 + cascade,
                    y: mainBounds.minY + 100 + cascade,
                    width: currentFrame.width,
                    height: currentFrame.height
                )
                return checkpoint(
                    MovedWindow(pid: pid, originalFrame: fallbackOriginal, placedOrigin: currentFrame.origin,
                                processLaunchDate: launchDate),
                    windowID: windowID
                )
            }
            placedOnVirtual.insert(windowID)
            return true
        }
        guard !returnedByUser(windowID) else { return false }
        // The record must survive even if the app quits while changing the window.
        let originalFrame = existing?.originalFrame ?? currentFrame
        var entry = MovedWindow(pid: pid, originalFrame: originalFrame, placedOrigin: currentFrame.origin,
                                processLaunchDate: launchDate)
        guard checkpoint(entry, windowID: windowID) else { return false }

        // 1. Shrink oversized windows so they fit entirely on the virtual display.
        var size = currentFrame.size
        if size.width > area.width || size.height > area.height {
            size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
            AXWindowLookup.setSize(axWin, size)
            if let actual = AXWindowLookup.frame(of: axWin)?.size { size = actual }
        }

        // 2. Choose a target origin that preserves the layout relative to an already-moved window of this app.
        var target: CGPoint
        if let anchor = movedWindows.first(where: { $0.key != windowID && $0.value.pid == pid })?.value {
            target = CGPoint(
                x: anchor.placedOrigin.x + ((existing?.originalFrame.minX ?? currentFrame.minX) - anchor.originalFrame.minX),
                y: anchor.placedOrigin.y + ((existing?.originalFrame.minY ?? currentFrame.minY) - anchor.originalFrame.minY)
            )
        } else {
            let cascade = CGFloat(movedWindows.count % 8) * 28
            target = CGPoint(x: area.minX + 44 + cascade, y: area.minY + 20 + cascade)
        }
        target.x = min(max(target.x, area.minX), area.maxX - size.width)
        target.y = min(max(target.y, area.minY), area.maxY - size.height)

        AXWindowLookup.setPosition(axWin, target)
        moved = true
        guard let placed = AXWindowLookup.frame(of: axWin) else { return false }
        entry.placedOrigin = placed.origin
        movedWindows[windowID] = entry
        guard isWindowOnVirtualDisplay(placed) else { return false }
        placedOnVirtual.insert(windowID)
        return true
    }

    /// Return a single window back onto the physical display with verified position + size restoration.
    func returnWindowToMainDisplay(windowID: CGWindowID) async -> Bool {
        guard loadLedgerIfNeeded() else { return false }
        guard let entry = movedWindows[windowID] else { return true }
        if returnedByUser(windowID) { return checkpoint(nil, windowID: windowID) }
        return await restoreWindow(windowID, entry: entry, excluding: effectiveVirtualDisplayID)?.verified == true
    }

    /// Move tracked windows to physical screens before restoring their dimensions.
    @discardableResult
    func returnAllWindowsToMainDisplayVerified(force: Bool = false) async -> WindowRestoreResult {
        guard loadLedgerIfNeeded() else { return WindowRestoreResult(ledgerUnavailable: true) }
        if !force {
            for id in Array(placedOnVirtual) where returnedByUser(id) {
                guard checkpoint(nil, windowID: id) else { return WindowRestoreResult(ledgerUnavailable: true) }
            }
        }
        return await restoreWindowsVerified(movedWindows, extraPIDs: knownSharedPIDs, virtualDisplayID: effectiveVirtualDisplayID)
    }

    static func isWindowDefinitivelyGone(
        pid: pid_t,
        windowID: CGWindowID,
        launchDate: Date?,
        bundleID: String? = nil
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return true }
        if let launchDate, let currentLaunch = app.launchDate, currentLaunch != launchDate {
            return true
        }
        if let bundleID, !bundleID.isEmpty, let actualBundle = app.bundleIdentifier, actualBundle != bundleID {
            return true
        }
        guard let rawList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
              !rawList.isEmpty else { return false }
        let exists = rawList.contains { info in
            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            return ownerPID == pid && wid == windowID
        }
        return !exists
    }

    @discardableResult
    static func applyFrameVerified(
        axWin: AXUIElement,
        targetOrigin: CGPoint,
        targetSize: CGSize,
        virtualDisplayID: CGDirectDisplayID = 0,
        shouldContinue: () -> Bool = { true }
    ) async -> Bool {
        guard !Task.isCancelled, shouldContinue() else { return false }
        let initial = AXWindowLookup.frame(of: axWin)
        if PlacedMobileWindowRecord.matchesRestoredFrame(initial, origin: targetOrigin, size: targetSize) {
            return true
        }
        // Shrink oversized windows (e.g. tall mobile virtual-display viewport) BEFORE moving across displays
        // so WindowServer does not reject or misclamp the cross-display relocation.
        if let initial,
           (initial.width > targetSize.width + 4 || initial.height > targetSize.height + 4) {
            AXWindowLookup.setSize(axWin, PhysicalDisplayRestoreGeometry.preMoveSize(current: initial.size, target: targetSize))
        }
        let isStageManager = UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") == true
        let initialDelayMs = isStageManager ? 120 : 80
        let settleDelayMs = isStageManager ? 110 : 70
        let maxPasses = isStageManager ? 5 : 3
        AXWindowLookup.setPosition(axWin, targetOrigin)
        try? await Task.sleep(for: .milliseconds(initialDelayMs))
        var prevFrame: CGRect?
        let physBounds = physicalDisplayBounds(excluding: virtualDisplayID)
        let virtBounds: CGRect? = {
            guard virtualDisplayID != 0 else { return nil }
            let b = CGDisplayBounds(virtualDisplayID)
            return b.width > 0 && b.height > 0 ? b : nil
        }()
        for pass in 0..<maxPasses {
            guard !Task.isCancelled, shouldContinue() else { return false }
            // A position write can be acknowledged before the window actually leaves the VD.
            // Do not expand to desktop width on that screen, even on a later verification pass.
            if let virtBounds, let frame = AXWindowLookup.frame(of: axWin),
               virtBounds.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                AXWindowLookup.setPosition(axWin, targetOrigin)
            } else {
                AXWindowLookup.setSize(axWin, targetSize)
                AXWindowLookup.setPosition(axWin, targetOrigin)
            }
            try? await Task.sleep(for: .milliseconds(settleDelayMs))
            guard !Task.isCancelled, shouldContinue() else { return false }
            let actual = AXWindowLookup.frame(of: axWin)
            if PlacedMobileWindowRecord.matchesRestoredFrame(actual, origin: targetOrigin, size: targetSize) {
                return true
            }
            if pass >= 1, let actual, let prevFrame {
                let stabilized = abs(actual.minX - prevFrame.minX) <= 1
                    && abs(actual.minY - prevFrame.minY) <= 1
                    && abs(actual.width - prevFrame.width) <= 1
                    && abs(actual.height - prevFrame.height) <= 1
                let center = CGPoint(x: actual.midX, y: actual.midY)
                let onPhysical = physBounds.contains { $0.contains(center) }
                let onVirtual = virtBounds?.contains(center) ?? false
                // Accept stable grid-snapped / min-size-clamped windows once confirmed on a physical screen.
                if stabilized && onPhysical && !onVirtual
                    && abs(actual.minX - targetOrigin.x) <= 24
                    && abs(actual.minY - targetOrigin.y) <= 24
                    && abs(actual.width - targetSize.width) <= 24
                    && abs(actual.height - targetSize.height) <= 24 {
                    return true
                }
            }
            prevFrame = actual
        }
        return false
    }

    static func physicalVisibleBounds(excluding virtualDisplayID: CGDirectDisplayID) -> [CGRect] {
        let screens = NSScreen.screens
        let primaryHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? screens.first?.frame.height
            ?? CGDisplayBounds(CGMainDisplayID()).height
        let result = screens.compactMap { screen -> CGRect? in
            if screen.localizedName.contains("Tally Virtual Display") { return nil }
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = CGDirectDisplayID(num.uint32Value)
            if id == virtualDisplayID || !VirtualDisplayTopology.isPhysical(id) { return nil }
            let cg = PhysicalDisplayRestoreGeometry.cocoaVisibleFrameToCG(
                screen.visibleFrame, primaryScreenHeight: primaryHeight
            )
            return cg.width >= 60 && cg.height >= 60 ? cg : nil
        }
        return result.isEmpty ? physicalDisplayBounds(excluding: virtualDisplayID) : result
    }

    static func safePhysicalTarget(
        for originalFrame: CGRect,
        targetSize: CGSize,
        excluding virtualDisplayID: CGDirectDisplayID
    ) -> PhysicalDisplayRestoreGeometry.TargetFrame {
        let visible = physicalVisibleBounds(excluding: virtualDisplayID)
        let fallback = visible.first ?? CGDisplayBounds(CGMainDisplayID())
        return PhysicalDisplayRestoreGeometry.resolveTarget(
            originalFrame: originalFrame,
            targetSize: targetSize,
            physicalVisibleFrames: visible,
            fallbackVisibleFrame: fallback
        )
    }

    static func safePhysicalOrigin(
        for originalFrame: CGRect,
        targetSize: CGSize,
        excluding virtualDisplayID: CGDirectDisplayID
    ) -> CGPoint {
        safePhysicalTarget(for: originalFrame, targetSize: targetSize, excluding: virtualDisplayID).origin
    }

    static func physicalDisplayBounds(excluding virtualDisplayID: CGDirectDisplayID) -> [CGRect] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return [CGDisplayBounds(CGMainDisplayID())] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let virtualScreenIDs: Set<CGDirectDisplayID> = Set(NSScreen.screens.compactMap { screen in
            guard screen.localizedName.contains("Tally Virtual Display"),
                  let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return CGDirectDisplayID(num.uint32Value)
        })
        let result = ids.prefix(Int(count)).compactMap { id -> CGRect? in
            if id == virtualDisplayID || virtualScreenIDs.contains(id) || !VirtualDisplayTopology.isPhysical(id) { return nil }
            let b = CGDisplayBounds(id)
            return b.width > 0 && b.height > 0 ? b : nil
        }
        return result.isEmpty ? [CGDisplayBounds(CGMainDisplayID())] : result
    }

    static func expandDescendantPIDs(from rootPIDs: Set<pid_t>) -> Set<pid_t> {
        guard !rootPIDs.isEmpty else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return rootPIDs }
        let stride = MemoryLayout<kinfo_proc>.stride
        let capacity = (size / stride) + 32
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = capacity * stride
        guard sysctl(&mib, 4, &procs, &actualSize, nil, 0) == 0 else { return rootPIDs }
        let count = actualSize / stride
        var ppidMap: [pid_t: pid_t] = [:]
        ppidMap.reserveCapacity(count)
        for i in 0..<count {
            let p = procs[i].kp_proc.p_pid
            let pp = procs[i].kp_eproc.e_ppid
            if p > 0 {
                ppidMap[p] = pp
            }
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        var matched = rootPIDs
        for candidate in ppidMap.keys where candidate > 1 && candidate != myPID {
            var cur = candidate
            for _ in 0..<8 {
                if matched.contains(cur) {
                    matched.insert(candidate)
                    break
                }
                guard let parent = ppidMap[cur], parent > 1, parent != cur else { break }
                cur = parent
            }
        }
        return matched
    }

    private static func allAXWindows(for pid: pid_t) -> [AXUIElement] {
        var list = AXWindowLookup.windows(pid: pid)
        let appAX = AXUIElementCreateApplication(pid)
        for attr in [kAXMainWindowAttribute as CFString, kAXFocusedWindowAttribute as CFString] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appAX, attr, &ref) == .success,
               let win = ref,
               CFGetTypeID(win) == AXUIElementGetTypeID() {
                let axWin = win as! AXUIElement
                if !list.contains(where: { CFEqual($0, axWin) }) {
                    list.append(axWin)
                }
            }
        }
        return list
    }

    private static func trackedWindow(_ windowID: CGWindowID, entry: MovedWindow) -> AXUIElement? {
        guard let app = NSRunningApplication(processIdentifier: entry.pid),
              entry.processLaunchDate == nil || entry.processLaunchDate == app.launchDate else { return nil }
        guard let window = AXWindowLookup.find(pid: entry.pid, windowID: windowID, frame: nil),
              AXWindowLookup.windowID(of: window) == windowID else { return nil }
        return window
    }

    private func restoreWindow(
        _ windowID: CGWindowID, entry: MovedWindow, excluding virtualDisplayID: CGDirectDisplayID,
        deadline: ContinuousClock.Instant = .now + .seconds(3)
    ) async -> (element: AXUIElement?, verified: Bool, pruned: Bool)? {
        guard restoringWindows.insert(windowID).inserted else { return nil }
        defer { restoringWindows.remove(windowID) }
        let expectedDisplayID = displayID
        func current() -> Bool {
            displayID == expectedDisplayID && movedWindows[windowID] == entry && AXIsProcessTrusted()
        }
        var element: AXUIElement?
        var gone = false
        let verified = await PhysicalDisplayRestoreGeometry.restoreWithRetry(
            deadline: deadline, isCurrent: current
        ) { attempt in
            guard let axWin = Self.trackedWindow(windowID, entry: entry) else {
                gone = Self.isWindowDefinitivelyGone(
                    pid: entry.pid, windowID: windowID, launchDate: entry.processLaunchDate
                )
                OpenUULogger.shared.info("VD", "restore window=\(windowID) attempt=\(attempt) missingAX gone=\(gone)")
                return gone
            }
            element = axWin
            // A partial programmatic move back to a physical display isn't a user override.
            placedOnVirtual.remove(windowID)
            let target = Self.safePhysicalTarget(
                for: entry.originalFrame, targetSize: entry.originalFrame.size, excluding: virtualDisplayID
            )
            let ok = await Self.applyFrameVerified(
                axWin: axWin, targetOrigin: target.origin, targetSize: target.size,
                virtualDisplayID: virtualDisplayID, shouldContinue: current
            )
            if !ok || attempt > 1 {
                let actual = AXWindowLookup.frame(of: axWin)
                let expected = CGRect(origin: target.origin, size: target.size)
                OpenUULogger.shared.info("VD", "restore window=\(windowID) attempt=\(attempt) verified=\(ok) actual=\(String(describing: actual)) target=\(expected)")
            }
            return ok
        }
        let saved = verified && checkpoint(nil, windowID: windowID)
        return (element, saved, gone && saved)
    }

    @discardableResult
    private func restoreWindowsVerified(
        _ entries: [CGWindowID: MovedWindow], extraPIDs: Set<pid_t> = [],
        virtualDisplayID: CGDirectDisplayID
    ) async -> WindowRestoreResult {
        var result = WindowRestoreResult(pending: Set(entries.keys))
        guard AXIsProcessTrusted() else {
            if virtualDisplayID != 0 && !extraPIDs.isEmpty { result.ledgerUnavailable = true }
            return result
        }
        let expectedDisplayID = displayID
        var handledAXWindows: [AXUIElement] = []
        let deadline = ContinuousClock.now + .seconds(3)
        var prunedCount = 0
        for (windowID, entry) in entries {
            guard !Task.isCancelled, displayID == expectedDisplayID else { return result }
            if let handled = await restoreWindow(windowID, entry: entry, excluding: virtualDisplayID, deadline: deadline) {
                if let el = handled.element { handledAXWindows.append(el) }
                if handled.pruned { prunedCount += 1 }
                if handled.verified { result.markRestored(windowID) }
            }
        }
        guard !Task.isCancelled, displayID == expectedDisplayID else { return result }
        result.pending.formUnion(Self.rescueOrphanedVirtualDisplayWindows(
            excludingHandled: handledAXWindows, extraPIDs: extraPIDs, virtualDisplayID: virtualDisplayID
        ))
        if !entries.isEmpty {
            OpenUULogger.shared.info(
                "VD",
                "restoreWindowsVerified restored=\(result.restored.count) pruned=\(prunedCount) pending=\(result.pending.count)"
            )
        }
        return result
    }

    private static func restoreWindows(
        _ entries: [CGWindowID: MovedWindow],
        extraPIDs: Set<pid_t> = [],
        virtualDisplayID: CGDirectDisplayID = 0
    ) {
        var handledAXWindows: [AXUIElement] = []

        // 1. Shrink oversized windows if needed, move to physical display, then restore exact dimensions.
        for (windowID, entry) in entries {
            if let axWin = trackedWindow(windowID, entry: entry) {
                let target = safePhysicalTarget(
                    for: entry.originalFrame,
                    targetSize: entry.originalFrame.size,
                    excluding: virtualDisplayID
                )
                if let current = AXWindowLookup.frame(of: axWin),
                   (current.width > target.size.width + 4 || current.height > target.size.height + 4) {
                    AXWindowLookup.setSize(axWin, PhysicalDisplayRestoreGeometry.preMoveSize(current: current.size, target: target.size))
                }
                AXWindowLookup.setPosition(axWin, target.origin)
                AXWindowLookup.setSize(axWin, target.size)
                AXWindowLookup.setPosition(axWin, target.origin)
                handledAXWindows.append(axWin)
            }
        }

        rescueOrphanedVirtualDisplayWindows(
            excludingHandled: handledAXWindows,
            extraPIDs: extraPIDs,
            virtualDisplayID: virtualDisplayID
        )
    }

    @discardableResult
    private static func rescueOrphanedVirtualDisplayWindows(
        excludingHandled handledAXWindows: [AXUIElement],
        extraPIDs: Set<pid_t>,
        virtualDisplayID: CGDirectDisplayID
    ) -> Set<CGWindowID> {
        guard virtualDisplayID != 0, !extraPIDs.isEmpty else { return [] }
        var pending = Set<CGWindowID>()
        let physicalBounds = physicalDisplayBounds(excluding: virtualDisplayID)
        let visibleBounds = physicalVisibleBounds(excluding: virtualDisplayID)
        let mainVisible = visibleBounds.first ?? CGDisplayBounds(CGMainDisplayID())
        let vBounds: CGRect? = {
            guard virtualDisplayID != 0 else { return nil }
            let b = CGDisplayBounds(virtualDisplayID)
            return b.width > 0 && b.height > 0 ? b : nil
        }()

        // Sheets can outlive their tracked parent. Only rescue windows on this display.
        let sharedPIDs = expandDescendantPIDs(from: extraPIDs)
        let myPID = ProcessInfo.processInfo.processIdentifier
        var cascadeIndex = 0
        for pid in sharedPIDs where pid > 0 && pid != myPID {
            for axWin in allAXWindows(for: pid) {
                if handledAXWindows.contains(where: { CFEqual($0, axWin) }) { continue }
                guard !AXWindowLookup.isMinimized(axWin), let frame = AXWindowLookup.frame(of: axWin),
                      frame.width >= 100, frame.height >= 80 else {
                    continue
                }
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if vBounds?.contains(center) == true {
                    let cascade = CGFloat(cascadeIndex % 8) * 32
                    cascadeIndex += 1
                    let targetSize = CGSize(
                        width: min(frame.width, mainVisible.width),
                        height: min(frame.height, mainVisible.height)
                    )
                    if PhysicalDisplayRestoreGeometry.needsPreMoveShrink(
                        currentSize: frame.size, targetSize: targetSize, destinationVisibleFrame: mainVisible
                    ) {
                        AXWindowLookup.setSize(axWin, targetSize)
                    }
                    let origin = CGPoint(
                        x: min(max(mainVisible.minX + 60 + cascade, mainVisible.minX), max(mainVisible.minX, mainVisible.maxX - targetSize.width)),
                        y: min(max(mainVisible.minY + 40 + cascade, mainVisible.minY), max(mainVisible.minY, mainVisible.maxY - targetSize.height))
                    )
                    AXWindowLookup.setPosition(axWin, origin)
                    guard let actual = AXWindowLookup.frame(of: axWin),
                          physicalBounds.contains(where: { $0.contains(CGPoint(x: actual.midX, y: actual.midY)) }) else {
                        pending.insert(AXWindowLookup.windowID(of: axWin) ?? 0)
                        continue
                    }
                }
            }
        }
        return pending
    }

    private func buildModeList(
        modeClass: NSObject.Type,
        primary: (width: UInt32, height: UInt32)
    ) -> [NSObject] {
        let candidates: [(UInt32, UInt32)] = [
            primary,
            (VirtualDisplayLayoutPolicy.defaultWidth, VirtualDisplayLayoutPolicy.defaultHeight),
            (1440, 1280),
        ]
        var seen: Set<String> = []
        var result: [NSObject] = []
        for (w, h) in candidates {
            let key = "\(w)x\(h)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            if let mode = createDisplayMode(modeClass: modeClass, width: w, height: h, refreshRate: 60.0) {
                result.append(mode)
            }
        }
        return result
    }

    private func applyVirtualDisplaySettings(
        to display: NSObject,
        settingsClass: NSObject.Type,
        modeClass: NSObject.Type,
        target: (width: UInt32, height: UInt32)
    ) -> Bool {
        let modes = buildModeList(modeClass: modeClass, primary: target)
        let settings = settingsClass.init()
        settings.setValue(NSNumber(value: 1), forKey: "hiDPI")
        if !modes.isEmpty {
            settings.setValue(modes, forKey: "modes")
        }
        let applySel = NSSelectorFromString("applySettings:")
        guard display.responds(to: applySel),
              let applyIMP = display.method(for: applySel) else {
            return false
        }
        typealias ApplySettingsFunc = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
        let applyFn = unsafeBitCast(applyIMP, to: ApplySettingsFunc.self)
        return applyFn(display, applySel, settings).boolValue
    }

    private func createDisplayMode(modeClass: NSObject.Type, width: UInt32, height: UInt32, refreshRate: Double) -> NSObject? {
        let sel = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard let allocUnmanaged = modeClass.perform(NSSelectorFromString("alloc")) else {
            return nil
        }
        guard modeClass.instancesRespond(to: sel),
              let methodIMP = class_getMethodImplementation(modeClass, sel) else {
            allocUnmanaged.release()
            return nil
        }
        typealias InitFunc = @convention(c) (UnsafeMutableRawPointer, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
        let fn = unsafeBitCast(methodIMP, to: InitFunc.self)
        return fn(allocUnmanaged.toOpaque(), sel, width, height, refreshRate)?.takeRetainedValue() as? NSObject
    }
}
