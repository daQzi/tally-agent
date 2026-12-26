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
/// Bitrate-first design: lock spatial resolution at 1920px across ordinary relay RTTs so transient
/// jitter adapts bitrate/FPS dynamically without destroying and rebuilding the hardware encoder.
public struct RelayRTTProfile: Equatable, Sendable {
    private let thresholdMs: UInt32
    public let maxLongEdge: Int
    public let maxFPS: Int
    public let maxAutoBitrate: Int

    private static let hysteresisMs: UInt32 = 22
    private static let profiles = [
        Self(thresholdMs: 280, maxLongEdge: 1600, maxFPS: 18, maxAutoBitrate: 1_300_000),
        Self(thresholdMs: 200, maxLongEdge: 1920, maxFPS: 24, maxAutoBitrate: 1_800_000),
        Self(thresholdMs: 120, maxLongEdge: 1920, maxFPS: 30, maxAutoBitrate: 2_600_000),
        Self(thresholdMs: 60, maxLongEdge: 1920, maxFPS: 45, maxAutoBitrate: 4_000_000),
    ]
    private static let healthy = Self(thresholdMs: 0, maxLongEdge: 1920, maxFPS: 60, maxAutoBitrate: 5_500_000)

    public static func resolve(_ rttMs: UInt32, previous: Self? = nil) -> Self {
        profiles.first { profile in
            let wasAbove = (previous?.thresholdMs ?? 0) >= profile.thresholdMs
            return rttMs >= profile.thresholdMs - (wasAbove ? hysteresisMs : 0)
        } ?? healthy
    }

    /// Clamps WAN Relay media parameters to cloud-issued Free (economy) or Pro limits.
    /// Direct LAN / Tailscale / WAN P2P links are never clamped by this cap.
    public func applying(cap: EntitlementRelayCap?) -> Self {
        guard let cap else { return self }
        return Self(
            thresholdMs: thresholdMs,
            maxLongEdge: min(maxLongEdge, max(640, cap.maxLongEdge)),
            maxFPS: min(maxFPS, max(12, cap.maxFPS)),
            maxAutoBitrate: min(maxAutoBitrate, max(500_000, cap.maxBitrateBps))
        )
    }
}

/// Hysteresis-guarded direct/Tailscale RTT tiers. Only relax a limit after RTT drops 12 ms below entry.
public enum DirectRTTProfile: UInt32, CaseIterable, Sendable {
    case fast = 0
    case medium = 45
    case reducedFPS = 85
    case slow = 135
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
        case .medium: 1920
        case .reducedFPS: 1600
        case .slow, .reducedBitrate: 1280
        }
    }

    public var maxFPS: Int {
        switch self {
        case .fast: 60
        case .medium: 45
        case .reducedFPS: 35
        case .slow, .reducedBitrate: 24
        }
    }
}

/// Single timer state machine for both step-wise congestion recovery and relay startup ramp.
public struct CaptureRateControl: Sendable {
    public enum Ramp: Int, Sendable, Equatable {
        case initial = 2_200_000
        case intermediate = 3_600_000
    }

    private let isRelay: Bool
    public private(set) var level = 0
    public private(set) var ramp: Ramp?

    public init(isRelay: Bool) {
        self.isRelay = isRelay
        self.ramp = isRelay ? .initial : nil
    }

    public var nextDelayMs: Int? {
        if level > 0 { return isRelay ? 8_000 : 3_500 }
        switch ramp {
        case .initial: return 400
        case .intermediate: return 700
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
    case unlimited = 99

    /// The client's target before applying network and congestion limits.
    public func targetFPS(requestedFPS: Int) -> Int {
        let cap: Int
        switch self {
        case .stable: return RemoteStreamPolicy.stableTargetFPS(requestedFPS: requestedFPS)
        case .auto, .high, .unlimited: cap = 120
        case .locked: cap = 60
        case .balanced: cap = 45
        case .smooth: cap = 30
        case .low: cap = 24
        }
        guard requestedFPS > 0 else { return min(60, cap) }
        return min(cap, max(self == .locked ? 1 : 15, requestedFPS))
    }
}

/// Keep cursor response ahead of detail when LAN queues grow. Recovery waits
/// for a clean interval; the caller samples on the capture queue, including
/// when the link monitor has suppressed near-identical RTT updates.
public struct LANStreamBudget: Sendable {
    public enum Level: Int, Sendable {
        case fast, normal, busy, slow, stalled
        public var fps: Int { [120, 60, 60, 45, 30][rawValue] }
        // RTT alone is a poor bandwidth estimate, especially on Wi-Fi. Keep enough
        // budget for desktop text here; measured path pressure and congestion still
        // apply their own lower caps.
        public var bitrateCeiling: Int { [32_000_000, 24_000_000, 16_000_000, 10_000_000, 6_000_000][rawValue] }
    }
    public private(set) var level: Level = .normal
    private var improvementSince: TimeInterval?
    private var fastSince: TimeInterval?
    public init() {}

    @discardableResult
    public mutating func update(rttMs: UInt32, congested: Bool, now: TimeInterval) -> Bool {
        let next: Level = switch rttMs {
        case 0...15: congested ? .busy : .fast
        case 16..<35: congested ? .busy : .normal
        case 35..<65: .busy
        case 65...120: .slow
        default: .stalled
        }
        if next == .fast { fastSince = fastSince ?? now } else { fastSince = nil }
        if next.rawValue < level.rawValue {
            if improvementSince == nil { improvementSince = now }
            guard let since = improvementSince, now - since >= 3 else { return false }
        }
        improvementSince = nil
        guard next != level else { return false }
        // Three seconds better than a stall need not be three seconds fast enough for 120 Hz.
        if next == .fast, let fastSince, now - fastSince < 3 {
            level = .normal
            improvementSince = fastSince
        } else {
            level = next
        }
        return true
    }
}

public enum RemoteStreamPolicy {
    /// Trade frame rate down to 1 fps before losing spatial detail under Locked Original mode.
    public static func lockedOriginalFPS(baseFPS: Int, bitrateBps: Int, encodedPixels: Int) -> Int {
        guard encodedPixels > 0 else { return max(1, baseFPS) }
        let detailFPS = Int(Double(bitrateBps) / (Double(encodedPixels) * 0.08))
        return max(1, min(baseFPS, detailFPS))
    }

    /// Fixed frame-rate target for Stable FPS mode (defaults to 60 fps, clamped 15...120 for high-refresh LAN/direct).
    public static func stableTargetFPS(requestedFPS: Int) -> Int {
        let fallback = requestedFPS > 0 ? requestedFPS : 60
        return max(15, min(120, fallback))
    }

    /// Fixed long-edge spatial cap for Stable FPS mode (defaults to 1920 px, clamped 640...2560).
    public static func stableMaxLongEdge(requestedLongEdge: Int) -> Int {
        let fallback = requestedLongEdge > 0 ? requestedLongEdge : 1920
        return max(640, min(2560, fallback))
    }
}

/// Progressive post-motion P-frame refiner (up to 6 rounds, stopping early once the encoded residual
/// drops below 512 bytes) so static text sharpens quickly without periodic forced-IDR bitrate spikes.
public struct StillFrameRefiner: Sendable {
    public static let maxRounds = 6
    public static let initialDelayMs = 320
    public static let convergedByteThreshold = 512
    public static let minRoundIntervalMs = 33
    public static let maxRoundIntervalMs = 80

    public private(set) var generation: UInt64 = 0
    public private(set) var roundsSent: Int = 0
    public private(set) var isActive: Bool = false

    public init() {}

    public mutating func onMotionFrame() -> UInt64 {
        generation &+= 1
        roundsSent = 0
        isActive = false
        return generation
    }

    public mutating func cancel() {
        generation &+= 1
        roundsSent = 0
        isActive = false
    }

    public mutating func beginRound(generation token: UInt64, congested: Bool, paused: Bool) -> Bool {
        guard token == generation, !congested, !paused, roundsSent < Self.maxRounds else {
            return false
        }
        isActive = true
        roundsSent += 1
        return true
    }

    public mutating func nextDelayAfterEncoded(generation token: UInt64, payloadBytes: Int, fps: Int) -> Int? {
        guard token == generation, isActive else { return nil }
        if payloadBytes < Self.convergedByteThreshold || roundsSent >= Self.maxRounds {
            isActive = false
            return nil
        }
        return min(Self.maxRoundIntervalMs, max(Self.minRoundIntervalMs, 1000 / max(1, fps)))
    }
}
