import CoreGraphics
import Foundation

public enum CapsuleWormPatrolPace: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case calm
    case playful
    case continuous

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "关闭"
        case .calm: return "安静"
        case .playful: return "活泼"
        case .continuous: return "持续"
        }
    }

    public var summary: String {
        switch self {
        case .off: return "固定贴边待机，不主动巡游"
        case .calm: return "偶尔沿屏幕边缘溜达并互动"
        case .playful: return "更常出来巡游、张望与吞吐玩耍"
        case .continuous: return "保持连续沿边蠕动巡逻"
        }
    }
}

public struct CapsuleWormConfig: Codable, Sendable, Equatable {
    public var patrolPace: CapsuleWormPatrolPace
    public var trackMode: CapsuleWormTrackMode
    public var eatWatchedAppsEnabled: Bool
    public var alertDashEnabled: Bool
    public var miniGameHighScore: Int
    public var lifetimeEatenCount: Int

    public init(
        patrolPace: CapsuleWormPatrolPace = .calm,
        trackMode: CapsuleWormTrackMode = .threeEdgeArch,
        eatWatchedAppsEnabled: Bool = true,
        alertDashEnabled: Bool = true,
        miniGameHighScore: Int = 0,
        lifetimeEatenCount: Int = 0
    ) {
        self.patrolPace = patrolPace
        self.trackMode = trackMode
        self.eatWatchedAppsEnabled = eatWatchedAppsEnabled
        self.alertDashEnabled = alertDashEnabled
        self.miniGameHighScore = max(0, miniGameHighScore)
        self.lifetimeEatenCount = max(0, lifetimeEatenCount)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        patrolPace = try c.decodeIfPresent(CapsuleWormPatrolPace.self, forKey: .patrolPace) ?? .calm
        trackMode = try c.decodeIfPresent(CapsuleWormTrackMode.self, forKey: .trackMode) ?? .threeEdgeArch
        eatWatchedAppsEnabled = try c.decodeIfPresent(Bool.self, forKey: .eatWatchedAppsEnabled) ?? true
        alertDashEnabled = try c.decodeIfPresent(Bool.self, forKey: .alertDashEnabled) ?? true
        miniGameHighScore = max(0, try c.decodeIfPresent(Int.self, forKey: .miniGameHighScore) ?? 0)
        lifetimeEatenCount = max(0, try c.decodeIfPresent(Int.self, forKey: .lifetimeEatenCount) ?? 0)
    }
}

public enum WormPhase: String, Sendable, Equatable {
    case resting
    case peeking
    case crawling
    case stalking
    case chomping
    case digesting
    case pooping
    case happyWiggle
    case alertDash
    case snakeGame
    case stunned
}

public enum WormMood: String, Sendable, Equatable {
    case idle
    case peeking
    case crawling
    case stalking
    case chomping
    case digesting
    case happy
    case alertDash
    case stunned
    case pausedHover
}

public struct WormAppTarget: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let bundleID: String
    public let title: String
    public let screenRect: CGRect
    public let hasUnreadAlert: Bool
    public let isAnalyzing: Bool

    public init(
        id: UUID,
        bundleID: String,
        title: String,
        screenRect: CGRect,
        hasUnreadAlert: Bool = false,
        isAnalyzing: Bool = false
    ) {
        self.id = id
        self.bundleID = bundleID
        self.title = title
        self.screenRect = screenRect
        self.hasUnreadAlert = hasUnreadAlert
        self.isAnalyzing = isAnalyzing
    }
}

public enum WormAppReaction: Sendable, Equatable {
    case none
    case approaching(intensity: Double)
    case beingEaten(progress: Double, mouthPoint: CGPoint)
    case insideBelly
    case poppingOut(progress: Double, from: CGPoint, to: CGPoint)
}

public struct WormSegmentPose: Sendable, Equatable {
    public let index: Int
    public let center: CGPoint
    public let radius: CGFloat
    public let tangent: CGVector
    public let inwardNormal: CGVector
    public let edge: CapsulePerimeterEdge
    public let legPhase: CGFloat
    public let bellyPinID: UUID?
    public let bellyBundleID: String?
    public let bellyBulge: CGFloat
}

public enum WormParticleKind: String, Sendable, Equatable {
    case sparkle
    case puff
    case heart
    case crumb
    case alertRing
}

public struct WormParticle: Sendable, Equatable, Identifiable {
    public let id: UInt64
    public let kind: WormParticleKind
    public let position: CGPoint
    public let size: CGFloat
    public let opacity: Double
    public let rotation: Double
}

public enum WormFoodKind: String, Sendable, Equatable {
    case star
    case treat
    case hazard
}

public struct WormFoodItem: Sendable, Equatable, Identifiable {
    public let id: UInt64
    public let kind: WormFoodKind
    public let trackS: CGFloat
    public let screenPoint: CGPoint
    public let inwardNormal: CGVector
    public let pulsePhase: Double
}

public struct WormPoppingIcon: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let bundleID: String
    public let currentPoint: CGPoint
    public let progress: Double
    public let scale: CGFloat
    public let rotationDegrees: Double
}

public struct WormMiniGameSnapshot: Sendable, Equatable {
    public let score: Int
    public let highScore: Int
    public let combo: Int
    public let growthCount: Int
    public let foods: [WormFoodItem]
    public let superFruitPinID: UUID?
    public let hudScreenFrame: CGRect
}

public struct CapsuleWormRenderFrame: Sendable, Equatable {
    public let phase: WormPhase
    public let mood: WormMood
    public let isActive: Bool
    public let isSnakeGame: Bool
    public let headS: CGFloat
    public let direction: CGFloat
    public let headEdge: CapsulePerimeterEdge
    public let headPoint: CGPoint
    public let gazeVector: CGSize
    public let mouthOpen: CGFloat
    public let segments: [WormSegmentPose]
    public let poppingIcons: [WormPoppingIcon]
    public let particles: [WormParticle]
    public let appReactions: [UUID: WormAppReaction]
    public let miniGame: WormMiniGameSnapshot?
    public let wormHitRect: CGRect
    public let panelScreenFrame: CGRect
    public let needsHighFrameRate: Bool
    public let settledAnchor: CapsuleDockAnchor?
}

public struct WormStepInput: Sendable, Equatable {
    public let pointerScreenPoint: CGPoint?
    public let isPointerHoveringWorm: Bool
    public let isPointerHoveringRack: Bool
    public let isTurboPressed: Bool
    public let baseBodyRadius: CGFloat
    public let displayID: UInt32?
    public let allowFreeFloat: Bool

    public init(
        pointerScreenPoint: CGPoint? = nil,
        isPointerHoveringWorm: Bool = false,
        isPointerHoveringRack: Bool = false,
        isTurboPressed: Bool = false,
        baseBodyRadius: CGFloat = 11.5,
        displayID: UInt32? = nil,
        allowFreeFloat: Bool = false
    ) {
        self.pointerScreenPoint = pointerScreenPoint
        self.isPointerHoveringWorm = isPointerHoveringWorm
        self.isPointerHoveringRack = isPointerHoveringRack
        self.isTurboPressed = isTurboPressed
        self.baseBodyRadius = baseBodyRadius
        self.displayID = displayID
        self.allowFreeFloat = allowFreeFloat
    }
}

public struct SplitMix64PRNG: Sendable, Equatable {
    private var state: UInt64

    public init(seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    public mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func nextDouble() -> Double {
        Double(nextUInt64() >> 11) / Double(1 << 53)
    }

    public mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextDouble()
    }

    public mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }
}

public struct CapsuleWormEngine: Sendable {
    private struct ChompState: Sendable, Equatable {
        let targetID: UUID
        let bundleID: String
        let homeRect: CGRect
        let targetS: CGFloat
        var elapsed: Double
        let duration: Double
    }

    private struct SwallowedApp: Sendable, Equatable {
        let id: UUID
        let bundleID: String
        let homeRect: CGRect
        let originS: CGFloat
        let swallowDirection: CGFloat
        var bellyProgress: Double
        var age: Double
    }

    private struct PoppingFlight: Sendable, Equatable {
        let id: UUID
        let bundleID: String
        let startPoint: CGPoint
        let controlPoint: CGPoint
        let targetPoint: CGPoint
        var elapsed: Double
        let duration: Double
    }

    private struct ParticleState: Sendable, Equatable {
        let id: UInt64
        let kind: WormParticleKind
        var position: CGPoint
        var velocity: CGVector
        var size: CGFloat
        var age: Double
        let lifetime: Double
        var rotation: Double
    }

    private struct FoodState: Sendable, Equatable {
        let id: UInt64
        let kind: WormFoodKind
        var trackS: CGFloat
        var pulsePhase: Double
    }

    private struct AlertDashTarget: Sendable, Equatable {
        let pinID: UUID?
        let targetS: CGFloat
    }

    public private(set) var config: CapsuleWormConfig
    public private(set) var phase: WormPhase = .resting
    public private(set) var headS: CGFloat = 0
    public private(set) var direction: CGFloat = 1
    public private(set) var score: Int = 0
    public private(set) var combo: Int = 1

    private var prng: SplitMix64PRNG
    private var gaitPhase: Double = 0
    private var phaseElapsed: Double = 0
    private var phaseDuration: Double = 0
    private var patrolTargetS: CGFloat?
    private var patrolStopsRemaining: Int = 0
    private var huntTargetID: UUID?
    private var recentlyEatenCooldowns: [UUID: Double] = [:]
    private var chompState: ChompState?
    private var swallowedApps: [SwallowedApp] = []
    private var poppingFlights: [PoppingFlight] = []
    private var particles: [ParticleState] = []
    private var nextParticleID: UInt64 = 1
    private var nextFoodID: UInt64 = 1
    private var foods: [FoodState] = []
    private var gameGrowthCount: Int = 0
    private var superFruitPinID: UUID?
    private var superFruitRotateTimer: Double = 0
    private var manualReverseCooldown: Double = 0
    private var alertDashTarget: AlertDashTarget?
    private var pendingPostEatGoalS: CGFloat?
    private var wantsHappyWiggleAfterRound = false
    private var lastAnchor: CapsuleDockAnchor = .defaultTopCenter
    private var needsSettledAnchorPublish = false

    public var isSnakeGameActive: Bool { phase == .snakeGame || (phase == .stunned && !foods.isEmpty) }
    public var swallowedAppCount: Int { swallowedApps.count }
    public var activePoppingCount: Int { poppingFlights.count }

    public init(config: CapsuleWormConfig = CapsuleWormConfig(), seed: UInt64? = nil) {
        self.config = config
        self.prng = seed.map { SplitMix64PRNG(seed: $0) } ?? SplitMix64PRNG()
    }

    public mutating func updateConfig(_ newConfig: CapsuleWormConfig) {
        let wasOff = config.patrolPace == .off
        config = newConfig
        if newConfig.patrolPace == .off && !isSnakeGameActive && phase != .alertDash {
            ejectAllSwallowedAppsImmediately()
            phase = .resting
            phaseElapsed = 0
        } else if wasOff && newConfig.patrolPace == .continuous && phase == .resting {
            phase = .peeking
            phaseElapsed = 0
            phaseDuration = 0.35
        }
    }

    public mutating func syncRestAnchor(_ anchor: CapsuleDockAnchor, track: CapsulePerimeterTrack) {
        lastAnchor = anchor
        if phase == .resting {
            headS = track.distance(for: anchor)
        }
    }

    public func nextIdleWakeDelay() -> Double? {
        switch config.patrolPace {
        case .off:
            return nil
        case .calm:
            return 28.0
        case .playful:
            return 11.0
        case .continuous:
            return 2.4
        }
    }

    public mutating func nextRandomIdleWakeDelay() -> Double? {
        switch config.patrolPace {
        case .off:
            return nil
        case .calm:
            return prng.nextDouble(in: 22.0...44.0)
        case .playful:
            return prng.nextDouble(in: 8.0...17.0)
        case .continuous:
            return prng.nextDouble(in: 1.8...4.2)
        }
    }

    /// Starts an autonomous peek → crawl / eat round immediately.
    public mutating func triggerPatrolOrEatRound(
        track: CapsulePerimeterTrack,
        targets: [WormAppTarget],
        preferEating: Bool
    ) {
        guard !isSnakeGameActive else { return }
        if phase == .resting {
            headS = track.distance(for: lastAnchor)
        }
        needsSettledAnchorPublish = false
        alertDashTarget = nil
        pendingPostEatGoalS = nil
        wantsHappyWiggleAfterRound = false
        phaseElapsed = 0
        phaseDuration = 0.42
        phase = .peeking

        if preferEating && config.eatWatchedAppsEnabled && !targets.isEmpty {
            let pick = chooseHuntTarget(track: track, targets: targets)
            huntTargetID = pick?.id
            patrolTargetS = pick.map { track.project(screenPoint: CGPoint(x: $0.screenRect.midX, y: $0.screenRect.midY)).distance }
            patrolStopsRemaining = 0
        } else {
            chooseNextPatrolLeg(track: track, targets: targets)
        }
    }

    public mutating func triggerAlertDash(
        targetPinID: UUID?,
        track: CapsulePerimeterTrack,
        targets: [WormAppTarget]
    ) {
        ejectAllSwallowedAppsImmediately()
        foods.removeAll()
        gameGrowthCount = 0
        superFruitPinID = nil

        guard config.alertDashEnabled else {
            phase = .resting
            phaseElapsed = 0
            return
        }

        if phase == .resting {
            headS = track.distance(for: lastAnchor)
        }

        let targetS: CGFloat
        if let targetPinID,
           let matched = targets.first(where: { $0.id == targetPinID }) {
            let projected = track.project(screenPoint: CGPoint(x: matched.screenRect.midX, y: matched.screenRect.midY)).distance
            // Stop cleanly right next to the alerting app rather than covering it.
            let offset: CGFloat = projected > 48 ? -34 : 34
            targetS = track.normalizeDistance(projected + offset)
        } else {
            targetS = track.distance(for: lastAnchor)
        }

        let delta = track.shortestSignedDelta(from: headS, to: targetS)
        direction = delta >= 0 ? 1 : -1
        alertDashTarget = AlertDashTarget(pinID: targetPinID, targetS: targetS)
        huntTargetID = nil
        patrolTargetS = nil
        phase = .alertDash
        phaseElapsed = 0
        phaseDuration = 2.0
    }

    public mutating func startSnakeGame(track: CapsulePerimeterTrack, targets: [WormAppTarget]) {
        ejectAllSwallowedAppsImmediately()
        alertDashTarget = nil
        huntTargetID = nil
        patrolTargetS = nil
        pendingPostEatGoalS = nil
        if phase == .resting {
            headS = track.distance(for: lastAnchor)
        }
        score = 0
        combo = 1
        gameGrowthCount = 1
        foods.removeAll()
        superFruitPinID = targets.first?.id
        superFruitRotateTimer = 9.0
        manualReverseCooldown = 0
        phase = .snakeGame
        phaseElapsed = 0
        phaseDuration = 0
        ensureFoodCount(track: track, desiredFoods: 2, allowHazards: false)
    }

    public mutating func stopSnakeGame(track: CapsulePerimeterTrack, displayID: UInt32?, allowFreeFloat: Bool) {
        guard isSnakeGameActive else { return }
        ejectAllSwallowedAppsImmediately()
        foods.removeAll()
        gameGrowthCount = 0
        superFruitPinID = nil
        combo = 1
        phase = .resting
        phaseElapsed = 0
        let settled = track.anchor(for: headS, displayID: displayID, allowFreeFloat: allowFreeFloat)
        lastAnchor = settled
        needsSettledAnchorPublish = true
    }

    public mutating func reverseDirection() {
        direction = -direction
        manualReverseCooldown = 0.35
    }

    /// Immediately puts all in-progress or swallowed apps back into their rack slots with zero animation lag.
    public mutating func ejectAllSwallowedAppsImmediately() {
        chompState = nil
        swallowedApps.removeAll()
        poppingFlights.removeAll()
        huntTargetID = nil
        if phase == .chomping || phase == .digesting || phase == .pooping || phase == .stalking {
            phase = .resting
            phaseElapsed = 0
        }
    }

    public mutating func step(
        dt rawDt: Double,
        track: CapsulePerimeterTrack,
        targets: [WormAppTarget],
        input: WormStepInput
    ) -> CapsuleWormRenderFrame {
        let dt = min(max(rawDt, 0.0), 0.05)

        // Cooldown ticks
        for key in Array(recentlyEatenCooldowns.keys) {
            let next = (recentlyEatenCooldowns[key] ?? 0) - dt
            if next <= 0 {
                recentlyEatenCooldowns.removeValue(forKey: key)
            } else {
                recentlyEatenCooldowns[key] = next
            }
        }
        if manualReverseCooldown > 0 {
            manualReverseCooldown = max(0, manualReverseCooldown - dt)
        }

        // User hovering or touching the rack always wins immediately.
        if input.isPointerHoveringRack && (!swallowedApps.isEmpty || chompState != nil || !poppingFlights.isEmpty) {
            ejectAllSwallowedAppsImmediately()
        }

        // Advance flying pop-out icons and particles regardless of worm pause state.
        stepPoppingFlights(dt: dt)
        stepParticles(dt: dt)

        if phase == .resting {
            let settled = needsSettledAnchorPublish ? lastAnchor : nil
            needsSettledAnchorPublish = false
            return buildRenderFrame(track: track, targets: targets, input: input, settledAnchor: settled)
        }

        phaseElapsed += dt

        // Freeze locomotion cleanly when the user hovers directly over the worm body (not during alertDash).
        if input.isPointerHoveringWorm && phase != .alertDash {
            stepSwallowedApps(dt: dt * 0.45, traveledDistance: 0, track: track)
            return buildRenderFrame(track: track, targets: targets, input: input, settledAnchor: nil)
        }

        switch phase {
        case .resting:
            break

        case .peeking:
            gaitPhase += dt * 4.5
            if phaseElapsed >= phaseDuration {
                if huntTargetID != nil && config.eatWatchedAppsEnabled && !targets.isEmpty {
                    phase = .stalking
                } else {
                    phase = .crawling
                }
                phaseElapsed = 0
                phaseDuration = prng.nextDouble(in: 2.2...5.0)
            }

        case .crawling:
            let speed: CGFloat = 78
            let prevS = headS
            advanceAlongTrack(distance: speed * CGFloat(dt), track: track)
            let traveled = abs(track.shortestSignedDelta(from: prevS, to: headS))
            gaitPhase += dt * 7.2
            stepSwallowedApps(dt: dt, traveledDistance: traveled, track: track)
            spawnRandomPopIfReady(track: track)

            // Opportunistic stalking when passing near watched apps
            if config.eatWatchedAppsEnabled && swallowedApps.count < 3 && !input.isPointerHoveringRack {
                if let candidate = nearbyUneatenTarget(track: track, targets: targets, maxDist: 86) {
                    huntTargetID = candidate.id
                    phase = .stalking
                    phaseElapsed = 0
                }
            }

            if let goal = patrolTargetS {
                let rem = track.shortestSignedDelta(from: headS, to: goal)
                if abs(rem) <= 14 || (!track.isClosedLoop && (headS <= 1 || headS >= track.totalLength - 1)) {
                    if patrolStopsRemaining > 0 {
                        patrolStopsRemaining -= 1
                        chooseNextPatrolLeg(track: track, targets: targets)
                        phase = .peeking
                        phaseElapsed = 0
                        phaseDuration = prng.nextDouble(in: 0.4...0.9)
                    } else if swallowedApps.isEmpty && poppingFlights.isEmpty {
                        finishPatrolToRest(track: track, displayID: input.displayID, allowFreeFloat: input.allowFreeFloat)
                    } else {
                        // Keep strolling until belly clears
                        patrolTargetS = track.normalizeDistance(headS + direction * 64)
                    }
                } else {
                    direction = rem >= 0 ? 1 : -1
                }
            } else if phaseElapsed >= phaseDuration && swallowedApps.isEmpty && poppingFlights.isEmpty {
                finishPatrolToRest(track: track, displayID: input.displayID, allowFreeFloat: input.allowFreeFloat)
            }

        case .stalking:
            guard config.eatWatchedAppsEnabled,
                  !input.isPointerHoveringRack,
                  let target = resolvedHuntTarget(in: targets) else {
                huntTargetID = nil
                chooseNextPatrolLeg(track: track, targets: targets)
                phase = .crawling
                phaseElapsed = 0
                break
            }
            let targetS = track.project(screenPoint: CGPoint(x: target.screenRect.midX, y: target.screenRect.midY)).distance
            let delta = track.shortestSignedDelta(from: headS, to: targetS)
            direction = delta >= 0 ? 1 : -1
            let speed: CGFloat = abs(delta) < 60 ? 96 : 86
            let prevS = headS
            advanceAlongTrack(distance: speed * CGFloat(dt), track: track)
            let traveled = abs(track.shortestSignedDelta(from: prevS, to: headS))
            gaitPhase += dt * 8.6
            stepSwallowedApps(dt: dt, traveledDistance: traveled, track: track)

            if abs(delta) <= 18 {
                beginChomp(target: target, targetS: targetS, track: track)
            }

        case .chomping:
            gaitPhase += dt * 3.0
            stepSwallowedApps(dt: dt * 0.5, traveledDistance: 0, track: track)
            if var chomp = chompState {
                chomp.elapsed += dt
                chompState = chomp
                if chomp.elapsed >= chomp.duration {
                    completeChomp(chomp, track: track)
                }
            } else {
                phase = swallowedApps.isEmpty ? .crawling : .digesting
                phaseElapsed = 0
            }

        case .digesting:
            let speed: CGFloat = 86
            let prevS = headS
            advanceAlongTrack(distance: speed * CGFloat(dt), track: track)
            let traveled = abs(track.shortestSignedDelta(from: prevS, to: headS))
            gaitPhase += dt * 7.8
            stepSwallowedApps(dt: dt, traveledDistance: traveled, track: track)

            // Chain-eat next nearby app if < 3 in belly (Snake effect)
            if config.eatWatchedAppsEnabled,
               swallowedApps.count < 3,
               !input.isPointerHoveringRack,
               let nextTarget = nearbyUneatenTarget(track: track, targets: targets, maxDist: 64) {
                let nextS = track.project(screenPoint: CGPoint(x: nextTarget.screenRect.midX, y: nextTarget.screenRect.midY)).distance
                let delta = track.shortestSignedDelta(from: headS, to: nextS)
                if abs(delta) <= 18 {
                    beginChomp(target: nextTarget, targetS: nextS, track: track)
                    break
                } else {
                    huntTargetID = nextTarget.id
                    phase = .stalking
                    phaseElapsed = 0
                    break
                }
            }

            if spawnReadyPopIfNeeded(track: track) {
                phase = .pooping
                phaseElapsed = 0
                phaseDuration = 0.24
            } else if swallowedApps.isEmpty {
                if wantsHappyWiggleAfterRound {
                    wantsHappyWiggleAfterRound = false
                    phase = .happyWiggle
                    phaseElapsed = 0
                    phaseDuration = 0.55
                } else {
                    phase = .crawling
                    phaseElapsed = 0
                }
            }

        case .pooping:
            gaitPhase += dt * 6.0
            let prevS = headS
            advanceAlongTrack(distance: 62 * CGFloat(dt), track: track)
            let traveled = abs(track.shortestSignedDelta(from: prevS, to: headS))
            stepSwallowedApps(dt: dt, traveledDistance: traveled, track: track)
            if phaseElapsed >= phaseDuration {
                if !swallowedApps.isEmpty {
                    phase = .digesting
                    phaseElapsed = 0
                } else {
                    phase = .happyWiggle
                    phaseElapsed = 0
                    phaseDuration = 0.58
                    spawnCelebrationParticles(at: track.sample(at: headS).point, inward: track.sample(at: headS).inwardNormal)
                }
            }

        case .happyWiggle:
            gaitPhase += dt * 11.5
            if phaseElapsed >= phaseDuration {
                if config.patrolPace == .continuous {
                    chooseNextPatrolLeg(track: track, targets: targets)
                    phase = .crawling
                    phaseElapsed = 0
                } else if pendingPostEatGoalS != nil || prng.nextDouble() < 0.55 {
                    let goal = pendingPostEatGoalS ?? clearRestTrackS(track: track, avoiding: targets)
                    pendingPostEatGoalS = nil
                    patrolTargetS = goal
                    patrolStopsRemaining = 0
                    let delta = track.shortestSignedDelta(from: headS, to: goal)
                    direction = delta >= 0 ? 1 : -1
                    phase = .crawling
                    phaseElapsed = 0
                } else {
                    finishPatrolToRest(track: track, displayID: input.displayID, allowFreeFloat: input.allowFreeFloat)
                }
            }

        case .alertDash:
            guard let target = alertDashTarget else {
                phase = .resting
                phaseElapsed = 0
                break
            }
            let delta = track.shortestSignedDelta(from: headS, to: target.targetS)
            direction = delta >= 0 ? 1 : -1
            let dashSpeed: CGFloat = 260
            let stepDist = min(abs(delta), dashSpeed * CGFloat(dt))
            advanceAlongTrack(distance: stepDist, track: track)
            gaitPhase += dt * 15.0

            if abs(delta) <= 8 || phaseElapsed >= phaseDuration {
                headS = target.targetS
                let headSample = track.sample(at: headS)
                spawnAlertParticles(at: headSample.point)
                alertDashTarget = nil
                phase = .resting
                phaseElapsed = 0
                lastAnchor = track.anchor(for: headS, displayID: input.displayID, allowFreeFloat: input.allowFreeFloat)
                needsSettledAnchorPublish = true
            }

        case .snakeGame:
            stepSnakeGame(dt: dt, track: track, targets: targets, input: input)

        case .stunned:
            gaitPhase += dt * 14.0
            if phaseElapsed >= phaseDuration {
                phase = !foods.isEmpty ? .snakeGame : .crawling
                phaseElapsed = 0
            }
        }

        return buildRenderFrame(track: track, targets: targets, input: input, settledAnchor: needsSettledAnchorPublish ? consumeSettledAnchor() : nil)
    }

    private mutating func consumeSettledAnchor() -> CapsuleDockAnchor? {
        guard needsSettledAnchorPublish else { return nil }
        needsSettledAnchorPublish = false
        return lastAnchor
    }

    private mutating func stepSnakeGame(
        dt: Double,
        track: CapsulePerimeterTrack,
        targets: [WormAppTarget],
        input: WormStepInput
    ) {
        // Optional pointer attraction when mouse is near the perimeter track
        if manualReverseCooldown <= 0, let pointer = input.pointerScreenPoint {
            let proj = track.project(screenPoint: pointer)
            if proj.edgeDistance <= 76 {
                let delta = track.shortestSignedDelta(from: headS, to: proj.distance)
                if abs(delta) > 28 {
                    direction = delta >= 0 ? 1 : -1
                }
            }
        }

        let baseSpeed: CGFloat = 162 + min(75, CGFloat(score) * 0.25)
        let speed = input.isTurboPressed ? baseSpeed * 1.72 : baseSpeed
        let prevS = headS
        advanceAlongTrack(distance: speed * CGFloat(dt), track: track)
        let traveled = abs(track.shortestSignedDelta(from: prevS, to: headS))
        gaitPhase += dt * (input.isTurboPressed ? 15.5 : 10.5)
        stepSwallowedApps(dt: dt, traveledDistance: traveled, track: track)
        _ = spawnReadyPopIfNeeded(track: track)

        for idx in foods.indices {
            foods[idx].pulsePhase += dt * 5.0
        }

        superFruitRotateTimer -= dt
        if superFruitRotateTimer <= 0 && !targets.isEmpty {
            superFruitRotateTimer = 10.0
            let candidates = targets.filter { target in
                !swallowedApps.contains(where: { $0.id == target.id })
                    && !poppingFlights.contains(where: { $0.id == target.id })
            }
            if !candidates.isEmpty {
                let pick = candidates[prng.nextInt(in: 0...(candidates.count - 1))]
                superFruitPinID = pick.id
            }
        }

        // Check food & hazard collisions
        var consumedIndices: [Int] = []
        for idx in foods.indices {
            let food = foods[idx]
            let d = abs(track.shortestSignedDelta(from: headS, to: food.trackS))
            if d <= 20 {
                consumedIndices.append(idx)
            }
        }

        for idx in consumedIndices.sorted(by: >) {
            let food = foods.remove(at: idx)
            let sample = track.sample(at: food.trackS)
            switch food.kind {
            case .star:
                score += 10 * combo
                combo = min(5, combo + 1)
                gameGrowthCount = min(8, gameGrowthCount + 1)
                config.miniGameHighScore = max(config.miniGameHighScore, score)
                spawnFoodBurstParticles(at: sample.point, kind: .sparkle, count: 6)

            case .treat:
                score += 20 * combo
                combo = min(5, combo + 1)
                gameGrowthCount = min(8, gameGrowthCount + 1)
                config.miniGameHighScore = max(config.miniGameHighScore, score)
                spawnFoodBurstParticles(at: sample.point, kind: .heart, count: 5)

            case .hazard:
                combo = 1
                gameGrowthCount = max(0, gameGrowthCount - 1)
                spawnFoodBurstParticles(at: sample.point, kind: .puff, count: 6)
                phase = .stunned
                phaseElapsed = 0
                phaseDuration = 0.6
            }
        }

        // Check super-fruit watched app collision
        if !input.isPointerHoveringRack,
           let fruitID = superFruitPinID,
           let target = targets.first(where: { $0.id == fruitID }),
           !swallowedApps.contains(where: { $0.id == fruitID }),
           !poppingFlights.contains(where: { $0.id == fruitID }) {
            let targetS = track.project(screenPoint: CGPoint(x: target.screenRect.midX, y: target.screenRect.midY)).distance
            if abs(track.shortestSignedDelta(from: headS, to: targetS)) <= 20 {
                score += 30 * combo
                combo = min(5, combo + 1)
                config.miniGameHighScore = max(config.miniGameHighScore, score)
                config.lifetimeEatenCount += 1
                swallowedApps.append(SwallowedApp(
                    id: target.id,
                    bundleID: target.bundleID,
                    homeRect: target.screenRect,
                    originS: targetS,
                    swallowDirection: direction,
                    bellyProgress: 0.05,
                    age: 0
                ))
                superFruitPinID = nil
                superFruitRotateTimer = 6.0
                spawnFoodBurstParticles(at: track.sample(at: targetS).point, kind: .sparkle, count: 7)
            }
        }

        ensureFoodCount(track: track, desiredFoods: 2, allowHazards: score >= 40)
    }

    private mutating func ensureFoodCount(track: CapsulePerimeterTrack, desiredFoods: Int, allowHazards: Bool) {
        let regularCount = foods.filter { $0.kind != .hazard }.count
        for _ in regularCount..<desiredFoods {
            let s = randomClearTrackS(track: track, minDistFromHead: 90)
            let kind: WormFoodKind = prng.nextDouble() < 0.25 ? .treat : .star
            nextFoodID &+= 1
            foods.append(FoodState(id: nextFoodID, kind: kind, trackS: s, pulsePhase: prng.nextDouble(in: 0...6.28)))
        }
        if allowHazards && !foods.contains(where: { $0.kind == .hazard }) && prng.nextDouble() < 0.35 {
            let s = randomClearTrackS(track: track, minDistFromHead: 120)
            nextFoodID &+= 1
            foods.append(FoodState(id: nextFoodID, kind: .hazard, trackS: s, pulsePhase: 0))
        }
    }

    private mutating func randomClearTrackS(track: CapsulePerimeterTrack, minDistFromHead: CGFloat) -> CGFloat {
        for _ in 0..<8 {
            let candidate = CGFloat(prng.nextDouble(in: 0.05...0.95)) * track.totalLength
            if abs(track.shortestSignedDelta(from: headS, to: candidate)) >= minDistFromHead {
                return candidate
            }
        }
        return track.normalizeDistance(headS + track.totalLength * 0.4)
    }

    private mutating func advanceAlongTrack(distance step: CGFloat, track: CapsulePerimeterTrack) {
        let raw = headS + direction * step
        if track.isClosedLoop {
            headS = track.normalizeDistance(raw)
        } else {
            if raw <= 0 {
                headS = 0
                direction = 1
            } else if raw >= track.totalLength {
                headS = track.totalLength
                direction = -1
            } else {
                headS = raw
            }
        }
    }

    private mutating func beginChomp(target: WormAppTarget, targetS: CGFloat, track: CapsulePerimeterTrack) {
        huntTargetID = nil
        chompState = ChompState(
            targetID: target.id,
            bundleID: target.bundleID,
            homeRect: target.screenRect,
            targetS: targetS,
            elapsed: 0,
            duration: 0.22
        )
        phase = .chomping
        phaseElapsed = 0
        let sample = track.sample(at: headS)
        spawnFoodBurstParticles(at: sample.point, kind: .crumb, count: 4)
    }

    private mutating func completeChomp(_ chomp: ChompState, track: CapsulePerimeterTrack) {
        chompState = nil
        config.lifetimeEatenCount += 1
        recentlyEatenCooldowns[chomp.targetID] = 14.0
        swallowedApps.append(SwallowedApp(
            id: chomp.targetID,
            bundleID: chomp.bundleID,
            homeRect: chomp.homeRect,
            originS: chomp.targetS,
            swallowDirection: direction,
            bellyProgress: 0.04,
            age: 0
        ))
        wantsHappyWiggleAfterRound = true
        phase = .digesting
        phaseElapsed = 0
        let sample = track.sample(at: headS)
        spawnFoodBurstParticles(at: sample.point, kind: .sparkle, count: 4)
    }

    private mutating func stepSwallowedApps(dt: Double, traveledDistance: CGFloat, track: CapsulePerimeterTrack) {
        guard !swallowedApps.isEmpty else { return }
        let bodySpan = max(72.0, Double(currentSegmentCount()) * 14.0)
        for idx in swallowedApps.indices {
            swallowedApps[idx].age += dt
            let progressGain = dt * 0.65 + (Double(traveledDistance) / bodySpan) * 0.7
            swallowedApps[idx].bellyProgress = min(1.0, swallowedApps[idx].bellyProgress + progressGain)
        }
        _ = track
    }

    private mutating func spawnRandomPopIfReady(track: CapsulePerimeterTrack) {
        _ = spawnReadyPopIfNeeded(track: track)
    }

    @discardableResult
    private mutating func spawnReadyPopIfNeeded(track: CapsulePerimeterTrack) -> Bool {
        guard let readyIdx = swallowedApps.firstIndex(where: { item in
            let passedDistance = abs(track.shortestSignedDelta(from: item.originS, to: headS))
            return item.bellyProgress >= 1.0 && (passedDistance >= 34 || item.age >= 1.8)
        }) else {
            return false
        }

        let item = swallowedApps.remove(at: readyIdx)
        let tailPose = computeSegmentPoses(track: track, baseRadius: 11.5).last
        let tailPoint = tailPose?.center ?? track.sample(at: headS).point
        let inward = tailPose?.inwardNormal ?? track.sample(at: headS).inwardNormal
        let targetPoint = CGPoint(x: item.homeRect.midX, y: item.homeRect.midY)
        let controlPoint = CGPoint(
            x: (tailPoint.x + targetPoint.x) * 0.5 + inward.dx * 22,
            y: (tailPoint.y + targetPoint.y) * 0.5 + inward.dy * 22
        )
        poppingFlights.append(PoppingFlight(
            id: item.id,
            bundleID: item.bundleID,
            startPoint: tailPoint,
            controlPoint: controlPoint,
            targetPoint: targetPoint,
            elapsed: 0,
            duration: 0.38
        ))
        spawnPopParticles(at: tailPoint, inward: inward)
        return true
    }

    private mutating func stepPoppingFlights(dt: Double) {
        guard !poppingFlights.isEmpty else { return }
        var finished: [PoppingFlight] = []
        for idx in poppingFlights.indices.reversed() {
            poppingFlights[idx].elapsed += dt
            if poppingFlights[idx].elapsed >= poppingFlights[idx].duration {
                finished.append(poppingFlights.remove(at: idx))
            }
        }
        for landed in finished {
            spawnFoodBurstParticles(at: landed.targetPoint, kind: .sparkle, count: 4)
        }
    }

    private mutating func stepParticles(dt: Double) {
        guard !particles.isEmpty else { return }
        for idx in particles.indices.reversed() {
            particles[idx].age += dt
            if particles[idx].age >= particles[idx].lifetime {
                particles.remove(at: idx)
            } else {
                particles[idx].position.x += particles[idx].velocity.dx * CGFloat(dt)
                particles[idx].position.y += particles[idx].velocity.dy * CGFloat(dt)
                particles[idx].velocity.dx *= 0.94
                particles[idx].velocity.dy *= 0.94
                particles[idx].rotation += dt * 3.4
            }
        }
    }

    private mutating func finishPatrolToRest(
        track: CapsulePerimeterTrack,
        displayID: UInt32?,
        allowFreeFloat: Bool
    ) {
        phase = .resting
        phaseElapsed = 0
        huntTargetID = nil
        patrolTargetS = nil
        lastAnchor = track.anchor(for: headS, displayID: displayID, allowFreeFloat: allowFreeFloat)
        needsSettledAnchorPublish = true
    }

    private mutating func chooseNextPatrolLeg(track: CapsulePerimeterTrack, targets: [WormAppTarget]) {
        if config.eatWatchedAppsEnabled && !targets.isEmpty && prng.nextDouble() < 0.62,
           let hunt = chooseHuntTarget(track: track, targets: targets) {
            huntTargetID = hunt.id
            patrolTargetS = track.project(screenPoint: CGPoint(x: hunt.screenRect.midX, y: hunt.screenRect.midY)).distance
            let delta = track.shortestSignedDelta(from: headS, to: patrolTargetS ?? headS)
            direction = delta >= 0 ? 1 : -1
            patrolStopsRemaining = 0
            return
        }

        huntTargetID = nil
        let goal = clearRestTrackS(track: track, avoiding: targets)
        patrolTargetS = goal
        let delta = track.shortestSignedDelta(from: headS, to: goal)
        direction = delta >= 0 ? 1 : -1
        patrolStopsRemaining = prng.nextInt(in: 0...1)
    }

    private mutating func clearRestTrackS(track: CapsulePerimeterTrack, avoiding targets: [WormAppTarget]) -> CGFloat {
        for _ in 0..<10 {
            let candidate = CGFloat(prng.nextDouble(in: 0.08...0.92)) * track.totalLength
            let pt = track.sample(at: candidate).point
            let overlaps = targets.contains { rect in
                rect.screenRect.insetBy(dx: -24, dy: -24).contains(pt)
            }
            if !overlaps && abs(track.shortestSignedDelta(from: headS, to: candidate)) >= 90 {
                return candidate
            }
        }
        return track.normalizeDistance(track.totalLength * 0.45)
    }

    private mutating func chooseHuntTarget(track: CapsulePerimeterTrack, targets: [WormAppTarget]) -> WormAppTarget? {
        let eligible = targets.filter { target in
            (recentlyEatenCooldowns[target.id] ?? 0) <= 0
                && !swallowedApps.contains(where: { $0.id == target.id })
                && !poppingFlights.contains(where: { $0.id == target.id })
        }
        let pool = eligible.isEmpty ? targets : eligible
        return pool.min { a, b in
            let sa = track.project(screenPoint: CGPoint(x: a.screenRect.midX, y: a.screenRect.midY)).distance
            let sb = track.project(screenPoint: CGPoint(x: b.screenRect.midX, y: b.screenRect.midY)).distance
            return abs(track.shortestSignedDelta(from: headS, to: sa)) < abs(track.shortestSignedDelta(from: headS, to: sb))
        }
    }

    private func resolvedHuntTarget(in targets: [WormAppTarget]) -> WormAppTarget? {
        guard let id = huntTargetID else { return nil }
        return targets.first(where: { $0.id == id })
    }

    private func nearbyUneatenTarget(
        track: CapsulePerimeterTrack,
        targets: [WormAppTarget],
        maxDist: CGFloat
    ) -> WormAppTarget? {
        targets.first { target in
            guard (recentlyEatenCooldowns[target.id] ?? 0) <= 0,
                  !swallowedApps.contains(where: { $0.id == target.id }),
                  !poppingFlights.contains(where: { $0.id == target.id }) else {
                return false
            }
            let s = track.project(screenPoint: CGPoint(x: target.screenRect.midX, y: target.screenRect.midY)).distance
            return abs(track.shortestSignedDelta(from: headS, to: s)) <= maxDist
        }
    }

    private mutating func spawnPopParticles(at point: CGPoint, inward: CGVector) {
        for i in 0..<6 {
            nextParticleID &+= 1
            let angle = Double(i) * (.pi / 3.0) + prng.nextDouble(in: -0.35...0.35)
            let speed = CGFloat(prng.nextDouble(in: 24...54))
            let vx = cos(angle) * speed + inward.dx * 22
            let vy = sin(angle) * speed + inward.dy * 22
            particles.append(ParticleState(
                id: nextParticleID,
                kind: i.isMultiple(of: 2) ? .sparkle : .puff,
                position: point,
                velocity: CGVector(dx: vx, dy: vy),
                size: CGFloat(prng.nextDouble(in: 4.5...8.0)),
                age: 0,
                lifetime: prng.nextDouble(in: 0.36...0.56),
                rotation: prng.nextDouble(in: 0...3.14)
            ))
        }
    }

    private mutating func spawnCelebrationParticles(at point: CGPoint, inward: CGVector) {
        for i in 0..<4 {
            nextParticleID &+= 1
            let spread = CGFloat(i - 1) * 14
            particles.append(ParticleState(
                id: nextParticleID,
                kind: i == 0 ? .heart : .sparkle,
                position: CGPoint(x: point.x + inward.dx * 10, y: point.y + inward.dy * 10),
                velocity: CGVector(dx: inward.dx * 32 + spread * 0.4, dy: inward.dy * 32 + 18),
                size: i == 0 ? 9 : 6,
                age: 0,
                lifetime: 0.62,
                rotation: 0
            ))
        }
    }

    private mutating func spawnAlertParticles(at point: CGPoint) {
        for i in 0..<4 {
            nextParticleID &+= 1
            let angle = Double(i) * (.pi * 0.5)
            particles.append(ParticleState(
                id: nextParticleID,
                kind: i == 0 ? .alertRing : .sparkle,
                position: point,
                velocity: CGVector(dx: cos(angle) * 20, dy: sin(angle) * 20),
                size: i == 0 ? 18 : 5,
                age: 0,
                lifetime: 0.45,
                rotation: 0
            ))
        }
    }

    private mutating func spawnFoodBurstParticles(at point: CGPoint, kind: WormParticleKind, count: Int) {
        for i in 0..<count {
            nextParticleID &+= 1
            let angle = (Double(i) / Double(max(1, count))) * (.pi * 2.0) + prng.nextDouble(in: -0.2...0.2)
            let speed = CGFloat(prng.nextDouble(in: 22...52))
            particles.append(ParticleState(
                id: nextParticleID,
                kind: kind,
                position: point,
                velocity: CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed),
                size: CGFloat(prng.nextDouble(in: 4.5...7.5)),
                age: 0,
                lifetime: prng.nextDouble(in: 0.34...0.52),
                rotation: angle
            ))
        }
    }

    private func currentSegmentCount() -> Int {
        min(12, max(4, 4 + swallowedApps.count + gameGrowthCount))
    }

    private func computeSegmentPoses(track: CapsulePerimeterTrack, baseRadius: CGFloat) -> [WormSegmentPose] {
        let count = currentSegmentCount()
        let baseGap = baseRadius * 1.18
        var distances = Array(repeating: headS, count: count)

        for i in 1..<count {
            let wave = sin(gaitPhase - Double(i) * 0.85)
            let gap = baseGap * CGFloat(1.0 - 0.28 * wave)
            distances[i] = track.normalizeDistance(distances[i - 1] - direction * gap)
        }

        // Map swallowed apps onto nearest body segments [1...(count - 1)]
        var bellyAssignments: [Int: (SwallowedApp, CGFloat)] = [:]
        if count > 1 {
            for swallowed in swallowedApps {
                let floatSeg = 1.0 + swallowed.bellyProgress * Double(max(1, count - 2))
                let segIdx = min(count - 1, max(1, Int(floatSeg.rounded())))
                let distFromCenter = abs(floatSeg - Double(segIdx))
                let bulge = CGFloat(max(0.35, 1.0 - distFromCenter * 0.6))
                if bellyAssignments[segIdx] == nil {
                    bellyAssignments[segIdx] = (swallowed, bulge)
                }
            }
        }

        var poses: [WormSegmentPose] = []
        poses.reserveCapacity(count)

        for i in 0..<count {
            let sample = track.sample(at: distances[i])
            let archWave = max(0.0, sin(gaitPhase - Double(i) * 0.85))
            let archFactor: CGFloat = (i == 0 || i == count - 1) ? 0.15 : 1.0
            let archLift = CGFloat(archWave) * 5.2 * archFactor

            let taper: CGFloat
            if i == 0 {
                taper = 1.10
            } else if i == count - 1 {
                taper = 0.80
            } else {
                taper = 0.96
            }

            let belly = bellyAssignments[i]
            let bulgeFactor = 1.0 + (belly?.1 ?? 0) * 0.42
            let radius = baseRadius * taper * bulgeFactor

            let center = CGPoint(
                x: sample.point.x + sample.inwardNormal.dx * (archLift + (belly?.1 ?? 0) * 2.0),
                y: sample.point.y + sample.inwardNormal.dy * (archLift + (belly?.1 ?? 0) * 2.0)
            )
            let directedTangent = CGVector(dx: sample.tangent.dx * direction, dy: sample.tangent.dy * direction)

            poses.append(WormSegmentPose(
                index: i,
                center: center,
                radius: radius,
                tangent: directedTangent,
                inwardNormal: sample.inwardNormal,
                edge: sample.edge,
                legPhase: CGFloat(sin(gaitPhase - Double(i) * 1.15)),
                bellyPinID: belly?.0.id,
                bellyBundleID: belly?.0.bundleID,
                bellyBulge: belly?.1 ?? 0
            ))
        }

        return poses
    }

    private func buildRenderFrame(
        track: CapsulePerimeterTrack,
        targets: [WormAppTarget],
        input: WormStepInput,
        settledAnchor: CapsuleDockAnchor?
    ) -> CapsuleWormRenderFrame {
        let isActive = phase != .resting || !poppingFlights.isEmpty || !particles.isEmpty
        let poses = computeSegmentPoses(track: track, baseRadius: input.baseBodyRadius)
        let headPose = poses.first
        let headSample = track.sample(at: headS)
        let headPoint = headPose?.center ?? headSample.point

        // Mouth opening animation during chomp
        let mouthOpen: CGFloat
        if let chomp = chompState {
            let p = min(max(chomp.elapsed / max(0.01, chomp.duration), 0), 1)
            mouthOpen = CGFloat(sin(p * .pi))
        } else {
            mouthOpen = 0
        }

        // Gaze vector toward active target, pointer, or travel direction
        let gazeVector: CGSize
        if let chomp = chompState {
            let dx = chomp.homeRect.midX - headPoint.x
            let dy = chomp.homeRect.midY - headPoint.y
            let d = max(1, hypot(dx, dy))
            gazeVector = CGSize(width: dx / d, height: dy / d)
        } else if let target = resolvedHuntTarget(in: targets) {
            let dx = target.screenRect.midX - headPoint.x
            let dy = target.screenRect.midY - headPoint.y
            let d = max(1, hypot(dx, dy))
            gazeVector = CGSize(width: dx / d, height: dy / d)
        } else if let ptr = input.pointerScreenPoint, hypot(ptr.x - headPoint.x, ptr.y - headPoint.y) <= 180 {
            let dx = ptr.x - headPoint.x
            let dy = ptr.y - headPoint.y
            let d = max(1, hypot(dx, dy))
            gazeVector = CGSize(width: dx / d, height: dy / d)
        } else {
            gazeVector = CGSize(
                width: headSample.tangent.dx * direction * 0.75,
                height: headSample.tangent.dy * direction * 0.75
            )
        }

        // Build app reactions
        var reactions: [UUID: WormAppReaction] = [:]
        for swallowed in swallowedApps {
            reactions[swallowed.id] = .insideBelly
        }
        if let chomp = chompState {
            let p = min(max(chomp.elapsed / max(0.01, chomp.duration), 0), 1)
            reactions[chomp.targetID] = .beingEaten(progress: p, mouthPoint: headPoint)
        }

        var poppingIcons: [WormPoppingIcon] = []
        for flight in poppingFlights {
            let t = min(max(flight.elapsed / max(0.01, flight.duration), 0), 1)
            let omt = 1.0 - t
            let pt = CGPoint(
                x: omt * omt * flight.startPoint.x + 2 * omt * t * flight.controlPoint.x + t * t * flight.targetPoint.x,
                y: omt * omt * flight.startPoint.y + 2 * omt * t * flight.controlPoint.y + t * t * flight.targetPoint.y
            )
            let scale: CGFloat
            if t < 0.72 {
                scale = CGFloat(0.55 + (t / 0.72) * 0.60)
            } else {
                let u = (t - 0.72) / 0.28
                scale = CGFloat(1.15 - 0.15 * sin(u * .pi * 0.5))
            }
            poppingIcons.append(WormPoppingIcon(
                id: flight.id,
                bundleID: flight.bundleID,
                currentPoint: pt,
                progress: t,
                scale: scale,
                rotationDegrees: (1.0 - t) * 18.0 * Double(direction)
            ))
            reactions[flight.id] = .poppingOut(progress: t, from: flight.startPoint, to: flight.targetPoint)
        }

        if !input.isPointerHoveringRack && (phase == .stalking || phase == .crawling || phase == .digesting) && config.eatWatchedAppsEnabled {
            for target in targets where reactions[target.id] == nil {
                let targetCenter = CGPoint(x: target.screenRect.midX, y: target.screenRect.midY)
                let dist = hypot(targetCenter.x - headPoint.x, targetCenter.y - headPoint.y)
                if dist < 64 {
                    let intensity = min(1.0, max(0.0, Double((64 - dist) / 64)))
                    reactions[target.id] = .approaching(intensity: intensity)
                }
            }
        }

        let renderedParticles = particles.map { p in
            let progress = min(max(p.age / max(0.01, p.lifetime), 0), 1)
            return WormParticle(
                id: p.id,
                kind: p.kind,
                position: p.position,
                size: p.size * CGFloat(1.0 - progress * 0.35),
                opacity: max(0, 1.0 - progress),
                rotation: p.rotation
            )
        }

        // Compute tight bounding boxes (never full-screen!)
        var hitRect = CGRect.null
        for pose in poses {
            let r = pose.radius + 6
            hitRect = hitRect.union(CGRect(x: pose.center.x - r, y: pose.center.y - r, width: r * 2, height: r * 2))
        }
        if hitRect.isNull {
            hitRect = CGRect(x: headPoint.x - 16, y: headPoint.y - 16, width: 32, height: 32)
        }

        var panelRect = hitRect.insetBy(dx: -24, dy: -24)
        for icon in poppingIcons {
            panelRect = panelRect.union(CGRect(x: icon.currentPoint.x - 20, y: icon.currentPoint.y - 20, width: 40, height: 40))
        }
        for pt in renderedParticles {
            panelRect = panelRect.union(CGRect(x: pt.position.x - 14, y: pt.position.y - 14, width: 28, height: 28))
        }

        var miniGameSnap: WormMiniGameSnapshot?
        if isSnakeGameActive {
            let foodItems = foods.map { f -> WormFoodItem in
                let sample = track.sample(at: f.trackS)
                return WormFoodItem(
                    id: f.id,
                    kind: f.kind,
                    trackS: f.trackS,
                    screenPoint: sample.point,
                    inwardNormal: sample.inwardNormal,
                    pulsePhase: f.pulsePhase
                )
            }
            let hudSize = CGSize(width: 96, height: 26)
            let hudCenter = CGPoint(
                x: headPoint.x + headSample.inwardNormal.dx * 34,
                y: headPoint.y + headSample.inwardNormal.dy * 26
            )
            let hudRect = CGRect(
                x: min(max(hudCenter.x - hudSize.width * 0.5, track.visibleFrame.minX + 6), track.visibleFrame.maxX - hudSize.width - 6),
                y: min(max(hudCenter.y - hudSize.height * 0.5, track.visibleFrame.minY + 6), track.visibleFrame.maxY - hudSize.height - 6),
                width: hudSize.width,
                height: hudSize.height
            )
            panelRect = panelRect.union(hudRect.insetBy(dx: -6, dy: -6))
            miniGameSnap = WormMiniGameSnapshot(
                score: score,
                highScore: config.miniGameHighScore,
                combo: combo,
                growthCount: gameGrowthCount,
                foods: foodItems,
                superFruitPinID: superFruitPinID,
                hudScreenFrame: hudRect
            )
        }

        let clampedPanel = panelRect.intersection(track.visibleFrame)
        let safePanelFrame = clampedPanel.isEmpty ? hitRect : clampedPanel

        let mood: WormMood = {
            if input.isPointerHoveringWorm && phase != .alertDash { return .pausedHover }
            switch phase {
            case .resting: return .idle
            case .peeking: return .peeking
            case .crawling: return .crawling
            case .stalking: return .stalking
            case .chomping: return .chomping
            case .digesting: return .digesting
            case .pooping, .happyWiggle: return .happy
            case .alertDash: return .alertDash
            case .snakeGame: return .crawling
            case .stunned: return .stunned
            }
        }()

        let highFPS = chompState != nil || !poppingFlights.isEmpty || !particles.isEmpty
            || phase == .alertDash || phase == .pooping || phase == .happyWiggle || isSnakeGameActive

        return CapsuleWormRenderFrame(
            phase: phase,
            mood: mood,
            isActive: isActive,
            isSnakeGame: isSnakeGameActive,
            headS: headS,
            direction: direction,
            headEdge: headSample.edge,
            headPoint: headPoint,
            gazeVector: gazeVector,
            mouthOpen: mouthOpen,
            segments: poses,
            poppingIcons: poppingIcons,
            particles: renderedParticles,
            appReactions: reactions,
            miniGame: miniGameSnap,
            wormHitRect: hitRect,
            panelScreenFrame: safePanelFrame,
            needsHighFrameRate: highFPS,
            settledAnchor: settledAnchor
        )
    }
}
