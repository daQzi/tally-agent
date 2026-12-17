package app.dingpin.remote.ui.components

import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.protocol.CompanionPinSummary
import app.dingpin.remote.ui.screens.Base64AppIcon
import app.dingpin.remote.ui.screens.rememberBase64Bitmap
import app.dingpin.remote.ui.theme.BrushedReelTokens as T
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.reelKnob
import kotlinx.coroutines.delay
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr
import kotlin.math.*

@Composable
internal fun MagneticWindowIsland(viewModel: OpenUUViewModel, windows: List<CompanionPinSummary>, remote: Boolean) {
    val pins = windows.filterNot { it.isFullDesktop }
    if (pins.isEmpty()) return
    val view = LocalView.current
    val reduced = remember(view) {
        Settings.Global.getFloat(view.context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    BoxWithConstraints(Modifier.fillMaxSize().systemBarsPadding().clipToBounds()) {
        val w = maxWidth.value
        val h = maxHeight.value
        val count = min(pins.size, (h / T.islandSpacing - 1).toInt().coerceIn(1, 5))
        key(pins.map { it.id }, w, h, reduced, remote) {
            val motion = remember { MagneticIslandMotion(count, reduced) }
            val midpoint = h * 0.56f
            var selection by remember { mutableStateOf<String?>(null) }
            var held by remember { mutableStateOf(false) }
            var expanded by remember { mutableStateOf(false) }
            var frame by remember { mutableLongStateOf(0) }
            val manager = LocalAccessibilityManager.current
            val label = tr("ws.switch_window")
            val listState = rememberLazyListState()
            fun close() { expanded = false; selection = null; held = false }
            LaunchedEffect(expanded, listState.isScrollInProgress, listState.firstVisibleItemIndex) {
                if (expanded && !listState.isScrollInProgress) {
                    val timeout = T.islandIdleSeconds * 1000L
                    delay(manager?.calculateRecommendedTimeoutMillis(timeout, containsControls = true) ?: timeout)
                    close()
                }
            }
            BackHandler(enabled = expanded) { close() }
            LaunchedEffect(held, expanded) {
                motion.dragging = held
                motion.expanded = expanded
                motion.advance(0f)
                frame++
                var previous = withFrameNanos { it }
                while (!motion.atRest && !reduced) {
                    withFrameNanos { now ->
                        motion.advance((now - previous) / 1_000_000_000f)
                        previous = now
                        frame++
                    }
                }
            }
            val inset = WindowInsets.systemBars.asPaddingValues().calculateTopPadding().value
            val listTop = if (h < 500) 66f else max(76f, 128 - inset)
            val profile = remember(frame) { motion.profile(w, h) }
            val contour = remember(profile) { IslandContour(profile) }
            if (motion.handleAlpha > 0) {
                IslandHandle(Modifier.align(Alignment.TopEnd).offset(y = (midpoint - 32).dp), motion.handleAlpha, reduced)
            }
            if (motion.visible) {
                val colors = LocalDingPinColors.current
                // Draw the thin edge directly; a generic border would cache a screen-sized bitmap per frame.
                Canvas(Modifier.fillMaxSize()) {
                    val outline = contour.createOutline(size, layoutDirection, this)
                    drawPath(outline.path, colors.capsuleBg)
                    val rim = Brush.verticalGradient(listOf(Color.Transparent, Color.White.copy(0.34f),
                        T.dark.sleeve.copy(0.3f), Color.Transparent),
                        (profile.center - profile.half) * density, (profile.center + profile.half) * density)
                    drawPath(outline.path, rim, style = Stroke(1.2.dp.toPx()))
                }
                if (motion.sheet > 0.02f) {
                    val thumbnails by viewModel.pinThumbnails.collectAsState()
                    val interactive = expanded && motion.fly == 1f
                    Column(Modifier.fillMaxSize().clip(contour).background(colors.capsuleBg)
                        .clickable(enabled = interactive) { close() }.semantics { paneTitle = label }) {
                        Row(Modifier.fillMaxWidth().height(listTop.dp).padding(start = 26.dp, end = 26.dp, top = (listTop - 62).dp, bottom = 6.dp)
                            .offset(x = ((1 - motion.headerAlpha) * 30).dp).alpha(motion.headerAlpha),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(label, color = colors.capsuleInk, fontSize = 23.sp, fontWeight = FontWeight.Light,
                                maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            IconButton(onClick = { close() }, modifier = Modifier.alpha(motion.closeAlpha)) {
                                Icon(Icons.Rounded.Close, tr("btn.close"), tint = colors.capsuleInk)
                            }
                        }
                        val fly = motion.fly
                        val highlight = motion.highlight
                        val checkAlpha = motion.checkAlpha
                        val checkScale = motion.checkScale
                        val progress = motion.sheet
                        LazyColumn(Modifier.fillMaxWidth(), state = listState, userScrollEnabled = interactive,
                            contentPadding = PaddingValues(start = 26.dp, end = 26.dp, bottom = 22.dp),
                            verticalArrangement = Arrangement.spacedBy(T.islandRowGap.dp)) {
                            itemsIndexed(pins, key = { _, pin -> pin.id }) { index, pin ->
                                val alpha = motion.rowAlpha(index, progress)
                                val selected = selection == pin.id
                                val shape = RoundedCornerShape(18.dp)
                                Row(Modifier.fillMaxWidth().semantics { this.selected = selected }
                                    .offset(x = ((1 - alpha) * 46).dp).alpha(alpha).clip(shape)
                                    .background(Color.White.copy(if (selected) 0.085f + 0.075f * highlight else 0.085f))
                                    .border(1.6.dp, T.dark.sleeve.copy(if (selected) 0.9f * highlight else 0f), shape)
                                    .clickable(enabled = interactive) {
                                        close()
                                        if (remote) viewModel.openWatchedPinRemote(pin)
                                        else viewModel.openPinDetail(pin.id)
                                    }.heightIn(min = T.islandRowHeight.dp).padding(horizontal = 13.dp),
                                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(11.dp)) {
                                    WindowBadge(pin, Modifier.alpha(if (index < count && fly < 1) 0f else 1f))
                                    Column(Modifier.weight(1f)) {
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                            Text(pin.appName, color = colors.capsuleInk, fontSize = 16.sp, maxLines = 1,
                                                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                            if (pin.isWatching) Icon(Icons.Rounded.Visibility, tr("home.watching_on"), Modifier.size(14.dp), tint = colors.capsuleInk)
                                            if (pin.isListening) Icon(Icons.Rounded.GraphicEq, tr("home.listening_on"), Modifier.size(14.dp), tint = colors.capsuleInk)
                                        }
                                        Text(pin.title.ifBlank { pin.stateLabel }, color = colors.capsuleInk.copy(0.75f), fontSize = 12.sp,
                                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                    rememberBase64Bitmap(thumbnails[pin.id]?.imageBase64)?.let {
                                        Image(it, null, Modifier.size(60.dp, 38.dp).clip(RoundedCornerShape(5.dp)), contentScale = ContentScale.Crop)
                                    }
                                    if (selected) Icon(Icons.Rounded.CheckCircle, null, Modifier.size(20.dp).graphicsLayer {
                                        scaleX = checkScale; scaleY = checkScale; this.alpha = checkAlpha
                                    }, tint = colors.capsuleInk)
                                }
                            }
                        }
                    }
                }
                if (motion.fly < 1) pins.take(count).forEachIndexed { index, pin ->
                    val selected = selection == pin.id
                    val icon = motion.icon(index, selected, w, profile, listTop)
                    if (selected && motion.labelAlpha > 0) {
                        val right = min(w - profile.width(icon.y), icon.x - 19 * icon.scale) - 12
                        Text(pin.title.ifBlank { pin.appName }, color = colors.capsuleInk, maxLines = 1,
                            overflow = TextOverflow.Ellipsis, fontSize = 14.sp, modifier = Modifier.align(Alignment.TopEnd)
                                .offset(x = (right - w + (1 - motion.labelAlpha) * 16).dp, y = (icon.y - 17).dp)
                                .widthIn(max = (right - 6).coerceAtLeast(1f).dp).alpha(motion.labelAlpha)
                                .background(colors.capsuleBg, CircleShape).padding(13.dp, 6.dp))
                    }
                    val light = motion.light
                    Box(Modifier.offset((icon.x - 19).dp, (icon.y - 19).dp).size(38.dp).clearAndSetSemantics { }
                        .graphicsLayer { scaleX = icon.scale; scaleY = icon.scale; alpha = icon.opacity }) {
                        Canvas(Modifier.fillMaxSize()) {
                            if (icon.ring > 0) {
                                drawCircle(Brush.radialGradient(listOf(Color.White.copy(icon.ring * light), Color.Transparent),
                                    center, 31.dp.toPx()), 31.dp.toPx())
                                drawCircle(Color.White.copy(icon.ring * 0.95f), 22.dp.toPx(), style = Stroke(1.4.dp.toPx()))
                            }
                        }
                        WindowBadge(pin)
                    }
                }
                val ripples = motion.ripples.map { (point, start) -> point to motion.rippleProgress(start) }
                Canvas(Modifier.fillMaxSize()) {
                    for ((point, u) in ripples) {
                        drawCircle(Color.White.copy((1 - u) * 0.5f), (16 + 34 * (1 - (1 - u).pow(3))).dp.toPx(),
                            point * density, style = Stroke(2.dp.toPx()))
                    }
                }
            }
            if (!expanded) Box(Modifier.align(Alignment.TopEnd).offset(y = (midpoint - 42).dp).size(60.dp, 84.dp)
                .semantics {
                    role = Role.Button
                    onClick(label) {
                        motion.center = midpoint
                        selection = pins.first().id
                        expanded = true
                        true
                    }
                }
                .pointerInput(motion) {
                    fun point(px: Offset) = Offset(w - 60, midpoint - 42) + px / density
                    try {
                        awaitEachGesture {
                            val down = awaitFirstDown()
                            down.consume()
                            val first = point(down.position)
                            motion.center = if (h < 460) h / 2 else first.y.coerceIn(230f, h - 230)
                            motion.contact = first
                            motion.ripple(first)
                            selection = pins[motion.nearest(first.y)].id
                            held = true
                            view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                            while (true) {
                                val changes = awaitPointerEvent().changes
                                val event = changes.firstOrNull { it.id == down.id }
                                if (event == null || event.isConsumed || changes.size > 1) { close(); break }
                                val p = point(event.position)
                                motion.contact = p
                                val id = pins[motion.nearest(p.y)].id
                                if (id != selection) {
                                    selection = id
                                    view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                                }
                                event.consume()
                                if (!event.pressed) {
                                    held = false
                                    if (p.x > w - T.islandReleaseDistance) {
                                        motion.ripple(p)
                                        expanded = true
                                        view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                                    } else close()
                                    break
                                }
                            }
                        }
                    } finally { held = false }
                })
            else if (motion.fly < 1) Box(Modifier.fillMaxSize().clickable { close() })
        }
    }
}

@Composable
private fun IslandHandle(modifier: Modifier, opacity: Float, reduced: Boolean) {
    val colors = LocalDingPinColors.current
    var pulse by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(reduced) {
        if (!reduced) while (true) {
            withFrameNanos { pulse = sin(it * 3.4e-9).toFloat() }
            delay(20)
        }
    }
    Canvas(modifier.size(14.dp, 64.dp)) {
        val y = (23 + 2.5f * pulse).dp.toPx()
        val offset = Offset(size.width - 5.5.dp.toPx(), size.height / 2)
        val a = offset - Offset(0f, y - 2.5.dp.toPx())
        val b = offset + Offset(0f, y - 2.5.dp.toPx())
        drawLine(colors.capsuleInk.copy(0.65f * opacity), a, b, 7.dp.toPx(), StrokeCap.Round)
        drawLine(colors.ink.copy((0.55f + 0.14f * pulse) * opacity), a, b, 5.dp.toPx(), StrokeCap.Round)
    }
}

@Composable
private fun WindowBadge(pin: CompanionPinSummary, modifier: Modifier = Modifier) {
    val colors = LocalDingPinColors.current
    Box(modifier.size(38.dp).reelKnob(colors.isDark), contentAlignment = Alignment.Center) {
        Base64AppIcon(pin.iconBase64, pin.appName, 30.dp)
        if (pin.unreadAlertCount > 0) Icon(Icons.Rounded.Notifications, null,
            Modifier.align(Alignment.TopEnd).size(14.dp).background(colors.capsuleBg, CircleShape), tint = colors.capsuleInk)
    }
}

private class IslandContour(private val profile: MagneticIslandMotion.Profile) : Shape {
    override fun createOutline(size: androidx.compose.ui.geometry.Size, layoutDirection: androidx.compose.ui.unit.LayoutDirection,
                               density: androidx.compose.ui.unit.Density): Outline.Generic {
        val path = Path()
        val d = density.density
        if (profile.depth > 0.3f) {
            var y = max(-20f, profile.center - profile.half)
            val end = min(size.height / d + 20, profile.center + profile.half)
            path.moveTo(size.width + 6 * d, y * d)
            while (y < end) {
                path.lineTo(size.width - profile.width(y) * d, y * d)
                y += if (profile.half > 420) 3f else 1f
            }
            path.lineTo(size.width - profile.width(end) * d, end * d)
            path.lineTo(size.width + 6 * d, end * d)
            path.close()
        }
        return Outline.Generic(path)
    }
}
