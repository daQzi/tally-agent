package app.dingpin.remote.ui.screens

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import app.dingpin.remote.ui.components.MobileMarkdownContent
import app.dingpin.remote.ui.components.stripMarkdownForPreview
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.CenterFocusStrong
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.DoneAll
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.NotificationsOff
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.StopCircle
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.dingpin.remote.core.protocol.CompanionPinSummary
import app.dingpin.remote.core.protocol.FormattedTimelineEntry
import app.dingpin.remote.core.protocol.PinDetailTimelineFormatter
import app.dingpin.remote.core.protocol.TimelineStatusTone
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.brushedReel
import ren.onekb.openuu.BotLive
import ren.onekb.openuu.DingPinWatchRuleState
import ren.onekb.openuu.DingPinWatchTimelineItem
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PinDetailScreen(
    viewModel: OpenUUViewModel,
    pin: CompanionPinSummary,
    isActive: Boolean
) {
    val colors = LocalDingPinColors.current
    val context = LocalContext.current
    val allowed by viewModel.allowControl.collectAsState()
    val watchRulesMap by viewModel.watchRules.collectAsState()
    val hostScreenLocked by viewModel.hostScreenLocked.collectAsState()
    val followStatuses by viewModel.follows.collectAsState()

    val ruleState = watchRulesMap[pin.id] ?: DingPinWatchRuleState(
        hasAnyActiveRule = pin.isWatching
    )
    var showOverflowMenu by remember { mutableStateOf(false) }
    var showUnpinConfirm by remember { mutableStateOf(false) }
    var showFinishConfirm by remember { mutableStateOf(false) }
    var lightboxImageBase64 by remember(pin.id) { mutableStateOf<String?>(null) }

    val bot = ruleState.live?.bot
    val quick = bot?.quickStart?.takeIf { it.isNotBlank() && bot.id.isEmpty() && allowed }
    val formattedDetail = remember(pin.appName, pin.title, ruleState.timelineItems, bot) {
        PinDetailTimelineFormatter.build(
            pinAppName = pin.appName,
            pinTitle = pin.title,
            timelineItems = ruleState.timelineItems,
            bot = bot
        )
    }
    val displayItems = formattedDetail.entries
    val summaryNote = formattedDetail.summaryNote
    val unreadIds = remember(bot?.pending, ruleState.timelineItems, displayItems) {
        (bot?.pending.orEmpty().map { it.id } +
            ruleState.timelineItems.filter { it.unread == true }.map { it.id } +
            displayItems.filter { it.isUnread }.map { it.item.id }).toSet()
    }
    val canMarkRead = allowed && followStatuses != null && unreadIds.isNotEmpty()
    val showBotBar = bot != null && (bot.id.isNotEmpty() || bot.profiles.isNotEmpty() || bot.status.isNotEmpty())
    val hasActiveBot = !bot?.id.isNullOrEmpty() && bot?.paused == false

    val hasBot = !bot?.id.isNullOrEmpty()
    val isPaused = hasBot && bot?.paused == true
    val waiting = isWaitingStatus(bot?.status.orEmpty(), hostScreenLocked)
    val activeRunning = !isPaused && (hasBot || pin.isWatching || pin.isListening)
    val headerDotColor = when {
        waiting -> colors.amber
        activeRunning -> colors.emerald
        else -> colors.muted.copy(alpha = 0.55f)
    }
    val conciseStatus = when {
        isPaused -> tr("activity.paused")
        activeRunning -> tr("home.watching_on")
        else -> tr("detail.status_standby")
    }
    val cleanTitle = pin.title.trim()
    val headerSubtitle = if (cleanTitle.isNotEmpty() && cleanTitle != pin.appName) cleanTitle else conciseStatus
    val copiedMessage = tr("detail.copied")

    val listState = rememberLazyListState()
    val selectedEntryId by viewModel.selectedEntryId.collectAsState()
    var expandedCardIds by remember(pin.id) { mutableStateOf<Set<String>>(emptySet()) }
    BackHandler(enabled = isActive) { viewModel.closePinDetail() }

    LaunchedEffect(pin.id, selectedEntryId, displayItems.size) {
        val targetId = selectedEntryId
        if (targetId != null && targetId !in expandedCardIds) {
            expandedCardIds = expandedCardIds + targetId
        }
        val index = displayItems.indexOfFirst { it.item.id == targetId }
        if (index >= 0) {
            val offset = (if (showBotBar) 1 else 0) +
                (if (quick != null) 1 else 0) +
                (if (summaryNote != null) 1 else 0) +
                (if (displayItems.isNotEmpty()) 1 else 0)
            listState.scrollToItem(index + offset)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(colors.canvas)
            .brushedReel(colors.isDark)
            .statusBarsPadding()
            .imePadding()
            .navigationBarsPadding()
    ) {
        // 1. Clean 1-Row Header + Action Pill
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.canvas)
                .heightIn(min = 56.dp)
                .padding(horizontal = 6.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Surface(
                onClick = { viewModel.closePinDetail() },
                color = Color.Transparent,
                shape = CircleShape,
                modifier = Modifier.size(44.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = tr("common.back"), tint = colors.ink, modifier = Modifier.size(20.dp))
                }
            }

            Base64AppIcon(pin.iconBase64, pin.appName, 30.dp)

            Column(modifier = Modifier.weight(1f)) {
                var chooseWindow by remember { mutableStateOf(false) }
                val windows by viewModel.watchedPins.collectAsState()
                Box {
                    Row(
                        modifier = Modifier
                            .clickable { chooseWindow = true }
                            .padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(
                            pin.appName,
                            color = colors.ink,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        Icon(Icons.Rounded.KeyboardArrowDown, contentDescription = null, tint = colors.muted, modifier = Modifier.size(16.dp))
                    }
                    DropdownMenu(expanded = chooseWindow, onDismissRequest = { chooseWindow = false }) {
                        windows.forEach { target ->
                            DropdownMenuItem(text = { Text(target.appName + " · " + target.title) }, onClick = {
                                chooseWindow = false
                                viewModel.openPinDetail(target.id)
                            })
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    OpticalHaloBeacon(
                        color = headerDotColor,
                        isActive = activeRunning && !waiting,
                        size = 5.5.dp
                    )
                    Text(
                        text = headerSubtitle,
                        color = colors.muted,
                        fontSize = 11.5.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            Box {
                Surface(
                    color = colors.surface,
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(0.8.dp, colors.border)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(
                            modifier = Modifier
                                .clickable { viewModel.openWatchedPinRemote(pin, selectedEntryId ?: bot?.pending?.lastOrNull()?.id) }
                                .size(42.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(Icons.Rounded.DesktopMac, contentDescription = tr("detail.enter_remote"), tint = colors.azure, modifier = Modifier.size(17.dp))
                        }

                        Box(
                            modifier = Modifier
                                .width(0.8.dp)
                                .height(16.dp)
                                .background(colors.border)
                        )

                        Box(
                            modifier = Modifier
                                .clickable { showOverflowMenu = true }
                                .size(42.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(Icons.Rounded.MoreHoriz, contentDescription = tr("common.more"), tint = colors.ink, modifier = Modifier.size(18.dp))
                        }
                    }
                }
                DropdownMenu(
                    expanded = showOverflowMenu,
                    onDismissRequest = { showOverflowMenu = false }
                ) {
                    if (bot != null && bot.id.isNotEmpty()) {
                        DropdownMenuItem(
                            enabled = allowed,
                            text = { Text(tr("bot.finish"), color = colors.vermilion) },
                            leadingIcon = { Icon(Icons.Rounded.StopCircle, contentDescription = null, tint = colors.vermilion) },
                            onClick = {
                                showOverflowMenu = false
                                showFinishConfirm = true
                            }
                        )
                        HorizontalDivider(color = colors.border, thickness = 0.6.dp)
                    }
                    DropdownMenuItem(
                        enabled = allowed,
                        text = { Text(tr("detail.unpin_app"), color = colors.vermilion) },
                        leadingIcon = { Icon(Icons.Rounded.Close, contentDescription = null, tint = colors.vermilion) },
                        onClick = {
                            showOverflowMenu = false
                            showUnpinConfirm = true
                        }
                    )
                }
            }
        }

        if (hostScreenLocked) {
            Surface(
                color = colors.amberSoft,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, colors.amber.copy(alpha = 0.4f)),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 4.dp)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = tr("home.locked_banner"),
                        color = colors.amber,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.weight(1f)
                    )
                    Surface(
                        onClick = { viewModel.wakeHostDisplay() },
                        color = colors.amber.copy(alpha = 0.16f),
                        shape = RoundedCornerShape(7.dp),
                        border = BorderStroke(1.dp, colors.amber.copy(alpha = 0.45f))
                    ) {
                        Text(
                            text = tr("home.wake_short"),
                            color = colors.amber,
                            fontSize = 10.5.sp,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
                        )
                    }
                }
            }
        }
        HorizontalDivider(thickness = 0.6.dp, color = colors.border)

        LazyColumn(
            state = listState,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = BrushedReelTokens.pageMargin.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (showBotBar) {
                item(key = "hero:${pin.id}") {
                    TaskHeroCard(
                        vm = viewModel,
                        pin = pin,
                        bot = bot!!,
                        allowed = allowed,
                        waiting = waiting,
                        canMarkRead = canMarkRead,
                        selected = selectedEntryId,
                        colors = colors
                    )
                }
            }

            if (quick != null) item(key = "start:${pin.id}") {
                var keyword by remember(pin.id) { mutableStateOf("") }
                Surface(
                    shape = RoundedCornerShape(BrushedReelTokens.plateRadius.dp),
                    color = colors.surface,
                    border = BorderStroke(0.8.dp, colors.border)
                ) {
                    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text(quick, color = colors.ink, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                        Text(tr("follow.scope"), color = colors.muted, fontSize = 13.sp)
                        BasicTextField(
                            value = keyword,
                            onValueChange = { keyword = it.take(180) },
                            singleLine = true,
                            textStyle = TextStyle(color = colors.ink, fontSize = 15.sp),
                            cursorBrush = SolidColor(colors.azure),
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(colors.recessed, RoundedCornerShape(10.dp))
                                .padding(12.dp),
                            decorationBox = { field ->
                                if (keyword.isEmpty()) Text(tr("follow.keyword"), color = colors.muted, fontSize = 14.sp)
                                field()
                            }
                        )
                        Button(
                            onClick = { viewModel.follow("start", pinId = pin.id, keyword = keyword) },
                            enabled = !hostScreenLocked,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = colors.ctaStart, contentColor = colors.ctaInk),
                            shape = RoundedCornerShape(12.dp)
                        ) {
                            Text(tr("bot.start"))
                        }
                    }
                }
            }

            if (summaryNote != null) {
                item(key = "bot_summary") {
                    Surface(
                        color = colors.surface,
                        shape = RoundedCornerShape(14.dp),
                        border = BorderStroke(0.8.dp, colors.border),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.fillMaxWidth().padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                text = tr("detail.summary_title"),
                                color = colors.muted,
                                fontSize = 11.5.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                            MobileMarkdownContent(
                                markdown = summaryNote,
                                colors = colors,
                                collapsible = true,
                                onCopyCode = { code ->
                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                    cm?.setPrimaryClip(ClipData.newPlainText("Tally", code))
                                    viewModel.showToast(copiedMessage)
                                }
                            )
                        }
                    }
                }
            }

            if (displayItems.isNotEmpty()) {
                item(key = "timeline_hdr") {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(top = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "${tr("detail.activity_feed")} · ${displayItems.size}",
                            color = colors.muted,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                        if (canMarkRead && !showBotBar) {
                            Text(
                                text = tr("workspace.read_all"),
                                color = colors.azure,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.clickable { viewModel.markPinAllRead(pin.id) }.padding(vertical = 4.dp)
                            )
                        }
                    }
                }
            }

            if (displayItems.isEmpty() && summaryNote == null && quick == null) {
                item(key = "empty_activity") {
                    EmptyActivityCard(hasActiveBot = hasActiveBot, allowed = allowed, colors = colors)
                }
            }

            itemsIndexed(displayItems, key = { _, entry -> entry.item.id }) { index, entry ->
                val item = entry.item
                val isUnread = entry.isUnread || item.id in unreadIds
                val isSelected = selectedEntryId == item.id
                if (item.kind == "user") {
                    UserQuestionBubble(entry.cleanedHeadline, entry.cleanedMarkdown, item.timeText, colors)
                } else {
                    val isExpanded = isUnread || isSelected || index == 0 || item.id in expandedCardIds
                    val canCollapse = !isUnread && !isSelected && index > 0
                    if (!isExpanded) {
                        CompactTimelineHistoryRow(
                            entry = entry,
                            colors = colors,
                            onClick = { expandedCardIds = expandedCardIds + item.id }
                        )
                    } else {
                        ActionableTimelineCard(
                            entry = entry,
                            pin = pin,
                            isUnread = isUnread,
                            isSelected = isSelected,
                            canMarkRead = isUnread && allowed && followStatuses != null,
                            canCollapse = canCollapse,
                            colors = colors,
                            onCollapse = { expandedCardIds = expandedCardIds - item.id },
                            onCopy = { text ->
                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                cm?.setPrimaryClip(ClipData.newPlainText("Tally", text))
                                viewModel.showToast(copiedMessage)
                            },
                            onMarkRead = { viewModel.markEntryRead(pin.id, item.id) },
                            onRemote = { viewModel.openWatchedPinRemote(pin, item.id) },
                            onPreviewClick = { lightboxImageBase64 = it }
                        )
                    }
                }
            }
        }
    }

    // Lightbox Fullscreen Image Dialog
    if (lightboxImageBase64 != null) {
        Dialog(
            onDismissRequest = { lightboxImageBase64 = null },
            properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
        ) {
            val bmp = rememberBase64Bitmap(lightboxImageBase64)
            var scale by remember(lightboxImageBase64) { mutableFloatStateOf(1f) }
            var offset by remember(lightboxImageBase64) { mutableStateOf(Offset.Zero) }
            var containerSize by remember { mutableStateOf(IntSize.Zero) }

            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color(0xF006080D))
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .onSizeChanged { containerSize = it }
                        .pointerInput(lightboxImageBase64) {
                            detectTransformGestures { _, pan, zoom, _ ->
                                val nextScale = (scale * zoom).coerceIn(1f, 4f)
                                if (nextScale <= 1.01f) {
                                    scale = 1f
                                    offset = Offset.Zero
                                } else {
                                    val maxX = (containerSize.width * (nextScale - 1f) / 2f).coerceAtLeast(0f)
                                    val maxY = (containerSize.height * (nextScale - 1f) / 2f).coerceAtLeast(0f)
                                    scale = nextScale
                                    offset = Offset(
                                        x = (offset.x + pan.x).coerceIn(-maxX, maxX),
                                        y = (offset.y + pan.y).coerceIn(-maxY, maxY)
                                    )
                                }
                            }
                        }
                        .pointerInput(lightboxImageBase64) {
                            detectTapGestures(
                                onDoubleTap = {
                                    if (scale > 1.05f) {
                                        scale = 1f
                                        offset = Offset.Zero
                                    } else {
                                        scale = 2.2f
                                    }
                                },
                                onTap = {
                                    if (scale <= 1.02f) {
                                        lightboxImageBase64 = null
                                    }
                                }
                            )
                        },
                    contentAlignment = Alignment.Center
                ) {
                    if (bmp != null) {
                        Image(
                            bitmap = bmp,
                            contentDescription = tr("detail.hd_snapshot"),
                            contentScale = ContentScale.Fit,
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(horizontal = 4.dp, vertical = 16.dp)
                                .graphicsLayer {
                                    scaleX = scale
                                    scaleY = scale
                                    translationX = offset.x
                                    translationY = offset.y
                                }
                        )
                    }
                }

                Row(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .statusBarsPadding()
                        .padding(16.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (scale > 1.05f) {
                        Surface(
                            onClick = {
                                scale = 1f
                                offset = Offset.Zero
                            },
                            color = Color(0xCC161820),
                            shape = RoundedCornerShape(3.dp),
                            border = BorderStroke(0.75.dp, Color(0x33FFFFFF))
                        ) {
                            Text(
                                text = "100%",
                                color = Color.White,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
                            )
                        }
                    }
                    Surface(
                        onClick = { lightboxImageBase64 = null },
                        color = Color(0xCC161820),
                        shape = RoundedCornerShape(3.dp),
                        border = BorderStroke(0.75.dp, Color(0x33FFFFFF))
                    ) {
                        Text(
                            text = tr("detail.close_preview"),
                            color = Color.White,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 7.dp)
                        )
                    }
                }
            }
        }
    }

    if (showFinishConfirm && bot != null && bot.id.isNotEmpty()) {
        AlertDialog(
            onDismissRequest = { showFinishConfirm = false },
            containerColor = colors.surface,
            title = { Text(tr("bot.finish"), color = colors.ink, fontSize = 16.sp, fontWeight = FontWeight.Medium) },
            text = {
                Text(
                    pin.appName + if (bot.name.isNotBlank()) " · ${bot.name}" else "",
                    color = colors.muted,
                    fontSize = 13.5.sp
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showFinishConfirm = false
                    viewModel.updateLiveTask(pin.id, "botFinish", bot.id)
                }) {
                    Text(tr("bot.finish"), color = colors.vermilion, fontWeight = FontWeight.Medium)
                }
            },
            dismissButton = {
                TextButton(onClick = { showFinishConfirm = false }) {
                    Text(tr("btn.cancel"), color = colors.muted)
                }
            }
        )
    }

    if (showUnpinConfirm) {
        AlertDialog(
            onDismissRequest = { showUnpinConfirm = false },
            containerColor = colors.surface,
            title = { Text(tr("detail.unpin_confirm_title"), color = colors.ink, fontSize = 16.sp, fontWeight = FontWeight.Medium) },
            text = {
                Text(tr("detail.unpin_confirm_msg", pin.appName), color = colors.muted, fontSize = 13.sp)
            },
            confirmButton = {
                TextButton(onClick = {
                    showUnpinConfirm = false
                    viewModel.closeRemotePin(pin.id)
                }) {
                    Text(tr("detail.unpin_confirm_ok"), color = colors.vermilion, fontWeight = FontWeight.Medium)
                }
            },
            dismissButton = {
                TextButton(onClick = { showUnpinConfirm = false }) {
                    Text(tr("btn.cancel"), color = colors.muted)
                }
            }
        )
    }
}

@Composable
private fun TaskHeroCard(
    vm: OpenUUViewModel,
    pin: CompanionPinSummary,
    bot: BotLive,
    allowed: Boolean,
    waiting: Boolean,
    canMarkRead: Boolean,
    selected: String?,
    colors: DingPinColors
) {
    val hasID = bot.id.isNotEmpty()
    val dotColor = when {
        waiting -> colors.amber
        !bot.paused && hasID -> colors.emerald
        else -> colors.muted.copy(alpha = 0.6f)
    }
    val pillText = when {
        bot.paused -> tr("activity.paused")
        hasID -> tr("home.watching_on")
        bot.status.isNotBlank() -> bot.status
        else -> tr("detail.status_standby")
    }
    val pillFg = when {
        waiting -> colors.amber
        !bot.paused && hasID -> colors.emerald
        else -> colors.muted
    }
    val pillBg = when {
        waiting -> colors.amberSoft
        !bot.paused && hasID -> colors.emeraldSoft
        else -> colors.recessed
    }
    val cleanFocus = bot.focus.trim()
    var menu by remember(pin.id) { mutableStateOf(false) }
    val hasActions = (hasID && allowed) || (bot.profiles.isNotEmpty() && allowed) || canMarkRead

    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(0.8.dp, colors.border),
        shadowElevation = if (colors.isDark) 0.dp else 1.dp,
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Box(Modifier.size(7.5.dp).background(dotColor, CircleShape))
                Text(
                    text = bot.name.ifBlank { pin.appName },
                    color = colors.ink,
                    fontSize = 14.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Surface(color = pillBg, shape = RoundedCornerShape(999.dp)) {
                    Text(
                        text = pillText,
                        color = pillFg,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.5.dp)
                    )
                }
            }

            if (bot.status.isNotBlank() && bot.status != pillText) {
                Text(
                    text = bot.status,
                    color = if (waiting) colors.amber else colors.muted,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }

            if (cleanFocus.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .background(colors.recessed)
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.CenterFocusStrong,
                        contentDescription = null,
                        tint = colors.azure,
                        modifier = Modifier.padding(top = 2.dp).size(13.dp)
                    )
                    Text(
                        text = cleanFocus,
                        color = colors.ink,
                        fontSize = 12.sp,
                        lineHeight = 16.5.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            if (hasActions) {
                Row(
                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (hasID && allowed) {
                        val resumeEnabled = !bot.paused || bot.canResume
                        Surface(
                            onClick = { vm.updateLiveTask(pin.id, if (bot.paused) "botResume" else "botPause", bot.id) },
                            enabled = resumeEnabled,
                            color = if (bot.paused) colors.azureSoft else colors.recessed,
                            contentColor = if (bot.paused) colors.azure else colors.ink,
                            shape = RoundedCornerShape(9.dp)
                        ) {
                            Row(
                                modifier = Modifier.heightIn(min = 34.dp).padding(horizontal = 11.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Icon(
                                    imageVector = if (bot.paused) Icons.Rounded.PlayArrow else Icons.Rounded.Pause,
                                    contentDescription = null,
                                    modifier = Modifier.size(14.dp)
                                )
                                Text(
                                    text = tr(if (bot.paused) "bot.resume" else "bot.pause"),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1
                                )
                            }
                        }
                    }

                    if (bot.profiles.isNotEmpty() && allowed) {
                        Box {
                            Surface(
                                onClick = { menu = true },
                                color = colors.azureSoft,
                                contentColor = colors.azure,
                                shape = RoundedCornerShape(9.dp)
                            ) {
                                Row(
                                    modifier = Modifier.heightIn(min = 34.dp).padding(horizontal = 11.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                                ) {
                                    Icon(Icons.Rounded.AutoAwesome, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text(
                                        text = tr(if (bot.quickStart == null) "bot.start" else "follow.saved"),
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1
                                    )
                                }
                            }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                bot.profiles.forEach { (key, name) ->
                                    DropdownMenuItem(text = { Text(name) }, onClick = {
                                        menu = false
                                        vm.updateLiveTask(pin.id, "botStart", key)
                                    })
                                }
                            }
                        }
                    }

                    if (canMarkRead) {
                        Surface(
                            onClick = { vm.markPinAllRead(pin.id) },
                            color = colors.emeraldSoft,
                            contentColor = colors.emerald,
                            shape = RoundedCornerShape(9.dp)
                        ) {
                            Row(
                                modifier = Modifier.heightIn(min = 34.dp).padding(horizontal = 11.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Icon(Icons.Rounded.DoneAll, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text(tr("workspace.read_all"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun EmptyActivityCard(hasActiveBot: Boolean, allowed: Boolean, colors: DingPinColors) {
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(0.8.dp, colors.border),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(
                imageVector = if (hasActiveBot) Icons.Rounded.Visibility else Icons.Rounded.NotificationsOff,
                contentDescription = null,
                tint = if (hasActiveBot) colors.emerald else colors.muted,
                modifier = Modifier.size(28.dp)
            )
            Text(
                text = tr(if (hasActiveBot) "home.watching_on" else "workspace.no_rules"),
                color = colors.ink,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold
            )
            Text(
                text = tr(
                    when {
                        hasActiveBot -> "workspace.no_rules"
                        allowed -> "bot.companion_hint"
                        else -> "follow.readonly"
                    }
                ),
                color = colors.muted,
                fontSize = 12.5.sp,
                lineHeight = 18.sp
            )
        }
    }
}

@Composable
private fun OpticalHaloBeacon(
    color: Color,
    isActive: Boolean,
    size: Dp = 7.dp
) {
    Box(Modifier.size(size * 2).padding(size / 2).background(if (isActive) color else color.copy(alpha = 0.6f), CircleShape))
}

@Composable
private fun UserQuestionBubble(
    headline: String,
    text: String,
    timeText: String,
    colors: DingPinColors
) {
    Surface(
        color = colors.azureSoft,
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text("$headline · $timeText", color = colors.muted, fontSize = 12.sp)
            Text(text, color = colors.ink, fontFamily = FontFamily.SansSerif, fontWeight = FontWeight.Medium, fontSize = 15.sp, lineHeight = 22.sp)
        }
    }
}

@Composable
private fun CompactTimelineHistoryRow(
    entry: FormattedTimelineEntry,
    colors: DingPinColors,
    onClick: () -> Unit
) {
    val item = entry.item
    val isCrit = item.severity == "critical"
    val dotColor = if (isCrit) colors.vermilion else colors.muted.copy(alpha = 0.45f)

    Surface(
        onClick = onClick,
        color = colors.surface.copy(alpha = 0.72f),
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(0.7.dp, colors.border),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Text(
                        text = entry.cleanedHeadline,
                        color = colors.muted,
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    if (entry.statusTag != null) {
                        StatusBadgePill(tag = entry.statusTag, tone = entry.statusTone, colors = colors)
                    }
                    if (entry.repeatCount > 1) {
                        RepeatCountPill(count = entry.repeatCount, colors = colors)
                    }
                    Spacer(Modifier.weight(1f))
                    if (item.timeText.isNotEmpty()) {
                        Text(
                            text = item.timeText,
                            color = colors.muted.copy(alpha = 0.85f),
                            fontSize = 10.5.sp,
                            fontFamily = FontFamily.Monospace
                        )
                    }
                }
                if (entry.previewText.isNotEmpty()) {
                    Text(
                        text = entry.previewText,
                        color = colors.ink.copy(alpha = 0.88f),
                        fontSize = 13.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            Text(
                text = tr("detail.expand"),
                color = colors.azure,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold
            )
        }
    }
}

@Composable
private fun ActionableTimelineCard(
    entry: FormattedTimelineEntry,
    pin: CompanionPinSummary,
    isUnread: Boolean,
    isSelected: Boolean,
    canMarkRead: Boolean,
    canCollapse: Boolean,
    colors: DingPinColors,
    onCollapse: () -> Unit,
    onCopy: (String) -> Unit,
    onMarkRead: () -> Unit,
    onRemote: () -> Unit,
    onPreviewClick: (String) -> Unit
) {
    val item = entry.item
    val isCrit = item.severity == "critical"
    val previewB64 = item.imageBase64
    var expanded by remember(item.id, isSelected) { mutableStateOf(isSelected) }
    val renderMd = entry.cleanedMarkdown
    val dotColor = when {
        isCrit -> colors.vermilion
        isUnread -> colors.azure
        else -> colors.muted.copy(alpha = 0.45f)
    }
    val borderColor = when {
        isCrit && isUnread -> colors.vermilion.copy(alpha = 0.45f)
        isUnread || isSelected -> colors.azure.copy(alpha = 0.38f)
        else -> colors.border
    }

    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(if (isUnread || isSelected) 1.dp else 0.8.dp, borderColor),
        shadowElevation = if (colors.isDark) 0.dp else 1.5.dp,
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(modifier = Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
            if (isUnread || isSelected) {
                Box(
                    Modifier
                        .width(3.dp)
                        .fillMaxHeight()
                        .background(if (isCrit) colors.vermilion else colors.azure)
                )
            }

            Column(
                modifier = Modifier.weight(1f).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(Modifier.size(6.5.dp).clip(CircleShape).background(dotColor))
                    Text(
                        text = entry.cleanedHeadline,
                        color = colors.ink,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    if (entry.statusTag != null) {
                        StatusBadgePill(tag = entry.statusTag, tone = entry.statusTone, colors = colors)
                    }
                    if (entry.repeatCount > 1) {
                        RepeatCountPill(count = entry.repeatCount, colors = colors)
                    }
                    Spacer(Modifier.weight(1f))
                    if (item.timeText.isNotEmpty()) {
                        Text(item.timeText, color = colors.muted, fontSize = 11.sp, fontFamily = FontFamily.Monospace)
                    }
                    if (canCollapse) {
                        Text(
                            text = tr("detail.collapse"),
                            color = colors.azure,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier
                                .clip(RoundedCornerShape(6.dp))
                                .clickable { onCollapse() }
                                .padding(horizontal = 4.dp, vertical = 2.dp)
                        )
                    }
                }

                if (renderMd.isNotBlank()) {
                    MobileMarkdownContent(
                        markdown = renderMd,
                        colors = colors,
                        collapsible = true,
                        onCopyCode = onCopy
                    )
                }

                if (!previewB64.isNullOrBlank()) {
                    val bmp = rememberBase64Bitmap(previewB64)
                    if (bmp != null) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .aspectRatio(16f / 9f)
                                .clip(RoundedCornerShape(10.dp))
                                .border(0.8.dp, colors.border, RoundedCornerShape(10.dp))
                                .clickable { onPreviewClick(previewB64) }
                        ) {
                            Image(
                                bitmap = bmp,
                                contentDescription = entry.cleanedHeadline,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize()
                            )
                            Surface(
                                color = Color(0x99000000),
                                shape = RoundedCornerShape(6.dp),
                                modifier = Modifier
                                    .align(Alignment.BottomEnd)
                                    .padding(6.dp)
                            ) {
                                Text(
                                    text = tr("detail.zoom_in"),
                                    color = Color.White,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Medium,
                                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp)
                                )
                            }
                        }
                    }
                }

                if (!item.evidence.isNullOrBlank()) {
                    Row(
                        modifier = Modifier
                            .clickable { expanded = !expanded }
                            .padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(
                            text = tr(if (expanded) "workspace.hide" else "workspace.evidence"),
                            color = colors.muted,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium
                        )
                        Icon(
                            imageVector = if (expanded) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier.size(15.dp)
                        )
                    }
                    if (expanded) {
                        Surface(
                            color = colors.recessed,
                            shape = RoundedCornerShape(8.dp),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            SelectionContainer {
                                Text(
                                    text = item.evidence,
                                    color = colors.muted,
                                    fontSize = 12.5.sp,
                                    lineHeight = 18.sp,
                                    modifier = Modifier.padding(10.dp)
                                )
                            }
                        }
                    }
                }

                HorizontalDivider(color = colors.border, thickness = 0.6.dp)

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (renderMd.isNotBlank()) {
                        Surface(
                            onClick = { onCopy(renderMd) },
                            color = colors.recessed,
                            contentColor = colors.muted,
                            shape = RoundedCornerShape(9.dp),
                            modifier = Modifier.size(34.dp)
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(Icons.Rounded.ContentCopy, contentDescription = tr("btn.copy"), modifier = Modifier.size(15.dp))
                            }
                        }
                    }

                    if (canMarkRead) {
                        Surface(
                            onClick = onMarkRead,
                            color = colors.recessed,
                            contentColor = colors.ink,
                            shape = RoundedCornerShape(9.dp)
                        ) {
                            Row(
                                modifier = Modifier.heightIn(min = 34.dp).padding(horizontal = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text(tr("detail.mark_read"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            }
                        }
                    }

                    Spacer(Modifier.weight(1f))

                    if (isUnread || isSelected) {
                        Surface(
                            onClick = onRemote,
                            color = colors.ctaStart,
                            contentColor = colors.ctaInk,
                            shape = RoundedCornerShape(10.dp)
                        ) {
                            Row(
                                modifier = Modifier.heightIn(min = 36.dp).padding(horizontal = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text(
                                    text = "${tr("detail.handle_action")} · ${pin.appName}",
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    } else {
                        Surface(
                            onClick = onRemote,
                            color = colors.azureSoft,
                            contentColor = colors.azure,
                            shape = RoundedCornerShape(9.dp)
                        ) {
                            Row(
                                modifier = Modifier.heightIn(min = 34.dp).padding(horizontal = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text(
                                    text = tr("detail.enter_remote_short"),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StatusBadgePill(
    tag: String,
    tone: TimelineStatusTone,
    colors: DingPinColors
) {
    val (bg, fg) = when (tone) {
        TimelineStatusTone.SUCCESS -> colors.emeraldSoft to colors.emerald
        TimelineStatusTone.WARNING -> colors.amberSoft to colors.amber
        TimelineStatusTone.ERROR -> colors.vermilionSoft to colors.vermilion
        TimelineStatusTone.NEUTRAL -> colors.recessed to colors.muted
    }
    Surface(color = bg, shape = RoundedCornerShape(999.dp)) {
        Text(
            text = tag,
            color = fg,
            fontSize = 10.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.5.dp)
        )
    }
}

@Composable
private fun RepeatCountPill(count: Int, colors: DingPinColors) {
    Surface(color = colors.recessed, shape = RoundedCornerShape(999.dp)) {
        Text(
            text = tr("detail.repeat_badge", count),
            color = colors.muted,
            fontSize = 10.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.5.dp)
        )
    }
}

private fun isWaitingStatus(text: String, hostLocked: Boolean): Boolean {
    if (hostLocked) return true
    val lower = text.lowercase()
    return listOf("等待", "恢复", "锁", "waiting", "recover", "lock").any { lower.contains(it) }
}
