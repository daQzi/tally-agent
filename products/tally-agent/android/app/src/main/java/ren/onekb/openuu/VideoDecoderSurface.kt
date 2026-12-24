package ren.onekb.openuu

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class VideoDecoderSurface(
    private val isPopover: Boolean = false,
    private val onTelemetry: (VideoTelemetry) -> Unit,
    private val onRequestKeyframe: () -> Unit,
    private val onHevcFailure: ((Long) -> Unit)? = null,
    private val onFirstFrameRendered: ((Long) -> Unit)? = null
) {
    private companion object {
        const val TAG = "DingPinVideoDecoder"
        const val CODEC_H264 = 1
        const val CODEC_HEVC = 2
        const val FLAG_KEYFRAME = 0x01
        const val MAX_CACHED_GOP_FRAMES = 16
        val START_CODE_4 = byteArrayOf(0, 0, 0, 1)
    }

    private class PendingEncodedPacket(
        val codecType: Int,
        val flags: Int,
        val timestampUs: Long,
        val width: Int,
        val height: Int,
        val data: ByteArray
    )

    private class CachedEncodedFrame(
        val codecType: Int,
        val flags: Int,
        val timestampUs: Long,
        val width: Int,
        val height: Int,
        val data: ByteArray,
        val isIdr: Boolean
    )

    private class QueuedInputSlice(
        val data: ByteArray,
        val timestampUs: Long,
        val isIdr: Boolean,
        val duplicate: Boolean,
        val queuedAtMs: Long = SystemClock.elapsedRealtime()
    )

    private val handlerThread = HandlerThread(
        if (isPopover) "DingPinPopoverDecoder" else "DingPinVideoDecoder",
        if (isPopover) android.os.Process.THREAD_PRIORITY_DEFAULT else android.os.Process.THREAD_PRIORITY_DISPLAY
    ).apply { start() }
    private val handler = Handler(handlerThread.looper)
    private val released = AtomicBoolean(false)

    private var renderedGeneration = 0L

    private var surface: Surface? = null
    private var targetFrameRate = 0f
    private val framePacer = FramePacer()
    private var codec: MediaCodec? = null
    private var activeCodecToken = 0L
    private val availableInputIndices = ArrayDeque<Int>(8)
    private val pendingInputSlices = ArrayDeque<QueuedInputSlice>(8)
    private var configuredCodecType: Int = 0
    private var configuredWidth: Int = 0
    private var configuredHeight: Int = 0
    private var actualDecodedWidth: Int = 0
    private var actualDecodedHeight: Int = 0

    // Cached Annex-B parameter sets (without start codes) & latest GOP for instant Surface replay
    private var cachedVps: ByteArray? = null
    private var cachedSps: ByteArray? = null
    private var cachedPps: ByteArray? = null
    private val cachedGop = ArrayList<CachedEncodedFrame>(8)
    private var cachedGopTruncated = false
    private var hevcFailures = 0

    private val retryRecovery: Runnable = Runnable {
        if (!released.get() && surface?.isValid == true) recovery.onRetry()
    }
    private val recovery: DecoderRecovery = DecoderRecovery(
        nowMs = SystemClock::elapsedRealtime,
        request = { if (!released.get() && surface?.isValid == true) onRequestKeyframe() },
        schedule = { handler.postDelayed(retryRecovery, it) },
        cancel = { handler.removeCallbacks(retryRecovery) }
    )

    private val inbox = DecoderInbox<PendingEncodedPacket>(
        capacity = MAX_PENDING_QUEUE_FRAMES,
        post = { handler.post(it) },
        onLoss = { if (!released.get()) recoverLostReference() },
        consume = { pkt ->
            if (!released.get()) {
                processFrameOnThread(pkt.codecType, pkt.flags, pkt.timestampUs, pkt.width, pkt.height, pkt.data)
            }
        }
    )

    private fun recoverLostReference() {
        cachedGop.clear()
        cachedGopTruncated = false
        recovery.onLoss()
    }

    private fun decoderFailed(codecType: Int) {
        if (surface?.isValid != true || released.get()) return
        if (codecType == CODEC_HEVC && ++hevcFailures == 2) onHevcFailure?.invoke(renderedGeneration)
        recoverLostReference()
    }
    private var firstFrameNotified: Boolean = false
    private val latestOutput = LatestDecodedOutput()
    private val renderWindow = RenderWindow()
    private val submittedAt = LinkedHashMap<Long, Long>()
    private var decodeMs = 0
    private var skippedFrames = 0L
    private var firstReleasePending = false
    // A few vendors never report rendered callbacks. Uncover the live Surface
    // after a bounded delay without counting a release as a rendered frame.
    private val firstReleaseFallback = Runnable { notifyFirstPicture() }
    private fun notifyFirstPicture() {
        if (!firstReleasePending || firstFrameNotified || released.get() || surface?.isValid != true) return
        firstReleasePending = false
        handler.removeCallbacks(firstReleaseFallback)
        firstFrameNotified = true
        onFirstFrameRendered?.invoke(renderedGeneration)
    }

    private val presentLatest = Runnable {
        val active = codec ?: return@Runnable
        try {
            latestOutput.drain { index, catchUp ->
                if (catchUp) framePacer.reset()
                if (surface?.isValid == true) {
                    active.releaseOutputBuffer(index, framePacer.nextPresentationTimeNs(System.nanoTime()))
                } else {
                    active.releaseOutputBuffer(index, false)
                }
            }
        } catch (e: IllegalStateException) {
            Log.w(TAG, "Output surface lost during release", e)
            stopAndReleaseCodec()
            decoderFailed(configuredCodecType)
        }
    }
    private var lastQueuedPtsUs: Long = 0L

    // Live telemetry
    private var totalDecodedFrames: Long = 0L
    private var statsWindowStartMs: Long = 0L
    private var statsFramesInWindow: Int = 0
    private var statsBytesInWindow: Long = 0L
    private var lastTelemetryEmitMs: Long = 0L
    private var currentFps: Int = 0
    private var currentBitrateMbps: Double = 0.0

    private val drainOutput: Runnable = Runnable {
        if (released.get() || surface?.isValid != true) return@Runnable
        try {
            outputDrain.poll()
        } catch (e: Throwable) {
            Log.w(TAG, "Output drain error, resetting decoder", e)
            stopAndReleaseCodec()
            decoderFailed(configuredCodecType)
        }
    }
    private val outputDrain: DecoderOutputDrain = DecoderOutputDrain(
        schedule = { handler.postDelayed(drainOutput, it) },
        cancel = { handler.removeCallbacks(drainOutput) },
        drain = { false },
        bumpIdr = { data ->
            codec?.let {
                queueRawSliceLocked(it, data, lastQueuedPtsUs + 16_666L, isIdr = true, duplicate = true)
            }
        },
        requestKeyframe = { if (recovery.canQueue(false)) onRequestKeyframe() }
    )

    fun requestIfWaiting() {
        if (released.get()) return
        handler.post {
            if (!released.get() && surface?.isValid == true) recovery.awaitReference()
        }
    }

    fun setTargetFrameRate(fps: Int) {
        if (released.get() || isPopover || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        // Match high-refresh 60/90/120Hz screens when streaming 60+ fps; let OS decide below 60.
        val rate = if (fps >= 60) fps.coerceAtMost(120).toFloat() else 0f
        handler.post {
            if (released.get() || targetFrameRate == rate) return@post
            targetFrameRate = rate
            framePacer.setTargetFps(rate)
            surface?.let { applyFrameRateHint(it) }
        }
    }

    private fun applyFrameRateHint(target: Surface) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !target.isValid) return
        // Only lock FIXED_SOURCE above 60fps; locking 60fps on 120Hz LTPO displays forces the whole UI to 60Hz.
        val compat = if (targetFrameRate > 60f) {
            Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE
        } else {
            Surface.FRAME_RATE_COMPATIBILITY_DEFAULT
        }
        runCatching { target.setFrameRate(targetFrameRate, compat) }
    }

    fun attachSurface(newSurface: Surface?) {
        if (released.get()) return
        handler.post {
            if (released.get()) return@post
            if (newSurface?.isValid != true) {
                detachSurfaceOnThread()
                return@post
            }
            if (surface === newSurface) {
                return@post
            }
            surface = newSurface
            if (targetFrameRate > 0f) applyFrameRateHint(newSurface)
            firstFrameNotified = false
            totalDecodedFrames = 0L
            stopAndReleaseCodec()
            recovery.reset()

            if (configuredCodecType != 0 && configuredWidth > 0 && configuredHeight > 0 && hasCachedCsd(configuredCodecType)) {
                if (configureCodecLocked(configuredCodecType, configuredWidth, configuredHeight)) {
                    if (!replayCachedGopLocked()) return@post
                }
            }
            if (cachedGopTruncated && recovery.canQueue(false)) {
                recoverLostReference()
            } else {
                recovery.awaitReference()
            }
        }
    }

    fun detachSurface(oldSurface: Surface, onDetached: (() -> Unit)? = null) {
        if (released.get()) {
            onDetached?.invoke()
            return
        }
        handler.post {
            try {
                if (surface === oldSurface) detachSurfaceOnThread()
            } finally {
                onDetached?.invoke()
            }
        }
    }

    fun detachSurfaceBlocking(oldSurface: Surface, timeoutMs: Long = 500L) {
        if (released.get()) return
        if (Thread.currentThread() === handlerThread) {
            if (surface === oldSurface) detachSurfaceOnThread()
            return
        }
        val latch = CountDownLatch(1)
        val posted = handler.post {
            try {
                if (surface === oldSurface) detachSurfaceOnThread()
            } finally {
                latch.countDown()
            }
        }
        if (posted) {
            runCatching { latch.await(timeoutMs, TimeUnit.MILLISECONDS) }
        }
    }

    private fun detachSurfaceOnThread() {
        surface = null
        recovery.reset()
        stopAndReleaseCodec()
    }

    fun resetStream(): Long {
        if (released.get()) return -1L
        return inbox.reset { generation ->
            renderedGeneration = generation
            recovery.reset()
            framePacer.reset()
            stopAndReleaseCodec()
            cachedVps = null
            cachedSps = null
            cachedPps = null
            cachedGop.clear()
            cachedGopTruncated = false
            hevcFailures = 0
            configuredCodecType = 0
            configuredWidth = 0
            configuredHeight = 0
            actualDecodedWidth = 0
            actualDecodedHeight = 0
            firstFrameNotified = false
            totalDecodedFrames = 0L
            skippedFrames = 0L
            lastQueuedPtsUs = 0L
            statsWindowStartMs = 0L
            statsFramesInWindow = 0
            statsBytesInWindow = 0L
            currentFps = 0
            currentBitrateMbps = 0.0
            reportedWidth = 0
            reportedHeight = 0
        }
    }

    fun submitFrame(
        codecType: Int,
        flags: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        data: ByteArray
    ) {
        if (released.get() || data.isEmpty()) return
        inbox.submit(
            PendingEncodedPacket(codecType, flags, timestampUs, width, height, data),
            keyframe = (flags and FLAG_KEYFRAME) != 0
        )
    }

    fun release() {
        if (!released.compareAndSet(false, true)) return
        inbox.reset {
            recovery.reset()
            surface = null
            cachedGop.clear()
            cachedGopTruncated = false
            stopAndReleaseCodec()
            handlerThread.quitSafely()
        }
    }

    private fun replayCachedGopLocked(): Boolean {
        val activeCodec = codec ?: return true
        if (cachedGop.isEmpty()) return true
        for (frame in cachedGop) {
            if (!recovery.canQueue(frame.isIdr)) continue
            try {
                if (!queueRawSliceLocked(activeCodec, frame.data, frame.timestampUs, frame.isIdr)) {
                    recoverLostReference()
                    return false
                }
                recovery.onQueued(frame.isIdr)
            } catch (e: Throwable) {
                Log.w(TAG, "Cached GOP replay error", e)
                stopAndReleaseCodec()
                decoderFailed(frame.codecType)
                return false
            }
        }
        return true
    }

    private fun queueRawSliceLocked(
        activeCodec: MediaCodec,
        data: ByteArray,
        timestampUs: Long,
        isIdr: Boolean,
        duplicate: Boolean = false
    ): Boolean {
        if (isIdr) {
            // A fresh IDR supersedes any older queued frames waiting for an input slot.
            pendingInputSlices.clear()
        } else if (pendingInputSlices.size >= MAX_PENDING_QUEUE_FRAMES ||
            pendingInputSlices.firstOrNull()?.let { SystemClock.elapsedRealtime() - it.queuedAtMs > 65L } == true) {
            pendingInputSlices.clear()
            // Input pipeline backed up: signal loss to request a clean IDR instead of queuing stale frames.
            return false
        }
        pendingInputSlices.addLast(QueuedInputSlice(data, timestampUs, isIdr, duplicate))
        return pumpQueuedInputsLocked(activeCodec)
    }

    private fun pumpQueuedInputsLocked(activeCodec: MediaCodec): Boolean {
        while (availableInputIndices.isNotEmpty() && pendingInputSlices.isNotEmpty()) {
            val inIdx = availableInputIndices.removeFirst()
            val slice = pendingInputSlices.removeFirst()
            val inputBuf = activeCodec.getInputBuffer(inIdx)
            if (inputBuf == null) {
                activeCodec.queueInputBuffer(inIdx, 0, 0, slice.timestampUs, 0)
                return false
            }
            inputBuf.clear()
            if (inputBuf.capacity() < slice.data.size) {
                Log.w(TAG, "Frame larger than MediaCodec input buffer (${slice.data.size} > ${inputBuf.capacity()})")
                activeCodec.queueInputBuffer(inIdx, 0, 0, slice.timestampUs, 0)
                return false
            }
            inputBuf.put(slice.data)
            val safePts = if (slice.timestampUs > lastQueuedPtsUs) slice.timestampUs else (lastQueuedPtsUs + 1_000L)
            val bufFlags = if (slice.isIdr) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
            activeCodec.queueInputBuffer(inIdx, 0, slice.data.size, safePts, bufFlags)
            if (submittedAt.size >= 32) submittedAt.remove(submittedAt.keys.first())
            submittedAt[safePts] = SystemClock.elapsedRealtime()
            lastQueuedPtsUs = safePts
            // MediaCodec runs in async Callback mode; only arm the IDR nudge before the very first frame renders,
            // avoiding 60-120/s handler wakeups and mid-stream duplicate IDR storms on >6ms hardware frames.
            if (!slice.duplicate && slice.isIdr && !firstFrameNotified) {
                outputDrain.queued(safePts, slice.data)
            }
        }
        return true
    }

    private fun processFrameOnThread(
        codecType: Int,
        flags: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        data: ByteArray
    ) {
        var csdChanged = false
        var hasSlice = false
        var isIdr = (flags and FLAG_KEYFRAME) != 0

        val foundNalus = if (codecType == CODEC_HEVC) {
            scanAnnexBNalus(data) { offset, length ->
                if (length <= 0) return@scanAnnexBNalus
                val naluType = (data[offset].toInt() shr 1) and 0x3F
                when (naluType) {
                    32 -> if (!regionEquals(cachedVps, data, offset, length)) {
                        cachedVps = data.copyOfRange(offset, offset + length)
                        csdChanged = true
                    }
                    33 -> if (!regionEquals(cachedSps, data, offset, length)) {
                        cachedSps = data.copyOfRange(offset, offset + length)
                        csdChanged = true
                    }
                    34 -> if (!regionEquals(cachedPps, data, offset, length)) {
                        cachedPps = data.copyOfRange(offset, offset + length)
                        csdChanged = true
                    }
                    in 16..21 -> {
                        hasSlice = true
                        isIdr = true
                    }
                    in 0..9 -> {
                        hasSlice = true
                    }
                }
            }
        } else {
            scanAnnexBNalus(data) { offset, length ->
                if (length <= 0) return@scanAnnexBNalus
                val naluType = data[offset].toInt() and 0x1F
                when (naluType) {
                    7 -> if (!regionEquals(cachedSps, data, offset, length)) {
                        cachedSps = data.copyOfRange(offset, offset + length)
                        csdChanged = true
                    }
                    8 -> if (!regionEquals(cachedPps, data, offset, length)) {
                        cachedPps = data.copyOfRange(offset, offset + length)
                        csdChanged = true
                    }
                    5 -> {
                        hasSlice = true
                        isIdr = true
                    }
                    1 -> {
                        hasSlice = true
                    }
                }
            }
        }
        if (!foundNalus) return

        val safeW = if (width > 0) width else configuredWidth.coerceAtLeast(if (isPopover) 160 else 1280)
        val safeH = if (height > 0) height else configuredHeight.coerceAtLeast(if (isPopover) 120 else 720)

        // Always cache the latest GOP BEFORE checking Surface readiness so static 1-frame right-click menus
        // whose packet arrives before Compose finishes attaching SurfaceTexture are replayed immediately!
        val formatChanged = codecType != configuredCodecType ||
            safeW != configuredWidth ||
            safeH != configuredHeight ||
            csdChanged

        // Cache latest IDR always without copying (JNI frame buffers are immutable after delivery);
        // skip caching P-frames while a live main Surface is attached to keep heap pressure minimal.
        val surfaceLive = surface?.isValid == true
        if (hasSlice) {
            if (isIdr || formatChanged) {
                cachedGop.clear()
                cachedGopTruncated = false
                cachedGop.add(CachedEncodedFrame(codecType, flags, timestampUs, safeW, safeH, data, isIdr))
            } else if ((!surfaceLive || isPopover) && cachedGop.isNotEmpty() && cachedGop.size < MAX_CACHED_GOP_FRAMES) {
                cachedGop.add(CachedEncodedFrame(codecType, flags, timestampUs, safeW, safeH, data, isIdr))
            } else if (cachedGop.isNotEmpty()) {
                cachedGopTruncated = true
            }
        }

        if (formatChanged || codec == null) {
            configuredCodecType = codecType
            configuredWidth = safeW
            configuredHeight = safeH
            if (formatChanged) {
                stopAndReleaseCodec()
                recovery.reset()
            }
            if (surface?.isValid != true) return
            if (!isIdr || !hasSlice || !hasCachedCsd(codecType)) {
                if (hasSlice) recovery.awaitReference()
                return
            }
            if (!configureCodecLocked(codecType, safeW, safeH)) return
        }

        if (!hasSlice) return
        if (!recovery.canQueue(isIdr)) {
            recovery.awaitReference()
            return
        }

        val activeCodec = codec ?: return
        val nowMs = SystemClock.elapsedRealtime()
        if (statsWindowStartMs == 0L) {
            statsWindowStartMs = nowMs
        }

        try {
            if (!queueRawSliceLocked(activeCodec, data, timestampUs, isIdr)) {
                recoverLostReference()
                return
            }
            recovery.onQueued(isIdr)
            statsBytesInWindow += data.size
        } catch (e: Throwable) {
            Log.e(TAG, "MediaCodec decode error, resetting decoder", e)
            stopAndReleaseCodec()
            decoderFailed(codecType)
        }
    }

    private fun handleAsyncOutputBuffer(
        activeCodec: MediaCodec,
        outIdx: Int,
        info: MediaCodec.BufferInfo
    ) {
        val isVideoFrame = (info.flags and (MediaCodec.BUFFER_FLAG_CODEC_CONFIG or MediaCodec.BUFFER_FLAG_END_OF_STREAM)) == 0
        val render = isVideoFrame && surface?.isValid == true
        if (render) {
            submittedAt.remove(info.presentationTimeUs)?.let {
                decodeMs = (SystemClock.elapsedRealtime() - it).coerceIn(0, 9999).toInt()
            }
            if (isPopover || !firstReleasePending && !firstFrameNotified) {
                activeCodec.releaseOutputBuffer(outIdx, System.nanoTime())
                if (!firstFrameNotified && !firstReleasePending) {
                    firstReleasePending = true
                    handler.postDelayed(firstReleaseFallback, 150L)
                }
            } else {
                val old = latestOutput.offer(outIdx)
                if (old >= 0) {
                    activeCodec.releaseOutputBuffer(old, false)
                    skippedFrames++
                } else {
                    handler.post(presentLatest)
                }
            }
            outputDrain.rendered(info.presentationTimeUs)
            hevcFailures = 0
            totalDecodedFrames++
            statsFramesInWindow++
            if (totalDecodedFrames == 1L || totalDecodedFrames == 5L || totalDecodedFrames % 50L == 0L) {
                Log.i(TAG, "decoded_frames=$totalDecodedFrames actual=${actualDecodedWidth}x${actualDecodedHeight} nominal=${configuredWidth}x${configuredHeight} popover=$isPopover")
            }
            maybeEmitTelemetry(configuredCodecType, configuredWidth, configuredHeight)
        } else {
            activeCodec.releaseOutputBuffer(outIdx, false)
        }
    }

    private fun handleAsyncOutputFormatChanged(outFmt: MediaFormat) {
        runCatching {
            val cropW = if (outFmt.containsKey("crop-right") && outFmt.containsKey("crop-left")) {
                outFmt.getInteger("crop-right") - outFmt.getInteger("crop-left") + 1
            } else 0
            val cropH = if (outFmt.containsKey("crop-bottom") && outFmt.containsKey("crop-top")) {
                outFmt.getInteger("crop-bottom") - outFmt.getInteger("crop-top") + 1
            } else 0
            actualDecodedWidth = if (cropW > 0) cropW else outFmt.getInteger(MediaFormat.KEY_WIDTH)
            actualDecodedHeight = if (cropH > 0) cropH else outFmt.getInteger(MediaFormat.KEY_HEIGHT)
        }
        Log.i(TAG, "Output format changed: $outFmt (actual=${actualDecodedWidth}x${actualDecodedHeight})")
    }

    private var reportedWidth = 0
    private var reportedHeight = 0
    private fun maybeEmitTelemetry(codecType: Int, width: Int, height: Int) {
        val now = SystemClock.elapsedRealtime()
        val elapsedMs = (now - statsWindowStartMs).coerceAtLeast(1L)
        if (elapsedMs >= 1000L) {
            currentFps = ((statsFramesInWindow * 1000.0) / elapsedMs).toInt()
            currentBitrateMbps = (statsBytesInWindow * 8.0) / (elapsedMs * 1000.0)
            statsWindowStartMs = now
            statsFramesInWindow = 0
            statsBytesInWindow = 0L
        }
        val shouldEmit = width != reportedWidth || height != reportedHeight || totalDecodedFrames <= 5L || (now - lastTelemetryEmitMs) >= 500L
        if (shouldEmit) {
            reportedWidth = width; reportedHeight = height
            lastTelemetryEmitMs = now
            val codecLabel = if (codecType == CODEC_HEVC) "HEVC" else "H.264"
            onTelemetry(
                VideoTelemetry(
                    codec = codecLabel,
                    fps = renderWindow.fps,
                    generation = renderedGeneration,
                    decodeFps = currentFps,
                    decodeMs = decodeMs,
                    worstGapMs = renderWindow.worstGapMs,
                    skippedFrames = skippedFrames,
                    pendingFrames = pendingInputSlices.size + submittedAt.size,
                    bitrateMbps = currentBitrateMbps,
                    width = width,
                    height = height,
                    actualWidth = actualDecodedWidth,
                    actualHeight = actualDecodedHeight,
                    decodedFrames = totalDecodedFrames
                )
            )
        }
    }

    private fun hasCachedCsd(codecType: Int): Boolean {
        return if (codecType == CODEC_HEVC) {
            cachedVps != null && cachedSps != null && cachedPps != null
        } else {
            cachedSps != null && cachedPps != null
        }
    }

    private fun clampDimensionsToLongEdge(width: Int, height: Int, maxEdge: Int): Pair<Int, Int> {
        val longEdge = maxOf(width, height)
        if (longEdge <= maxEdge || longEdge <= 0) return width to height
        val scale = maxEdge.toFloat() / longEdge.toFloat()
        val cw = ((width * scale).toInt() / 2 * 2).coerceAtLeast(64)
        val ch = ((height * scale).toInt() / 2 * 2).coerceAtLeast(64)
        return cw to ch
    }

    private fun findPreferredDecoderName(mime: String, width: Int, height: Int): String? {
        return runCatching {
            val infos = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            var swCandidate: String? = null
            var hwSupportsSize = false
            // Packet header carries nominal 2x Retina logical size (e.g. 3456x2234) even when the actual SPS
            // is downscaled to 1920/1280/960; check hardware capability against <=1920 probe as well so mid-range
            // phones never fall back to slow CPU software decoding on Retina Mac streams!
            val (probeW, probeH) = if (!isPopover) clampDimensionsToLongEdge(width, height, 1920) else (width to height)

            for (info in infos) {
                if (info.isEncoder) continue
                if (info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) continue
                val nameLower = info.name.lowercase()
                val isSw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    info.isSoftwareOnly
                } else {
                    nameLower.startsWith("c2.android.") || nameLower.startsWith("omx.google.")
                }
                val vc = runCatching { info.getCapabilitiesForType(mime)?.videoCapabilities }.getOrNull()
                val exactOk = runCatching { vc?.isSizeSupported(width, height) ?: true }.getOrDefault(true)
                val probeOk = exactOk || (!isPopover && runCatching {
                    vc?.isSizeSupported(probeW, probeH) ?: true
                }.getOrDefault(true))

                if (isSw) {
                    if (swCandidate == null && (exactOk || probeOk)) {
                        swCandidate = info.name
                    }
                } else if (probeOk) {
                    hwSupportsSize = true
                }
            }

            // Use Android's official C2 software decoder for compact popovers/menus (avoids VPU session contention
            // and small-dimension rejections on Qualcomm/MTK hardware decoders) or when hardware rejects the size.
            if (isPopover || !hwSupportsSize) swCandidate else null
        }.getOrNull()
    }

    private fun configureCodecLocked(codecType: Int, width: Int, height: Int): Boolean {
        val targetSurface = surface
        if (targetSurface == null || !targetSurface.isValid) return false
        stopAndReleaseCodec()

        val mime = if (codecType == CODEC_HEVC) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
        fun buildFormat(fmtW: Int, fmtH: Int, withLowLatency: Boolean): MediaFormat {
            val fmt = MediaFormat.createVideoFormat(mime, fmtW, fmtH)
            fmt.setInteger(MediaFormat.KEY_PRIORITY, 0)
            fmt.setInteger(MediaFormat.KEY_OPERATING_RATE, Short.MAX_VALUE.toInt())
            if (withLowLatency) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    fmt.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
                fmt.setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
                fmt.setInteger("vendor.rtc-ext-dec-low-latency.enable", 1)
                fmt.setInteger("vendor.mtk-ext-dec-low-latency.enable", 1)
                fmt.setInteger("vendor.hisi-ext-low-latency-video-dec.video-scene-for-low-latency-req", 1)
            }
            if (codecType == CODEC_HEVC) {
                val out = ByteArrayOutputStream()
                cachedVps?.let { out.write(START_CODE_4); out.write(it) }
                cachedSps?.let { out.write(START_CODE_4); out.write(it) }
                cachedPps?.let { out.write(START_CODE_4); out.write(it) }
                fmt.setByteBuffer("csd-0", ByteBuffer.wrap(out.toByteArray()))
            } else {
                cachedSps?.let { sps ->
                    val b = ByteArray(4 + sps.size)
                    System.arraycopy(START_CODE_4, 0, b, 0, 4)
                    System.arraycopy(sps, 0, b, 4, sps.size)
                    fmt.setByteBuffer("csd-0", ByteBuffer.wrap(b))
                }
                cachedPps?.let { pps ->
                    val b = ByteArray(4 + pps.size)
                    System.arraycopy(START_CODE_4, 0, b, 0, 4)
                    System.arraycopy(pps, 0, b, 4, pps.size)
                    fmt.setByteBuffer("csd-1", ByteBuffer.wrap(b))
                }
            }
            return fmt
        }

        val preferredName = findPreferredDecoderName(mime, width, height)
        // Prefer <=2560 initial MediaFormat hint for non-popover streams so HiDPI portrait streams (1080p-2K)
        // configure crisp output immediately while 5K virtual displays still avoid over-allocating giant pools.
        val sizeTries = buildList {
            if (!isPopover && maxOf(width, height) > 2560) {
                add(clampDimensionsToLongEdge(width, height, 2560))
            }
            add(width to height)
        }.distinct()

        fun instantiateDecoder(byName: String?): MediaCodec {
            return if (byName != null) {
                MediaCodec.createByCodecName(byName)
            } else {
                MediaCodec.createDecoderByType(mime)
            }
        }

        fun buildAsyncCallback(token: Long): MediaCodec.Callback = object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(mc: MediaCodec, index: Int) {
                if (token != activeCodecToken || codec !== mc || released.get()) return
                availableInputIndices.addLast(index)
                try {
                    if (!pumpQueuedInputsLocked(mc)) {
                        recoverLostReference()
                    }
                } catch (e: Throwable) {
                    Log.w(TAG, "Async input queue error, resetting decoder", e)
                    stopAndReleaseCodec()
                    decoderFailed(configuredCodecType)
                }
            }

            override fun onOutputBufferAvailable(mc: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                if (token != activeCodecToken || codec !== mc || released.get()) {
                    runCatching { mc.releaseOutputBuffer(index, false) }
                    return
                }
                try {
                    handleAsyncOutputBuffer(mc, index, info)
                } catch (e: Throwable) {
                    Log.w(TAG, "Async output render error, resetting decoder", e)
                    stopAndReleaseCodec()
                    decoderFailed(configuredCodecType)
                }
            }

            override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
                if (token != activeCodecToken || codec !== mc || released.get()) return
                Log.w(TAG, "Async MediaCodec error (recoverable=${e.isRecoverable}), resetting decoder", e)
                stopAndReleaseCodec()
                decoderFailed(configuredCodecType)
            }

            override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) {
                if (token != activeCodecToken || codec !== mc || released.get()) return
                handleAsyncOutputFormatChanged(format)
            }
        }

        fun tryConfigureAndStart(byName: String?): Pair<MediaCodec, Long>? {
            for ((tryW, tryH) in sizeTries) {
                for (lowLatency in listOf(true, false)) {
                    var mc: MediaCodec? = null
                    try {
                        val nextToken = activeCodecToken + 1L
                        mc = instantiateDecoder(byName)
                        mc.setCallback(buildAsyncCallback(nextToken), handler)
                        mc.configure(buildFormat(tryW, tryH, withLowLatency = lowLatency), targetSurface, null, 0)
                        mc.setOnFrameRenderedListener({ source, ptsUs, nowNs ->
                            if (activeCodecToken == nextToken && codec === source && !released.get() &&
                                ptsUs != Long.MAX_VALUE && surface?.isValid == true) {
                                renderWindow.record(nowNs)
                                notifyFirstPicture()
                            }
                        }, handler)
                        activeCodecToken = nextToken
                        codec = mc
                        mc.start()
                        return mc to nextToken
                    } catch (e: Throwable) {
                        codec = null
                        runCatching { mc?.release() }
                        if (tryW == sizeTries.last().first && !lowLatency) {
                            Log.w(TAG, "Configure failed for decoder=${byName ?: mime} ${tryW}x${tryH}", e)
                        }
                    }
                }
            }
            return null
        }

        val startedPair = (if (preferredName != null) tryConfigureAndStart(preferredName) else null)
            ?: tryConfigureAndStart(null)
        if (startedPair == null) {
            Log.e(TAG, "Failed to configure any MediaCodec for $mime ${width}x${height}")
            stopAndReleaseCodec()
            decoderFailed(codecType)
            return false
        }
        val started = startedPair.first

        codec = started
        configuredCodecType = codecType
        configuredWidth = width
        configuredHeight = height
        recovery.onCodecStarted()
        lastQueuedPtsUs = 0L
        Log.i(TAG, "Configured async $mime decoder ${width}x${height} (${started.name}) popover=$isPopover")
        return true
    }

    private fun stopAndReleaseCodec() {
        activeCodecToken += 1L
        handler.removeCallbacks(presentLatest)
        handler.removeCallbacks(firstReleaseFallback)
        firstReleasePending = false
        latestOutput.reset()
        submittedAt.clear()
        renderWindow.reset()
        decodeMs = 0
        availableInputIndices.clear()
        pendingInputSlices.clear()
        framePacer.reset()
        outputDrain.reset()
        val active = codec ?: return
        codec = null
        try {
            active.stop()
        } catch (_: Throwable) {
        }
        try {
            active.release()
        } catch (_: Throwable) {
        }
    }
}
