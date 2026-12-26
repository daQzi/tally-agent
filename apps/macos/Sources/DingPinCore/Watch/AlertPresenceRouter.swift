import Foundation

/// Inputs describing whether the user is actively looking at the target window, elsewhere at the desk, or away.
public struct PresenceSnapshot: Sendable, Equatable {
    public let isScreenLocked: Bool
    public let idleSeconds: TimeInterval
    public let isTargetWindowFocused: Bool
    public let hasConnectedMobile: Bool
    public let awayThresholdSeconds: Int
    public let alwaysExternalPush: Bool
    public let alertsPaused: Bool

    public init(
        isScreenLocked: Bool,
        idleSeconds: TimeInterval,
        isTargetWindowFocused: Bool,
        hasConnectedMobile: Bool,
        awayThresholdSeconds: Int = 45,
        alwaysExternalPush: Bool = false,
        alertsPaused: Bool = false
    ) {
        self.isScreenLocked = isScreenLocked
        self.idleSeconds = max(0, idleSeconds)
        self.isTargetWindowFocused = isTargetWindowFocused
        self.hasConnectedMobile = hasConnectedMobile
        self.awayThresholdSeconds = max(10, awayThresholdSeconds)
        self.alwaysExternalPush = alwaysExternalPush
        self.alertsPaused = alertsPaused
    }
}

/// Output channels selected by AlertPresenceRouter for a single alert emission.
public struct AlertRoutingDecision: Sendable, Equatable {
    public let showDesktopBanner: Bool
    public let updateCapsuleAndDock: Bool
    public let pushOnlineMobile: Bool
    public let dispatchExternalWebhook: Bool

    public init(
        showDesktopBanner: Bool,
        updateCapsuleAndDock: Bool,
        pushOnlineMobile: Bool,
        dispatchExternalWebhook: Bool
    ) {
        self.showDesktopBanner = showDesktopBanner
        self.updateCapsuleAndDock = updateCapsuleAndDock
        self.pushOnlineMobile = pushOnlineMobile
        self.dispatchExternalWebhook = dispatchExternalWebhook
    }

    public static let silent = AlertRoutingDecision(
        showDesktopBanner: false,
        updateCapsuleAndDock: false,
        pushOnlineMobile: false,
        dispatchExternalWebhook: false
    )
}

/// Presence-aware router preventing notification fatigue while keeping away-from-desk delivery reliable.
public enum AlertPresenceRouter {
    public static func route(
        _ snapshot: PresenceSnapshot,
        allowRemote: Bool,
        externalPushConfigured: Bool
    ) -> AlertRoutingDecision {
        guard !snapshot.alertsPaused else {
            return .silent
        }

        let isAwayFromDesk = snapshot.isScreenLocked
            || snapshot.idleSeconds >= Double(snapshot.awayThresholdSeconds)
            || snapshot.hasConnectedMobile

        if isAwayFromDesk {
            return AlertRoutingDecision(
                showDesktopBanner: true,
                updateCapsuleAndDock: true,
                pushOnlineMobile: allowRemote,
                dispatchExternalWebhook: externalPushConfigured
            )
        }

        // User is actively looking at the target window right now: stay completely quiet
        // unless the user explicitly opted into always dispatching external / mobile pushes.
        if snapshot.isTargetWindowFocused {
            if snapshot.alwaysExternalPush {
                return AlertRoutingDecision(
                    showDesktopBanner: false,
                    updateCapsuleAndDock: false,
                    pushOnlineMobile: allowRemote,
                    dispatchExternalWebhook: externalPushConfigured
                )
            }
            return .silent
        }

        return AlertRoutingDecision(
            showDesktopBanner: true,
            updateCapsuleAndDock: true,
            pushOnlineMobile: false,
            dispatchExternalWebhook: externalPushConfigured && snapshot.alwaysExternalPush
        )
    }
}
