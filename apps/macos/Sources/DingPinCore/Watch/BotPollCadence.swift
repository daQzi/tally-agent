import Foundation

public enum BotNativeHookCoverage: Equatable, Sendable {
    case none
    case installedUnverified
    case activeRecently
}

public struct BotPollCadence: Equatable, Sendable {
    public let minOCRInterval: TimeInterval
    public let minorJitterSafetyInterval: TimeInterval
    public let pollSleepMilliseconds: Int

    public init(
        minOCRInterval: TimeInterval,
        minorJitterSafetyInterval: TimeInterval = 12.0,
        pollSleepMilliseconds: Int
    ) {
        self.minOCRInterval = minOCRInterval
        self.minorJitterSafetyInterval = minorJitterSafetyInterval
        self.pollSleepMilliseconds = pollSleepMilliseconds
    }

    public static func resolve(
        profile: BotProfile,
        hookCoverage: BotNativeHookCoverage,
        isFrontmostApp: Bool,
        consecutiveSameTextCount: Int
    ) -> BotPollCadence {
        let hookThrottleEligible = hookCoverage != .none
            && (profile.templateID == "coding" || profile.supports("sessionRows"))
            && profile.local
            && !profile.pictures
            && !profile.supports("notes")
            && profile.keywords.isEmpty
            && profile.area.width >= 0.95
            && profile.area.height >= 0.95

        if hookThrottleEligible {
            switch hookCoverage {
            case .activeRecently:
                return BotPollCadence(minOCRInterval: 12.0, minorJitterSafetyInterval: 12.0, pollSleepMilliseconds: 3000)
            case .installedUnverified:
                return BotPollCadence(minOCRInterval: 6.0, minorJitterSafetyInterval: 12.0, pollSleepMilliseconds: 2000)
            case .none:
                break
            }
        }

        let baseInterval: TimeInterval
        let baseSleep: Int
        if isFrontmostApp && profile.local {
            baseInterval = 3.5
            baseSleep = 1500
        } else if profile.supports("notes") {
            baseInterval = 2.5
            baseSleep = 1500
        } else {
            baseInterval = 2.0
            baseSleep = 1200
        }

        let minOCRInterval: TimeInterval
        if consecutiveSameTextCount > 0 {
            minOCRInterval = min(8.0, baseInterval * pow(1.5, Double(min(consecutiveSameTextCount, 4))))
        } else {
            minOCRInterval = baseInterval
        }

        return BotPollCadence(
            minOCRInterval: minOCRInterval,
            minorJitterSafetyInterval: 12.0,
            pollSleepMilliseconds: baseSleep
        )
    }
}
