import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation

/// Fits only on the dedicated display. Physical windows use the separate maximize path.
@MainActor
final class MobileViewportCoordinator {
    private let storageDir: URL
    private let ledgerURL: URL
    private let zoomURL: URL
    var virtualDisplayIDProvider: () -> CGDirectDisplayID
    var virtualDisplayOriginalFrameProvider: (UInt32) -> CGRect? = { _ in nil }
    var onSyncVirtualDisplayOriginalFrame: ((UInt32, pid_t, CGRect) -> Void)?
    var onRequestVirtualDisplayWidth: ((CGFloat) async -> Void)?

    private var activeSpec: MobileViewportRequestSpec? {
        didSet {
            if activeSpec?.enabled != true || activeSpec?.targetWindowID != oldValue?.targetWindowID {
                stopSheetObservation()
                activeSheetSize = nil
            }
        }
    }
    private var activeSheetSize: CGSize?
    private var sheetObservationTask: Task<Void, Never>?
    private var sheetAXObserver: AXObserver?
    private var sheetObservedElement: AXUIElement?
    private var sheetObservedWindowID: UInt32 = 0
    private var sheetObservedAllowBypass: Bool = false

    private var placedRecords: [UInt32: PlacedMobileWindowRecord] = [:]
    private var ledgerLoaded = false
    private var pendingRecoveryWindows: Set<UInt32> = []
    private var restoringWindows: Set<UInt32> = []
    private var inFlightFitWindows: Set<UInt32> = []
    private var pendingRespecByWindow: [UInt32: (spec: MobileViewportRequestSpec, allowRigidMinWidthBypass: Bool)] = [:]
    private var zoomBook = MobileZoomBook()
    private var lastTelemetryByWindow: [UInt32: ViewportAdaptTelemetry] = [:]

    var onWindowFitted: ((UInt32) -> Void)?

    var hasTrackedWindows: Bool {
        _ = loadLedgerIfNeeded()
        return !placedRecords.isEmpty
    }

    func lastTelemetry(for windowID: UInt32) -> ViewportAdaptTelemetry? {
        lastTelemetryByWindow[windowID]
    }

    func zoomSummary(for bundleID: String, deviceKind: String = "phone") -> (zoomable: Bool, steps: Int) {
        let zoomable = MobileZoomBook.isZoomable(bundleID)
        let steps = zoomable ? zoomBook.targetSteps(for: bundleID, deviceKind: deviceKind) : 0
        return (zoomable, steps)
    }

    var activeTargetWindowID: UInt32 {
        guard let spec = activeSpec, spec.enabled else { return 0 }
        return spec.targetWindowID
    }

    init(
        virtualDisplayIDProvider: @escaping () -> CGDirectDisplayID = { 0 },
        storageDirectory: URL? = nil
    ) {
        self.virtualDisplayIDProvider = virtualDisplayIDProvider
        let appSupport = storageDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Tally", isDirectory: true)
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/DingPin", isDirectory: true)
        self.storageDir = appSupport
        self.ledgerURL = appSupport.appendingPathComponent("placed-mobile-windows.json")
        self.zoomURL = appSupport.appendingPathComponent("mobile-zoom.json")
        loadZoomBook()
    }

    @discardableResult
    private func saveLedger() -> Bool {
        do {
            try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
            let list = Array(placedRecords.values)
            let data = try JSONEncoder().encode(list)
            try data.write(to: ledgerURL, options: .atomic)
            return true
        } catch {
            OpenUULogger.shared.error("MOBILE_VP", "saveLedger failed error=\(error.localizedDescription)")
            return false
        }
    }

    private func loadLedgerIfNeeded() -> Bool {
        if ledgerLoaded { return true }
        do {
            let data = try Data(contentsOf: ledgerURL)
            for record in try JSONDecoder().decode([PlacedMobileWindowRecord].self, from: data) {
                placedRecords[record.windowID] = record
                pendingRecoveryWindows.insert(record.windowID)
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // No windows have been placed yet.
        } catch {
            OpenUULogger.shared.error("MOBILE_VP", "Could not load window recovery ledger: \(error.localizedDescription)")
            return false
        }
        ledgerLoaded = true
        return true
    }

    // Commit each recovery step before moving on so the next attempt can resume it.
    @discardableResult
    private func checkpoint(_ record: PlacedMobileWindowRecord?, windowID: UInt32) -> Bool {
        let previous = placedRecords[windowID]
        placedRecords[windowID] = record
        if saveLedger() { return true }
        placedRecords[windowID] = previous
        return false
    }

    private func loadZoomBook() {
        guard let data = try? Data(contentsOf: zoomURL),
              let book = try? JSONDecoder().decode(MobileZoomBook.self, from: data) else {
            return
        }
        zoomBook = book
    }

    func yieldPlacement(_ id: UInt32) {
        guard var record = placedRecords[id] else { return }
        record.userOverridden = true
        _ = checkpoint(record, windowID: id)
    }

    func maximizeWasOverridden(_ id: UInt32) -> Bool {
        guard var record = placedRecords[id], let expected = record.maximizedFrame,
              let element = AXWindowLookup.find(pid: record.pid, windowID: id, frame: nil),
              AXWindowLookup.windowID(of: element) == id,
              let actual = AXWindowLookup.frame(of: element) else { return false }
        guard AXWindowLookup.isMinimized(element) || AXWindowLookup.isFullScreen(element) ||
            !PlacedMobileWindowRecord.matchesRestoredFrame(actual, origin: expected.origin, size: expected.size)
        else { return false }
        record.userOverridden = true
        _ = checkpoint(record, windowID: id)
        return true
    }

    func target(_ id: UInt32) -> (pid_t, AXUIElement)? {
        guard AXIsProcessTrusted(),
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
              let element = AXWindowLookup.find(pid: pid, windowID: id, frame: nil),
              AXWindowLookup.windowID(of: element) == id else { return nil }
        return (pid, element)
    }

    // Save before touching AX, including a predicted frame for recovery after a crash mid-write.
    func maximize(_ id: UInt32, current: () -> Bool) async -> String {
        guard loadLedgerIfNeeded(), placedRecords[id] == nil else { return "restore_pending" }
        guard let (pid, element) = target(id), let app = NSRunningApplication(processIdentifier: pid),
              let frame = AXWindowLookup.frame(of: element), !isOnVirtualDisplay(frame),
              !AXWindowLookup.isFullScreen(element), !AXWindowLookup.isMinimized(element),
              let area = VirtualDisplayManager.physicalVisibleBounds(excluding: virtualDisplayIDProvider()).max(by: {
                  $0.intersection(frame).areaForLayout < $1.intersection(frame).areaForLayout
              }), area.intersects(frame), current() else { return "window_not_resizable" }
        if PlacedMobileWindowRecord.matchesRestoredFrame(frame, origin: area.origin, size: area.size) { return "applied" }
        var record = PlacedMobileWindowRecord(windowID: id, pid: pid, bundleID: app.bundleIdentifier ?? "",
            title: "", originalX: frame.minX, originalY: frame.minY, originalWidth: frame.width,
            originalHeight: frame.height, wasFullScreen: false, wasMinimized: false, appliedZoomSteps: 0,
            placedWidth: area.width, placedHeight: area.height, hasPlacedGeometry: true,
            updatedAtEpochSec: Int64(Date().timeIntervalSince1970), processLaunchDate: app.launchDate)
        record.maximizedFrame = area
        guard checkpoint(record, windowID: id) else { return "ledger_unavailable" }
        let verified = await VirtualDisplayManager.applyFrameVerified(axWin: element, targetOrigin: area.origin,
            targetSize: area.size, virtualDisplayID: virtualDisplayIDProvider(), shouldContinue: current)
        guard current(), let actual = AXWindowLookup.frame(of: element), !isOnVirtualDisplay(actual),
              area.contains(CGPoint(x: actual.midX, y: actual.midY)),
              verified || actual.width > frame.width + 4 || actual.height > frame.height + 4 else { return "apply_failed" }
        record.maximizedFrame = actual
        record.placedWidth = actual.width
        record.placedHeight = actual.height
        guard checkpoint(record, windowID: id) else { return "ledger_unavailable" }
        return verified ? "applied" : "applied_limited"
    }

    func stopViewportFitting() {
        stopSheetObservation()
        pendingRespecByWindow.removeAll()
        activeSpec = nil
    }

    func restoreAllNow(reason: String = "manual") {
        stopViewportFitting()
        guard loadLedgerIfNeeded() else { return }
        let windows = Array(placedRecords.keys)
        var restored = 0
        for windowID in windows where restoreTrackedWindowNow(windowID) { restored += 1 }
        OpenUULogger.shared.info("MOBILE_VP", "restoreAllNow reason=\(reason) restored=\(restored) remaining=\(placedRecords.count)")
    }

    @discardableResult
    func restoreAllNowVerified(reason: String = "manual", forceRestoreGeometry: Bool = false) async -> WindowRestoreResult {
        stopViewportFitting()
        guard loadLedgerIfNeeded() else { return WindowRestoreResult(ledgerUnavailable: true) }
        let windows = Array(placedRecords.keys)
        var result = WindowRestoreResult(pending: Set(windows))
        for windowID in windows {
            guard !Task.isCancelled else { break }
            guard activeTargetWindowID != windowID else { continue }
            if await restoreTrackedWindow(windowID, forceRestoreGeometry: forceRestoreGeometry) {
                result.markRestored(windowID)
            }
        }
        OpenUULogger.shared.info("MOBILE_VP", "restoreAllNowVerified reason=\(reason) restored=\(result.restored.count) remaining=\(result.pending.count)")
        return result
    }

    @discardableResult
    func restoreWindowNowVerified(_ windowID: UInt32, forceRestoreGeometry: Bool = false) async -> Bool {
        if activeTargetWindowID == windowID { activeSpec = nil }
        pendingRespecByWindow.removeValue(forKey: windowID)
        guard loadLedgerIfNeeded() else { return false }
        return placedRecords[windowID] == nil ? true : await restoreTrackedWindow(windowID, forceRestoreGeometry: forceRestoreGeometry)
    }

    func applyViewport(_ viewport: WindowLayoutRequest.Viewport, targetWindowID: UInt32) async {
        guard AXIsProcessTrusted(), virtualDisplayIDProvider() != 0 else { return }
        let spec = MobileViewportRequestSpec(
            enabled: true, canvasWidthPt: CGFloat(viewport.canvasWidthPt), canvasHeightPt: CGFloat(viewport.canvasHeightPt),
            devicePixelRatio: CGFloat(viewport.devicePixelRatio), preferredBaseWidth: viewport.preferredBaseWidth ?? 0,
            deviceKind: viewport.deviceKind, targetWindowID: targetWindowID, heightOverflowPolicy: 0,
            deferRestoreUntilDisconnect: true, disconnectGraceSecs: 0
        )
        zoomBook.defaultStepsOverride = Int(viewport.fontZoomSteps ?? 0)
        let previous = activeSpec
        if previous != spec { lastTelemetryByWindow.removeValue(forKey: targetWindowID) }
        activeSpec = spec
        await fitTargetWindow(spec: spec, prevSpec: previous)
    }

    @discardableResult
    func exitFullscreenIfRequested(windowID: UInt32) async -> Bool {
        guard windowID != 0, AXIsProcessTrusted() else { return false }
        let cgWinID = CGWindowID(windowID)
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], cgWinID) as? [[String: Any]])?.first
        let livePID = (info?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        let liveBounds = (info?[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        guard let rawPID = placedRecords[windowID]?.pid ?? livePID, rawPID > 0,
              let axWin = AXWindowLookup.find(pid: pid_t(rawPID), windowID: cgWinID, frame: liveBounds),
              AXWindowLookup.isFullScreen(axWin)
        else { return false }

        guard AXWindowLookup.setFullScreen(axWin, enabled: false) else { return false }
        try? await Task.sleep(for: .milliseconds(650))
        if let spec = activeSpec, spec.enabled, spec.targetWindowID == windowID {
            await fitTargetWindow(spec: spec, prevSpec: nil)
        }
        return true
    }

    private static func inPlaceScreenWorkArea(for windowFrame: CGRect) -> CGRect {
        let screens = NSScreen.screens
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let primaryHeight = screens.first?.frame.height ?? mainBounds.height

        var bestVisibleCG: CGRect?
        var bestArea: CGFloat = -1
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)

        for screen in screens {
            let sf = screen.frame
            let vf = screen.visibleFrame
            let cgFull = CGRect(x: sf.minX, y: primaryHeight - sf.maxY, width: sf.width, height: sf.height)
            let cgVis = CGRect(x: vf.minX, y: primaryHeight - vf.maxY, width: vf.width, height: vf.height)

            let inter = cgFull.intersection(windowFrame)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            let bonus: CGFloat = cgFull.contains(center) ? 1_000_000 : 0
            if area + bonus > bestArea {
                bestArea = area + bonus
                bestVisibleCG = cgVis
            }
        }

        let chosen = bestVisibleCG ?? CGRect(
            x: mainBounds.minX,
            y: mainBounds.minY + 28,
            width: mainBounds.width,
            height: max(360, mainBounds.height - 80)
        )
        return chosen.insetBy(dx: 6, dy: 6)
    }

    private func isOnVirtualDisplay(_ frame: CGRect) -> Bool {
        let vdID = virtualDisplayIDProvider()
        guard vdID != 0 else { return false }
        let vb = CGDisplayBounds(vdID)
        guard vb.width > 0, vb.height > 0 else { return false }
        return vb.insetBy(dx: -4, dy: -4).contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func stopSheetObservation() {
        sheetObservationTask?.cancel()
        sheetObservationTask = nil
        if let observer = sheetAXObserver {
            if let element = sheetObservedElement {
                AXObserverRemoveNotification(observer, element, kAXSheetCreatedNotification as CFString)
                AXObserverRemoveNotification(observer, element, kAXUIElementDestroyedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            sheetAXObserver = nil
        }
        sheetObservedElement = nil
        sheetObservedWindowID = 0
        sheetObservedAllowBypass = false
    }

    private func handleSheetAXNotification() {
        let windowID = sheetObservedWindowID
        let allowBypass = sheetObservedAllowBypass
        guard let element = sheetObservedElement,
              let spec = activeSpec, spec.enabled, spec.targetWindowID == windowID,
              placedRecords[windowID]?.hasPlacedGeometry == true,
              placedRecords[windowID]?.userOverridden != true,
              !inFlightFitWindows.contains(windowID) else { return }
        Task { @MainActor [weak self] in
            // Allow Open/Save sheet layout 90ms to settle before measuring size.
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, self.activeSpec == spec, !Task.isCancelled else { return }
            guard case let .measured(size) = AXWindowLookup.attachedSheetSize(of: element),
                  size != self.activeSheetSize else { return }
            await self.fitTargetWindow(
                spec: spec, prevSpec: spec,
                allowRigidMinWidthBypass: allowBypass
            )
        }
    }

    private func observeSheets(of window: AXUIElement, windowID: UInt32, pid: pid_t, allowRigidMinWidthBypass: Bool) {
        if sheetObservedWindowID == windowID && (sheetAXObserver != nil || sheetObservationTask != nil) {
            return
        }
        stopSheetObservation()
        sheetObservedElement = window
        sheetObservedWindowID = windowID
        sheetObservedAllowBypass = allowRigidMinWidthBypass

        // Snug v2.15.2: event-driven AXObserver for Open/Save sheets (kAXSheetCreated / Destroyed),
        // falling back to a lightweight poll only if AXObserverCreate fails for this app.
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let coordinator = Unmanaged<MobileViewportCoordinator>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                coordinator.handleSheetAXNotification()
            }
        }
        var observer: AXObserver?
        if AXObserverCreate(pid, callback, &observer) == .success, let observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let addedSheet = AXObserverAddNotification(observer, window, kAXSheetCreatedNotification as CFString, refcon)
            _ = AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
            if addedSheet == .success || addedSheet == .notificationAlreadyRegistered {
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
                sheetAXObserver = observer
                return
            }
        }

        sheetObservationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                guard let self, let spec = self.activeSpec, spec.enabled, spec.targetWindowID == windowID else {
                    return
                }
                guard self.placedRecords[windowID]?.hasPlacedGeometry == true,
                      self.placedRecords[windowID]?.userOverridden != true,
                      !self.inFlightFitWindows.contains(windowID),
                      case let .measured(size) = AXWindowLookup.attachedSheetSize(of: window),
                      size != self.activeSheetSize
                else { continue }
                await self.fitTargetWindow(
                    spec: spec, prevSpec: spec,
                    allowRigidMinWidthBypass: allowRigidMinWidthBypass
                )
            }
        }
    }

    private func resumePendingFit(for windowID: UInt32) {
        guard let next = pendingRespecByWindow.removeValue(forKey: windowID) else { return }
        Task { @MainActor [weak self] in
            await self?.fitTargetWindow(
                spec: next.spec, prevSpec: nil,
                allowRigidMinWidthBypass: next.allowRigidMinWidthBypass
            )
        }
    }

    private func fitTargetWindow(
        spec: MobileViewportRequestSpec,
        prevSpec: MobileViewportRequestSpec?,
        allowRigidMinWidthBypass: Bool = false
    ) async {
        guard activeSpec == spec, !Task.isCancelled, loadLedgerIfNeeded() else { return }
        if inFlightFitWindows.contains(spec.targetWindowID) || restoringWindows.contains(spec.targetWindowID) {
            pendingRespecByWindow[spec.targetWindowID] = (spec, allowRigidMinWidthBypass)
            return
        }
        inFlightFitWindows.insert(spec.targetWindowID)
        defer {
            inFlightFitWindows.remove(spec.targetWindowID)
            resumePendingFit(for: spec.targetWindowID)
        }

        let winID = CGWindowID(spec.targetWindowID)
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], winID) as? [[String: Any]])?.first,
              let pidNum = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              pidNum > 0 else {
            return
        }
        let pid = pid_t(pidNum)
        let cgRect = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        guard let axWin = AXWindowLookup.find(pid: pid, windowID: winID, frame: cgRect),
              AXWindowLookup.windowID(of: axWin) == winID, let live = AXWindowLookup.frame(of: axWin),
              isOnVirtualDisplay(live), virtualDisplayOriginalFrameProvider(winID) != nil else {
            return
        }

        let runningApp = NSRunningApplication(processIdentifier: pid)
        let bundleID = runningApp?.bundleIdentifier ?? ""
        let title = AXWindowLookup.title(of: axWin) ?? (info[kCGWindowName as String] as? String) ?? ""

        // Rigid min-width apps (WeChat / WeCom / QQ) cannot shrink cleanly to phone portrait width and fight
        // async Qt/Cocoa layout clamps; preserve their original window size to prevent squeeze & lag.
        if !allowRigidMinWidthBypass && SnugViewportGeometry.isRigidMinWidthBundle(bundleID) {
            let liveFrame = AXWindowLookup.frame(of: axWin) ?? cgRect ?? CGRect(x: 120, y: 100, width: 1024, height: 720)
            lastTelemetryByWindow[spec.targetWindowID] = ViewportAdaptTelemetry(
                status: .minWidthClamped,
                requestedWidth: Double(spec.canvasWidthPt),
                actualWidth: Double(liveFrame.width),
                actualHeight: Double(liveFrame.height),
                zoomSupported: false,
                zoomCategory: .unsupported,
                recommendedSplitFocus: "right_chat",
                reasonText: "该应用存在固定最小宽度，已自动保持原有尺寸以避免挤压与卡顿"
            )
            onWindowFitted?(spec.targetWindowID)
            return
        }

        let previousSheetSize = activeSheetSize
        if case let .measured(size) = AXWindowLookup.attachedSheetSize(of: axWin) {
            activeSheetSize = size
        }
        let sheetSize = activeSheetSize

        var record: PlacedMobileWindowRecord
        let previousRecord = placedRecords[spec.targetWindowID]
        if var existing = previousRecord {
            guard existing.matchesProcess(pid: pid, bundleID: bundleID, launchDate: runningApp?.launchDate) else {
                return
            }
            if isOnVirtualDisplay(existing.originalFrame),
               let vdOrig = virtualDisplayOriginalFrameProvider(spec.targetWindowID),
               vdOrig.width >= 60, vdOrig.height >= 60,
               !isOnVirtualDisplay(vdOrig) {
                existing = PlacedMobileWindowRecord(
                    windowID: existing.windowID,
                    pid: existing.pid,
                    bundleID: existing.bundleID,
                    title: existing.title,
                    originalX: vdOrig.origin.x,
                    originalY: vdOrig.origin.y,
                    originalWidth: vdOrig.size.width,
                    originalHeight: vdOrig.size.height,
                    wasFullScreen: existing.wasFullScreen,
                    wasMinimized: existing.wasMinimized,
                    appliedZoomSteps: existing.appliedZoomSteps,
                    placedWidth: existing.placedWidth,
                    placedHeight: existing.placedHeight,
                    hasPlacedGeometry: existing.hasPlacedGeometry,
                    userOverridden: existing.userOverridden,
                    updatedAtEpochSec: existing.updatedAtEpochSec,
                    processLaunchDate: existing.processLaunchDate,
                    geometryRestored: existing.geometryRestored
                )
                placedRecords[spec.targetWindowID] = existing
                saveLedger()
            }
            if previousSheetSize == nil, sheetSize == nil,
               !pendingRecoveryWindows.contains(spec.targetWindowID),
               existing.hasPlacedGeometry == true,
               existing.userOverridden != true,
               !AXWindowLookup.isMinimized(axWin),
               !AXWindowLookup.isFullScreen(axWin),
               let live = AXWindowLookup.frame(of: axWin),
               SnugViewportGeometry.isTrueHostManualResize(
                   liveSize: live.size,
                   placedWidth: existing.placedWidth,
                   placedHeight: existing.placedHeight,
                   onVirtualDisplay: isOnVirtualDisplay(live)
               ) {
                let isLikelyMinWidthClamp = lastTelemetryByWindow[spec.targetWindowID]?.status == .minWidthClamped &&
                    abs(live.height - existing.placedHeight) <= 16 &&
                    live.width > existing.placedWidth
                if !isLikelyMinWidthClamp {
                    existing.userOverridden = true
                    placedRecords[spec.targetWindowID] = existing
                    saveLedger()
                    OpenUULogger.shared.info("MOBILE_VP", "detected host user manual resize on window \(spec.targetWindowID); yielding layout control")
                }
            }
            existing.processLaunchDate = existing.processLaunchDate ?? runningApp?.launchDate
            record = existing
        } else {
            let wasMin = AXWindowLookup.isMinimized(axWin)
            let wasFS = AXWindowLookup.isFullScreen(axWin)
            let vdOrig = virtualDisplayOriginalFrameProvider(spec.targetWindowID)
            let fallbackLive = AXWindowLookup.frame(of: axWin) ?? cgRect ?? CGRect(x: 120, y: 100, width: 1024, height: 720)
            var origFrame: CGRect
            if let vdOrig, vdOrig.width >= 60, vdOrig.height >= 60 {
                origFrame = vdOrig
            } else {
                origFrame = fallbackLive
            }
            let candidates = placedRecords.values.filter { owed in
                pendingRecoveryWindows.contains(owed.windowID) &&
                    !restoringWindows.contains(owed.windowID) && owed.geometryRestored != true &&
                    !bundleID.isEmpty && owed.bundleID == bundleID && !title.isEmpty && owed.title == title &&
                    AXWindowLookup.cgBounds(of: CGWindowID(owed.windowID)) == nil &&
                    abs(origFrame.width - owed.placedWidth) < 8 && abs(origFrame.height - owed.placedHeight) < 8
            }
            let owed = candidates.count == 1 ? candidates.first : nil
            if let owed { origFrame = owed.originalFrame }
            record = PlacedMobileWindowRecord(
                windowID: spec.targetWindowID,
                pid: pid,
                bundleID: bundleID,
                title: title,
                originalX: origFrame.origin.x,
                originalY: origFrame.origin.y,
                originalWidth: origFrame.size.width,
                originalHeight: origFrame.size.height,
                wasFullScreen: wasFS,
                wasMinimized: wasMin,
                appliedZoomSteps: owed?.appliedZoomSteps ?? 0,
                placedWidth: origFrame.size.width,
                placedHeight: origFrame.size.height,
                hasPlacedGeometry: false,
                userOverridden: false,
                updatedAtEpochSec: Int64(Date().timeIntervalSince1970),
                processLaunchDate: runningApp?.launchDate
            )
            if let owed { placedRecords.removeValue(forKey: owed.windowID) }
            guard checkpoint(record, windowID: spec.targetWindowID) else {
                if let owed { placedRecords[owed.windowID] = owed }
                return
            }
            if let owed { pendingRecoveryWindows.remove(owed.windowID) }
            onSyncVirtualDisplayOriginalFrame?(spec.targetWindowID, pid, origFrame)
            if wasMin {
                AXWindowLookup.unminimize(axWin)
                try? await Task.sleep(for: .milliseconds(140))
                guard activeSpec == spec, !Task.isCancelled else { return }
            }
        }

        let wasRecovering = pendingRecoveryWindows.contains(spec.targetWindowID)
        if wasRecovering {
            record.geometryRestored = nil
            guard checkpoint(record, windowID: spec.targetWindowID) else { return }
            pendingRecoveryWindows.remove(spec.targetWindowID)
        }
        let isCurrentlyFullScreen = AXWindowLookup.isFullScreen(axWin)
        let geometryUnchanged = !wasRecovering && prevSpec != nil
            && prevSpec?.targetWindowID == spec.targetWindowID
            && abs((prevSpec?.canvasWidthPt ?? 0) - spec.canvasWidthPt) < 2
            && abs((prevSpec?.canvasHeightPt ?? 0) - spec.canvasHeightPt) < 2
            && prevSpec?.preferredBaseWidth == spec.preferredBaseWidth
            && prevSpec?.heightOverflowPolicy == spec.heightOverflowPolicy
            && previousSheetSize == sheetSize
            && record.hasPlacedGeometry == true

        if isCurrentlyFullScreen {
            lastTelemetryByWindow[spec.targetWindowID] = ViewportAdaptTelemetry.evaluate(
                isFullScreen: true,
                requestedSize: CGSize(width: spec.canvasWidthPt, height: spec.canvasHeightPt),
                actualSize: record.originalFrame.size,
                bundleID: bundleID
            )
        } else if !geometryUnchanged && record.userOverridden != true {
            var liveFrame = AXWindowLookup.frame(of: axWin) ?? record.originalFrame
            var workArea = Self.inPlaceScreenWorkArea(for: liveFrame)
            let onVirtualDisplay = isOnVirtualDisplay(liveFrame)
            // Snug v2.15.2: if an attached Open/Save sheet is wider than the virtual display,
            // widen the virtual display first so the sheet is never clipped off-screen.
            if onVirtualDisplay, let sheetSize, sheetSize.width + 48 > workArea.width,
               let widen = onRequestVirtualDisplayWidth {
                await widen(sheetSize.width + 64)
                guard !Task.isCancelled, activeSpec == spec else { return }
                liveFrame = AXWindowLookup.frame(of: axWin) ?? liveFrame
                workArea = Self.inPlaceScreenWorkArea(for: liveFrame)
            }
            var effectiveSpec = spec
            if onVirtualDisplay &&
                spec.deviceKind == "phone" &&
                spec.canvasHeightPt > spec.canvasWidthPt &&
                workArea.height >= 1100 {
                // 3-tier Display Scale mapped onto the 2x HiDPI virtual display:
                // Large Text (<=380pt) -> 430pt, Balanced HD (381...465pt) -> 520pt, More Space (466...560pt) -> 620pt
                switch spec.preferredBaseWidth {
                case 0...380: effectiveSpec.preferredBaseWidth = 430
                case 381...465: effectiveSpec.preferredBaseWidth = 520
                case 466...560: effectiveSpec.preferredBaseWidth = 620
                default: break
                }
            }
            let placedRect = SnugViewportGeometry.computePlacedRect(
                workArea: workArea,
                spec: effectiveSpec,
                originalFrame: record.originalFrame,
                attachedSheetSize: sheetSize
            )

            _ = AXWindowLookup.setSize(axWin, placedRect.size)
            _ = AXWindowLookup.setPosition(axWin, placedRect.origin)
            _ = AXWindowLookup.setSize(axWin, placedRect.size)

            if let actual = AXWindowLookup.frame(of: axWin),
               let promoted = SnugViewportGeometry.promotedRectForMinWidth(
                   actualSize: actual.size,
                   plannedWidth: placedRect.width,
                   workArea: workArea,
                   spec: effectiveSpec,
                   originalFrame: record.originalFrame
               ) {
                _ = AXWindowLookup.setPosition(axWin, promoted.origin)
                _ = AXWindowLookup.setSize(axWin, promoted.size)
            }

            // Electron / Qt apps may enforce minimum width asynchronously; two-pass settle before locking geometry
            try? await Task.sleep(for: .milliseconds(160))
            let firstSettled = AXWindowLookup.frame(of: axWin)
            if let first = firstSettled,
               (abs(first.width - placedRect.width) > 4 || abs(first.height - placedRect.height) > 4) {
                try? await Task.sleep(for: .milliseconds(160))
            }

            guard !Task.isCancelled, activeSpec == spec,
                  placedRecords[spec.targetWindowID] != nil else { return }
            let settled = AXWindowLookup.frame(of: axWin) ?? firstSettled
            let finalSize = settled?.size ?? placedRect.size
            record.placedWidth = finalSize.width
            record.placedHeight = finalSize.height
            record.hasPlacedGeometry = true
            record.updatedAtEpochSec = Int64(Date().timeIntervalSince1970)
            guard checkpoint(record, windowID: spec.targetWindowID) else { return }

            lastTelemetryByWindow[spec.targetWindowID] = ViewportAdaptTelemetry.evaluate(
                isFullScreen: false,
                requestedSize: placedRect.size,
                actualSize: finalSize,
                bundleID: bundleID
            )
        }

        guard activeSpec == spec, !Task.isCancelled else { return }
        if MobileZoomBook.isZoomable(bundleID) {
            let desiredTotal = zoomBook.defaultStepsOverride ?? 0
            let diff = desiredTotal - record.appliedZoomSteps
            if diff != 0 {
                AXWindowLookup.activateProcess(pid, windowID: winID)
                AXWindowLookup.raise(axWin)
                try? await Task.sleep(for: .milliseconds(45))
                guard activeSpec == spec, !Task.isCancelled,
                      placedRecords[spec.targetWindowID] != nil else { return }
                guard AXWindowLookup.focusedOrMainWindowID(pid: pid) == winID else { return }
                record.appliedZoomSteps = desiredTotal
                record.updatedAtEpochSec = Int64(Date().timeIntervalSince1970)
                guard checkpoint(record, windowID: spec.targetWindowID) else { return }
                sendFontZoomSteps(diff, toPID: pid)
            }
        }

        if record.hasPlacedGeometry == true && record.userOverridden != true {
            observeSheets(of: axWin, windowID: spec.targetWindowID, pid: pid, allowRigidMinWidthBypass: allowRigidMinWidthBypass)
        }
        onWindowFitted?(spec.targetWindowID)
    }

    private func resolvedRestoreTarget(
        for rec: PlacedMobileWindowRecord,
        axWin: AXUIElement,
        forceRestoreGeometry: Bool
    ) -> (shouldRestore: Bool, targetOrigin: CGPoint, originalSize: CGSize) {
        var userResizedNow = (rec.userOverridden == true)
        if !forceRestoreGeometry, let expected = rec.maximizedFrame {
            userResizedNow = userResizedNow || AXWindowLookup.isMinimized(axWin) ||
                !PlacedMobileWindowRecord.matchesRestoredFrame(AXWindowLookup.frame(of: axWin),
                                                               origin: expected.origin, size: expected.size)
        }
        if !userResizedNow,
           !forceRestoreGeometry,
           rec.hasPlacedGeometry == true,
           !AXWindowLookup.isMinimized(axWin),
           !AXWindowLookup.isFullScreen(axWin),
           let live = AXWindowLookup.frame(of: axWin),
           SnugViewportGeometry.isTrueHostManualResize(
               liveSize: live.size,
               placedWidth: rec.placedWidth,
               placedHeight: rec.placedHeight,
               onVirtualDisplay: isOnVirtualDisplay(live)
           ) {
            userResizedNow = true
        }

        let shouldRestore = SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: forceRestoreGeometry,
            userOverridden: userResizedNow,
            wasFullScreen: rec.wasFullScreen,
            isCurrentlyFullScreen: AXWindowLookup.isFullScreen(axWin)
        )
        let target = VirtualDisplayManager.safePhysicalTarget(
            for: rec.originalFrame,
            targetSize: rec.originalFrame.size,
            excluding: virtualDisplayIDProvider()
        )
        return (shouldRestore, target.origin, target.size)
    }

    private func pruneDeadWindowIfGone(_ windowID: UInt32, record: PlacedMobileWindowRecord) -> Bool {
        guard VirtualDisplayManager.isWindowDefinitivelyGone(
            pid: record.pid,
            windowID: CGWindowID(windowID),
            launchDate: record.processLaunchDate,
            bundleID: record.bundleID
        ) else {
            return false
        }
        let ok = checkpoint(nil, windowID: windowID)
        if ok {
            pendingRecoveryWindows.remove(windowID)
            OpenUULogger.shared.info("MOBILE_VP", "pruned dead window=\(windowID) pid=\(record.pid)")
        }
        return ok
    }

    private func beginRestore(_ windowID: UInt32) -> (record: PlacedMobileWindowRecord, element: AXUIElement?, pruned: Bool)? {
        guard let record = placedRecords[windowID], !restoringWindows.contains(windowID) else { return nil }
        pendingRecoveryWindows.insert(windowID)
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSRunningApplication(processIdentifier: record.pid),
              record.matchesProcess(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "", launchDate: app.launchDate),
              let axWin = AXWindowLookup.find(pid: record.pid, windowID: CGWindowID(windowID),
                                             frame: AXWindowLookup.cgBounds(of: CGWindowID(windowID)))
        else {
            if pruneDeadWindowIfGone(windowID, record: record) {
                return (record, nil, true)
            }
            return nil
        }

        return (record, axWin, false)
    }

    private func finishRestore(
        _ record: PlacedMobileWindowRecord,
        axWin: AXUIElement,
        restoreMinimized: Bool,
        allowFocusForZoom: Bool = true
    ) -> Bool {
        var remaining = record
        remaining.geometryRestored = true
        guard checkpoint(remaining, windowID: record.windowID) else { return false }
        if remaining.appliedZoomSteps != 0 {
            var focused = AXWindowLookup.focusedOrMainWindowID(pid: record.pid) == CGWindowID(record.windowID)
            let isHidden = NSRunningApplication(processIdentifier: record.pid)?.isHidden ?? true
            if !focused && allowFocusForZoom && !isHidden {
                AXWindowLookup.activateProcess(record.pid, windowID: CGWindowID(record.windowID))
                AXWindowLookup.raise(axWin)
                usleep(45_000)
                focused = AXWindowLookup.focusedOrMainWindowID(pid: record.pid) == CGWindowID(record.windowID)
            }
            if focused {
                let steps = remaining.appliedZoomSteps
                remaining.appliedZoomSteps = 0
                // Zoom is a relative keystroke and cannot be acknowledged by AX. Clear the
                // saved delta first so a later retry cannot send the same inverse twice.
                guard checkpoint(remaining, windowID: record.windowID) else { return false }
                sendFontZoomSteps(-steps, toPID: record.pid)
            } else {
                // Keep the outstanding delta until the original window can receive it.
                return false
            }
        }
        if restoreMinimized {
            _ = AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            guard AXWindowLookup.isMinimized(axWin) else { return false }
        }
        guard remaining.appliedZoomSteps == 0, checkpoint(nil, windowID: record.windowID) else { return false }
        pendingRecoveryWindows.remove(record.windowID)
        return true
    }

    private func restoreTrackedWindowNow(_ windowID: UInt32) -> Bool {
        guard let started = beginRestore(windowID) else { return false }
        if started.pruned { return true }
        guard let axWin = started.element else { return false }
        let record = started.record
        let resolved = resolvedRestoreTarget(for: record, axWin: axWin, forceRestoreGeometry: false)
        if record.geometryRestored != true, resolved.shouldRestore {
            if AXWindowLookup.isMinimized(axWin) { AXWindowLookup.unminimize(axWin) }
            if let current = AXWindowLookup.frame(of: axWin),
               (current.width > resolved.originalSize.width + 4 || current.height > resolved.originalSize.height + 4) {
                _ = AXWindowLookup.setSize(axWin, resolved.originalSize)
            }
            _ = AXWindowLookup.setPosition(axWin, resolved.targetOrigin)
            _ = AXWindowLookup.setSize(axWin, resolved.originalSize)
            _ = AXWindowLookup.setPosition(axWin, resolved.targetOrigin)
            guard PlacedMobileWindowRecord.matchesRestoredFrame(
                AXWindowLookup.frame(of: axWin), origin: resolved.targetOrigin, size: resolved.originalSize
            ) else { return false }
        }
        return finishRestore(record, axWin: axWin, restoreMinimized: record.wasMinimized && resolved.shouldRestore)
    }

    private func restoreTrackedWindow(_ windowID: UInt32, forceRestoreGeometry: Bool) async -> Bool {
        guard let started = beginRestore(windowID) else { return false }
        if started.pruned { return true }
        guard let axWin = started.element else { return false }
        let record = started.record
        restoringWindows.insert(windowID)
        defer {
            restoringWindows.remove(windowID)
            resumePendingFit(for: windowID)
        }

        let resolved = resolvedRestoreTarget(for: record, axWin: axWin, forceRestoreGeometry: forceRestoreGeometry)
        if record.geometryRestored != true, resolved.shouldRestore,
           (record.hasPlacedGeometry == true || forceRestoreGeometry) {
            if AXWindowLookup.isMinimized(axWin) { AXWindowLookup.unminimize(axWin) }
            guard await VirtualDisplayManager.applyFrameVerified(
                axWin: axWin,
                targetOrigin: resolved.targetOrigin,
                targetSize: resolved.originalSize,
                virtualDisplayID: virtualDisplayIDProvider(),
                shouldContinue: { self.activeTargetWindowID != windowID }
            ) else { return false }
        }
        guard !Task.isCancelled, activeTargetWindowID != windowID else { return false }
        return finishRestore(
            record,
            axWin: axWin,
            restoreMinimized: record.wasMinimized && resolved.shouldRestore,
            allowFocusForZoom: forceRestoreGeometry || record.userOverridden != true
        )
    }

    private func sendFontZoomSteps(_ steps: Int, toPID pid: pid_t) {
        guard steps != 0 else { return }
        let keyCode: CGKeyCode = steps > 0 ? 24 /* '=' / '+' */ : 27 /* '-' */
        let count = min(abs(steps), 12)
        for _ in 0..<count {
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) {
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postToPid(pid)
                usleep(16_000)
                up.postToPid(pid)
                usleep(22_000)
            }
        }
    }
}

private extension CGRect {
    var areaForLayout: CGFloat { isNull ? 0 : width * height }
}
