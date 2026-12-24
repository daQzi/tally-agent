package ren.onekb.openuu

internal const val MAX_PENDING_QUEUE_FRAMES = 8

/** Bounded display-synced release scheduler to eliminate burst VSync collisions without drifting latency. */
internal class FramePacer {
    private var lastReleaseTargetNs: Long = 0L
    private var minIntervalNs: Long = 14_500_000L

    fun setTargetFps(fps: Float) {
        minIntervalNs = if (fps >= 90f) {
            (1_000_000_000L / fps.toLong()).coerceIn(7_000_000L, 12_000_000L)
        } else {
            14_500_000L
        }
    }

    fun nextPresentationTimeNs(nowNs: Long): Long {
        val target = if (lastReleaseTargetNs <= 0L) {
            nowNs
        } else {
            val nextSlot = lastReleaseTargetNs + minIntervalNs
            val maxLead = nowNs + (minIntervalNs * 3L) / 2L
            when {
                nextSlot <= nowNs -> nowNs
                nextSlot <= maxLead -> nextSlot
                else -> maxLead
            }
        }
        lastReleaseTargetNs = target
        return target
    }

    fun reset() {
        lastReleaseTargetNs = 0L
    }
}

/** Only decoded outputs may replace one another. The codec still consumes every reference. */
internal class LatestDecodedOutput {
    private var index = -1
    private var skipped = false

    fun offer(next: Int): Int {
        val old = index
        index = next
        if (old >= 0) skipped = true
        return old
    }

    inline fun drain(render: (Int, Boolean) -> Unit) {
        if (index < 0) return
        val current = index
        val catchUp = skipped
        reset()
        render(current, catchUp)
    }

    fun reset() { index = -1; skipped = false }
}

/** Display timestamps, not callback arrival times (some codecs batch callbacks). */
internal class RenderWindow {
    private var startNs = 0L
    private var lastNs = 0L
    private var frames = 0
    private var maxGapNs = 0L
    var fps = 0
        private set
    var worstGapMs = 0
        private set

    fun record(nowNs: Long) {
        if (nowNs <= lastNs || nowNs == Long.MAX_VALUE) return
        if (lastNs == 0L || nowNs - lastNs > 1_000_000_000L) {
            reset()
            startNs = nowNs
        } else {
            frames++
            maxGapNs = maxOf(maxGapNs, nowNs - lastNs)
        }
        lastNs = nowNs
        val elapsed = nowNs - startNs
        if (elapsed >= 500_000_000L) {
            fps = ((frames * 1_000_000_000L + elapsed / 2) / elapsed).toInt()
            worstGapMs = (maxGapNs / 1_000_000L).toInt()
            startNs = nowNs
            frames = 0
            maxGapNs = 0
        }
    }

    fun reset() {
        startNs = 0L; lastNs = 0L; frames = 0; maxGapNs = 0L; fps = 0; worstGapMs = 0
    }
}

/** Zero-allocation linear Annex-B NALU scanner supporting 3-byte and 4-byte start codes. */
internal inline fun scanAnnexBNalus(data: ByteArray, onNalu: (offset: Int, length: Int) -> Unit): Boolean {
    val n = data.size
    var i = 0
    var payloadStart = -1
    var found = false
    while (i + 2 < n) {
        if (data[i].toInt() == 0 && data[i + 1].toInt() == 0) {
            val scLen = when {
                data[i + 2].toInt() == 1 -> 3
                i + 3 < n && data[i + 2].toInt() == 0 && data[i + 3].toInt() == 1 -> 4
                else -> 0
            }
            if (scLen != 0) {
                if (payloadStart >= 0 && i > payloadStart) {
                    onNalu(payloadStart, i - payloadStart)
                    found = true
                }
                i += scLen
                payloadStart = i
                continue
            }
        }
        i++
    }
    if (payloadStart >= 0 && n > payloadStart) {
        onNalu(payloadStart, n - payloadStart)
        found = true
    }
    return found
}

internal fun regionEquals(cached: ByteArray?, data: ByteArray, offset: Int, length: Int): Boolean {
    if (cached == null || cached.size != length) return false
    for (idx in 0 until length) {
        if (cached[idx] != data[offset + idx]) return false
    }
    return true
}

/** Queue callbacks run on the decoder handler. Input and reset can arrive on different threads. */
internal class DecoderInbox<T : Any>(
    private val capacity: Int,
    private val post: (() -> Unit) -> Unit,
    private val onLoss: () -> Unit,
    private val consume: (T) -> Unit
) {
    private val packets = ArrayDeque<T>(capacity)
    private var lost = false
    private var draining = false
    private var generation = 0L

    @Synchronized
    fun submit(packet: T, keyframe: Boolean) {
        if (keyframe || packets.size >= capacity) {
            packets.clear()
            lost = !keyframe
        }
        packets.addLast(packet)
        if (draining) return
        draining = true
        val stream = generation
        post { drain(stream) }
    }

    @Synchronized
    fun reset(clearDecoder: (Long) -> Unit): Long {
        // An old handler callback may already be draining. It must not process
        // a new window's IDR just before clearDecoder drops its parameter sets.
        val next = ++generation
        packets.clear()
        lost = false
        draining = false
        post { clearDecoder(next) }
        return next
    }

    @Synchronized
    fun isEmpty(): Boolean = packets.isEmpty()

    private fun drain(stream: Long) {
        while (true) {
            val packet: T
            val resync: Boolean
            synchronized(this) {
                if (stream != generation) return
                if (packets.isEmpty()) {
                    draining = false
                    return
                }
                resync = lost
                lost = false
                packet = packets.removeFirst()
            }
            if (resync) onLoss()
            consume(packet)
        }
    }
}

/** Decoder-thread only. Dropping even one reference requires a successfully queued IDR. */
internal class DecoderRecovery(
    private val nowMs: () -> Long,
    private val request: () -> Unit,
    private val schedule: (Long) -> Unit,
    private val cancel: () -> Unit
) {
    private var waiting = true
    private var pending = false
    private var nextRequestMs = 0L

    fun reset() {
        waiting = true
        nextRequestMs = 0L
        cancelPending()
    }

    private fun cancelPending() {
        if (pending) cancel()
        pending = false
    }

    fun canQueue(isIdr: Boolean) = isIdr || !waiting

    fun onCodecStarted() {
        // A restart can happen while the previous loss is still waiting for its retry.
        waiting = true
    }

    fun onQueued(isIdr: Boolean) {
        if (!isIdr) return
        waiting = false
        cancelPending()
    }

    fun onLoss() {
        waiting = true
        if (pending) return
        val now = nowMs()
        if (now < nextRequestMs) {
            pending = true
            schedule(nextRequestMs - now)
        } else {
            nextRequestMs = now + 350L
            request()
        }
    }

    // An initial request may precede host capture startup. Retry once even
    // on a static desktop, cancelling as soon as the decoder accepts an IDR.
    fun awaitReference() {
        if (!waiting || pending || nowMs() < nextRequestMs) return
        onLoss()
        pending = true
        schedule(700L)
    }

    fun onRetry() {
        if (!pending) return
        pending = false
        onLoss()
    }
}

/** Watch the last successfully queued picture, including a replay before the first live frame. */
internal class DecoderOutputDrain(
    private val schedule: (Long) -> Unit,
    private val cancel: () -> Unit,
    private val drain: () -> Unit,
    private val bumpIdr: (ByteArray) -> Unit,
    private val requestKeyframe: () -> Unit
) {
    private var target = 0L
    private var idr: ByteArray? = null
    private var attempt = 0
    private var requested = false

    fun queued(ptsUs: Long, keyframe: ByteArray?) {
        clearTarget()
        target = ptsUs
        idr = keyframe
        schedule(2L)
    }

    fun rendered(ptsUs: Long) {
        requested = false
        if (ptsUs >= target) clearTarget()
    }

    fun reset() {
        requested = false
        clearTarget()
    }

    private fun clearTarget() {
        if (target != 0L) cancel()
        target = 0L
        idr = null
        attempt = 0
    }

    fun poll() {
        if (target == 0L) return
        drain()
        if (target == 0L) return
        // Some decoders keep a single picture until a second input arrives.
        // Only a self-contained IDR may be repeated. Keep the original PTS
        // as the target so the duplicate cannot start another drain cycle.
        if (attempt == 1 || attempt == 3) idr?.let(bumpIdr)
        if (target == 0L) return
        when (attempt++) {
            0 -> schedule(4L)
            1 -> schedule(8L)
            2 -> schedule(16L)
            3 -> schedule(40L)
            4 -> schedule(90L)
            5 -> schedule(120L)
            else -> {
                clearTarget()
                // A decoder that also stalls on the replacement IDR must
                // not create a continuous stream of keyframe requests.
                if (!requested) {
                    requested = true
                    requestKeyframe()
                }
            }
        }
    }
}
