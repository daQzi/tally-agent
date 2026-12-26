package app.dingpin.remote.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import app.dingpin.remote.ui.theme.BrushedReelTokens
import kotlin.math.PI
import kotlin.math.sin
import kotlin.math.sqrt

/** Animated "Tally Window" (哨灯视窗) brand mark matching Apple & Windows launch overlays. */
@Composable
internal fun LaunchCamera(modifier: Modifier, progress: () -> Float) {
    // Centre of the 23-unit metal bezel, starting directly above the LED.
    val track = remember {
        val path = Path().apply {
            moveTo(377f, 65.5f)
            lineTo(124f, 65.5f)
            cubicTo(91.7f, 65.5f, 65.5f, 91.7f, 65.5f, 124f)
            lineTo(65.5f, 388f)
            cubicTo(65.5f, 420.3f, 91.7f, 446.5f, 124f, 446.5f)
            lineTo(388f, 446.5f)
            cubicTo(420.3f, 446.5f, 446.5f, 420.3f, 446.5f, 388f)
            lineTo(446.5f, 124f)
            cubicTo(446.5f, 91.7f, 420.3f, 65.5f, 388f, 65.5f)
            lineTo(377f, 65.5f)
        }
        PathMeasure().apply { setPath(path, false) }
    }
    val segment = remember { Path() }
    Canvas(modifier) {
        val motionMs = (BrushedReelTokens.launchMs - BrushedReelTokens.launchFadeMs).toFloat()
        val time = progress() * motionMs
        fun phase(start: Float, end: Float): Float {
            val t = ((time - start) / (end - start)).coerceIn(0f, 1f)
            return t * t * (3f - 2f * t)
        }

        val traceEnd = BrushedReelTokens.launchTraceMs.toFloat()
        val ignition = BrushedReelTokens.launchIgniteMs.toFloat()
        val bodyReveal = phase(0f, traceEnd * 0.55f)
        val grooveSweep = phase(traceEnd * 0.42f, traceEnd)
        val trace = 0.32f * (time / traceEnd).coerceIn(0f, 1f) + 0.68f * phase(0f, traceEnd)
        val drop = phase(traceEnd, ignition)
        val lamp = phase(ignition, BrushedReelTokens.launchLitMs.toFloat())
        val ring = phase(ignition, motionMs)
        val alpha = 0.58f + 0.42f * bodyReveal

        fun section(from: Float, to: Float): Path {
            segment.reset()
            track.getSegment(from.coerceAtLeast(0f) * track.length, to * track.length, segment)
            return segment
        }

        val side = minOf(size.width, size.height)
        val scaleFactor = (side / 512f) * (0.966f + 0.034f * bodyReveal)
        val offsetX = (size.width - 512f * scaleFactor) / 2f
        val offsetY = (size.height - 512f * scaleFactor) / 2f

        translate(offsetX, offsetY) {
            scale(scaleFactor, Offset.Zero) {
                // 1. Deep anodized Flight Deck midnight-slate chassis
                drawRoundRect(
                    brush = Brush.verticalGradient(
                        listOf(
                            Color(0xFF2D354A),
                            Color(0xFF1A1E2D),
                            Color(0xFF0E111A),
                        ),
                        startY = 0f,
                        endY = 512f,
                    ),
                    topLeft = Offset.Zero,
                    size = Size(512f, 512f),
                    cornerRadius = CornerRadius(114f, 114f),
                    alpha = alpha,
                )
                drawRoundRect(
                    brush = Brush.verticalGradient(
                        listOf(
                            Color.White.copy(alpha = 0.26f),
                            Color.White.copy(alpha = 0.04f),
                            Color.Black.copy(alpha = 0.48f),
                        ),
                        startY = 0f,
                        endY = 512f,
                    ),
                    topLeft = Offset(2f, 2f),
                    size = Size(508f, 508f),
                    cornerRadius = CornerRadius(112f, 112f),
                    style = Stroke(3.5f),
                    alpha = alpha,
                )

                // 2. Machined brushed-silver inner bezel
                drawPath(section(0f, 1f), Color.Black.copy(alpha = 0.62f), alpha, style = Stroke(28f))
                drawPath(
                    path = section(0f, trace),
                    brush = Brush.linearGradient(
                        colorStops = arrayOf(
                            0.00f to Color(0xFFF5F7FC),
                            0.24f to Color(0xFFD1D9E3),
                            0.52f to Color(0xFF9EA8B8),
                            0.80f to Color(0xFFE0E8F0),
                            1.00f to Color(0xFFB0BAC9),
                        ),
                        start = Offset(54f, 54f),
                        end = Offset(458f, 458f),
                    ),
                    style = Stroke(23f, cap = StrokeCap.Round),
                    alpha = alpha,
                )

                // 3. Recessed Flight Deck workbench window interior
                val innerLeft = 77f
                val innerTop = 77f
                val innerSize = 358f
                val innerBottom = innerTop + innerSize
                val innerRight = innerLeft + innerSize

                drawRoundRect(
                    brush = Brush.verticalGradient(
                        listOf(
                            Color(0xFF262436),
                            Color(0xFF1B1D28),
                            Color(0xFF14161F),
                        ),
                        startY = innerTop,
                        endY = innerBottom,
                    ),
                    topLeft = Offset(innerLeft, innerTop),
                    size = Size(innerSize, innerSize),
                    cornerRadius = CornerRadius(47f, 47f),
                    alpha = alpha,
                )

                val topBarY = innerTop + innerSize * 0.285f
                val sidebarX = innerLeft + innerSize * 0.245f
                val innerClip = Path().apply {
                    addRoundRect(
                        RoundRect(
                            Rect(innerLeft, innerTop, innerRight, innerBottom),
                            CornerRadius(47f, 47f),
                        )
                    )
                }
                clipPath(innerClip) {
                    val hWidth = innerSize * grooveSweep
                    val vHeight = (innerBottom - topBarY) * grooveSweep
                    val groove = Color(0xFF080A12)
                    val hi = Color.White.copy(alpha = 0.11f)
                    if (hWidth > 0.5f) {
                        drawRect(groove, Offset(innerLeft, topBarY - 2f), Size(hWidth, 4f), alpha = alpha)
                        drawRect(hi, Offset(innerLeft, topBarY + 2f), Size(hWidth, 1.5f), alpha = alpha)
                    }
                    if (vHeight > 0.5f) {
                        drawRect(groove, Offset(sidebarX - 2f, topBarY), Size(4f, vHeight), alpha = alpha)
                        drawRect(hi, Offset(sidebarX + 2f, topBarY + 1.5f), Size(1.5f, vHeight), alpha = alpha)
                    }
                    if (grooveSweep > 0.02f) {
                        val paneCx = (sidebarX + innerRight) / 2f - 4f
                        val paneCy = (topBarY + innerBottom) / 2f
                        val promptAlpha = alpha * grooveSweep
                        val chevronPath = Path().apply {
                            moveTo(paneCx - 65f, paneCy - 40f)
                            lineTo(paneCx - 17f, paneCy)
                            lineTo(paneCx - 65f, paneCy + 40f)
                        }
                        val chevronShadow = Path().apply {
                            moveTo(paneCx - 65f, paneCy - 37f)
                            lineTo(paneCx - 17f, paneCy + 3f)
                            lineTo(paneCx - 65f, paneCy + 43f)
                        }
                        val promptStroke = Stroke(width = 21f, cap = StrokeCap.Round, join = StrokeJoin.Round)
                        drawPath(chevronShadow, Color.Black.copy(alpha = 0.45f), alpha = promptAlpha, style = promptStroke)
                        drawLine(
                            color = Color.Black.copy(alpha = 0.45f),
                            start = Offset(paneCx + 1f, paneCy + 43f),
                            end = Offset(paneCx + 65f, paneCy + 43f),
                            strokeWidth = 21f,
                            cap = StrokeCap.Round,
                            alpha = promptAlpha,
                        )
                        drawPath(
                            path = chevronPath,
                            brush = Brush.verticalGradient(
                                listOf(Color(0xFFF5F7FC), Color(0xFFB6C0D4)),
                                startY = paneCy - 48f,
                                endY = paneCy + 48f,
                            ),
                            alpha = promptAlpha,
                            style = promptStroke,
                        )
                        drawLine(
                            brush = Brush.verticalGradient(
                                listOf(Color(0xFFA89BFF), Color(0xFF8571F5)),
                                startY = paneCy + 26f,
                                endY = paneCy + 56f,
                            ),
                            start = Offset(paneCx + 1f, paneCy + 40f),
                            end = Offset(paneCx + 65f, paneCy + 40f),
                            strokeWidth = 21f,
                            cap = StrokeCap.Round,
                            alpha = promptAlpha,
                        )
                    }
                    drawRoundRect(
                        color = Color.Black.copy(alpha = 0.75f),
                        topLeft = Offset(innerLeft, innerTop),
                        size = Size(innerSize, innerSize),
                        cornerRadius = CornerRadius(47f, 47f),
                        style = Stroke(5f),
                        alpha = alpha,
                    )
                }

                // 4. Signal-Red Tally Lamp ignition
                val lampCenter = Offset(innerRight - 58f, (innerTop + topBarY) / 2f)
                val red = BrushedReelTokens.light.signal
                if (lamp > 0.01f) {
                    val spillRadius = 88f * (0.65f + 0.35f * lamp)
                    drawCircle(
                        brush = Brush.radialGradient(
                            colorStops = arrayOf(
                                0.00f to red.copy(alpha = 0.48f * lamp),
                                0.45f to red.copy(alpha = 0.16f * lamp),
                                1.00f to Color.Transparent,
                            ),
                            center = lampCenter,
                            radius = spillRadius,
                        ),
                        radius = spillRadius,
                        center = lampCenter,
                    )
                }

                // Machined metallic socket ring
                drawCircle(Color.Black.copy(alpha = 0.65f), 28f, lampCenter, alpha = alpha)
                drawCircle(
                    brush = Brush.linearGradient(
                        listOf(Color(0xFFEBF0F7), Color(0xFF737D8C), Color(0xFFCCD4E0)),
                        start = Offset(lampCenter.x - 26f, lampCenter.y - 26f),
                        end = Offset(lampCenter.x + 26f, lampCenter.y + 26f),
                    ),
                    radius = 26f,
                    center = lampCenter,
                    alpha = alpha,
                )

                // Unlit LED base + lit crimson dome
                drawCircle(BrushedReelTokens.dark.ledOff, 20.5f, lampCenter, alpha = alpha)
                drawCircle(
                    brush = Brush.radialGradient(
                        colorStops = arrayOf(
                            0.00f to Color(0xFFFFD1C7),
                            0.34f to Color(0xFFFF5747),
                            0.76f to Color(0xFFED2929),
                            1.00f to Color(0xFF9E0F14),
                        ),
                        center = Offset(lampCenter.x - 4.5f, lampCenter.y - 4.5f),
                        radius = 23.5f,
                    ),
                    radius = 20.5f,
                    center = lampCenter,
                    alpha = alpha * lamp,
                )

                // Specular catchlight
                drawOval(
                    color = Color.White.copy(alpha = 0.62f * (0.35f + 0.65f * lamp)),
                    topLeft = Offset(lampCenter.x - 9.8f, lampCenter.y - 10.6f),
                    size = Size(11.4f, 7.8f),
                    alpha = alpha,
                )

                fun glow(center: Offset, radius: Float, tint: Color) {
                    val brush = Brush.radialGradient(listOf(tint, tint.copy(alpha = 0f)), center, radius)
                    drawCircle(brush, radius, center)
                }
                if (lamp < 1f) {
                    val ice = Color(0xFF6BC4FF)
                    fun tail(fraction: Float, width: Float, tint: Color) {
                        drawPath(section(trace - fraction, trace), tint, alpha * (1f - drop),
                            style = Stroke(width, cap = StrokeCap.Round))
                    }
                    tail(0.19f, 26f, ice.copy(alpha = 0.64f))
                    tail(0.10f, 11f, Color.White.copy(alpha = 0.72f))
                    tail(0.04f, 4f, Color.White)
                    val tip = track.getPosition(trace * track.length)
                    val point = Offset(tip.x + 6f * sin(PI.toFloat() * drop), tip.y + (lampCenter.y - tip.y) * drop)
                    val light = if (drop > 0.55f) Color(0xFFFF8A47) else ice
                    val strength = alpha * (1f - lamp)
                    glow(point, 82f, light.copy(alpha = 0.66f * strength))
                    glow(point, 36f, light.copy(alpha = strength))
                    drawCircle(Color.White, 15f - 5f * drop, point, strength, style = Stroke(2.5f))
                    drawCircle(Color.White, 5f, point, strength)
                }
                if (lamp > 0f && ring < 1f) {
                    val strength = lamp * (1f - ring)
                    glow(lampCenter, 134f, red.copy(alpha = 0.44f * strength))
                    glow(lampCenter, 35f, Color(0xFFFF9500).copy(alpha = 0.62f * strength))
                    drawCircle(red, 23f + 105f * sqrt(ring), lampCenter, 0.8f * strength, style = Stroke(2.8f))
                    drawCircle(Color.White, 7f, lampCenter, 0.78f * strength)
                }
            }
        }
    }
}
