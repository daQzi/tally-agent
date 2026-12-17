package app.dingpin.remote.core.media

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

data class H264ParameterSets(
    val spsWithStartCode: ByteArray,
    val ppsWithStartCode: ByteArray
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is H264ParameterSets) return false
        return spsWithStartCode.contentEquals(other.spsWithStartCode) &&
            ppsWithStartCode.contentEquals(other.ppsWithStartCode)
    }

    override fun hashCode(): Int {
        return 31 * spsWithStartCode.contentHashCode() + ppsWithStartCode.contentHashCode()
    }
}

internal data class CachedAccessUnit(
    val isKeyframe: Boolean,
    val ptsUs: Long,
    val data: ByteArray
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is CachedAccessUnit) return false
        return isKeyframe == other.isKeyframe && ptsUs == other.ptsUs && data.contentEquals(other.data)
    }

    override fun hashCode(): Int {
        var result = isKeyframe.hashCode()
        result = 31 * result + ptsUs.hashCode()
        result = 31 * result + data.contentHashCode()
        return result
    }
}

/**
 * Pure-Kotlin ring/GOP cache for static-frame sole-IDR DPB bumping and instant Surface replay
 * (clean-room MIT reference: onekb/OpenUU).
 */
internal class GopReplayBuffer(private val maxFrames: Int = 16) {
    private val frames = ArrayList<CachedAccessUnit>(maxFrames)

    fun record(isKeyframe: Boolean, ptsUs: Long, data: ByteArray) {
        if (data.isEmpty()) return
        if (isKeyframe) {
            frames.clear()
            frames.add(CachedAccessUnit(isKeyframe = true, ptsUs = ptsUs, data = data.copyOf()))
            return
        }
        if (frames.isEmpty()) {
            return
        }
        if (frames.size < maxFrames) {
            frames.add(CachedAccessUnit(isKeyframe = false, ptsUs = ptsUs, data = data.copyOf()))
        }
    }

    fun soleIdrForBump(): CachedAccessUnit? {
        if (frames.size == 1 && frames[0].isKeyframe) {
            return frames[0]
        }
        return null
    }

    fun snapshotForReplay(): List<CachedAccessUnit> {
        if (frames.isEmpty() || !frames[0].isKeyframe) return emptyList()
        return ArrayList(frames)
    }

    fun clear() {
        frames.clear()
    }
}

interface RemoteMediaSink {
    fun onSessionReset()
    fun onSpsPps(configAnnexB: ByteArray)
    fun onAccessUnit(isKeyframe: Boolean, ptsUs: Long, annexBData: ByteArray)
}

/**
 * Clean-room hardware `MediaCodec` (`video/avc`) H.264 decoder outputting zero-copy directly
 * onto an Android `SurfaceView`'s `Surface`, with OpenUU-inspired static-frame IDR DPB bump & GOP replay.
 */
class HardwareH264Decoder(
    private val onVideoSizeChanged: (width: Int, height: Int) -> Unit,
    private val onRequestKeyframe: () -> Unit
) : RemoteMediaSink {
    private val codecLock = Object()
    private val sessionCounter = AtomicInteger(0)
    private val decodedFrameCount = AtomicLong(0L)
    private val gopBuffer = GopReplayBuffer(maxFrames = 16)

    @Volatile
    private var codec: MediaCodec? = null

    @Volatile
    private var currentSurface: Surface? = null

    @Volatile
    private var latestParamSets: H264ParameterSets? = null

    @Volatile
    private var configuredParamSets: H264ParameterSets? = null

    @Volatile
    private var awaitingKeyframe: Boolean = true

    private var lastQueuedPtsUs: Long = 0L
    private var firstFrameBumpCount: Int = 0
    private var outputDrainThread: Thread? = null

    private val flushThread = HandlerThread("DingPin-H264-Flush").apply { start() }
    private val flushHandler = Handler(flushThread.looper)

    fun attachSurface(surface: Surface) {
        synchronized(codecLock) {
            currentSurface = surface
            val params = latestParamSets
            if (params != null && surface.isValid) {
                configureCodecLocked(surface, params)
                val replayUnits = gopBuffer.snapshotForReplay()
                val activeCodec = codec
                if (activeCodec != null && replayUnits.isNotEmpty()) {
                    awaitingKeyframe = false
                    var replayedOk = true
                    for (unit in replayUnits) {
                        if (!queueAccessUnitLocked(activeCodec, unit.isKeyframe, unit.ptsUs, unit.data)) {
                            replayedOk = false
                            break
                        }
                        lastQueuedPtsUs = unit.ptsUs.coerceAtLeast(lastQueuedPtsUs)
                    }
                    if (replayedOk && gopBuffer.soleIdrForBump() != null && decodedFrameCount.get() == 0L) {
                        firstFrameBumpCount = 0
                        scheduleFirstFrameFlushLocked(sessionCounter.get())
                    }
                    if (!replayedOk) {
                        awaitingKeyframe = true
                        onRequestKeyframe()
                    }
                } else {
                    awaitingKeyframe = true
                }
            } else {
                awaitingKeyframe = true
            }
        }
    }

    fun detachSurface() {
        synchronized(codecLock) {
            currentSurface = null
            releaseCodecLocked()
        }
    }

    override fun onSessionReset() {
        synchronized(codecLock) {
            awaitingKeyframe = true
            latestParamSets = null
            gopBuffer.clear()
            lastQueuedPtsUs = 0L
            releaseCodecLocked()
        }
    }

    override fun onSpsPps(configAnnexB: ByteArray) {
        val parsed = extractSpsAndPps(configAnnexB) ?: return
        synchronized(codecLock) {
            val changed = (configuredParamSets != parsed)
            latestParamSets = parsed
            val surf = currentSurface
            if (surf != null && surf.isValid && (codec == null || changed)) {
                configureCodecLocked(surf, parsed)
                awaitingKeyframe = true
            }
        }
    }

    override fun onAccessUnit(isKeyframe: Boolean, ptsUs: Long, annexBData: ByteArray) {
        if (annexBData.isEmpty()) return

        synchronized(codecLock) {
            if (isKeyframe) {
                extractSpsAndPps(annexBData)?.let { parsed ->
                    val changed = (configuredParamSets != parsed)
                    latestParamSets = parsed
                    val surf = currentSurface
                    if (surf != null && surf.isValid && (codec == null || changed)) {
                        configureCodecLocked(surf, parsed)
                    }
                }
                awaitingKeyframe = false
            } else if (awaitingKeyframe) {
                return
            }

            gopBuffer.record(isKeyframe = isKeyframe, ptsUs = ptsUs, data = annexBData)

            val activeCodec = codec ?: run {
                if (isKeyframe) {
                    val surf = currentSurface
                    val params = latestParamSets
                    if (surf != null && surf.isValid && params != null) {
                        configureCodecLocked(surf, params)
                    }
                }
                return
            }

            val queued = queueAccessUnitLocked(activeCodec, isKeyframe, ptsUs, annexBData)
            if (!queued) {
                onRequestKeyframe()
                return
            }
            lastQueuedPtsUs = ptsUs.coerceAtLeast(0L)

            if (isKeyframe && decodedFrameCount.get() == 0L) {
                firstFrameBumpCount = 0
                scheduleFirstFrameFlushLocked(sessionCounter.get())
            }
        }
    }

    fun release() {
        synchronized(codecLock) {
            currentSurface = null
            latestParamSets = null
            gopBuffer.clear()
            releaseCodecLocked()
        }
        runCatching { flushThread.quitSafely() }
    }

    private fun queueAccessUnitLocked(
        activeCodec: MediaCodec,
        isKeyframe: Boolean,
        ptsUs: Long,
        annexBData: ByteArray
    ): Boolean {
        return try {
            val inputIndex = activeCodec.dequeueInputBuffer(15_000L)
            if (inputIndex >= 0) {
                val inputBuf = activeCodec.getInputBuffer(inputIndex) ?: return false
                inputBuf.clear()
                if (annexBData.size > inputBuf.capacity()) {
                    awaitingKeyframe = true
                    return false
                }
                inputBuf.put(annexBData)
                val flags = if (isKeyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                activeCodec.queueInputBuffer(inputIndex, 0, annexBData.size, ptsUs.coerceAtLeast(0L), flags)
                true
            } else {
                awaitingKeyframe = true
                false
            }
        } catch (_: Throwable) {
            awaitingKeyframe = true
            releaseCodecLocked()
            false
        }
    }

    private fun scheduleFirstFrameFlushLocked(expectedSessionId: Int) {
        flushHandler.removeCallbacksAndMessages(null)
        val delayMs = when (firstFrameBumpCount) {
            0 -> 12L
            1 -> 24L
            else -> 45L
        }
        flushHandler.postDelayed({
            synchronized(codecLock) {
                if (sessionCounter.get() != expectedSessionId) return@synchronized
                if (decodedFrameCount.get() > 0L) return@synchronized
                val surf = currentSurface
                val activeCodec = codec
                if (surf == null || !surf.isValid || activeCodec == null) return@synchronized
                val soleIdr = gopBuffer.soleIdrForBump() ?: return@synchronized
                if (firstFrameBumpCount >= MAX_FIRST_FRAME_BUMPS) return@synchronized

                firstFrameBumpCount++
                val bumpPts = lastQueuedPtsUs + 16_666L
                if (queueAccessUnitLocked(activeCodec, isKeyframe = true, ptsUs = bumpPts, annexBData = soleIdr.data)) {
                    lastQueuedPtsUs = bumpPts
                    if (decodedFrameCount.get() == 0L && firstFrameBumpCount < MAX_FIRST_FRAME_BUMPS) {
                        scheduleFirstFrameFlushLocked(expectedSessionId)
                    }
                }
            }
        }, delayMs)
    }

    private fun configureCodecLocked(surface: Surface, params: H264ParameterSets) {
        releaseCodecLocked()
        val sessionId = sessionCounter.incrementAndGet()
        decodedFrameCount.set(0L)
        firstFrameBumpCount = 0

        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, 1280, 720).apply {
            setByteBuffer("csd-0", ByteBuffer.wrap(params.spsWithStartCode))
            setByteBuffer("csd-1", ByteBuffer.wrap(params.ppsWithStartCode))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                runCatching { setInteger(MediaFormat.KEY_LOW_LATENCY, 1) }
            }
            runCatching { setInteger(MediaFormat.KEY_PRIORITY, 0) }
        }

        val created = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        try {
            created.configure(format, surface, null, 0)
            created.start()
        } catch (t: Throwable) {
            runCatching { created.release() }
            throw t
        }

        codec = created
        configuredParamSets = params

        val drain = Thread({
            drainOutputLoop(created, sessionId)
        }, "DingPin-MediaCodec-Drain-$sessionId")
        drain.isDaemon = true
        outputDrainThread = drain
        drain.start()
    }

    private fun drainOutputLoop(targetCodec: MediaCodec, expectedSessionId: Int) {
        val info = MediaCodec.BufferInfo()
        while (sessionCounter.get() == expectedSessionId) {
            try {
                val outIndex = targetCodec.dequeueOutputBuffer(info, 10_000L)
                if (sessionCounter.get() != expectedSessionId) break
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFmt = targetCodec.outputFormat
                        val rawW = outFmt.getInteger(MediaFormat.KEY_WIDTH)
                        val rawH = outFmt.getInteger(MediaFormat.KEY_HEIGHT)
                        val cropLeft = if (outFmt.containsKey("crop-left")) outFmt.getInteger("crop-left") else 0
                        val cropRight = if (outFmt.containsKey("crop-right")) outFmt.getInteger("crop-right") else rawW - 1
                        val cropTop = if (outFmt.containsKey("crop-top")) outFmt.getInteger("crop-top") else 0
                        val cropBottom = if (outFmt.containsKey("crop-bottom")) outFmt.getInteger("crop-bottom") else rawH - 1
                        val w = (cropRight - cropLeft + 1).coerceAtLeast(1)
                        val h = (cropBottom - cropTop + 1).coerceAtLeast(1)
                        onVideoSizeChanged(w, h)
                    }
                    outIndex >= 0 -> {
                        decodedFrameCount.incrementAndGet()
                        targetCodec.releaseOutputBuffer(outIndex, true)
                    }
                }
            } catch (_: Throwable) {
                break
            }
        }
    }

    private fun releaseCodecLocked() {
        sessionCounter.incrementAndGet()
        flushHandler.removeCallbacksAndMessages(null)
        decodedFrameCount.set(0L)
        firstFrameBumpCount = 0
        val existing = codec
        codec = null
        configuredParamSets = null
        if (existing != null) {
            runCatching { existing.stop() }
            runCatching { existing.release() }
        }
        outputDrainThread = null
    }

    companion object {
        private const val MAX_FIRST_FRAME_BUMPS = 4

        /**
         * Splits Annex-B NALU stream (supporting both 4-byte `00 00 00 01` and 3-byte `00 00 01` start codes)
         * and extracts the first H.264 SPS (NAL type 7) and PPS (NAL type 8), normalized to 4-byte Annex-B headers.
         */
        fun extractSpsAndPps(annexB: ByteArray): H264ParameterSets? {
            if (annexB.size < 5) return null

            val starts = mutableListOf<Pair<Int, Int>>() // (startCodeOffset, payloadOffset)
            var i = 0
            while (i + 3 < annexB.size) {
                if (annexB[i] == 0.toByte() && annexB[i + 1] == 0.toByte()) {
                    if (i + 3 < annexB.size && annexB[i + 2] == 0.toByte() && annexB[i + 3] == 1.toByte()) {
                        starts.add(i to (i + 4))
                        i += 4
                        continue
                    } else if (annexB[i + 2] == 1.toByte()) {
                        starts.add(i to (i + 3))
                        i += 3
                        continue
                    }
                }
                i++
            }
            if (starts.isEmpty()) return null

            var sps: ByteArray? = null
            var pps: ByteArray? = null

            for (idx in starts.indices) {
                val payloadStart = starts[idx].second
                val payloadEnd = if (idx + 1 < starts.size) starts[idx + 1].first else annexB.size
                if (payloadStart >= payloadEnd) continue

                val nalType = annexB[payloadStart].toInt() and 0x1F
                if (nalType == 7 || nalType == 8) {
                    val nalBodyLen = payloadEnd - payloadStart
                    val normalized = ByteArray(4 + nalBodyLen)
                    normalized[0] = 0
                    normalized[1] = 0
                    normalized[2] = 0
                    normalized[3] = 1
                    System.arraycopy(annexB, payloadStart, normalized, 4, nalBodyLen)
                    if (nalType == 7 && sps == null) {
                        sps = normalized
                    } else if (nalType == 8 && pps == null) {
                        pps = normalized
                    }
                }
                if (sps != null && pps != null) break
            }

            val finalSps = sps ?: return null
            val finalPps = pps ?: return null
            return H264ParameterSets(spsWithStartCode = finalSps, ppsWithStartCode = finalPps)
        }
    }
}
