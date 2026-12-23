import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit.pwr_mgt
import TallySharedCore

public struct MemoryAndPowerSnapshot: Sendable {
    public let residentMemoryMB: Double
    public let physicalFootprintMB: Double
    public let packageIdleWakeups: UInt64
    public let diskBytesWritten: UInt64
    public let cpuSeconds: Double
    public let capturedAt: Date

    public static func sampleCurrentProcess() -> MemoryAndPowerSnapshot {
        var info = rusage_info_v4()
        let rusageResult = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reboundPtr in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, reboundPtr)
            }
        }

        var residentBytes: UInt64 = 0
        var machInfo = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &machInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        if kerr == KERN_SUCCESS {
            residentBytes = machInfo.resident_size
        }

        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let denom = max(1, UInt64(timebase.denom))
        let totalTicks = rusageResult == 0 ? (info.ri_user_time + info.ri_system_time) : 0
        let cpuNs = (totalTicks * UInt64(timebase.numer)) / denom

        return MemoryAndPowerSnapshot(
            residentMemoryMB: Double(residentBytes) / (1024.0 * 1024.0),
            physicalFootprintMB: rusageResult == 0 ? Double(info.ri_phys_footprint) / (1024.0 * 1024.0) : Double(residentBytes) / (1024.0 * 1024.0),
            packageIdleWakeups: rusageResult == 0 ? info.ri_pkg_idle_wkups : 0,
            diskBytesWritten: rusageResult == 0 ? info.ri_diskio_byteswritten : 0,
            cpuSeconds: Double(cpuNs) / 1_000_000_000.0,
            capturedAt: Date()
        )
    }
}

/// Observes display sleep/wake, user session lock/unlock, and screen layout changes
/// so active streams pause cleanly on sleep and auto-reconnect on wake.
@MainActor
public final class PowerManager {
    private final class AssertionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var displayAssertionID: IOPMAssertionID = 0
        private var systemAssertionID: IOPMAssertionID = 0
        func setKeepAwake(_ enabled: Bool, display: Bool = true, reason: String) -> Bool {
            lock.withLock {
                func update(_ id: inout IOPMAssertionID, required: Bool, type: CFString) {
                    if required && id == 0 {
                        var acquired: IOPMAssertionID = 0
                        if IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                       reason as CFString, &acquired) == kIOReturnSuccess {
                            id = acquired
                        }
                    } else if !required && id != 0 {
                        IOPMAssertionRelease(id)
                        id = 0
                    }
                }
                update(&systemAssertionID, required: enabled, type: kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)
                update(&displayAssertionID, required: enabled && display, type: kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
                return systemAssertionID != 0 || displayAssertionID != 0
            }
        }

        func releaseAll() {
            _ = setKeepAwake(false, reason: "shutdown")
        }
    }

    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
    private let assertionBox = AssertionBox()

    public private(set) var isKeepAwakeActive: Bool = false
    public private(set) var isScreenLocked: Bool = false

    public var onSleep: (() -> Void)?
    public var onWake: (() -> Void)?
    public var onSystemSleep: (() -> Void)?
    public var onSystemWake: (() -> Void)?
    public var onScreenParametersChanged: (() -> Void)?

    public init() {
        self.isScreenLocked = Self.queryScreenLocked()
        let wsCenter = NSWorkspace.shared.notificationCenter

        tokens.append(wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                DiagnosticLogger.power.info("System will sleep -> notifying remote host")
                self?.onSystemSleep?()
            }
        })

        tokens.append(wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = Self.queryScreenLocked()
                DiagnosticLogger.power.info("System did wake -> refreshing transport and cloud state")
                self?.onSystemWake?()
            }
        })

        tokens.append(wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = Self.queryScreenLocked()
                DiagnosticLogger.power.info("Screens did sleep -> pausing active capture streams")
                self?.onSleep?()
            }
        })

        tokens.append(wsCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = true
                DiagnosticLogger.power.info("Session locked/resigned -> pausing active capture streams")
                self?.onSleep?()
            }
        })

        tokens.append(wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = Self.queryScreenLocked()
                DiagnosticLogger.power.info("Screens did wake -> resuming/reconnecting active pins")
                self?.onWake?()
            }
        })

        tokens.append(wsCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = false
                DiagnosticLogger.power.info("Session active -> resuming/reconnecting active pins")
                self?.onWake?()
            }
        })

        tokens.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                DiagnosticLogger.power.info("Display topology changed -> validating active pins")
                self?.onScreenParametersChanged?()
            }
        })
    }

    public func setKeepAwake(_ enabled: Bool, display: Bool = true, reason: String) {
        let next = assertionBox.setKeepAwake(enabled, display: display, reason: reason)
        if next != isKeepAwakeActive {
            isKeepAwakeActive = next
            DiagnosticLogger.power.info("Keep-awake assertion set to \(next) (\(reason))")
        }
    }

    public func wakeDisplayIfNeeded() {
        var activityID: IOPMAssertionID = 0
        let status = IOPMAssertionDeclareUserActivity(
            "Tally Remote Wake" as CFString,
            kIOPMUserActiveLocal,
            &activityID
        )
        if status == kIOReturnSuccess {
            DiagnosticLogger.power.info("Declared user activity to wake display cleanly")
        }
    }

    public static func queryScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        if let num = dict["CGSSessionScreenIsLocked"] as? NSNumber {
            return num.boolValue
        }
        return false
    }

    deinit {
        assertionBox.releaseAll()
        for token in tokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
    }
}
