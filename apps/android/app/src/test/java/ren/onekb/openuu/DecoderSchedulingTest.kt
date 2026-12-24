package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DecoderSchedulingTest {
    @Test
    fun backloggedOutputsReleaseOldSlotsAndNeverCrossAReset() {
        val slot = LatestDecodedOutput()
        assertEquals(-1, slot.offer(4))
        assertEquals(4, slot.offer(7))
        assertEquals(7, slot.offer(1))
        val shown = mutableListOf<Pair<Int, Boolean>>()
        slot.drain { id, catchUp -> shown.add(id to catchUp) }
        slot.offer(3)
        slot.reset()
        slot.drain { id, catchUp -> shown.add(id to catchUp) }
        assertEquals(listOf(1 to true), shown)
    }

    @Test
    fun countsOnlyDistinctRenderedPicturesAndIgnoresIdleGaps() {
        val window = RenderWindow()
        for (i in 1L..31L) {
            window.record(i * 16_666_667L)
            window.record(i * 16_666_667L)
        }
        assertEquals(60, window.fps)
        window.record(2_000_000_000L)
        assertEquals(0, window.fps)
        assertEquals(0, window.worstGapMs)
    }

    @Test
    fun backgroundResumeNeedsExactWindowOrExplicitDesktop() {
        assertFalse(RemoteWindowTarget("", 7).canResume())
        assertFalse(RemoteWindowTarget("app", 0).canResume())
        assertFalse(RemoteWindowTarget(OpenUUConstants.FULL_DESKTOP_BUNDLE_ID, 7).canResume())
        assertTrue(RemoteWindowTarget("app", 7).canResume())
        assertTrue(RemoteWindowTarget(OpenUUConstants.FULL_DESKTOP_BUNDLE_ID, OpenUUConstants.FULL_DESKTOP_WINDOW_ID).canResume())
    }

    @Test
    fun resetIsolatesBufferedWorkFromPreviousStreamAndReturnsNewGeneration() {
        val queued = ArrayList<Runnable>()
        val delivered = ArrayList<String>()
        var losses = 0
        var lastClearedGen = -1L
        val inbox = DecoderInbox<String>(
            capacity = MAX_PENDING_QUEUE_FRAMES,
            post = { action -> queued.add(Runnable { action() }) },
            onLoss = { losses++ },
            consume = { delivered.add(it) }
        )

        inbox.submit("old-0", keyframe = true)
        inbox.submit("old-1", keyframe = false)
        assertEquals(1, queued.size)

        val gen1 = inbox.reset { lastClearedGen = it }
        assertTrue(gen1 > 0L)
        inbox.submit("new-0", keyframe = true)

        queued.removeAt(0).run() // stale drain must exit cleanly
        assertTrue(delivered.isEmpty())
        assertEquals(0, losses)

        while (queued.isNotEmpty()) {
            queued.removeAt(0).run()
        }
        assertEquals(gen1, lastClearedGen)
        assertEquals(listOf("new-0"), delivered)
        assertTrue(inbox.isEmpty())
    }

    @Test
    fun queueOverflowDropsBacklogAndRequestsResyncUnlessKeyframeReplacesIt() {
        val queued = ArrayList<Runnable>()
        val delivered = ArrayList<String>()
        var losses = 0
        val inbox = DecoderInbox<String>(
            capacity = 3,
            post = { action -> queued.add(Runnable { action() }) },
            onLoss = { losses++ },
            consume = { delivered.add(it) }
        )

        inbox.submit("idr-1", keyframe = true)
        inbox.submit("p-1", keyframe = false)
        inbox.submit("p-2", keyframe = false)
        inbox.submit("p-3", keyframe = false) // triggers capacity overflow & loss flag
        while (queued.isNotEmpty()) queued.removeAt(0).run()
        assertEquals(1, losses)
        assertEquals(listOf("p-3"), delivered)

        delivered.clear()
        inbox.submit("p-4", keyframe = false)
        inbox.submit("p-5", keyframe = false)
        inbox.submit("idr-2", keyframe = true) // keyframe clears cleanly without loss
        while (queued.isNotEmpty()) queued.removeAt(0).run()
        assertEquals(1, losses)
        assertEquals(listOf("idr-2"), delivered)
    }

    @Test
    fun decoderRecoveryThrottlesRetriesAndCancelsPendingRetryOnIdr() {
        var now = 1000L
        var requests = 0
        var scheduledDelay = -1L
        var cancels = 0
        val recovery = DecoderRecovery(
            nowMs = { now },
            request = { requests++ },
            schedule = { scheduledDelay = it },
            cancel = { cancels++ }
        )

        assertTrue(recovery.canQueue(true))
        assertFalse(recovery.canQueue(false))

        // awaitReference requests immediately and arms a 700ms backup retry
        recovery.awaitReference()
        assertEquals(1, requests)
        assertEquals(700L, scheduledDelay)

        // Receiving a queued IDR unlocks P-frames and cancels the scheduled backup retry
        recovery.onQueued(true)
        assertEquals(1, cancels)
        assertTrue(recovery.canQueue(false))

        // Dropping a frame immediately relocks and throttles within 350ms
        now += 100L
        recovery.onLoss()
        assertFalse(recovery.canQueue(false))
        assertEquals(1, requests)
        assertEquals(250L, scheduledDelay)

        now += 250L
        recovery.onRetry()
        assertEquals(2, requests)
    }

    @Test
    fun outputDrainBumpsSingleIdrAndRequestsKeyframeOnceOnExhaustion() {
        var nextDelay = -1L
        var cancels = 0
        var drains = 0
        var bumps = 0
        var keyframeRequests = 0
        val drain = DecoderOutputDrain(
            schedule = { nextDelay = it },
            cancel = { cancels++ },
            drain = { drains++ },
            bumpIdr = { bumps++ },
            requestKeyframe = { keyframeRequests++ }
        )

        drain.queued(ptsUs = 500L, keyframe = byteArrayOf(0, 0, 0, 1, 0x65))
        assertEquals(2L, nextDelay)

        // Render completes before poll cancels cleanly
        drain.rendered(500L)
        assertEquals(1, cancels)

        // Persistent stall bumps at attempts 1 and 3 and requests keyframe once after attempt 6
        drain.queued(ptsUs = 1000L, keyframe = byteArrayOf(0, 0, 0, 1, 0x65))
        val expectedDelays = listOf(4L, 8L, 16L, 40L, 90L, 120L)
        for (expected in expectedDelays) {
            drain.poll()
            assertEquals(expected, nextDelay)
        }
        assertEquals(2, bumps)
        drain.poll() // exhaustion
        assertEquals(1, keyframeRequests)

        // Another failure before a rendered frame must not trigger a second keyframe storm
        drain.queued(ptsUs = 2000L, keyframe = null)
        repeat(7) { drain.poll() }
        assertEquals(1, keyframeRequests)
        drain.rendered(2000L)
    }

    @Test
    fun lockedOriginalQualityPresetMapsToMode5() {
        assertEquals(5, StreamQualityPreset.LOCKED.modeCode)
        assertEquals(StreamQualityPreset.LOCKED, StreamQualityPreset.fromPref("locked"))
        assertEquals(StreamQualityPreset.LOCKED, StreamQualityPreset.fromModeCode(5))
    }

    @Test
    fun framePacerSpacesBurstsWithoutAccumulatingUnboundedLatency() {
        val pacer = FramePacer()
        pacer.setTargetFps(60f)
        val t0 = 1_000_000_000L
        assertEquals(t0, pacer.nextPresentationTimeNs(t0))

        // Back-to-back burst frames are spaced by minInterval (14.5ms) up to 1.5x lead (~21.75ms)
        val t1 = pacer.nextPresentationTimeNs(t0 + 1_000_000L)
        assertEquals(t0 + 14_500_000L, t1)
        val t2 = pacer.nextPresentationTimeNs(t0 + 2_000_000L)
        assertEquals(t0 + 2_000_000L + 21_750_000L, t2)

        // After idle gap, pacing returns immediately to nowNs with zero added delay
        val tIdle = t0 + 200_000_000L
        assertEquals(tIdle, pacer.nextPresentationTimeNs(tIdle))

        pacer.reset()
        assertEquals(t0, pacer.nextPresentationTimeNs(t0))
        pacer.setTargetFps(120f)
        assertEquals(t0 + 8_333_333L, pacer.nextPresentationTimeNs(t0 + 1_000_000L))
    }

    @Test
    fun annexBScannerHandles3And4ByteStartCodesAndRegionEquals() {
        val h264 = byteArrayOf(
            0, 0, 0, 1, 0x67, 0x42, 0x1E,
            0, 0, 1, 0x68, 0xCE.toByte(),
            0, 0, 0, 1, 0x65, 0x88.toByte(), 0x84.toByte()
        )
        val found = ArrayList<Pair<Int, Int>>()
        val ok = scanAnnexBNalus(h264) { offset, length -> found.add(offset to length) }
        assertTrue(ok)
        assertEquals(listOf(4 to 3, 10 to 2, 16 to 3), found)
        assertTrue(regionEquals(byteArrayOf(0x67, 0x42, 0x1E), h264, 4, 3))
        assertFalse(regionEquals(byteArrayOf(0x67, 0x42, 0x1F), h264, 4, 3))
        assertFalse(regionEquals(byteArrayOf(0x67, 0x42), h264, 4, 3))

        val hevc = byteArrayOf(
            0, 0, 0, 1, 0x40, 0x01,
            0, 0, 0, 1, 0x42, 0x01,
            0, 0, 1, 0x44, 0x01,
            0, 0, 0, 1, 0x26, 0x01
        )
        val hevcTypes = ArrayList<Int>()
        assertTrue(scanAnnexBNalus(hevc) { offset, _ -> hevcTypes.add((hevc[offset].toInt() shr 1) and 0x3F) })
        assertEquals(listOf(32, 33, 34, 19), hevcTypes)
        assertFalse(scanAnnexBNalus(byteArrayOf(1, 2, 3, 4)) { _, _ -> })
    }
}
