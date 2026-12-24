package app.dingpin.remote.core.gesture

import androidx.compose.runtime.withFrameNanos
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.hypot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

enum class ScrollPhase(val raw: Int) {
    NONE(0),
    BEGAN(1),
    CHANGED(2),
    ENDED(4)
}

enum class MomentumPhase(val raw: Int) {
    NONE(0),
    BEGIN(1),
    CONTINUE(2),
    END(3)
}

/**
 * Pure 60/120Hz exponential inertial scroll physics engine & velocity tracker.
 * Decouples gesture tracking and momentum emission from Composables and JNI calls.
 */
class InertialScrollEngine(
    private val scope: CoroutineScope,
    private val onEmitScroll: (nx: Float, ny: Float, dx: Float, dy: Float, scrollPhase: Int, momentumPhase: Int) -> Unit
) {
    companion object {
        const val DEFAULT_DECAY_RATE = 3.6f // per second (~280ms half-life feel)
        const val MIN_VELOCITY_PX_PER_SEC = 55f
        const val STOP_SPEED_THRESHOLD = 18f
        const val VELOCITY_SMOOTH_ALPHA = 0.42f
        const val VELOCITY_WINDOW_NANOS = 80_000_000L
        const val MAX_VELOCITY_SAMPLES = 16

        data class VelocitySample(val dx: Float, val dy: Float, val nanos: Long)

        /** Pure step helper exposed for deterministic JVM unit tests. */
        fun decayStep(vx: Float, vy: Float, dtSeconds: Float, decayRate: Float = DEFAULT_DECAY_RATE): Pair<Float, Float> {
            val factor = exp((-decayRate * dtSeconds.coerceIn(0f, 0.05f)).toDouble()).toFloat()
            return (vx * factor) to (vy * factor)
        }

        /** Sliding 80ms window velocity estimator resilient to finger-lift jitter spikes. */
        fun estimateVelocity(samples: List<VelocitySample>, nowNanos: Long): Pair<Float, Float> {
            val cutoff = nowNanos - VELOCITY_WINDOW_NANOS
            val recent = samples.filter { it.nanos >= cutoff }
            if (recent.isEmpty()) return 0f to 0f
            val firstNanos = recent.first().nanos
            val lastNanos = recent.last().nanos
            if (nowNanos - lastNanos >= VELOCITY_WINDOW_NANOS) return 0f to 0f
            var sumDx = 0f
            var sumDy = 0f
            for (sample in recent) {
                sumDx += sample.dx
                sumDy += sample.dy
            }
            val dtSec = if (recent.size == 1) {
                ((nowNanos - firstNanos).coerceIn(12_000_000L, 50_000_000L)) / 1_000_000_000f
            } else {
                ((lastNanos - firstNanos).coerceAtLeast(12_000_000L)) / 1_000_000_000f
            }
            return (sumDx / dtSec) to (sumDy / dtSec)
        }
    }

    private var momentumJob: Job? = null
    private var lastAnchorNx = 0.5f
    private var lastAnchorNy = 0.5f
    private val velocitySamples = ArrayDeque<VelocitySample>(MAX_VELOCITY_SAMPLES)
    private var lastSampleNanos = 0L
    private var activeGestureStarted = false

    val isCoasting: Boolean
        get() = momentumJob?.isActive == true

    fun cancelMomentumAndBrake(): Boolean {
        val wasActive = momentumJob?.isActive == true
        momentumJob?.cancel()
        momentumJob = null
        velocitySamples.clear()
        if (wasActive) {
            onEmitScroll(lastAnchorNx, lastAnchorNy, 0f, 0f, ScrollPhase.NONE.raw, MomentumPhase.END.raw)
        }
        return wasActive
    }

    fun onScrollBegan(nx: Float, ny: Float, nowNanos: Long = System.nanoTime()) {
        cancelMomentumAndBrake()
        lastAnchorNx = nx.coerceIn(0f, 1f)
        lastAnchorNy = ny.coerceIn(0f, 1f)
        velocitySamples.clear()
        lastSampleNanos = nowNanos
        activeGestureStarted = true
        onEmitScroll(lastAnchorNx, lastAnchorNy, 0f, 0f, ScrollPhase.BEGAN.raw, MomentumPhase.NONE.raw)
    }

    fun onScrollDelta(nx: Float, ny: Float, dx: Float, dy: Float, nowNanos: Long = System.nanoTime()) {
        if (!activeGestureStarted) {
            onScrollBegan(nx, ny, nowNanos)
        }
        lastAnchorNx = nx.coerceIn(0f, 1f)
        lastAnchorNy = ny.coerceIn(0f, 1f)
        val elapsed = nowNanos - lastSampleNanos
        if (elapsed >= 100_000_000L) {
            velocitySamples.clear()
        }
        lastSampleNanos = nowNanos
        velocitySamples.addLast(VelocitySample(dx, dy, nowNanos))
        val cutoff = nowNanos - VELOCITY_WINDOW_NANOS
        while (velocitySamples.size > MAX_VELOCITY_SAMPLES || (velocitySamples.isNotEmpty() && velocitySamples.first().nanos < cutoff)) {
            velocitySamples.removeFirst()
        }
        onEmitScroll(lastAnchorNx, lastAnchorNy, dx, dy, ScrollPhase.CHANGED.raw, MomentumPhase.NONE.raw)
    }

    fun onScrollEnded(nowNanos: Long = System.nanoTime(), cancelled: Boolean = false) {
        if (!activeGestureStarted) return
        activeGestureStarted = false
        onEmitScroll(lastAnchorNx, lastAnchorNy, 0f, 0f, ScrollPhase.ENDED.raw, MomentumPhase.NONE.raw)

        val (estVx, estVy) = if (cancelled || nowNanos - lastSampleNanos >= VELOCITY_WINDOW_NANOS) {
            0f to 0f
        } else {
            estimateVelocity(velocitySamples, nowNanos)
        }
        velocitySamples.clear()
        val speed = hypot(estVx.toDouble(), estVy.toDouble()).toFloat()
        // Holding still before lifting stops the page. Don't swallow the next tap to brake stale velocity.
        if (cancelled || speed < MIN_VELOCITY_PX_PER_SEC) {
            return
        }

        val initialVx = estVx.coerceIn(-4500f, 4500f)
        val initialVy = estVy.coerceIn(-4500f, 4500f)

        momentumJob?.cancel()
        momentumJob = scope.launch {
            var curVx = initialVx
            var curVy = initialVy
            var prevNanos = 0L
            var firstFrame = true
            while (true) {
                val stopped = withFrameNanos { frameNanos ->
                    if (prevNanos == 0L) {
                        prevNanos = frameNanos
                        return@withFrameNanos false
                    }
                    val dt = ((frameNanos - prevNanos).coerceIn(1_000_000L, 50_000_000L)) / 1_000_000_000f
                    prevNanos = frameNanos
                    val (nxV, nyV) = decayStep(curVx, curVy, dt)
                    curVx = nxV
                    curVy = nyV
                    val dx = curVx * dt
                    val dy = curVy * dt
                    val remSpeed = hypot(curVx.toDouble(), curVy.toDouble()).toFloat()
                    if (remSpeed < STOP_SPEED_THRESHOLD || (abs(dx) < 0.08f && abs(dy) < 0.08f)) {
                        onEmitScroll(lastAnchorNx, lastAnchorNy, 0f, 0f, ScrollPhase.NONE.raw, MomentumPhase.END.raw)
                        true
                    } else {
                        val mPhase = if (firstFrame) MomentumPhase.BEGIN.raw else MomentumPhase.CONTINUE.raw
                        firstFrame = false
                        onEmitScroll(lastAnchorNx, lastAnchorNy, dx, dy, ScrollPhase.NONE.raw, mPhase)
                        false
                    }
                }
                if (stopped) break
            }
        }
    }
}
