package app.dingpin.remote.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.LocalDingPinColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * 60fps Stringers Motion Primitives adapted cleanly to Flight Deck tokens (DESIGN.md):
 * 1. HoldToConfirmFillButton       (hold-to-confirm-fill-button)
 * 2. SendPaperPlaneButton          (send-paper-plane-micro-flight)
 * 3. DynamicPillToastBanner        (dynamic-pill-toast-notification)
 * 4. SonarVoicePulseButton         (deep-sapphire-sonar-pulse)
 * 5. ListeningAuroraEdgeGlow       (listening-aurora-edge-glow)
 * 6. SwipeToActionSpringRow        (swipe-to-action-spring-row)
 * 7. EdgeMagneticQuickIslandShell  (edge-magnetic-quick-island)
 */

// 1) Hold-to-Confirm Liquid Wave Fill Button (防误触长按蓄力按钮)
@Composable
fun HoldToConfirmFillButton(
    text: String,
    holdingHint: String = "继续按住确认…",
    nudgeText: String = "请长按 1 秒确认",
    doneText: String = "已确认",
    holdDurationMs: Long = 1150L,
    accentColor: Color = LocalDingPinColors.current.stateAlert,
    modifier: Modifier = Modifier,
    height: Dp = 48.dp,
    enabled: Boolean = true,
    onConfirmed: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    var isHolding by remember { mutableStateOf(false) }
    var isDone by remember { mutableStateOf(false) }
    var showNudge by remember { mutableStateOf(false) }
    val fill = remember { Animatable(0f) }
    val shakeX = remember { Animatable(0f) }
    var wavePhase by remember { mutableFloatStateOf(0f) }

    val squeeze by animateFloatAsState(
        targetValue = if (isHolding) 1f else 0f,
        animationSpec = spring(stiffness = 420f, dampingRatio = 0.62f),
        label = "holdSqueeze"
    )

    LaunchedEffect(isHolding) {
        if (!isHolding) return@LaunchedEffect
        val startMs = System.currentTimeMillis()
        while (isActive && isHolding && !isDone) {
            val elapsed = System.currentTimeMillis() - startMs
            val p = (elapsed.toFloat() / holdDurationMs.toFloat()).coerceIn(0f, 1f)
            // Accelerating pressure curve matching hold-to-confirm-fill-button
            val curved = p * (0.72f + 0.28f * p)
            fill.snapTo(curved)
            wavePhase += 0.22f + 0.16f * curved
            if (p >= 1f) {
                isDone = true
                isHolding = false
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                onConfirmed()
                delay(900L)
                isDone = false
                fill.snapTo(0f)
                break
            }
            delay(16L)
        }
    }

    val trembleX = if (isHolding) (fill.value.pow(2.4f) * 2.4f * sin(wavePhase * 3.1f)) else 0f

    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(height)
            .graphicsLayer {
                scaleX = 1f - 0.025f * squeeze
                scaleY = 1f - 0.055f * squeeze
                translationX = shakeX.value + trembleX
            }
            .clip(RoundedCornerShape(14.dp))
            .background(if (colors.isDark) colors.stagePanel else colors.surface)
            .border(
                width = 0.85.dp,
                color = if (isHolding || isDone) accentColor else accentColor.copy(alpha = 0.45f),
                shape = RoundedCornerShape(14.dp)
            )
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                detectTapGestures(
                    onPress = {
                        if (isDone) return@detectTapGestures
                        showNudge = false
                        isHolding = true
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        tryAwaitRelease()
                        if (!isDone && isHolding) {
                            val progressAtRelease = fill.value
                            isHolding = false
                            scope.launch {
                                fill.animateTo(0f, spring(stiffness = 140f, dampingRatio = 0.72f))
                            }
                            if (progressAtRelease > 0.05f && progressAtRelease < 0.96f) {
                                showNudge = true
                                scope.launch {
                                    shakeX.snapTo(0f)
                                    shakeX.animateTo(10f, tween(45))
                                    shakeX.animateTo(-8f, tween(55))
                                    shakeX.animateTo(5f, tween(50))
                                    shakeX.animateTo(0f, spring(stiffness = 700f, dampingRatio = 0.5f))
                                    delay(950L)
                                    showNudge = false
                                }
                            }
                        }
                    }
                )
            },
        contentAlignment = Alignment.Center
    ) {
        // Liquid wave fill canvas
        Canvas(modifier = Modifier.fillMaxSize()) {
            val p = if (isDone) 1f else fill.value
            if (p > 0.002f) {
                val edge = p * (size.width + 18f) - 9f
                val amp = (if (isHolding) 1f else 0.45f) *
                    (p * 6f).coerceAtMost(1f) * ((1f - p) * 8f).coerceAtMost(1f)
                val path = Path().apply {
                    moveTo(0f, 0f)
                    val steps = 24
                    for (i in 0..steps) {
                        val u = i.toFloat() / steps
                        val y = size.height * u
                        val wave = amp * (7f * sin(u * 5.2f + wavePhase) + 3.2f * sin(u * 9.4f - wavePhase * 1.4f))
                        lineTo(edge + wave, y)
                    }
                    lineTo(0f, size.height)
                    close()
                }
                drawPath(path = path, color = if (isDone) colors.stateOk else accentColor)
            }
        }

        val filledEnough = isDone || fill.value > 0.48f
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
            modifier = Modifier.padding(horizontal = 16.dp)
        ) {
            if (isDone) {
                Icon(Icons.Rounded.Check, contentDescription = null, tint = Color.White, modifier = Modifier.size(17.dp))
            }
            Text(
                text = when {
                    isDone -> doneText
                    isHolding -> holdingHint
                    showNudge -> nudgeText
                    else -> text
                },
                color = if (filledEnough) Color.White else accentColor,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

// 2) Send Paper Plane Micro-Flight Button (发送按钮纸飞机起飞反馈)
@Composable
fun SendPaperPlaneButton(
    text: String,
    sentText: String = "已发送",
    enabled: Boolean,
    modifier: Modifier = Modifier,
    height: Dp = 44.dp,
    compactWhenDisabled: Boolean = false,
    onSend: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    var stage by remember { mutableStateOf(0) } // 0=idle, 1=launching, 2=sent
    val flightProgress = remember { Animatable(0f) }
    val isCompact = compactWhenDisabled && !enabled && stage == 0

    val bg = when {
        stage == 2 -> colors.stateOk
        !enabled -> if (colors.isDark) colors.surface else colors.recessed
        else -> colors.ctaStart
    }
    val fg = when {
        stage == 2 -> Color.White
        !enabled -> colors.muted
        else -> colors.ctaInk
    }

    Box(
        modifier = modifier
            .animateContentSize(animationSpec = spring(stiffness = 420f, dampingRatio = 0.78f))
            .then(if (isCompact) Modifier.size(height) else Modifier.height(height))
            .clip(RoundedCornerShape(12.dp))
            .background(bg)
            .then(
                if (isCompact) {
                    Modifier.border(0.75.dp, colors.border, RoundedCornerShape(12.dp))
                } else {
                    Modifier
                }
            )
            .clickable(enabled = enabled && stage == 0) {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                scope.launch {
                    stage = 1
                    flightProgress.snapTo(0f)
                    flightProgress.animateTo(1f, tween(durationMillis = 360))
                    stage = 2
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    onSend()
                    delay(420L)
                    stage = 0
                    flightProgress.snapTo(0f)
                }
            }
            .padding(horizontal = if (isCompact) 0.dp else 14.dp),
        contentAlignment = Alignment.Center
    ) {
        val p = flightProgress.value
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(if (isCompact) 0.dp else 6.dp)
        ) {
            if (stage == 2) {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = null,
                    tint = fg,
                    modifier = Modifier.size(16.dp)
                )
            } else {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.Send,
                    contentDescription = text,
                    tint = fg,
                    modifier = Modifier
                        .size(if (isCompact) 17.dp else 15.dp)
                        .graphicsLayer {
                            translationX = if (stage == 1) p * 28.dp.toPx() else 0f
                            translationY = if (stage == 1) (-sin(p * PI) * 14f - p * 8f).toFloat() else 0f
                            rotationZ = if (stage == 1) -28f * p else 0f
                            scaleX = if (stage == 1) (1f - 0.3f * p) else 1f
                            scaleY = if (stage == 1) (1f - 0.3f * p) else 1f
                            alpha = if (stage == 1) (1f - p * 0.85f) else 1f
                        }
                )
            }
            if (!isCompact) {
                Text(
                    text = if (stage == 2) sentText else text,
                    color = fg,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

// 3) Dynamic Pill Toast Notification (悬浮通知灵动胶囊横幅)
@Composable
fun DynamicPillToastBanner(
    message: String?,
    onDismiss: () -> Unit = {},
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    var dragY by remember(message) { mutableFloatStateOf(0f) }

    AnimatedVisibility(
        visible = !message.isNullOrBlank(),
        enter = slideInVertically(
            initialOffsetY = { -it - 40 },
            animationSpec = spring(stiffness = 340f, dampingRatio = 0.66f)
        ) + scaleIn(
            initialScale = 0.78f,
            animationSpec = spring(stiffness = 380f, dampingRatio = 0.64f)
        ) + fadeIn(tween(140)),
        exit = slideOutVertically(
            targetOffsetY = { -it - 30 },
            animationSpec = tween(180)
        ) + scaleOut(targetScale = 0.86f, animationSpec = tween(160)) + fadeOut(tween(150)),
        modifier = modifier
    ) {
        message?.let { text ->
            val isError = text.contains("失败") || text.contains("错误") || text.contains("无法") || text.contains("未")
            val dotColor = if (isError) colors.stateCaution else colors.stateOk
            Surface(
                color = colors.stageBg.copy(alpha = 0.96f),
                shape = CircleShape,
                shadowElevation = 10.dp,
                border = BorderStroke(0.6.dp, colors.stageHairline),
                modifier = Modifier
                    .offset { IntOffset(0, dragY.roundToInt()) }
                    .pointerInput(message) {
                        detectVerticalDragGestures(
                            onDragEnd = {
                                if (dragY < -28f) onDismiss()
                                dragY = 0f
                            },
                            onDragCancel = { dragY = 0f },
                            onVerticalDrag = { _, dragAmount ->
                                dragY = (dragY + dragAmount).coerceIn(-64f, 20f)
                            }
                        )
                    }
                    .clickable(onClick = onDismiss)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FlightDeckLiveDot(color = dotColor, active = true, size = 7.dp)
                    Text(
                        text = text,
                        color = Color.White,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
    }
}

// 4) Deep Sapphire Sonar Pulse Voice Button (声波雷达监听按钮)
@Composable
fun SonarVoicePulseButton(
    isListening: Boolean,
    label: String,
    listeningLabel: String,
    modifier: Modifier = Modifier,
    height: Dp = 44.dp,
    onClick: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val haptic = LocalHapticFeedback.current
    val infinite = rememberInfiniteTransition(label = "sonarPulse")
    val wave1 by infinite.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1250, easing = LinearEasing), RepeatMode.Restart),
        label = "sonarWave1"
    )
    val wave2 by infinite.animateFloat(
        initialValue = 0.5f,
        targetValue = 1.5f,
        animationSpec = infiniteRepeatable(tween(1250, easing = LinearEasing), RepeatMode.Restart),
        label = "sonarWave2"
    )
    val scale by animateFloatAsState(
        targetValue = if (isListening) 1.01f else 1f,
        animationSpec = spring(stiffness = 380f, dampingRatio = 0.55f),
        label = "sonarScale"
    )

    Box(
        modifier = modifier
            .scale(scale)
            .height(height)
            .clip(RoundedCornerShape(12.dp))
            .background(if (isListening) colors.stateInfo else colors.recessed)
            .border(
                width = 0.75.dp,
                color = if (isListening) colors.selectedViolet else colors.border,
                shape = RoundedCornerShape(12.dp)
            )
            .clickable {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                onClick()
            },
        contentAlignment = Alignment.Center
    ) {
        if (isListening) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val center = Offset(size.width * 0.22f, size.height / 2f)
                val maxR = size.width * 0.65f
                listOf(wave1, wave2 % 1f).forEach { progress ->
                    val radius = 10.dp.toPx() + progress * maxR
                    val alpha = (1f - progress).pow(1.6f) * 0.55f
                    drawCircle(
                        color = Color.White.copy(alpha = alpha),
                        radius = radius,
                        center = center,
                        style = Stroke(width = 1.6.dp.toPx())
                    )
                }
            }
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(horizontal = 12.dp)
        ) {
            Icon(
                imageVector = if (isListening) Icons.Rounded.Close else Icons.Rounded.Mic,
                contentDescription = null,
                tint = if (isListening) Color.White else colors.ink,
                modifier = Modifier.size(16.dp)
            )
            Text(
                text = if (isListening) listeningLabel else label,
                color = if (isListening) Color.White else colors.ink,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/**
 * WeChat-style Hold-to-Talk bar: press & hold to record, slide up > 56dp to cancel,
 * release to transcribe into the editable draft.
 */
@Composable
fun WeChatHoldToTalkButton(
    isListening: Boolean,
    isTranscribing: Boolean,
    isCancelZone: Boolean,
    hasPermission: Boolean,
    idleLabel: String = "按住 说话",
    holdingLabel: String = "松开 转写 · 上滑取消",
    cancelLabel: String = "松开手指，取消录音",
    transcribingLabel: String = "正在转写…",
    modifier: Modifier = Modifier,
    height: Dp = 44.dp,
    onCancelZoneChanged: (Boolean) -> Unit,
    onRequestPermission: () -> Unit,
    onStartRecording: () -> Unit,
    onFinishRecording: () -> Unit,
    onCancelRecording: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    val cancelThresholdPx = with(density) { 56.dp.toPx() }

    val latestTranscribing by rememberUpdatedState(isTranscribing)
    val latestHasPermission by rememberUpdatedState(hasPermission)
    val latestOnCancelZone by rememberUpdatedState(onCancelZoneChanged)
    val latestOnRequestPerm by rememberUpdatedState(onRequestPermission)
    val latestOnStart by rememberUpdatedState(onStartRecording)
    val latestOnFinish by rememberUpdatedState(onFinishRecording)
    val latestOnCancel by rememberUpdatedState(onCancelRecording)

    var isPressed by remember { mutableStateOf(false) }
    val active = isListening || isPressed

    val infinite = rememberInfiniteTransition(label = "wechatHoldPulse")
    val wave1 by infinite.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1250, easing = LinearEasing), RepeatMode.Restart),
        label = "wechatWave1"
    )
    val wave2 by infinite.animateFloat(
        initialValue = 0.5f,
        targetValue = 1.5f,
        animationSpec = infiniteRepeatable(tween(1250, easing = LinearEasing), RepeatMode.Restart),
        label = "wechatWave2"
    )
    val scale by animateFloatAsState(
        targetValue = if (active) 0.985f else 1f,
        animationSpec = spring(stiffness = 420f, dampingRatio = 0.65f),
        label = "wechatHoldScale"
    )

    val bgColor = when {
        isTranscribing -> colors.recessed
        active && isCancelZone -> colors.vermilion
        active -> colors.stateInfo
        else -> if (colors.isDark) colors.elevated else colors.surface
    }
    val fgColor = when {
        isTranscribing -> colors.muted
        active -> Color.White
        else -> colors.ink
    }
    val borderColor = when {
        active && isCancelZone -> colors.vermilion
        active -> colors.selectedViolet
        else -> colors.borderStrong
    }

    Box(
        modifier = modifier
            .scale(scale)
            .height(height)
            .clip(RoundedCornerShape(12.dp))
            .background(bgColor)
            .border(width = 0.8.dp, color = borderColor, shape = RoundedCornerShape(12.dp))
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    if (latestTranscribing) {
                        while (true) {
                            val ev = awaitPointerEvent()
                            if (ev.changes.all { !it.pressed }) break
                        }
                        return@awaitEachGesture
                    }
                    if (!latestHasPermission) {
                        latestOnRequestPerm()
                        while (true) {
                            val ev = awaitPointerEvent()
                            if (ev.changes.all { !it.pressed }) break
                        }
                        return@awaitEachGesture
                    }

                    down.consume()
                    val startY = down.position.y
                    var inCancel = false
                    isPressed = true
                    latestOnCancelZone(false)
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    latestOnStart()

                    var cancelledBySystem = false
                    while (true) {
                        val event = awaitPointerEvent()
                        val change = event.changes.firstOrNull { it.id == down.id } ?: event.changes.firstOrNull()
                        if (change == null || !change.pressed) {
                            if (change == null) cancelledBySystem = true
                            break
                        }
                        change.consume()
                        val dy = change.position.y - startY
                        val nextCancel = dy < -cancelThresholdPx
                        if (nextCancel != inCancel) {
                            inCancel = nextCancel
                            latestOnCancelZone(inCancel)
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        }
                    }

                    isPressed = false
                    latestOnCancelZone(false)
                    if (inCancel || cancelledBySystem) {
                        latestOnCancel()
                    } else {
                        latestOnFinish()
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        if (active && !isCancelZone && !isTranscribing) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val center = Offset(size.width * 0.22f, size.height / 2f)
                val maxR = size.width * 0.65f
                listOf(wave1, wave2 % 1f).forEach { progress ->
                    val radius = 10.dp.toPx() + progress * maxR
                    val alpha = (1f - progress).pow(1.6f) * 0.50f
                    drawCircle(
                        color = Color.White.copy(alpha = alpha),
                        radius = radius,
                        center = center,
                        style = Stroke(width = 1.6.dp.toPx())
                    )
                }
            }
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(horizontal = 12.dp)
        ) {
            Icon(
                imageVector = if (active && isCancelZone) Icons.Rounded.Close else Icons.Rounded.Mic,
                contentDescription = null,
                tint = fgColor,
                modifier = Modifier.size(16.dp)
            )
            Text(
                text = when {
                    isTranscribing -> transcribingLabel
                    active && isCancelZone -> cancelLabel
                    active -> holdingLabel
                    else -> idleLabel
                },
                color = fgColor,
                fontSize = 13.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

/**
 * WeChat-style floating recording HUD displaying live audio waveform bars, elapsed seconds,
 * partial preview, and slide-up cancel warning.
 */
@Composable
fun WeChatVoiceRecordingHud(
    isListening: Boolean,
    isTranscribing: Boolean,
    isCancelZone: Boolean,
    rmsLevel: Float,
    partialText: String = "",
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    var elapsedSec by remember { mutableIntStateOf(0) }
    LaunchedEffect(isListening) {
        if (!isListening) {
            elapsedSec = 0
            return@LaunchedEffect
        }
        elapsedSec = 0
        while (isActive && isListening) {
            delay(1_000L)
            elapsedSec += 1
        }
    }

    AnimatedVisibility(
        visible = isListening || isTranscribing,
        enter = fadeIn(tween(140)) + scaleIn(initialScale = 0.94f, animationSpec = tween(140)),
        exit = fadeOut(tween(120)) + scaleOut(targetScale = 0.96f, animationSpec = tween(120)),
        modifier = modifier
    ) {
        val bg = when {
            isTranscribing -> colors.stagePanel
            isCancelZone -> colors.vermilion
            else -> colors.stageBg
        }
        Surface(
            color = bg.copy(alpha = 0.96f),
            shape = RoundedCornerShape(14.dp),
            border = BorderStroke(0.7.dp, Color.White.copy(alpha = 0.14f)),
            shadowElevation = 8.dp,
            modifier = Modifier.fillMaxWidth()
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                if (isListening && !isCancelZone) {
                    val infinite = rememberInfiniteTransition(label = "hudBars")
                    val phase by infinite.animateFloat(
                        initialValue = 0f,
                        targetValue = (2f * PI).toFloat(),
                        animationSpec = infiniteRepeatable(tween(900, easing = LinearEasing), RepeatMode.Restart),
                        label = "hudBarPhase"
                    )
                    val level = rmsLevel.coerceIn(0.12f, 1f)
                    Canvas(modifier = Modifier.width(34.dp).height(20.dp)) {
                        val count = 7
                        val barW = 2.6.dp.toPx()
                        val gap = (size.width - barW * count) / (count - 1).coerceAtLeast(1)
                        for (i in 0 until count) {
                            val env = 0.55f + 0.45f * sin(phase + i * 0.9f)
                            val h = (size.height * (0.22f + 0.78f * level * env)).coerceIn(3.dp.toPx(), size.height)
                            val left = i * (barW + gap)
                            val top = (size.height - h) / 2f
                            drawRoundRect(
                                color = Color.White,
                                topLeft = Offset(left, top),
                                size = Size(barW, h),
                                cornerRadius = CornerRadius(barW / 2f, barW / 2f)
                            )
                        }
                    }
                } else {
                    Icon(
                        imageVector = if (isCancelZone) Icons.Rounded.Close else Icons.Rounded.Mic,
                        contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(18.dp)
                    )
                }

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        text = when {
                            isTranscribing -> "正在转写语音，完成后自动填入草稿…"
                            isCancelZone -> "松开手指，取消本次录音"
                            else -> "正在录音 · 上滑取消，松开转写"
                        },
                        color = Color.White,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (!isCancelZone && !isTranscribing && partialText.isNotBlank() && !partialText.startsWith("正在录音")) {
                        Text(
                            text = partialText,
                            color = Color.White.copy(alpha = 0.78f),
                            fontSize = 11.5.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }

                if (isListening) {
                    val mins = elapsedSec / 60
                    val secs = elapsedSec % 60
                    Text(
                        text = String.format("%02d:%02d", mins, secs),
                        color = Color.White.copy(alpha = 0.9f),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium
                    )
                }
            }
        }
    }
}

// 5) Listening Aurora Edge Glow (底部声波极光监听光弧)
@Composable
fun ListeningAuroraEdgeGlow(
    active: Boolean,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    val alpha by animateFloatAsState(
        targetValue = if (active) 1f else 0f,
        animationSpec = spring(stiffness = 220f, dampingRatio = 0.8f),
        label = "auroraAlpha"
    )
    if (alpha <= 0.01f) return

    val infinite = rememberInfiniteTransition(label = "auroraWave")
    val phase by infinite.animateFloat(
        initialValue = 0f,
        targetValue = (2f * PI).toFloat(),
        animationSpec = infiniteRepeatable(tween(2200, easing = LinearEasing), RepeatMode.Restart),
        label = "auroraPhase"
    )

    Canvas(
        modifier = modifier
            .fillMaxWidth()
            .height(22.dp)
            .alpha(alpha)
    ) {
        val w = size.width
        val h = size.height
        val drift = (sin(phase) * w * 0.14f)
        drawRect(
            brush = Brush.radialGradient(
                0.0f to colors.stateInfo.copy(alpha = 0.55f),
                0.45f to colors.selectedViolet.copy(alpha = 0.35f),
                1.0f to Color.Transparent,
                center = Offset(w * 0.5f + drift, h * 1.15f),
                radius = w * 0.62f
            )
        )
        // Bright audio waveform crest along bottom edge
        val crest = Path().apply {
            moveTo(0f, h - 2.dp.toPx())
            val steps = 36
            for (i in 0..steps) {
                val u = i.toFloat() / steps
                val env = sin(u * PI).toFloat().pow(1.4f)
                val y = h - 3.dp.toPx() - env * (5.dp.toPx() + 4.dp.toPx() * sin(u * 10f + phase * 2f))
                lineTo(u * w, y)
            }
        }
        drawPath(
            path = crest,
            brush = Brush.horizontalGradient(
                listOf(Color.Transparent, colors.stateInfo, colors.selectedViolet, colors.stateOk, Color.Transparent)
            ),
            style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
        )
    }
}

// 6) Swipe-to-Action Spring Row (侧滑快捷操作弹性行)
@Composable
fun SwipeToActionSpringRow(
    canSwipeRight: Boolean,
    rightActionLabel: String,
    rightActionIcon: ImageVector,
    rightActionColor: Color,
    onSwipeRightAction: () -> Unit,
    canSwipeLeft: Boolean,
    leftActionLabel: String,
    leftActionIcon: ImageVector,
    leftActionColor: Color,
    onSwipeLeftAction: () -> Unit,
    revealLeftButtonOnSwipe: Boolean = false,
    modifier: Modifier = Modifier,
    content: @Composable BoxScope.() -> Unit
) {
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val thresholdPx = with(density) { 82.dp.toPx() }
    val revealPx = with(density) { 88.dp.toPx() }
    val deepSwipePx = with(density) { 150.dp.toPx() }
    val maxDragPx = with(density) { if (revealLeftButtonOnSwipe) 172.dp.toPx() else 126.dp.toPx() }

    val offsetX = remember { Animatable(0f) }
    var crossedDetent by remember { mutableStateOf(false) }

    Box(modifier = modifier.fillMaxWidth()) {
        // Revealed background tray
        val x = offsetX.value
        if (abs(x) > 2f) {
            val isRight = x > 0f
            val progress = (abs(x) / thresholdPx).coerceIn(0f, 1.15f)
            val bg = if (isRight) rightActionColor else leftActionColor
            val icon = if (isRight) rightActionIcon else leftActionIcon
            val label = if (isRight) rightActionLabel else leftActionLabel

            Box(
                modifier = Modifier
                    .matchParentSize()
                    .background(
                        if (!isRight && revealLeftButtonOnSwipe) bg
                        else bg.copy(alpha = (0.14f + 0.86f * progress.coerceAtMost(1f)))
                    )
                    .then(
                        if (!isRight && revealLeftButtonOnSwipe) {
                            Modifier.clickable {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                scope.launch {
                                    offsetX.animateTo(0f, spring(stiffness = 420f, dampingRatio = 0.82f))
                                    onSwipeLeftAction()
                                }
                            }
                        } else {
                            Modifier
                        }
                    ),
                contentAlignment = if (isRight) Alignment.CenterStart else Alignment.CenterEnd
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 18.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    val fg = if (!isRight && revealLeftButtonOnSwipe) Color.White else if (progress >= 0.72f) Color.White else bg
                    Icon(
                        imageVector = icon,
                        contentDescription = label,
                        tint = fg,
                        modifier = Modifier
                            .size(18.dp)
                            .scale(0.82f + 0.24f * progress.coerceAtMost(1.1f))
                    )
                    Text(
                        text = label,
                        color = fg,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }

        // Foreground row with resisted overscroll + spring snap
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .offset { IntOffset(offsetX.value.roundToInt(), 0) }
                .pointerInput(canSwipeRight, canSwipeLeft, revealLeftButtonOnSwipe) {
                    detectHorizontalDragGestures(
                        onHorizontalDrag = { _, dragAmount ->
                            scope.launch {
                                val next = offsetX.value + dragAmount
                                val allowed = when {
                                    next > 0f && !canSwipeRight -> next * 0.12f
                                    next < 0f && !canSwipeLeft -> next * 0.12f
                                    abs(next) > thresholdPx -> {
                                        val sign = if (next > 0f) 1f else -1f
                                        val over = abs(next) - thresholdPx
                                        sign * (thresholdPx + over * 0.45f).coerceAtMost(maxDragPx)
                                    }
                                    else -> next
                                }
                                offsetX.snapTo(allowed)
                                val nowCrossed = (allowed > thresholdPx && canSwipeRight) ||
                                    (allowed < -(if (revealLeftButtonOnSwipe) revealPx * 0.65f else thresholdPx) && canSwipeLeft)
                                if (nowCrossed && !crossedDetent) {
                                    crossedDetent = true
                                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                } else if (!nowCrossed) {
                                    crossedDetent = false
                                }
                            }
                        },
                        onDragEnd = {
                            val current = offsetX.value
                            crossedDetent = false
                            scope.launch {
                                when {
                                    current >= thresholdPx && canSwipeRight -> {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onSwipeRightAction()
                                        offsetX.animateTo(0f, spring(stiffness = 380f, dampingRatio = 0.72f))
                                    }
                                    revealLeftButtonOnSwipe && current <= -deepSwipePx && canSwipeLeft -> {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onSwipeLeftAction()
                                        offsetX.animateTo(0f, spring(stiffness = 380f, dampingRatio = 0.72f))
                                    }
                                    revealLeftButtonOnSwipe && current <= -(revealPx * 0.45f) && canSwipeLeft -> {
                                        offsetX.animateTo(-revealPx, spring(stiffness = 420f, dampingRatio = 0.78f))
                                    }
                                    !revealLeftButtonOnSwipe && current <= -thresholdPx && canSwipeLeft -> {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onSwipeLeftAction()
                                        offsetX.animateTo(0f, spring(stiffness = 380f, dampingRatio = 0.72f))
                                    }
                                    else -> {
                                        offsetX.animateTo(0f, spring(stiffness = 380f, dampingRatio = 0.72f))
                                    }
                                }
                            }
                        },
                        onDragCancel = {
                            crossedDetent = false
                            scope.launch {
                                offsetX.animateTo(0f, spring(stiffness = 380f, dampingRatio = 0.72f))
                            }
                        }
                    )
                },
            content = content
        )
    }
}

// 7) Edge Magnetic Quick Island Shell (侧边磁吸快捷灵动条容器)
@Composable
fun EdgeMagneticQuickIslandShell(
    expanded: Boolean,
    onExpand: () -> Unit,
    modifier: Modifier = Modifier,
    collapsedContent: @Composable RowScopeWrapper.() -> Unit,
    expandedContent: @Composable () -> Unit
) {
    val colors = LocalDingPinColors.current
    val corner by animateDpAsState(
        targetValue = if (expanded) 22.dp else 18.dp,
        animationSpec = spring(stiffness = 340f, dampingRatio = 0.68f),
        label = "islandCorner"
    )
    val scale by animateFloatAsState(
        targetValue = if (expanded) 1f else 0.96f,
        animationSpec = spring(stiffness = 420f, dampingRatio = 0.64f),
        label = "islandScale"
    )

    Surface(
        color = colors.stageBg.copy(alpha = if (expanded) 0.90f else 0.72f),
        shape = RoundedCornerShape(corner),
        border = BorderStroke(0.65.dp, colors.stageHairline.copy(alpha = 0.85f)),
        shadowElevation = if (expanded) 10.dp else 4.dp,
        modifier = modifier.scale(scale)
    ) {
        if (!expanded) {
            Row(
                modifier = Modifier
                    .clickable(onClick = onExpand)
                    .height(30.dp)
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                RowScopeWrapper(this).collapsedContent()
            }
        } else {
            expandedContent()
        }
    }
}

class RowScopeWrapper(val scope: androidx.compose.foundation.layout.RowScope)
