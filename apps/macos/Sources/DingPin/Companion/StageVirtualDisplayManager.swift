import AppKit
import CoreGraphics
import DingPinCore
import DingPinVirtualDisplay
import Foundation

public struct StageEnterResult: Sendable {
    public let ok: Bool
    public let displayID: CGDirectDisplayID?
    public let actualFrame: CGRect?
    public let usedFallbackInPlace: Bool
    public let modeLabel: String
    public let message: String
}

/// Manages an isolated `CGVirtualDisplay` stage for mobile Single-App remote control
/// and guarantees returning windows to their original screen frame on exit or shutdown.
@MainActor
public final class StageVirtualDisplayManager {
    private struct StagedRecord {
        let pinID: UUID
        let pid: Int32
        let windowTitle: String
        let originalFrameCG: CGRect
        let wasMinimized: Bool
        let wasAppHidden: Bool
        let handle: DPVirtualDisplayHandle
        let displayID: CGDirectDisplayID
        let orientation: String
        let logicalSize: CGSize
    }

    private var activeStage: StagedRecord?
    private let retirement = VirtualDisplayRetirement<DPVirtualDisplayHandle>()
    private var parkedSize: CGSize?
    private var enteringPinID: UUID?
    private var stageRequest = 0
    private let stageQueue = DispatchQueue(label: "app.tally.companion.stage", qos: .userInitiated)

    public init() {}

    public var isVirtualDisplaySupported: Bool {
        DPVirtualDisplayHandle.isSupported()
    }

    public var hasActiveStage: Bool {
        activeStage != nil
    }

    public var activeDisplayID: CGDirectDisplayID? {
        guard let active = activeStage, active.displayID != 0 else { return nil }
        return active.displayID
    }

    public func isStaged(pinID: UUID) -> Bool {
        activeStage?.pinID == pinID && (activeStage?.displayID ?? 0) != 0
    }

    public func stageDisplayID(for pinID: UUID) -> CGDirectDisplayID? {
        guard let active = activeStage, active.pinID == pinID, active.displayID != 0 else {
            return nil
        }
        return active.displayID
    }

    public func currentOrientation(for pinID: UUID) -> String? {
        guard let active = activeStage, active.pinID == pinID else {
            return nil
        }
        return active.orientation
    }

    public func enterStage(
        pinID: UUID,
        pid: Int32,
        windowTitle: String,
        orientation: String,
        viewportWidth: Double?,
        viewportHeight: Double?,
        fallbackOriginalFrameCG: CGRect?,
        windowMover: AccessibilityWindowMover
    ) async -> StageEnterResult {
        guard enteringPinID == nil else {
            return StageEnterResult(ok: false, displayID: nil, actualFrame: nil,
                                    usedFallbackInPlace: true, modeLabel: "inplace", message: "虚拟舞台正在切换")
        }
        enteringPinID = pinID
        stageRequest += 1
        let request = stageRequest
        defer { enteringPinID = nil }

        let cancelled = StageEnterResult(ok: false, displayID: nil, actualFrame: nil,
                                         usedFallbackInPlace: false, modeLabel: "inplace", message: "虚拟舞台已取消")
        func restoreVisibility(appWasHidden: Bool, windowWasMinimized: Bool) {
            if windowWasMinimized {
                _ = windowMover.setWindowMinimized(true, pid: pid, matchingTitle: windowTitle)
            }
            if appWasHidden { windowMover.hideApp(pid: pid) }
        }
        let normalizedOrientation = (orientation.lowercased() == "landscape") ? "landscape" : "portrait"
        let logicalSize = Self.computeLogicalSize(
            orientation: normalizedOrientation,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight
        )

        // Reuse already-staged same orientation if matching display is still online.
        if let current = activeStage,
           current.pinID == pinID,
           current.orientation == normalizedOrientation,
           Self.isDisplayOnline(current.displayID) {
            let bounds = CGDisplayBounds(current.displayID)
            let targetRect = Self.contentRectOnStageDisplay(bounds)
            let placed = windowMover.setWindowFrameOnDisplayCG(
                targetRect,
                displayBoundsCG: bounds,
                pid: pid,
                matchingTitle: windowTitle,
                raiseWindow: true
            ) ?? targetRect
            return StageEnterResult(
                ok: true,
                displayID: current.displayID,
                actualFrame: placed,
                usedFallbackInPlace: false,
                modeLabel: normalizedOrientation,
                message: "已在舞台虚拟屏运行"
            )
        }

        // Preserve earliest original frame & Ghost visibility state across orientation switches for the same pin.
        let preservedWasAppHidden: Bool
        let preservedWasMinimized: Bool
        let preservedOriginalFrame: CGRect?
        if let current = activeStage, current.pinID == pinID {
            preservedWasAppHidden = current.wasAppHidden
            preservedWasMinimized = current.wasMinimized
            preservedOriginalFrame = current.originalFrameCG
        } else {
            let wasHiddenNow = windowMover.isAppHidden(pid: pid)
            preservedWasAppHidden = wasHiddenNow
            if wasHiddenNow {
                _ = windowMover.unhideAppIfNeeded(pid: pid)
                try? await Task.sleep(for: .milliseconds(60))
            }
            preservedWasMinimized = windowMover.isWindowMinimized(pid: pid, matchingTitle: windowTitle)
            preservedOriginalFrame = windowMover.readWindowFrameCG(pid: pid, matchingTitle: windowTitle) ?? fallbackOriginalFrameCG
        }

        guard request == stageRequest, !Task.isCancelled else {
            restoreVisibility(appWasHidden: preservedWasAppHidden, windowWasMinimized: preservedWasMinimized)
            return cancelled
        }
        if let current = activeStage {
            activeStage = nil
            // Restore first in case the old display must stay parked and the new stage cannot be created.
            await tearDownRecord(current, windowMover: windowMover)
            if current.logicalSize != logicalSize {
                for _ in 0..<6 {
                    guard retirement.parkedID == current.displayID,
                          VirtualDisplayTopology.canRetire(current.displayID) else { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                await VirtualDisplayTopology.shared.waitForSettlement()
            }
            guard request == stageRequest, !Task.isCancelled else {
                restoreVisibility(appWasHidden: preservedWasAppHidden, windowWasMinimized: preservedWasMinimized)
                return cancelled
            }
            if current.pinID == pinID {
                if current.wasAppHidden { _ = windowMover.unhideAppIfNeeded(pid: pid) }
                if current.wasMinimized {
                    _ = windowMover.setWindowMinimized(false, pid: pid, matchingTitle: windowTitle)
                }
            }
        }

        guard let originalFrame = preservedOriginalFrame else {
            if preservedWasAppHidden {
                windowMover.hideApp(pid: pid)
            }
            return StageEnterResult(
                ok: false,
                displayID: nil,
                actualFrame: nil,
                usedFallbackInPlace: true,
                modeLabel: "inplace",
                message: "无法读取目标窗口原始位置"
            )
        }

        guard DPVirtualDisplayHandle.isSupported() else {
            if preservedWasAppHidden {
                windowMover.hideApp(pid: pid)
            }
            return StageEnterResult(
                ok: false,
                displayID: nil,
                actualFrame: nil,
                usedFallbackInPlace: true,
                modeLabel: "inplace",
                message: "当前系统不支持虚拟舞台，将使用原位适配"
            )
        }

        let handle: DPVirtualDisplayHandle
        let displayID: CGDirectDisplayID
        let arrangement: Task<Void, Never>?
        if parkedSize == logicalSize, let parked = retirement.reuse() {
            handle = parked.handle
            displayID = parked.id
            parkedSize = nil
            arrangement = nil
        } else {
            guard retirement.parkedID == nil else {
                if preservedWasMinimized {
                    _ = windowMover.setWindowMinimized(true, pid: pid, matchingTitle: windowTitle)
                }
                if preservedWasAppHidden { windowMover.hideApp(pid: pid) }
                return StageEnterResult(ok: false, displayID: nil, actualFrame: nil,
                                        usedFallbackInPlace: true, modeLabel: "inplace",
                                        message: "虚拟舞台正在等待安全释放，已切回原位适配")
            }
            let topology = VirtualDisplayTopology.shared
            topology.willChange()
            guard let created = DPVirtualDisplayHandle(
                name: "Tally Stage",
                logicalWidth: UInt(logicalSize.width),
                logicalHeight: UInt(logicalSize.height),
                hiDPI: true,
                queue: stageQueue
            ) else {
                topology.didChange(0, online: true)
                if preservedWasAppHidden { windowMover.hideApp(pid: pid) }
                return StageEnterResult(ok: false, displayID: nil, actualFrame: nil,
                                        usedFallbackInPlace: true, modeLabel: "inplace",
                                        message: "虚拟舞台初始化失败，已切回原位适配")
            }
            handle = created
            displayID = CGDirectDisplayID(handle.displayID)
            arrangement = topology.didChange(displayID, online: true)
        }

        var online = false
        for _ in 0..<50 {
            guard request == stageRequest, !Task.isCancelled else { break }
            if Self.isDisplayOnline(displayID) {
                online = true
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        if online {
            await arrangement?.value
            await VirtualDisplayTopology.shared.waitForSettlement()
        }
        guard request == stageRequest, !Task.isCancelled else {
            retire(handle, id: displayID, logicalSize: logicalSize)
            restoreVisibility(appWasHidden: preservedWasAppHidden, windowWasMinimized: preservedWasMinimized)
            return cancelled
        }
        guard online, Self.isDisplayOnline(displayID) else {
            retire(handle, id: displayID, logicalSize: logicalSize)
            if preservedWasAppHidden {
                windowMover.hideApp(pid: pid)
            }
            return StageEnterResult(
                ok: false,
                displayID: nil,
                actualFrame: nil,
                usedFallbackInPlace: true,
                modeLabel: "inplace",
                message: "虚拟舞台未就绪，已切回原位适配"
            )
        }

        let bounds = CGDisplayBounds(displayID)
        let targetRect = Self.contentRectOnStageDisplay(bounds)
        let placedFrame = windowMover.setWindowFrameOnDisplayCG(
            targetRect,
            displayBoundsCG: bounds,
            pid: pid,
            matchingTitle: windowTitle,
            raiseWindow: true
        )

        if placedFrame == nil {
            retire(handle, id: displayID, logicalSize: logicalSize)
            if preservedWasAppHidden {
                windowMover.hideApp(pid: pid)
            }
            return StageEnterResult(
                ok: false,
                displayID: nil,
                actualFrame: nil,
                usedFallbackInPlace: true,
                modeLabel: "inplace",
                message: "请在系统设置开启「辅助功能」权限以移动窗口到舞台"
            )
        }

        let record = StagedRecord(
            pinID: pinID,
            pid: pid,
            windowTitle: windowTitle,
            originalFrameCG: originalFrame,
            wasMinimized: preservedWasMinimized,
            wasAppHidden: preservedWasAppHidden,
            handle: handle,
            displayID: displayID,
            orientation: normalizedOrientation,
            logicalSize: logicalSize
        )
        activeStage = record

        DiagnosticLogger.ui.info("Stage virtual display \(displayID) ready (\(Int(logicalSize.width))x\(Int(logicalSize.height)) \(normalizedOrientation)) for pin \(pinID)")
        return StageEnterResult(
            ok: true,
            displayID: displayID,
            actualFrame: placedFrame,
            usedFallbackInPlace: false,
            modeLabel: normalizedOrientation,
            message: normalizedOrientation == "landscape"
                ? "已进入横屏宽舞台（含弹窗隔离）"
                : "已进入手机竖屏舞台（含弹窗隔离）"
        )
    }

    public func leaveStage(pinID: UUID, windowMover: AccessibilityWindowMover) async {
        if enteringPinID == pinID { stageRequest += 1 }
        guard let current = activeStage, current.pinID == pinID else { return }
        activeStage = nil
        await tearDownRecord(current, windowMover: windowMover)
    }

    public func leaveAllStages(windowMover: AccessibilityWindowMover) async {
        stageRequest += 1
        guard let current = activeStage else { return }
        activeStage = nil
        await tearDownRecord(current, windowMover: windowMover)
    }

    /// Synchronous best-effort cleanup for `AppState.shutdown()` / `CompanionController.stop()`.
    public func leaveAllStagesSync(windowMover: AccessibilityWindowMover) {
        stageRequest += 1
        guard let current = activeStage else { return }
        activeStage = nil
        _ = windowMover.setWindowFrameCG(
            current.originalFrameCG,
            pid: current.pid,
            matchingTitle: current.windowTitle,
            unminimize: false,
            raiseWindow: false
        )
        if current.wasMinimized {
            _ = windowMover.setWindowMinimized(true, pid: current.pid, matchingTitle: current.windowTitle)
        }
        if current.wasAppHidden {
            windowMover.hideApp(pid: current.pid)
        }
        retire(current.handle, id: current.displayID, logicalSize: current.logicalSize)
    }

    private func tearDownRecord(_ record: StagedRecord, windowMover: AccessibilityWindowMover) async {
        // Clear the stage before it is removed or parked.
        _ = windowMover.setWindowFrameCG(
            record.originalFrameCG,
            pid: record.pid,
            matchingTitle: record.windowTitle,
            unminimize: false,
            raiseWindow: false
        )
        try? await Task.sleep(for: .milliseconds(40))
        if record.wasMinimized {
            _ = windowMover.setWindowMinimized(true, pid: record.pid, matchingTitle: record.windowTitle)
        }
        if record.wasAppHidden {
            windowMover.hideApp(pid: record.pid)
        }
        retire(record.handle, id: record.displayID, logicalSize: record.logicalSize)
    }

    private func retire(_ handle: DPVirtualDisplayHandle, id: CGDirectDisplayID, logicalSize: CGSize) {
        parkedSize = logicalSize
        retirement.retire(handle, id: id, invalidate: { $0.invalidate() })
    }

    private static func computeLogicalSize(
        orientation: String,
        viewportWidth: Double?,
        viewportHeight: Double?
    ) -> CGSize {
        AppMobileAdaptationEngine.recommendedLogicalStageSize(
            orientation: orientation,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight
        )
    }

    private static func contentRectOnStageDisplay(_ bounds: CGRect) -> CGRect {
        // Leave headroom for macOS menu bar if WindowServer draws one on the stage display.
        let topInset: CGFloat = 26
        let usableH = max(320, bounds.height - topInset)
        return CGRect(x: bounds.minX, y: bounds.minY + topInset, width: bounds.width, height: usableH)
    }

    private static func isDisplayOnline(_ targetID: CGDirectDisplayID) -> Bool {
        guard targetID != 0 else { return false }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        let err = CGGetActiveDisplayList(16, &ids, &count)
        guard err == .success else { return false }
        let slice = ids.prefix(Int(count))
        guard slice.contains(targetID) else { return false }
        let b = CGDisplayBounds(targetID)
        guard b.width >= 300 && b.height >= 300 else { return false }
        // Clean-room MIT readiness check (OpenUU): on macOS 15-27, CGDisplayCopyDisplayMode can stay nil briefly after applySettings.
        return CGDisplayCopyDisplayMode(targetID) != nil
    }
}
