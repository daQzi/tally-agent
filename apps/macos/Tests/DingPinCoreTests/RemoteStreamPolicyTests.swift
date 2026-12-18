import DingPinCore
import Testing

@Suite("Remote Stream Policy & Hysteresis")
struct RemoteStreamPolicyTests {
    @Test("Explicit 60 fps requests respect the preset cap and preserve automatic defaults")
    func mobileCaptureTargets() {
        #expect(StreamQualityMode.high.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.locked.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.high.targetFPS(requestedFPS: 30) == 30)
        #expect(StreamQualityMode.locked.targetFPS(requestedFPS: 120) == 60)
        #expect(StreamQualityMode.auto.targetFPS(requestedFPS: 0) == 45)
        #expect(StreamQualityMode.auto.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.stable.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.stable.targetFPS(requestedFPS: 30) == 30)
        #expect(StreamQualityMode.balanced.targetFPS(requestedFPS: 60) == 45)
        #expect(StreamQualityMode.smooth.targetFPS(requestedFPS: 60) == 30)
        #expect(StreamQualityMode.low.targetFPS(requestedFPS: 60) == 24)
    }

    @Test("A stalled encoder catches up in one callback, keeping the last change before idle")
    func scrollBurst() {
        let inbox = RemoteCaptureInbox<Int>()
        var callbacks = 0
        for frame in 1...60 {
            if inbox.offer(frame, isIdle: frame > 57) { callbacks += 1 }
        }
        #expect(callbacks == 1)
        #expect(inbox.take() == 57)
        #expect(inbox.offer(61, isIdle: true))
        #expect(!inbox.offer(62, isIdle: false))
        #expect(inbox.take() == 62)
        #expect(inbox.offer(63, isIdle: false))
        inbox.close()
        #expect(!inbox.offer(64, isIdle: false))
        #expect(inbox.take() == nil)
    }

    @Test("Relay RTT profile keeps 12ms hysteresis around step boundaries")
    func relayHysteresis() {
        let initial = RelayRTTProfile.resolve(155)
        #expect(initial.maxLongEdge == 1920)
        #expect(initial.maxFPS == 24)
        #expect(initial.maxAutoBitrate == 3_200_000)

        let elevated = RelayRTTProfile.resolve(185, previous: initial)
        #expect(elevated.maxLongEdge == 1600)
        #expect(elevated.maxFPS == 20)
        #expect(elevated.maxAutoBitrate == 1_800_000)

        // Small improvement inside the 12ms margin stays in the safer 180ms band
        let sticky = RelayRTTProfile.resolve(170, previous: elevated)
        #expect(sticky == elevated)

        // Larger improvement below 180 - 12 = 168ms steps back to 160ms/1920
        let recovered = RelayRTTProfile.resolve(167, previous: elevated)
        #expect(recovered.maxLongEdge == 1920)
        #expect(recovered.maxAutoBitrate == 1_800_000)
    }

    @Test("Direct RTT profile keeps 12ms hysteresis around recovery thresholds")
    func directHysteresis() {
        let slow = DirectRTTProfile.resolve(145)
        #expect(slow == .slow)
        #expect(slow.maxLongEdge == 1280)
        #expect(slow.maxFPS == 30)

        #expect(DirectRTTProfile.resolve(130, previous: slow) == .slow)
        let relaxed = DirectRTTProfile.resolve(125, previous: slow)
        #expect(relaxed == .reducedFPS)
        #expect(relaxed.maxLongEdge == 1600)
        #expect(relaxed.maxFPS == 30)
    }

    @Test("CaptureRateControl decays congestion step-by-step and resets relay ramp on pressure")
    func captureRateControl() {
        var relay = CaptureRateControl(isRelay: true)
        #expect(relay.ramp == .initial)
        #expect(relay.nextDelayMs == 800)

        relay.advance()
        #expect(relay.ramp == .intermediate)
        #expect(relay.nextDelayMs == 1400)

        relay.recordCongestion()
        #expect(relay.level == 1)
        #expect(relay.ramp == .initial)
        #expect(relay.nextDelayMs == 10_000)

        relay.recordCongestion()
        relay.recordCongestion()
        relay.recordCongestion()
        #expect(relay.level == 3)

        relay.advance()
        #expect(relay.level == 2)
        relay.advance()
        #expect(relay.level == 1)
        relay.advance()
        #expect(relay.level == 0)
        #expect(relay.nextDelayMs == 800)

        relay.advance()
        relay.advance()
        #expect(relay.ramp == nil)
        #expect(relay.nextDelayMs == nil)
    }

    @Test("WANKeyframePolicy bounds duplicate recovery windows by RTT")
    func keyframePolicy() {
        var policy = WANKeyframePolicy()
        #expect(policy.wait(at: 10.0, rttMs: 100) == 0)

        policy.submitted(at: 10.0)
        // rtt 100ms -> 0.4s minimum bound
        #expect(abs(policy.wait(at: 10.1, rttMs: 100) - 0.3) < 0.001)
        // rtt 1500ms -> 0.9s ceiling
        #expect(abs(policy.wait(at: 10.1, rttMs: 1500) - 0.8) < 0.001)
        #expect(policy.wait(at: 11.0, rttMs: 1500) == 0)
    }

    @Test("Locked Original trades cadence down to 1 fps before losing pixels")
    func lockedOriginalCadence() {
        let pixels1080p = 1920 * 1080
        // 3.2 Mbps easily sustains full 24 fps
        #expect(RemoteStreamPolicy.lockedOriginalFPS(baseFPS: 24, bitrateBps: 3_200_000, encodedPixels: pixels1080p) == 19)
        // Severe 350 kbps link drops cadence to ~2 fps without changing spatial resolution
        #expect(RemoteStreamPolicy.lockedOriginalFPS(baseFPS: 24, bitrateBps: 350_000, encodedPixels: pixels1080p) == 2)
        // Tiny throughput still clamps cleanly to 1 fps
        #expect(RemoteStreamPolicy.lockedOriginalFPS(baseFPS: 24, bitrateBps: 10_000, encodedPixels: pixels1080p) == 1)
    }

    @Test("Stable FPS mode clamps target FPS and long edge across mobile sessions")
    func stableModePolicy() {
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 0) == 30)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 10) == 15)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 30) == 30)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 60) == 60)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 120) == 60)

        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 0) == 1920)
        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 320) == 640)
        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 1920) == 1920)
        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 4096) == 2560)
    }
}
