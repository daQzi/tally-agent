import Foundation
import IOKit.pwr_mgt

/// Prevents macOS display sleep, idle system sleep, App Nap, timer coalescing, and Wi-Fi / E-core
/// scheduling throttling during an active Tally remote streaming session, with a timed idle release
/// watchdog so abandoned or disconnected sessions never pin a laptop awake unnecessarily.
final class SleepPreventer: @unchecked Sendable {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var latencyActivity: NSObjectProtocol?
    private var isActive = false
    private var idleReleaseTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "app.tally.power.sleep-preventer", qos: .utility)

    func setEnabled(_ enabled: Bool) {
        lock.withLock {
            cancelIdleTimerLocked()
            if enabled {
                enableLocked()
            } else {
                disableLocked()
            }
        }
    }

    /// Cancels any pending idle-release countdown and ensures sleep prevention is active.
    func touchActivity() {
        lock.withLock {
            cancelIdleTimerLocked()
            if !isActive {
                enableLocked()
            }
        }
    }

    /// Schedules automatic release of display/latency assertions after `delaySeconds` of inactivity.
    /// Any subsequent `touchActivity()` or `setEnabled(true)` cancels this timer.
    func scheduleIdleRelease(after delaySeconds: TimeInterval = 30.0) {
        let clamped = max(1.0, delaySeconds)
        lock.withLock {
            guard isActive else { return }
            cancelIdleTimerLocked()
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            timer.schedule(deadline: .now() + clamped, leeway: .seconds(1))
            timer.setEventHandler { [weak self] in
                self?.handleIdleReleaseFired()
            }
            idleReleaseTimer = timer
            timer.resume()
        }
    }

    private func handleIdleReleaseFired() {
        lock.withLock {
            cancelIdleTimerLocked()
            disableLocked()
        }
    }

    private func enableLocked() {
        if isActive { return }
        let reason = OpenUUL10n.t("power.assertion_reason") as CFString
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &assertionID
        )
        latencyActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical],
            reason: "Active Tally low-latency remote streaming session"
        )
        isActive = (status == kIOReturnSuccess) || (latencyActivity != nil)
    }

    private func disableLocked() {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
        if let token = latencyActivity {
            ProcessInfo.processInfo.endActivity(token)
            latencyActivity = nil
        }
        isActive = false
    }

    private func cancelIdleTimerLocked() {
        idleReleaseTimer?.cancel()
        idleReleaseTimer = nil
    }

    deinit {
        lock.withLock {
            cancelIdleTimerLocked()
            disableLocked()
        }
    }
}
