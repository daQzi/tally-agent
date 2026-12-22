import Foundation
import IOKit.pwr_mgt

/// Prevents macOS display sleep, idle system sleep, App Nap, timer coalescing, and Wi-Fi / E-core
/// scheduling throttling during an active Tally remote streaming session.
final class SleepPreventer: @unchecked Sendable {
    private var assertionID: IOPMAssertionID = 0
    private var latencyActivity: NSObjectProtocol?
    private var isActive = false

    func setEnabled(_ enabled: Bool) {
        if enabled == isActive { return }
        if enabled {
            let reason = OpenUUL10n.t("power.assertion_reason") as CFString
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &assertionID
            )
            // Keep screen capture, VideoToolbox hardware encoding, and QUIC UDP sockets on P-cores
            // with zero App Nap or timer coalescing jitter (same scheduling class as Parsec/Sunshine).
            latencyActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Active Tally low-latency remote streaming session"
            )
            isActive = (status == kIOReturnSuccess) || (latencyActivity != nil)
        } else {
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
    }

    deinit {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
        }
        if let token = latencyActivity {
            ProcessInfo.processInfo.endActivity(token)
        }
    }
}
