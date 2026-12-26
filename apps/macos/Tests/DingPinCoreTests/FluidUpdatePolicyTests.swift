import Foundation
import Testing
@testable import DingPinCore

@Suite("Fluid Silent Update Policy & State Compatibility Tests")
struct FluidUpdatePolicyTests {
    @Test("Silent check throttles within 24 hours and resumes after interval")
    func silentCheckThrottleRespectsInterval() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SilentUpdatePolicy.shouldPerformSilentCheck(lastCheckedAt: nil, now: now))

        let sixHoursAgo = now.addingTimeInterval(-6 * 3600)
        #expect(!SilentUpdatePolicy.shouldPerformSilentCheck(lastCheckedAt: sixHoursAgo, now: now))

        let twentyFiveHoursAgo = now.addingTimeInterval(-25 * 3600)
        #expect(SilentUpdatePolicy.shouldPerformSilentCheck(lastCheckedAt: twentyFiveHoursAgo, now: now))
    }

    @Test("Ignored update versions stay hidden while active sessions demote alerts to badgeOnly")
    func updateBannerVisibilityRespectsIgnoreAndFocusStates() {
        #expect(
            SilentUpdatePolicy.shouldSurfaceUpdate(
                candidateVersion: "v1.2.0",
                ignoredVersion: "1.2.0",
                isDistractionFreeSessionActive: false,
                sessionDismissed: false
            ) == .hidden
        )

        #expect(
            SilentUpdatePolicy.shouldSurfaceUpdate(
                candidateVersion: "1.2.0",
                ignoredVersion: "1.1.9",
                isDistractionFreeSessionActive: true,
                sessionDismissed: false
            ) == .badgeOnly
        )

        #expect(
            SilentUpdatePolicy.shouldSurfaceUpdate(
                candidateVersion: "1.2.0",
                ignoredVersion: nil,
                isDistractionFreeSessionActive: false,
                sessionDismissed: true
            ) == .badgeOnly
        )

        #expect(
            SilentUpdatePolicy.shouldSurfaceUpdate(
                candidateVersion: "1.2.0",
                ignoredVersion: nil,
                isDistractionFreeSessionActive: false,
                sessionDismissed: false
            ) == .capsuleChip
        )
    }

    @Test("SHA256SUMS parser matches exact release artifact digest")
    func parseSHA256SumsExtractsExpectedHash() {
        let manifest = """
        # DingPin Release Checksums
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  DingPin-v1.2.0-macOS-universal.dmg
        fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210 *dist/DingPin-v1.2.0-Windows-x64.zip
        """
        #expect(
            SilentUpdatePolicy.parseSHA256Sums(manifest, matchingFileName: "DingPin-v1.2.0-macOS-universal.dmg")
                == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        )
        #expect(
            SilentUpdatePolicy.parseSHA256Sums(manifest, matchingFileName: "DingPin-v1.2.0-Windows-x64.zip")
                == "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
        )
        #expect(SilentUpdatePolicy.parseSHA256Sums(manifest, matchingFileName: "missing.dmg") == nil)
    }

    @Test("PersistedAppState empty JSON decoding retains backward-compatible defaults")
    func persistedStateDecodesNewOptionalFieldsSafely() throws {
        let data = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: data)
        #expect(decoded.visualTheme == .cloudAzure)
        #expect(decoded.lastSilentUpdateCheckAt == nil)
        #expect(decoded.ignoredUpdateVersion == nil)
    }

    @Test("Legacy and fresh installs both get the quiet mini capsule defaults without forced wakeups")
    func capsuleRedesignDefaultsAndMigration() throws {
        let legacy = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(legacy.studioCapsuleSizePreset == .mini)
        #expect(legacy.studioCapsuleAllowFreeFloat == true)
        #expect(legacy.studioWakeOnAlertWhenHidden == false)
        #expect(legacy.studioCapsuleAlertPeekSeconds == 3)
        #expect(legacy.autoDismissAlertsOnFocus == true)
        #expect(legacy.dockPresenceMode == .alwaysInDock)
        #expect(legacy.openHomeOnLaunch == true)
        #expect(legacy.hasCompletedInitialAgentSetup == true)
        #expect(legacy.studioCapsuleVisible == true)

        let fresh = PersistedAppState()
        #expect(fresh.studioCapsuleSizePreset == .mini)
        #expect(fresh.studioCapsuleAllowFreeFloat == true)
        #expect(fresh.studioWakeOnAlertWhenHidden == false)
        #expect(fresh.studioCapsuleAlertPeekSeconds == 3)
        #expect(fresh.autoDismissAlertsOnFocus == true)
        #expect(fresh.playLaunchIntroAnimation == false)
        #expect(fresh.dockPresenceMode == .dockWhenWindowOpen)
        #expect(fresh.openHomeOnLaunch == false)
        #expect(fresh.hasCompletedInitialAgentSetup == false)
        #expect(fresh.studioCapsuleVisible == true)
    }
}
