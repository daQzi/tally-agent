package app.dingpin.remote.ui.components

import androidx.compose.ui.geometry.Offset
import app.dingpin.remote.ui.theme.BrushedReelTokens as T
import kotlin.math.*

// Stringers Edge Magnetic Quick Island, in dp. Mirror MagneticIslandMotion.swift.
internal class MagneticIslandMotion(val count: Int, val reduced: Boolean) {
    private class Spring(val k: Int, val c: Int) {
        var x = 0f
        var v = 0f
        fun step(target: Float, h: Float) {
            v += (-k * (x - target) - c * v) * h
            x += v * h
            if (abs(x - target) < 0.0001f && abs(v) < 0.001f) { x = target; v = 0f }
        }
    }

    private val button = Spring(T.islandButtonStiffness, T.islandButtonDamping)
    private val reveal = Spring(T.islandRevealStiffness, T.islandRevealDamping)
    private val magnet = Spring(T.islandMagnetStiffness, T.islandMagnetDamping)
    private val panel = Spring(T.islandSheetStiffness, T.islandSheetDamping)
    private val alert = Spring(T.islandAlertStiffness, T.islandAlertDamping)
    private val finger = Spring(T.islandContactStiffness, T.islandContactDamping)
    private val press = Spring(T.islandPressStiffness, T.islandPressDamping)
    private val glow = Spring(T.islandGlowStiffness, T.islandGlowDamping)
    private var elapsed = 0.0
    private var openedAt: Double? = null
    val ripples = mutableListOf<Pair<Offset, Double>>()
    var contact = Offset.Zero
    var center = 0f
    var dragging = false
    var expanded = false
    val sheet get() = max(0f, panel.x)
    val highlight get() = glow.x.coerceIn(0f, 1f)
    val checkScale get() = 0.82f + 0.18f * alert.x
    val checkAlpha get() = smooth(alert.x * 1.4f)
    val light get() = finger.x.coerceIn(0f, 1f) * (0.62f + 0.2f * press.x)
    val handleAlpha get() = max(0f, 1 - reveal.x * 3) * (1 - smooth(sheet * 4))
    val closeAlpha get() = smooth((button.x - 0.4f) / 0.5f)
    val headerAlpha get() = smooth((sheet - 0.5f) / 0.4f)
    val labelAlpha get() = magnet.x.coerceIn(0f, 1f) * (1 - smooth(sheet * 3))
    val fly get() = smooth((sheet - 0.05f) / 0.85f)
    val visible get() = expanded || dragging || reveal.x != 0f || panel.x != 0f || ripples.isNotEmpty()
    val atRest get() = !dragging && if (expanded) panel.x == 1f && alert.x == 1f else !visible

    private fun smooth(t: Float): Float {
        val x = t.coerceIn(0f, 1f)
        return x * x * (3 - 2 * x)
    }

    fun ripple(point: Offset) { if (!reduced) ripples.add(point to elapsed) }
    fun rippleProgress(time: Double) = min(1f, ((elapsed - time) * 1000 / T.islandRippleMs).toFloat())

    fun advance(seconds: Float) {
        val dt = seconds.coerceIn(0f, 1f / 20)
        elapsed += dt
        ripples.removeAll { elapsed - it.second > 0.6 }
        if (!expanded) openedAt = null else if (openedAt == null) openedAt = elapsed
        val showCheck = expanded && elapsed - (openedAt ?: elapsed) >= T.islandAlertDelayMs / 1000.0
        val open = if (dragging || expanded) 1f else 0f
        val held = if (dragging) 1f else 0f
        val shown = if (expanded) 1f else 0f
        if (reduced) {
            button.x = open; reveal.x = open; magnet.x = held
            panel.x = shown; glow.x = shown; alert.x = shown
            return
        }
        val steps = max(1, ceil(dt * T.islandStepHz - 1e-6f).toInt())
        val h = dt / steps
        repeat(steps) {
            button.step(open, h)
            reveal.step(open, h)
            magnet.step(held, h)
            panel.step(shown, h)
            alert.step(if (showCheck) 1f else 0f, h)
            finger.step(held, h)
            press.step(held, h)
            glow.step(shown, h)
        }
    }

    fun nearest(y: Float) = ((y - center) / T.islandSpacing + (count - 1) * 0.5f).roundToInt().coerceIn(0, count - 1)
    fun rowAlpha(index: Int, progress: Float) = smooth((progress - 0.42f - min(index, 7) * 0.035f) / 0.38f)

    class Profile(val depth: Float, val half: Float, val bulge: Float, val touchY: Float, val center: Float) {
        fun width(y: Float): Float {
            val e = half - abs(y - center)
            if (e <= 0 || depth <= 0) return 0f
            val rc = min(depth * 0.4f, 26f)
            val rv = min(depth * 0.6f, 40f)
            val base = when {
                e < rc -> rc - sqrt(rc * rc - e * e)
                e < rc + rv -> {
                    val q = rv - (e - rc)
                    depth - rv + sqrt(max(0f, rv * rv - q * q))
                }
                else -> depth
            }
            val dy = y - touchY
            return base + bulge * exp(-dy * dy / (2 * 50 * 50)) * (base / max(depth, 1f))
        }
    }

    fun profile(w: Float, h: Float): Profile {
        val pull = ((w - 33 - contact.x) * 0.55f).coerceIn(0f, 36f)
        val depth = max(0f, reveal.x) * T.islandDepth + smooth(sheet) * (w + 30) + max(0f, sheet - 1) * 60
        val half = 150 - (5 - count) * T.islandSpacing / 2 + 34 * reveal.x.coerceIn(0f, 1.3f)
        return Profile(depth, half + 10 * magnet.x + sheet * h * 1.7f,
            max(0f, magnet.x) * (8 + pull) * max(0f, 1 - sheet * 1.5f), contact.y, center)
    }

    data class Icon(val x: Float, val y: Float, val scale: Float, val opacity: Float, val ring: Float)

    fun icon(index: Int, selected: Boolean, w: Float, shape: Profile, listTop: Float): Icon {
        val m = magnet.x.coerceIn(0f, 1.2f)
        val offset = index - (count - 1) * 0.5f
        val base = center + offset * T.islandSpacing
        val dy = base - contact.y
        val pull = exp(-dy * dy / (2 * 36 * 36))
        val y = base + m * 15 * (dy / T.islandSpacing) * exp(-dy * dy / (2 * 80 * 80))
        val x = w - min(shape.width(y), 130f) + 33 + m * pull * 4
        val appear = max(smooth((reveal.x - 0.2f - abs(offset) * 0.08f) / 0.5f), smooth(sheet))
        val arc = sin(fly * PI.toFloat()) * -24 * if (selected) 1.6f else 1f
        val scale = (1 + 0.42f * m * pull) * (0.4f + 0.6f * appear)
        val focus = maxOf(pull * m, 1 - m * 0.55f, fly)
        val row = listTop + index * (T.islandRowHeight + T.islandRowGap) + T.islandRowHeight / 2
        return Icon(x + (58 - x) * fly, y + (row - y) * fly + arc,
            scale + (1 - scale) * fly, min(1f, appear * (0.45f + 0.55f * focus)),
            (m * pull * (1 - fly * 2)).coerceIn(0f, 1f))
    }
}
