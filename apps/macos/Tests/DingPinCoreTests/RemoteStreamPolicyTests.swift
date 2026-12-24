import DingPinCore
import Dispatch
import Foundation
import Testing

@Suite("Remote Stream Policy & Hysteresis")
struct RemoteStreamPolicyTests {
    @Test("A stuck popover encoder cannot block the next window layout or publish late frames")
    func retiredCaptureDoesNotBlockLayout() {
        let encoder = DispatchQueue(label: "test.popover.encoder")
        let unblock = DispatchSemaphore(value: 0)
        let cleaned = DispatchSemaphore(value: 0)
        let returned = DispatchSemaphore(value: 0)
        encoder.async { _ = unblock.wait(timeout: .now() + 5) }

        var old = RemoteCaptureState()
        #expect(old.activate() == true)
        old.retire()
        DispatchQueue.global().async { [old] in
            old.finishEncoding(on: encoder) { cleaned.signal() }
            returned.signal()
        }
        let ready = returned.wait(timeout: .now() + 1)
        #expect(ready == .success)
        #expect(cleaned.wait(timeout: .now()) == .timedOut)
        #expect(old.markSent() == false)
        unblock.signal()
        #expect(cleaned.wait(timeout: .now() + 2) == .success)
    }

    @Test("A reusable capture drains the previous encoder before starting again")
    func reusableCaptureWaitsForCleanup() {
        let encoder = DispatchQueue(label: "test.window.encoder")
        let cleaned = DispatchSemaphore(value: 0)
        RemoteCaptureState().finishEncoding(on: encoder) { cleaned.signal() }
        #expect(cleaned.wait(timeout: .now()) == .success)
    }

    @Test("Explicit 60 fps requests respect the preset cap and preserve automatic defaults")
    func mobileCaptureTargets() {
        #expect(StreamQualityMode.high.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.high.targetFPS(requestedFPS: 120) == 120)
        #expect(StreamQualityMode.locked.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.high.targetFPS(requestedFPS: 30) == 30)
        #expect(StreamQualityMode.locked.targetFPS(requestedFPS: 120) == 60)
        #expect(StreamQualityMode.auto.targetFPS(requestedFPS: 0) == 60)
        #expect(StreamQualityMode.auto.targetFPS(requestedFPS: 60) == 60)
        #expect(StreamQualityMode.auto.targetFPS(requestedFPS: 90) == 90)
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

    @Test("Relay RTT profile keeps 1920 clarity up to 250ms and uses 22ms hysteresis around severe step boundaries")
    func relayHysteresis() {
        let fastPro = RelayRTTProfile.resolve(32)
        #expect(fastPro.maxLongEdge == 1920)
        #expect(fastPro.maxFPS == 60)
        #expect(fastPro.maxAutoBitrate == 5_500_000)

        let midPro = RelayRTTProfile.resolve(80)
        #expect(midPro.maxLongEdge == 1920)
        #expect(midPro.maxFPS == 45)
        #expect(midPro.maxAutoBitrate == 4_000_000)

        let elevated = RelayRTTProfile.resolve(185, previous: midPro)
        #expect(elevated.maxLongEdge == 1920)
        #expect(elevated.maxFPS == 30)
        #expect(elevated.maxAutoBitrate == 2_600_000)

        // Only severe RTT (>= 280ms) drops encode resolution to 1600
        let severe = RelayRTTProfile.resolve(290, previous: elevated)
        #expect(severe.maxLongEdge == 1600)
        #expect(severe.maxFPS == 18)
        #expect(severe.maxAutoBitrate == 1_300_000)

        // Small improvement inside the 22ms hysteresis margin stays in the severe band
        let sticky = RelayRTTProfile.resolve(265, previous: severe)
        #expect(sticky == severe)

        // Larger improvement below 280 - 22 = 258ms steps back to the 200ms 1920/24fps band
        let recovered = RelayRTTProfile.resolve(250, previous: severe)
        #expect(recovered.maxLongEdge == 1920)
        #expect(recovered.maxFPS == 24)
        #expect(recovered.maxAutoBitrate == 1_800_000)
    }

    @Test("Direct RTT profile unlocks 60fps on fast P2P and keeps 12ms hysteresis around recovery thresholds")
    func directHysteresis() {
        let fast = DirectRTTProfile.resolve(28)
        #expect(fast == .fast)
        #expect(fast.maxLongEdge == 2560)
        #expect(fast.maxFPS == 60)

        let slow = DirectRTTProfile.resolve(145)
        #expect(slow == .slow)
        #expect(slow.maxLongEdge == 1280)
        #expect(slow.maxFPS == 24)

        #expect(DirectRTTProfile.resolve(130, previous: slow) == .slow)
        let relaxed = DirectRTTProfile.resolve(120, previous: slow)
        #expect(relaxed == .reducedFPS)
        #expect(relaxed.maxLongEdge == 1600)
        #expect(relaxed.maxFPS == 35)
    }

    @Test("CaptureRateControl decays congestion faster and ramps Pro relay quickly")
    func captureRateControl() {
        var relay = CaptureRateControl(isRelay: true)
        #expect(relay.ramp == .initial)
        #expect(relay.nextDelayMs == 400)

        relay.advance()
        #expect(relay.ramp == .intermediate)
        #expect(relay.nextDelayMs == 700)

        relay.recordCongestion()
        #expect(relay.level == 1)
        #expect(relay.ramp == .initial)
        #expect(relay.nextDelayMs == 8_000)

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
        #expect(relay.nextDelayMs == 400)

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

    @Test("Stable FPS mode clamps target FPS (up to 120fps) and long edge across mobile sessions")
    func stableModePolicy() {
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 0) == 60)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 10) == 15)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 30) == 30)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 60) == 60)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 120) == 120)
        #expect(RemoteStreamPolicy.stableTargetFPS(requestedFPS: 240) == 120)

        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 0) == 1920)
        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 320) == 640)
        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 1920) == 1920)
        #expect(RemoteStreamPolicy.stableMaxLongEdge(requestedLongEdge: 4096) == 2560)
    }

    @Test("StillFrameRefiner caps at 6 rounds, converges early under 512 bytes, and rejects stale tokens")
    func stillFrameRefiner() {
        var refiner = StillFrameRefiner()
        let gen1 = refiner.onMotionFrame()

        // 6 full rounds when payload remains >= 512 bytes
        for round in 1...6 {
            let started = refiner.beginRound(generation: gen1, congested: false, paused: false)
            #expect(started)
            let next = refiner.nextDelayAfterEncoded(generation: gen1, payloadBytes: 1024, fps: 30)
            if round < 6 {
                #expect(next == 33)
            } else {
                #expect(next == nil)
            }
        }
        let extraRound = refiner.beginRound(generation: gen1, congested: false, paused: false)
        #expect(!extraRound)

        // Early convergence below 512 bytes
        let gen2 = refiner.onMotionFrame()
        let started2 = refiner.beginRound(generation: gen2, congested: false, paused: false)
        #expect(started2)
        let converged = refiner.nextDelayAfterEncoded(generation: gen2, payloadBytes: 511, fps: 30)
        #expect(converged == nil)
        #expect(!refiner.isActive)

        // New motion / cancel invalidates previous tokens; congestion/pause skips round
        let gen3 = refiner.onMotionFrame()
        let stale = refiner.beginRound(generation: gen2, congested: false, paused: false)
        let congested = refiner.beginRound(generation: gen3, congested: true, paused: false)
        let paused = refiner.beginRound(generation: gen3, congested: false, paused: true)
        #expect(!stale)
        #expect(!congested)
        #expect(!paused)
        refiner.cancel()
        let afterCancel = refiner.beginRound(generation: gen3, congested: false, paused: false)
        #expect(!afterCancel)
    }

    @Test("RemoteInputModifierPolicy strips Fn/NumPad/Help from letters while keeping nav/arrow/F/keypad flags")
    func modifierSanitization() {
        // Letters d (2), e (14), f (3) with Shift (1) + Command (8)
        for keyCode: UInt16 in [2, 3, 14] {
            let flags = RemoteInputModifierPolicy.sanitizedEventFlagsRaw(keyCode: keyCode, modifierMask: 1 | 8)
            #expect((flags & RemoteInputModifierPolicy.maskShift) != 0)
            #expect((flags & RemoteInputModifierPolicy.maskCommand) != 0)
            #expect((flags & RemoteInputModifierPolicy.maskControl) == 0)
            #expect((flags & RemoteInputModifierPolicy.maskAlternate) == 0)
            #expect((flags & RemoteInputModifierPolicy.maskSecondaryFn) == 0)
            #expect((flags & RemoteInputModifierPolicy.maskNumericPad) == 0)
            #expect((flags & RemoteInputModifierPolicy.maskHelp) == 0)
        }

        // Arrow keys preserve Fn + NumericPad
        for arrow: UInt16 in [123, 124, 125, 126] {
            let flags = RemoteInputModifierPolicy.sanitizedEventFlagsRaw(keyCode: arrow, modifierMask: 0)
            #expect(flags == (RemoteInputModifierPolicy.maskSecondaryFn | RemoteInputModifierPolicy.maskNumericPad))
        }

        // Function key F1 (122) & Home (115) preserve Fn only
        for fnKey: UInt16 in [115, 122] {
            let flags = RemoteInputModifierPolicy.sanitizedEventFlagsRaw(keyCode: fnKey, modifierMask: 0)
            #expect(flags == RemoteInputModifierPolicy.maskSecondaryFn)
        }

        // Keypad digit 0 (82) preserves NumericPad only
        let kpFlags = RemoteInputModifierPolicy.sanitizedEventFlagsRaw(keyCode: 82, modifierMask: 0)
        #expect(kpFlags == RemoteInputModifierPolicy.maskNumericPad)
    }

    @Test("ClipboardSyncBarrier returns immediately when idle, waits for overlapping tokens, and times out cleanly")
    func clipboardBarrier() {
        let barrier = ClipboardSyncBarrier()
        #expect(barrier.waitForPending(timeoutMs: 10))

        let t1 = barrier.beginSync()
        let t2 = barrier.beginSync()
        let done = DispatchSemaphore(value: 0)
        final class ResultBox: @unchecked Sendable { var value = false }
        let box = ResultBox()

        DispatchQueue.global().async {
            box.value = barrier.waitForPending(timeoutMs: 500)
            done.signal()
        }

        Thread.sleep(forTimeInterval: 0.03)
        barrier.endSync(t1)
        #expect(done.wait(timeout: .now() + .milliseconds(30)) == .timedOut)
        barrier.endSync(t2)
        #expect(done.wait(timeout: .now() + .milliseconds(400)) == .success)
        #expect(box.value)

        let leaked = barrier.beginSync()
        #expect(!barrier.waitForPending(timeoutMs: 30))
        barrier.endSync(leaked)
        #expect(barrier.waitForPending(timeoutMs: 10))
    }
}
