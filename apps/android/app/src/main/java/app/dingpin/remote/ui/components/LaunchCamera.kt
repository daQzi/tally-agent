package app.dingpin.remote.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import app.dingpin.remote.ui.theme.BrushedReelTokens

/** Animated "Tally Window" (哨灯视窗) brand mark matching Apple & Windows launch overlays. */
@Composable
internal fun LaunchCamera(modifier: Modifier, progress: () -> Float) {
    Canvas(modifier) {
        val time = progress()
        fun phase(start: Float, end: Float): Float {
            val t = ((time - start) / (end - start)).coerceIn(0f, 1f)
            return t * t * (3f - 2f * t)
        }

        val bodyReveal = phase(0f, 0.36f)
        val grooveSweep = phase(0.22f, 0.62f)
        val lamp = phase(0.55f, 1f)
        val alpha = 0.15f + 0.85f * bodyReveal

        val side = minOf(size.width, size.height)
        val scaleFactor = (side / 512f) * (0.93f + 0.07f * bodyReveal)
        val offsetX = (size.width - 512f * scaleFactor) / 2f
        val offsetY = (size.height - 512f * scaleFactor) / 2f

        translate(offsetX, offsetY) {
            scale(scaleFactor, Offset.Zero) {
                // 1. Deep anodized midnight-slate chassis
                drawRoundRect(
                    brush = Brush.verticalGradient(
                        listOf(
                            Color(0xFF2D3849),
                            Color(0xFF18202D),
                            Color(0xFF0E131C),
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
                            Color.White.copy(alpha = 0.24f),
                            Color.White.copy(alpha = 0.04f),
                            Color.Black.copy(alpha = 0.45f),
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
                drawRoundRect(
                    color = Color.Black.copy(alpha = 0.68f),
                    topLeft = Offset(52f, 52f),
                    size = Size(408f, 408f),
                    cornerRadius = CornerRadius(72f, 72f),
                    style = Stroke(4f),
                    alpha = alpha,
                )
                drawRoundRect(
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
                    topLeft = Offset(54f, 54f),
                    size = Size(404f, 404f),
                    cornerRadius = CornerRadius(70f, 70f),
                    alpha = alpha,
                )

                // 3. Recessed workbench window interior
                val innerLeft = 77f
                val innerTop = 77f
                val innerSize = 358f
                val innerBottom = innerTop + innerSize
                val innerRight = innerLeft + innerSize

                drawRoundRect(
                    brush = Brush.verticalGradient(
                        listOf(
                            Color(0xFF252E3C),
                            Color(0xFF1B222D),
                            Color(0xFF151B25),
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
                val sidebarX = innerLeft + innerSize * 0.255f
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
                    val groove = Color(0xFF080B12)
                    val hi = Color.White.copy(alpha = 0.11f)
                    if (hWidth > 0.5f) {
                        drawRect(groove, Offset(innerLeft, topBarY - 2f), Size(hWidth, 4f), alpha = alpha)
                        drawRect(hi, Offset(innerLeft, topBarY + 2f), Size(hWidth, 1.5f), alpha = alpha)
                    }
                    if (vHeight > 0.5f) {
                        drawRect(groove, Offset(sidebarX - 2f, topBarY), Size(4f, vHeight), alpha = alpha)
                        drawRect(hi, Offset(sidebarX + 2f, topBarY + 1.5f), Size(1.5f, vHeight), alpha = alpha)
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
                drawCircle(Color(0xFF3D1214), 20.5f, lampCenter, alpha = alpha)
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
                    alpha = alpha * (0.18f + 0.82f * lamp),
                )

                // Specular catchlight
                drawOval(
                    color = Color.White.copy(alpha = 0.62f * (0.35f + 0.65f * lamp)),
                    topLeft = Offset(lampCenter.x - 9.8f, lampCenter.y - 10.6f),
                    size = Size(11.4f, 7.8f),
                    alpha = alpha,
                )
            }
        }
    }
}
