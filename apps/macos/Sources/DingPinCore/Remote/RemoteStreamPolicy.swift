import Foundation

/// Bound WAN keyframe recovery by round-trip plus decoder settle time.
/// Coalesce duplicate surface requests within this window.
public struct WANKeyframePolicy: Sendable {
    private var lastForced: TimeInterval?

    public init() {}

    public mutating func submitted(at now: TimeInterval) {
        lastForced = now
    }

    public func wait(at now: TimeInterval, rttMs: UInt32) -> TimeInterval {
        guard let lastForced else { return 0 }
        let interval = min(0.9, max(0.4, 0.2 + Double(rttMs) / 1000))
        return max(0, lastForced + interval - now)
    }
}

/// Hysteresis-guarded relay RTT tiers to prevent repeated encoder restarts around boundaries.
public struct RelayRTTProfile: Equatable, Sendable {
    private let thresholdMs: UInt32
    public let maxLongEdge: Int
    public let maxFPS: Int
    public let maxAutoBitrate: Int

    private static let profiles = [
        Self(thresholdMs: 260, maxLongEdge: 1280, maxFPS: 18, maxAutoBitrate: 1_300_000),
        Self(thresholdMs: 250, maxLongEdge: 1600, maxFPS: 18, maxAutoBitrate: 1_300_000),
        Self(thresholdMs: 180, maxLongEdge: 1600, maxFPS: 20, maxAutoBitrate: 1_800_000),
        Self(thresholdMs: 160, maxLongEdge: 1920, maxFPS: 20, maxAutoBitrate: 1_800_000),
    ]
    private static let healthy = Self(thresholdMs: 0, maxLongEdge: 1920, maxFPS: 24, maxAutoBitrate: 3_200_000)

    public static func resolve(_ rttMs: UInt32, previous: Self? = nil) -> Self {
        profiles.first { profile in
            let wasAbove = (previous?.thresholdMs ?? 0) >= profile.thresholdMs
            return rttMs >= profile.thresholdMs - (wasAbove ? 12 : 0)
        } ?? healthy
    }
}

/// Hysteresis-guarded direct/Tailscale RTT tiers. Only relax a limit after RTT drops 12 ms below entry.
public enum DirectRTTProfile: UInt32, CaseIterable, Sendable {
    case fast = 0
    case medium = 65
    case reducedFPS = 95
    case slow = 140
    case reducedBitrate = 160

    public static func resolve(_ ms: UInt32, previous: Self? = nil) -> Self {
        for band in allCases.reversed() where band != .fast {
            let margin: UInt32 = (previous?.rawValue ?? 0) >= band.rawValue ? 12 : 0
            if ms >= band.rawValue - margin { return band }
        }
        return .fast
    }

    public var maxLongEdge: Int {
        switch self {
        case .fast: 2560
        case .medium, .reducedFPS: 1600
        case .slow, .reducedBitrate: 1280
        }
    }

    public var maxFPS: Int {
        self == .fast || self == .medium ? 45 : 30
    }
}

/// Single timer state machine for both step-wise congestion recovery and relay startup ramp.
public struct CaptureRateControl: Sendable {
    public enum Ramp: Int, Sendable, Equatable {
        case initial = 950_000
        case intermediate = 1_800_000
    }

    private let isRelay: Bool
    public private(set) var level = 0
    public private(set) var ramp: Ramp?

    public init(isRelay: Bool) {
        self.isRelay = isRelay
        self.ramp = isRelay ? .initial : nil
    }

    public var nextDelayMs: Int? {
        if level > 0 { return isRelay ? 10_000 : 8_000 }
        switch ramp {
        case .initial: return 800
        case .intermediate: return 1_400
        case nil: return nil
        }
    }

    public mutating func recordCongestion() {
        level = min(level + 1, isRelay ? 3 : 2)
        if ramp != nil { ramp = .initial }
    }

    public mutating func advance() {
        if level > 0 {
            level -= 1
        } else {
            ramp = ramp == .initial ? .intermediate : nil
        }
    }
}

public enum StreamQualityMode: UInt32, Sendable, Equatable {
    case auto = 0
    case high = 1
    case balanced = 2
    case smooth = 3
    case low = 4
    case locked = 5
    case stable = 6

    /// The client's target before applying network and congestion limits.
    public func targetFPS(requestedFPS: Int) -> Int {
        let cap: Int
        switch self {
        case .stable: return RemoteStreamPolicy.stableTargetFPS(requestedFPS: requestedFPS)
        case .auto, .high, .locked: cap = 60
        case .balanced: cap = 45
        case .smooth: cap = 30
        case .low: cap = 24
        }
        guard requestedFPS > 0 else { return min(45, cap) }
        return min(cap, max(self == .locked ? 1 : 15, requestedFPS))
    }
}

public enum RemoteStreamPolicy {
    /// Trade frame rate down to 1 fps before losing spatial detail under Locked Original mode.
    public static func lockedOriginalFPS(baseFPS: Int, bitrateBps: Int, encodedPixels: Int) -> Int {
        guard encodedPixels > 0 else { return max(1, baseFPS) }
        let detailFPS = Int(Double(bitrateBps) / (Double(encodedPixels) * 0.08))
        return max(1, min(baseFPS, detailFPS))
    }

    /// Fixed frame-rate target for Stable FPS mode (defaults to 30 fps, clamped 15...60).
    public static func stableTargetFPS(requestedFPS: Int) -> Int {
        let fallback = requestedFPS > 0 ? requestedFPS : 30
        return max(15, min(60, fallback))
    }

    /// Fixed long-edge spatial cap for Stable FPS mode (defaults to 1920 px, clamped 640...2560).
    public static func stableMaxLongEdge(requestedLongEdge: Int) -> Int {
        let fallback = requestedLongEdge > 0 ? requestedLongEdge : 1920
        return max(640, min(2560, fallback))
    }
}
