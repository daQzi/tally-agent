import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Capsule Perimeter Track & Catbug-Snake Engine")
struct CapsuleWormEngineTests {
    private let mainVisible = CGRect(x: 0, y: 74, width: 1512, height: 870)

    @Test("Three-edge arch and four-edge loop tracks preserve inward normals, corners, and negative display coordinates")
    func trackGeometryAndMultiDisplay() {
        let arch = CapsulePerimeterTrack(visibleFrame: mainVisible, mode: .threeEdgeArch)
        #expect(!arch.isClosedLoop)
        #expect(arch.totalLength > mainVisible.width)

        let leftSample = arch.sample(at: arch.distance(for: CapsuleDockAnchor(edge: .left, ratio: 0.4)))
        #expect(leftSample.edge == .left)
        #expect(leftSample.inwardNormal.dx > 0.9)

        let topSample = arch.sample(at: arch.distance(for: CapsuleDockAnchor(edge: .top, ratio: 0.5)))
        #expect(topSample.edge == .top)
        #expect(topSample.inwardNormal.dy < -0.9)

        let rightSample = arch.sample(at: arch.distance(for: CapsuleDockAnchor(edge: .right, ratio: 0.4)))
        #expect(rightSample.edge == .right)
        #expect(rightSample.inwardNormal.dx < -0.9)

        let loop = CapsulePerimeterTrack(visibleFrame: mainVisible, mode: .fourEdgeLoop)
        #expect(loop.isClosedLoop)
        #expect(loop.totalLength > arch.totalLength)
        let wrapped = loop.sample(at: loop.totalLength + 25)
        let direct = loop.sample(at: 25)
        #expect(abs(wrapped.point.x - direct.point.x) < 0.01)
        #expect(abs(wrapped.point.y - direct.point.y) < 0.01)

        // Secondary monitor with negative origin
        let secondary = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let secTrack = CapsulePerimeterTrack(visibleFrame: secondary, mode: .threeEdgeArch)
        for edge in [CapsuleDockEdge.left, .top, .right] {
            let anchor = CapsuleDockAnchor(edge: edge, ratio: 0.35, displayID: 2)
            let s = secTrack.distance(for: anchor)
            let roundTrip = secTrack.anchor(for: s, displayID: 2)
            #expect(roundTrip.edge == edge)
            #expect(abs(roundTrip.ratio - 0.35) < 0.05)
            #expect(secondary.contains(secTrack.sample(at: s).point))
        }
    }

    @Test("PersistedAppState defaults capsule worm patrol ON with three-edge arch and decodes legacy JSON safely")
    func configDefaultsAndBackwardCompatDecoding() throws {
        let fresh = PersistedAppState()
        #expect(fresh.studioCapsuleWormConfig.patrolPace == .calm)
        #expect(fresh.studioCapsuleWormConfig.trackMode == .threeEdgeArch)
        #expect(fresh.studioCapsuleWormConfig.eatWatchedAppsEnabled == true)
        #expect(fresh.studioCapsuleWormConfig.alertDashEnabled == true)

        let legacyJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: legacyJSON)
        #expect(decoded.studioCapsuleWormConfig.patrolPace == .calm)
        #expect(decoded.studioCapsuleWormConfig.trackMode == .threeEdgeArch)
        #expect(decoded.studioCapsuleWormConfig.eatWatchedAppsEnabled == true)
    }

    @Test("Catbug worm crawls along perimeter with tight bounding panel and sequentially eats and pops watched apps")
    func eatDigestAndPopOutLifecycle() {
        let track = CapsulePerimeterTrack(visibleFrame: mainVisible, mode: .threeEdgeArch)
        var engine = CapsuleWormEngine(config: CapsuleWormConfig(patrolPace: .playful), seed: 42)
        let startAnchor = CapsuleDockAnchor(edge: .right, ratio: 0.65)
        engine.syncRestAnchor(startAnchor, track: track)

        // Three stacked watched apps on the right edge above the capsule (matching user's layout)
        let app1 = WormAppTarget(id: UUID(), bundleID: "com.tencent.xinWeChat", title: "WeChat",
                                 screenRect: CGRect(x: mainVisible.maxX - 44, y: mainVisible.maxY - 240, width: 42, height: 42))
        let app2 = WormAppTarget(id: UUID(), bundleID: "com.openai.chat", title: "ChatGPT",
                                 screenRect: CGRect(x: mainVisible.maxX - 44, y: mainVisible.maxY - 290, width: 42, height: 42))
        let app3 = WormAppTarget(id: UUID(), bundleID: "com.google.antigravity", title: "Antigravity",
                                 screenRect: CGRect(x: mainVisible.maxX - 44, y: mainVisible.maxY - 340, width: 42, height: 42))
        let targets = [app1, app2, app3]

        engine.triggerPatrolOrEatRound(track: track, targets: targets, preferEating: true)

        var sawStalkingOrChomp = false
        var sawInsideBelly = false
        var sawBellyBulgeSegment = false
        var sawPoppingOut = false
        var maxPanelWidth: CGFloat = 0
        var maxPanelHeight: CGFloat = 0

        for _ in 0..<240 {
            let frame = engine.step(dt: 1.0 / 30.0, track: track, targets: targets, input: WormStepInput())
            maxPanelWidth = max(maxPanelWidth, frame.panelScreenFrame.width)
            maxPanelHeight = max(maxPanelHeight, frame.panelScreenFrame.height)

            if frame.phase == .stalking || frame.phase == .chomping {
                sawStalkingOrChomp = true
            }
            if frame.appReactions.values.contains(.insideBelly) {
                sawInsideBelly = true
            }
            if frame.segments.contains(where: { $0.bellyBulge > 0.2 && $0.bellyPinID != nil }) {
                sawBellyBulgeSegment = true
            }
            if frame.appReactions.values.contains(where: {
                if case .poppingOut = $0 { return true }
                return false
            }) {
                sawPoppingOut = true
            }
            if !frame.isActive && sawPoppingOut {
                break
            }
        }

        #expect(sawStalkingOrChomp)
        #expect(sawInsideBelly)
        #expect(sawBellyBulgeSegment)
        #expect(sawPoppingOut)
        #expect(engine.config.lifetimeEatenCount >= 1)
        // Panel must stay a tight bounding box, never full-screen
        #expect(maxPanelWidth < 360)
        #expect(maxPanelHeight < 360)
    }

    @Test("Hovering rack, immediate eject, hovering worm, and alert dash keep user control 100% responsive")
    func safetyInterruptsAndAlertDash() {
        let track = CapsulePerimeterTrack(visibleFrame: mainVisible, mode: .threeEdgeArch)
        var engine = CapsuleWormEngine(config: CapsuleWormConfig(patrolPace: .calm), seed: 99)
        engine.syncRestAnchor(CapsuleDockAnchor(edge: .right, ratio: 0.55), track: track)

        let target = WormAppTarget(
            id: UUID(),
            bundleID: "com.tencent.xinWeChat",
            title: "WeChat",
            screenRect: CGRect(x: mainVisible.maxX - 44, y: mainVisible.maxY - 300, width: 42, height: 42)
        )
        engine.triggerPatrolOrEatRound(track: track, targets: [target], preferEating: true)

        // Advance until swallowed into belly
        for _ in 0..<140 {
            _ = engine.step(dt: 1.0 / 30.0, track: track, targets: [target], input: WormStepInput())
            if engine.swallowedAppCount > 0 { break }
        }
        #expect(engine.swallowedAppCount == 1)

        // Hovering worm pauses locomotion cleanly
        let beforeS = engine.headS
        let pausedFrame = engine.step(
            dt: 1.0 / 30.0,
            track: track,
            targets: [target],
            input: WormStepInput(isPointerHoveringWorm: true)
        )
        #expect(pausedFrame.mood == .pausedHover)
        #expect(abs(engine.headS - beforeS) < 0.001)

        // Hovering the clothesline rack immediately ejects swallowed apps
        let ejectedFrame = engine.step(
            dt: 1.0 / 30.0,
            track: track,
            targets: [target],
            input: WormStepInput(isPointerHoveringRack: true)
        )
        #expect(engine.swallowedAppCount == 0)
        #expect(ejectedFrame.appReactions.isEmpty)

        // Alert dash ejects any swallowed apps and speeds toward alerting app
        engine.triggerAlertDash(targetPinID: target.id, track: track, targets: [target])
        #expect(engine.phase == .alertDash)
        var settled: CapsuleDockAnchor?
        for _ in 0..<60 {
            let f = engine.step(dt: 1.0 / 60.0, track: track, targets: [target], input: WormStepInput())
            if let a = f.settledAnchor { settled = a }
        }
        #expect(settled != nil)
        #expect(engine.phase == .resting)
    }

    @Test("Edge Snake mini-game spawns perimeter foods, scores points, grows body, and cleans up on stop")
    func snakeMiniGameFlow() {
        let track = CapsulePerimeterTrack(visibleFrame: mainVisible, mode: .fourEdgeLoop)
        var engine = CapsuleWormEngine(config: CapsuleWormConfig(patrolPace: .calm, trackMode: .fourEdgeLoop), seed: 7)
        let target = WormAppTarget(
            id: UUID(),
            bundleID: "com.openai.chat",
            title: "ChatGPT",
            screenRect: CGRect(x: mainVisible.maxX - 44, y: mainVisible.maxY - 260, width: 42, height: 42)
        )

        engine.startSnakeGame(track: track, targets: [target])
        #expect(engine.isSnakeGameActive)

        var firstFrame = engine.step(dt: 0.016, track: track, targets: [target], input: WormStepInput())
        #expect(firstFrame.miniGame?.foods.count == 2)
        let initialSegments = firstFrame.segments.count

        // Steer pointer near first food to guide worm directly into eating it
        var scored = false
        for _ in 0..<240 {
            let foodPt = firstFrame.miniGame?.foods.first?.screenPoint
            firstFrame = engine.step(
                dt: 1.0 / 60.0,
                track: track,
                targets: [target],
                input: WormStepInput(pointerScreenPoint: foodPt, isTurboPressed: true)
            )
            if (firstFrame.miniGame?.score ?? 0) > 0 {
                scored = true
                break
            }
        }
        #expect(scored)
        #expect(engine.config.miniGameHighScore > 0)
        #expect(firstFrame.segments.count > initialSegments)

        engine.stopSnakeGame(track: track, displayID: 1, allowFreeFloat: false)
        #expect(!engine.isSnakeGameActive)
        let stoppedFrame = engine.step(dt: 0.016, track: track, targets: [target], input: WormStepInput())
        #expect(stoppedFrame.miniGame == nil)
        #expect(stoppedFrame.settledAnchor != nil)
    }
}
