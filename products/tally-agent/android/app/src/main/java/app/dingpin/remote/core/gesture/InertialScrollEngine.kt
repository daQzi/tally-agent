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

        /** Pure step helper exposed for deterministic JVM unit tests. */
        fun decayStep(vx: Float, vy: Float, dtSeconds: Float, decayRate: Float = DEFAULT_DECAY_RATE): Pair<Float, Float> {
            val factor = exp((-decayRate * dtSeconds.coerceIn(0f, 0.05f)).toDouble()).toFloat()
            return (vx * factor) to (vy * factor)
        }
    }

    private var momentumJob: Job? = null
    private var lastAnchorNx = 0.5f
    private var lastAnchorNy = 0.5f
    private var velX = 0f
    private var velY = 0f
    private var lastSampleNanos = 0L
    private var activeGestureStarted = false

    val isCoasting: Boolean
        get() = momentumJob?.isActive == true

    fun cancelMomentumAndBrake(): Boolean {
        val wasActive = momentumJob?.isActive == true
        momentumJob?.cancel()
        momentumJob = null
        velX = 0f
        velY = 0f
        if (wasActive) {
            onEmitScroll(lastAnchorNx, lastAnchorNy, 0f, 0f, ScrollPhase.NONE.raw, MomentumPhase.END.raw)
        }
        return wasActive
    }

    fun onScrollBegan(nx: Float, ny: Float, nowNanos: Long = System.nanoTime()) {
        cancelMomentumAndBrake()
        lastAnchorNx = nx.coerceIn(0f, 1f)
        lastAnchorNy = ny.coerceIn(0f, 1f)
        velX = 0f
        velY = 0f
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
        if (elapsed >= 100_000_000L) { velX = 0f; velY = 0f }
        val dtSec = if (elapsed > 0L) elapsed.coerceAtLeast(4_000_000L) / 1_000_000_000f else 1f / 60f
        lastSampleNanos = nowNanos
        val instVx = dx / dtSec
        val instVy = dy / dtSec
        velX = velX * (1f - VELOCITY_SMOOTH_ALPHA) + instVx * VELOCITY_SMOOTH_ALPHA
        velY = velY * (1f - VELOCITY_SMOOTH_ALPHA) + instVy * VELOCITY_SMOOTH_ALPHA
        onEmitScroll(lastAnchorNx, lastAnchorNy, dx, dy, ScrollPhase.CHANGED.raw, MomentumPhase.NONE.raw)
    }

    fun onScrollEnded(nowNanos: Long = System.nanoTime(), cancelled: Boolean = false) {
        if (!activeGestureStarted) return
        activeGestureStarted = false
        onEmitScroll(lastAnchorNx, lastAnchorNy, 0f, 0f, ScrollPhase.ENDED.raw, MomentumPhase.NONE.raw)

        val speed = hypot(velX.toDouble(), velY.toDouble()).toFloat()
        // Holding still before lifting stops the page. Don't swallow the next tap to brake stale velocity.
        if (cancelled || nowNanos - lastSampleNanos >= 100_000_000L || speed < MIN_VELOCITY_PX_PER_SEC) {
            velX = 0f
            velY = 0f
            return
        }

        val initialVx = velX.coerceIn(-4500f, 4500f)
        val initialVy = velY.coerceIn(-4500f, 4500f)
        velX = 0f
        velY = 0f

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
