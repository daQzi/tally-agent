package app.dingpin.remote.ui.theme

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.unit.dp

@Composable
internal fun BrushedReelBackdrop(modifier: Modifier, isDark: Boolean) {
    Box(modifier.brushedReel(isDark))
}

internal fun Modifier.brushedReel(isDark: Boolean): Modifier = drawWithCache {
    val p = if (isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val bg = Brush.verticalGradient(listOf(p.plateTop, p.plateMid))
    onDrawBehind {
        drawRect(bg)
    }
}

internal fun Modifier.engravedLine(isDark: Boolean): Modifier = subtleEngravedLine(isDark, alpha = 1f)

internal fun Modifier.subtleEngravedLine(isDark: Boolean, alpha: Float = 0.55f): Modifier = drawWithCache {
    val p = if (isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val line = Size(size.width, 0.75.dp.toPx())
    onDrawBehind {
        drawRect(p.engraveDark.copy(alpha = alpha), size = line)
    }
}

internal fun reelPlateBorder(isDark: Boolean): BorderStroke {
    val p = if (isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    return BorderStroke(0.8.dp, p.engraveDark.copy(alpha = if (isDark) 0.9f else 0.85f))
}

internal fun Modifier.reelKnob(isDark: Boolean, selected: Boolean = false): Modifier = drawWithCache {
    val p = if (isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val fill = if (isDark) Color(0xFF1F2636) else Color(0xFFFFFFFF)
    val accent = if (isDark) Color(0xFF60A5FA) else Color(0xFF2563EB)
    val ringColor = if (selected) accent else p.engraveDark
    val ringWidth = (if (selected) 1.5.dp else 0.75.dp).toPx()
    onDrawBehind {
        val radius = (size.minDimension / 2f).coerceAtLeast(0f)
        drawCircle(fill, radius)
        drawCircle(ringColor, (radius - ringWidth / 2f).coerceAtLeast(0f), style = Stroke(ringWidth))
    }
}

internal fun Modifier.tapeReel(isDark: Boolean): Modifier = drawWithCache {
    val p = if (isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val r = size.minDimension * 0.49f
    val c = Offset(size.width / 2, size.height / 2)
    val face = Brush.radialGradient(listOf(p.plateTop, p.plateBottom), c, r.coerceAtLeast(1f))
    fun sector(outer: Float) = Path().apply {
        arcTo(Rect(c, r * outer), 70f, 40f, true)
        arcTo(Rect(c, r * 0.32f), 110f, -40f, false)
        close()
    }
    val sleeve = sector(0.83f)
    val tape = sector(0.68f)
    onDrawBehind {
        drawCircle(face, r)
        drawCircle(p.engraveDark, r, style = Stroke(1.dp.toPx()))
        repeat(3) { i -> rotate(i * 120f) {
            drawPath(sleeve, p.sleeve)
            drawPath(tape, p.strip)
            drawCircle(p.engraveDark, r * 0.026f, c + Offset(0f, r * 0.31f))
        } }
        drawCircle(p.knobLow, r * 0.22f)
        drawCircle(p.engraveDark, r * 0.22f, style = Stroke(1.dp.toPx()))
    }
}
