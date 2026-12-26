package app.dingpin.remote.ui.components

import app.dingpin.remote.ui.theme.BrushedReelTokens
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.LocalDingPinColors
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * Flight Deck Design System Primitives (DESIGN.md):
 * - Near-black cockpit stage (#1C1C1E -> #262436 top violet shadow)
 * - White reading sheet (#FFFFFF, or #2A2A2E in dark mode) rising with 28dp top corners
 * - Hairline 0.5dp dividers, tabular figures, state-only capsules, and floating capsule tab bar
 *   where soft violet (#8E7CF8) marks ONLY the selected tab well.
 */

enum class FlightDeckStateTone {
    OK,
    CAUTION,
    ALERT,
    INFO,
    NEUTRAL
}

/** Adaptive Flight Deck stage: misty daylight lift in Light mode, violet-shadowed cockpit in Dark mode. */
@Composable
fun FlightDeckStageSurface(
    modifier: Modifier = Modifier,
    forceDark: Boolean = false,
    content: @Composable BoxScope.() -> Unit
) {
    val colors = LocalDingPinColors.current
    val dark = forceDark || colors.isDark
    val topColor = if (dark) colors.stageShadow else Color(0xFFEEEFF7)
    val baseColor = if (dark) colors.stageBg else colors.canvas
    Box(
        modifier = modifier.background(
            Brush.verticalGradient(
                0.0f to topColor,
                0.38f to baseColor,
                1.0f to baseColor
            )
        ),
        content = content
    )
}

/** Signature Flight Deck live point: 10-12dp green dot + 2dp white ring + soft 24dp radial glow. */
@Composable
fun FlightDeckLiveDot(
    color: Color = LocalDingPinColors.current.stateOk,
    active: Boolean = true,
    size: Dp = 10.dp,
    modifier: Modifier = Modifier
) {
    Box(
        modifier = modifier.size(size * 2.2f),
        contentAlignment = Alignment.Center
    ) {
        if (active) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                drawCircle(
                    brush = Brush.radialGradient(
                        0.0f to color.copy(alpha = 0.34f),
                        1.0f to Color.Transparent
                    )
                )
            }
        }
        Box(
            modifier = Modifier
                .size(size)
                .clip(CircleShape)
                .background(if (active) color else LocalDingPinColors.current.stageTertiary.copy(alpha = 0.45f))
                .border(if (active) 1.6.dp else 1.dp, if (active) Color.White else Color.Transparent, CircleShape)
        )
    }
}

/**
 * Flight Deck State Capsule (DESIGN.md §4):
 * - Filled 24dp capsule for OK (#1DB954), Caution (#F5A623 w/ #111114 ink), Alert (#E5383B)
 * - Quiet dot + text for Info (#2F7BF6) and Neutral states
 */
@Composable
fun FlightDeckStatePill(
    text: String,
    tone: FlightDeckStateTone,
    quiet: Boolean = false,
    onDarkStage: Boolean = false,
    modifier: Modifier = Modifier,
    onClick: (() -> Unit)? = null
) {
    val colors = LocalDingPinColors.current
    val useQuiet = quiet || tone == FlightDeckStateTone.INFO || tone == FlightDeckStateTone.NEUTRAL
    val darkSurface = onDarkStage && colors.isDark
    val toneColor = when (tone) {
        FlightDeckStateTone.OK -> colors.stateOk
        FlightDeckStateTone.CAUTION -> colors.stateCaution
        FlightDeckStateTone.ALERT -> colors.stateAlert
        FlightDeckStateTone.INFO -> colors.stateInfo
        FlightDeckStateTone.NEUTRAL -> if (darkSurface) colors.stageTertiary else colors.tertiary
    }
    val clickMod = if (onClick != null) modifier.clickable(onClick = onClick) else modifier

    if (useQuiet) {
        Row(
            modifier = clickMod.heightIn(min = 24.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(8.dp)
                    .border(2.dp, toneColor, CircleShape)
            )
            Text(
                text = text,
                color = if (darkSurface) colors.stageSecondary else colors.muted,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                style = TextStyle(fontFeatureSettings = "tnum")
            )
        }
    } else {
        val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
        val (pillBg, labelColor, pillBorder) = when (tone) {
            FlightDeckStateTone.CAUTION -> Triple(
                metal.chipButter,
                metal.chipButterInk,
                colors.stateCaution.copy(alpha = if (colors.isDark) 0.35f else 0.28f)
            )
            FlightDeckStateTone.OK -> Triple(
                metal.chipSage,
                metal.chipSageInk,
                colors.stateOk.copy(alpha = if (colors.isDark) 0.32f else 0.24f)
            )
            else -> Triple(toneColor, Color.White, Color.Transparent)
        }
        Row(
            modifier = clickMod
                .height(24.dp)
                .clip(CircleShape)
                .background(pillBg)
                .then(
                    if (pillBorder != Color.Transparent) Modifier.border(0.6.dp, pillBorder, CircleShape)
                    else Modifier
                )
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .clip(CircleShape)
                    .background(if (tone == FlightDeckStateTone.OK) colors.stateOk else if (tone == FlightDeckStateTone.CAUTION) colors.stateCaution else labelColor)
            )
            Text(
                text = text,
                color = labelColor,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                style = TextStyle(fontFeatureSettings = "tnum")
            )
        }
    }
}

/**
 * Understated hairline surface capsule for bound-host quota & plan tier (replaces loud solid amber pill).
 */
@Composable
fun FlightDeckQuotaPill(
    quotaText: String,
    planLabel: String,
    isPro: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    Row(
        modifier = modifier
            .height(28.dp)
            .clip(CircleShape)
            .background(colors.surface)
            .border(0.6.dp, colors.border, CircleShape)
            .clickable(onClick = onClick)
            .padding(start = 10.dp, end = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Text(
            text = quotaText,
            color = colors.muted,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            style = TextStyle(fontFeatureSettings = "tnum")
        )
        Box(
            modifier = Modifier
                .clip(CircleShape)
                .background(if (isPro) metal.chipSage else colors.tabWell)
                .padding(horizontal = 7.dp, vertical = 2.dp)
        ) {
            Text(
                text = planLabel,
                color = if (isPro) metal.chipSageInk else colors.ink,
                fontSize = 10.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1
            )
        }
        if (!isPro) {
            Text(
                text = "升级 ›",
                color = colors.selectedViolet,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(end = 3.dp)
            )
        }
    }
}

/**
 * Calm hairline surface pill for device lobby online summary (aligned with iOS).
 */
@Composable
fun FlightDeckOnlineSummaryPill(
    text: String,
    online: Boolean,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    Row(
        modifier = modifier
            .height(26.dp)
            .clip(CircleShape)
            .background(colors.surface)
            .border(0.6.dp, colors.border, CircleShape)
            .padding(horizontal = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        if (online) {
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .clip(CircleShape)
                    .background(colors.stateOk)
            )
        } else {
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .border(1.5.dp, colors.tertiary, CircleShape)
            )
        }
        Text(
            text = text,
            color = colors.muted,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            style = TextStyle(fontFeatureSettings = "tnum")
        )
    }
}

/** Flight Deck Polar / Radar Hairline Instrument decoration adapting cleanly to Light & Dark modes. */
@Composable
fun FlightDeckPolarDialBackdrop(
    active: Boolean = true,
    accentColor: Color = LocalDingPinColors.current.stateOk,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    Canvas(modifier = modifier) {
        val cx = size.width * 0.78f
        val cy = size.height * 0.56f
        val outerR = minOf(size.width, size.height) * 0.72f
        val ringColor = if (colors.isDark) colors.stageHairline.copy(alpha = 0.7f) else Color(0xFFD9D9E4)
        val majorTickColor = if (colors.isDark) colors.stageTertiary else Color(0xFFB4B4C4)
        val arcBaseColor = if (colors.isDark) Color.White else colors.ink

        // Concentric 0.5dp altitude rings
        listOf(0.35f, 0.68f, 1.0f).forEach { f ->
            drawCircle(
                color = ringColor,
                radius = outerR * f,
                center = Offset(cx, cy),
                style = Stroke(width = if (f == 1f) 1.dp.toPx() else 0.5.dp.toPx())
            )
        }
        // Crosshair axes
        drawLine(ringColor, Offset(cx - outerR, cy), Offset(cx + outerR, cy), strokeWidth = 0.5.dp.toPx())
        drawLine(ringColor, Offset(cx, cy - outerR), Offset(cx, cy + outerR), strokeWidth = 0.5.dp.toPx())

        // Outer degree ticks every 15 deg
        for (deg in 0 until 360 step 15) {
            val rad = deg * PI / 180.0
            val inner = outerR - if (deg % 45 == 0) 6.dp.toPx() else 3.dp.toPx()
            drawLine(
                color = if (deg % 45 == 0) majorTickColor else ringColor,
                start = Offset(cx + (cos(rad) * inner).toFloat(), cy + (sin(rad) * inner).toFloat()),
                end = Offset(cx + (cos(rad) * outerR).toFloat(), cy + (sin(rad) * outerR).toFloat()),
                strokeWidth = 0.8.dp.toPx()
            )
        }

        // Crisp orbital pass arc + live green point
        val arcPath = Path().apply {
            moveTo(cx - outerR * 0.78f, cy + outerR * 0.36f)
            quadraticTo(cx - outerR * 0.08f, cy - outerR * 0.64f, cx + outerR * 0.68f, cy - outerR * 0.28f)
        }
        drawPath(
            path = arcPath,
            color = arcBaseColor.copy(alpha = if (active) (if (colors.isDark) 0.88f else 0.68f) else 0.28f),
            style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round)
        )
        val dotCenter = Offset(cx + outerR * 0.08f, cy - outerR * 0.28f)
        if (active) {
            drawCircle(
                brush = Brush.radialGradient(
                    0.0f to accentColor.copy(alpha = 0.36f),
                    1.0f to Color.Transparent,
                    center = dotCenter,
                    radius = 18.dp.toPx()
                ),
                radius = 18.dp.toPx(),
                center = dotCenter
            )
        }
        drawCircle(
            color = if (active) accentColor else majorTickColor,
            radius = 4.5.dp.toPx(),
            center = dotCenter
        )
        drawCircle(
            color = Color.White,
            radius = 4.5.dp.toPx(),
            center = dotCenter,
            style = Stroke(width = 1.4.dp.toPx())
        )
    }
}

/** Flight Deck adaptive telemetry stat strip (#FFFFFF in Light, #2A2A2E in Dark). */
@Composable
fun FlightDeckStatStrip(
    items: List<Pair<String, String>>,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    val panelBg = if (colors.isDark) colors.stagePanel else colors.surface
    val borderCol = if (colors.isDark) colors.stageHairline else colors.border
    val labelCol = if (colors.isDark) colors.stageTertiary else colors.tertiary
    val valueCol = if (colors.isDark) Color.White else colors.ink

    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(panelBg)
            .border(0.6.dp, borderCol, RoundedCornerShape(18.dp))
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        items.forEachIndexed { idx, (label, value) ->
            if (idx > 0) {
                Box(
                    modifier = Modifier
                        .width(0.5.dp)
                        .height(26.dp)
                        .background(borderCol)
                )
            }
            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(horizontal = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Text(
                    text = label,
                    color = labelCol,
                    fontSize = 9.5.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = value,
                    color = valueCol,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    style = TextStyle(fontFeatureSettings = "tnum")
                )
            }
        }
    }
}

/** Flight Deck 28dp rising sheet over the dark cockpit stage. */
@Composable
fun FlightDeckRisingSheet(
    title: String? = null,
    meta: String? = null,
    showGrabber: Boolean = true,
    headerTrailing: (@Composable () -> Unit)? = null,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit
) {
    val colors = LocalDingPinColors.current
    val sheetShape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)
    val sheetBg = if (colors.isDark) colors.stagePanel else colors.surface

    Surface(
        color = sheetBg,
        shape = sheetShape,
        shadowElevation = if (colors.isDark) 0.dp else 6.dp,
        border = BorderStroke(0.6.dp, if (colors.isDark) colors.stageHairline else colors.border),
        modifier = modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            if (showGrabber) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = 8.dp, bottom = 4.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Box(
                        modifier = Modifier
                            .width(36.dp)
                            .height(4.dp)
                            .clip(CircleShape)
                            .background(colors.tertiary.copy(alpha = 0.4f))
                    )
                }
            }
            if (!title.isNullOrBlank() || !meta.isNullOrBlank() || headerTrailing != null) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = title.orEmpty(),
                        color = colors.ink,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-0.2).sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        if (!meta.isNullOrBlank()) {
                            Text(
                                text = meta,
                                color = colors.tertiary,
                                fontSize = 12.sp,
                                style = TextStyle(fontFeatureSettings = "tnum")
                            )
                        }
                        headerTrailing?.invoke()
                    }
                }
            }
            content()
        }
    }
}

/** 1dp dotted telemetry leader line connecting left/right values inside a row. */
@Composable
fun FlightDeckDottedLeader(
    color: Color = LocalDingPinColors.current.tertiary.copy(alpha = 0.55f),
    modifier: Modifier = Modifier
) {
    Canvas(modifier = modifier.height(2.dp)) {
        drawLine(
            color = color,
            start = Offset(0f, size.height / 2f),
            end = Offset(size.width, size.height / 2f),
            strokeWidth = 1.dp.toPx(),
            pathEffect = PathEffect.dashPathEffect(floatArrayOf(2.dp.toPx(), 4.dp.toPx()), 0f)
        )
    }
}

/** Flight Deck crisp button with 0.97 spring press feedback (zero comic drop-shadow). */
@Composable
fun FlightDeckPrimaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    enabled: Boolean = true,
    loading: Boolean = false,
    containerColor: Color? = null,
    contentColor: Color? = null,
    minHeight: Dp = 46.dp
) {
    val colors = LocalDingPinColors.current
    val haptic = LocalHapticFeedback.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed && enabled && !loading) 0.97f else 1f,
        animationSpec = spring(stiffness = Spring.StiffnessMediumLow, dampingRatio = 0.65f),
        label = "flightDeckBtnScale"
    )

    val bg = when {
        !enabled -> colors.recessed
        containerColor != null -> containerColor
        else -> colors.ctaStart
    }
    val fg = when {
        !enabled -> colors.muted
        contentColor != null -> contentColor
        else -> colors.ctaInk
    }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .scale(scale)
            .heightIn(min = minHeight)
            .clip(RoundedCornerShape(14.dp))
            .background(bg)
            .clickable(
                interactionSource = interactionSource,
                indication = null,
                enabled = enabled && !loading
            ) {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onClick()
            }
            .padding(horizontal = 16.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        if (loading) {
            CircularProgressIndicator(
                modifier = Modifier.size(18.dp),
                strokeWidth = 2.dp,
                color = fg
            )
        } else {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (icon != null) {
                    Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(17.dp))
                }
                Text(
                    text = text,
                    color = fg,
                    fontSize = 14.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

/** Flight Deck hairline secondary button. */
@Composable
fun FlightDeckSecondaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    enabled: Boolean = true,
    tintColor: Color? = null,
    minHeight: Dp = 42.dp
) {
    val colors = LocalDingPinColors.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed && enabled) 0.97f else 1f,
        animationSpec = spring(stiffness = Spring.StiffnessMediumLow, dampingRatio = 0.7f),
        label = "flightDeckSecondaryScale"
    )
    val fg = tintColor ?: colors.ink

    Box(
        modifier = modifier
            .scale(scale)
            .heightIn(min = minHeight)
            .clip(RoundedCornerShape(12.dp))
            .background(if (pressed) colors.recessed else colors.surface)
            .border(0.75.dp, colors.borderStrong, RoundedCornerShape(12.dp))
            .clickable(
                interactionSource = interactionSource,
                indication = null,
                enabled = enabled,
                onClick = onClick
            )
            .padding(horizontal = 14.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            if (icon != null) {
                Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(16.dp))
            }
            Text(
                text = text,
                color = fg,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/** Flight Deck hairline input field with subtle focus border. */
@Composable
fun FlightDeckTextField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    placeholder: String,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    trailing: (@Composable () -> Unit)? = null,
    visualTransformation: VisualTransformation = VisualTransformation.None,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    singleLine: Boolean = true
) {
    val colors = LocalDingPinColors.current
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        if (label.isNotBlank()) {
            Text(
                text = label,
                color = colors.muted,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium
            )
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 46.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(if (colors.isDark) colors.stageBg else colors.canvas)
                .border(0.75.dp, colors.borderStrong, RoundedCornerShape(12.dp))
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (leadingIcon != null) {
                Icon(
                    imageVector = leadingIcon,
                    contentDescription = null,
                    tint = colors.muted,
                    modifier = Modifier.size(17.dp)
                )
            }
            Box(modifier = Modifier.weight(1f)) {
                if (value.isEmpty()) {
                    Text(
                        text = placeholder,
                        color = colors.tertiary,
                        fontSize = 14.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                BasicTextField(
                    value = value,
                    onValueChange = onValueChange,
                    singleLine = singleLine,
                    visualTransformation = visualTransformation,
                    keyboardOptions = keyboardOptions,
                    cursorBrush = SolidColor(colors.ink),
                    textStyle = TextStyle(
                        color = colors.ink,
                        fontSize = 14.5.sp,
                        fontWeight = FontWeight.Medium
                    ),
                    modifier = Modifier.fillMaxWidth()
                )
            }
            trailing?.invoke()
        }
    }
}

/** Clean monochrome Flight Deck instrument control tile (Desktop / Terminal / Files / Privacy). */
@Composable
fun FlightDeckControlTile(
    title: String,
    subtitle: String,
    icon: ImageVector,
    stateTone: FlightDeckStateTone = FlightDeckStateTone.NEUTRAL,
    active: Boolean = false,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val haptic = LocalHapticFeedback.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.97f else 1f,
        animationSpec = spring(stiffness = Spring.StiffnessMedium, dampingRatio = 0.65f),
        label = "flightDeckTileScale"
    )
    val tileBg = when {
        pressed -> colors.recessed
        colors.isDark -> colors.stageBg
        else -> colors.canvas
    }
    val dotColor = when (stateTone) {
        FlightDeckStateTone.OK -> colors.stateOk
        FlightDeckStateTone.CAUTION -> colors.stateCaution
        FlightDeckStateTone.ALERT -> colors.stateAlert
        FlightDeckStateTone.INFO -> colors.stateInfo
        FlightDeckStateTone.NEUTRAL -> colors.tertiary
    }

    Column(
        modifier = modifier
            .scale(scale)
            .clip(RoundedCornerShape(16.dp))
            .background(tileBg)
            .border(0.75.dp, if (active) dotColor.copy(alpha = 0.55f) else colors.border, RoundedCornerShape(16.dp))
            .clickable(
                interactionSource = interactionSource,
                indication = null
            ) {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onClick()
            }
            .padding(horizontal = 14.dp, vertical = 13.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = colors.ink,
                modifier = Modifier.size(20.dp)
            )
            if (active || stateTone != FlightDeckStateTone.NEUTRAL) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(dotColor)
                )
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = title,
                color = colors.ink,
                fontSize = 14.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = subtitle,
                color = colors.muted,
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                style = TextStyle(fontFeatureSettings = "tnum")
            )
        }
    }
}

/** Flight Deck hairline 0.5dp horizontal divider. */
@Composable
fun FlightDeckHairline(
    onDarkStage: Boolean = false,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    HorizontalDivider(
        color = if (onDarkStage) colors.stageHairline else colors.border,
        thickness = 0.5.dp,
        modifier = modifier
    )
}
