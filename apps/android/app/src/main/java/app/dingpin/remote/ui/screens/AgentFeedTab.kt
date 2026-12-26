package app.dingpin.remote.ui.screens

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.cloud.MobileAgentHookSession
import app.dingpin.remote.core.voice.AndroidVoiceInputEngine
import app.dingpin.remote.core.voice.VoiceEngineCapability
import app.dingpin.remote.ui.components.FlightDeckDottedLeader
import app.dingpin.remote.ui.components.FlightDeckHairline
import app.dingpin.remote.ui.components.FlightDeckLiveDot
import app.dingpin.remote.ui.components.FlightDeckRisingSheet
import app.dingpin.remote.ui.components.FlightDeckStatePill
import app.dingpin.remote.ui.components.FlightDeckStateTone
import app.dingpin.remote.ui.components.ListeningAuroraEdgeGlow
import app.dingpin.remote.ui.components.MobileMarkdownContent
import app.dingpin.remote.ui.components.SendPaperPlaneButton
import app.dingpin.remote.ui.components.SwipeToActionSpringRow
import app.dingpin.remote.ui.components.WeChatHoldToTalkButton
import app.dingpin.remote.ui.components.WeChatVoiceRecordingHud
import app.dingpin.remote.ui.components.stripMarkdownForPreview
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import ren.onekb.openuu.L10n
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

private enum class AgentFeedFilter {
    PENDING,
    WORKING,
    ALL
}

/**
 * Compact Precision Utility Agent Inbox Triage Feed (1:1 parity with iOS MobileAgentFeedView):
 * - Zero oversized serif greeting banner or prose bubbles.
 * - Segmented Pending / Running / All filter bar + pull-to-refresh.
 * - Tiered cards: urgent attention cards (3dp vermilion rail + reply/remote/mark-read) vs compact history rows.
 * - Single clean Markdown reader sheet (no double collapse), .imePadding() + .verticalScroll() reply sheet,
 *   and 3-tier AndroidVoiceInputEngine (in-app streaming -> system Intent -> inline keyboard-mic guidance).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AgentFeedTab(
    viewModel: OpenUUViewModel,
    onHostSwitchTap: () -> Unit,
    onOpenTerminalAtCwd: ((String) -> Unit)? = null
) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val hostName by viewModel.hostName.collectAsState()
    val sessions by viewModel.agentHookSessions.collectAsState()

    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var filter by rememberSaveable { mutableStateOf(AgentFeedFilter.ALL) }
    var activeReplySessionId by rememberSaveable { mutableStateOf<String?>(null) }
    var viewingFullSessionId by rememberSaveable { mutableStateOf<String?>(null) }
    var draftText by rememberSaveable { mutableStateOf("") }
    var voiceBaseDraft by remember { mutableStateOf("") }
    var submitOnSend by rememberSaveable { mutableStateOf(true) }
    var isRefreshing by remember { mutableStateOf(false) }
    var showClearConfirm by remember { mutableStateOf(false) }
    val pendingOpenSessionId by viewModel.pendingOpenAgentSessionId.collectAsState()
    val offlinePushGuardEnabled by viewModel.offlinePushGuardEnabled.collectAsState()
    var notifGranted by remember {
        mutableStateOf(
            Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        )
    }

    val notifPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted -> notifGranted = granted }

    LaunchedEffect(pendingOpenSessionId, sessions) {
        val target = pendingOpenSessionId ?: return@LaunchedEffect
        if (sessions.any { it.sessionId == target }) {
            viewingFullSessionId = target
            viewModel.consumePendingOpenAgentSession()
        }
    }

    val voiceEngine = remember(context) { AndroidVoiceInputEngine(context) }
    val voiceState by voiceEngine.state.collectAsState()
    val replyInputFocusRequester = remember { FocusRequester() }
    val keyboardController = LocalSoftwareKeyboardController.current
    DisposableEffect(voiceEngine) {
        onDispose { voiceEngine.release() }
    }

    fun focusReplyForImeVoice(message: String? = null) {
        voiceEngine.showFallbackGuidance(message ?: "手机系统语音引擎受限，请直接点击键盘上的麦克风键语音输入")
        runCatching { replyInputFocusRequester.requestFocus() }
        keyboardController?.show()
    }

    val startVoiceCapture: () -> Unit = {
        voiceEngine.clearError()
        voiceBaseDraft = draftText
        if (viewModel.isConnectedToHostForVoice) {
            voiceEngine.startHostAssistedRecording(
                onAudioReady = { wavBytes ->
                    viewModel.requestHostVoiceTranscription(wavBytes) { ok, text, err ->
                        if (ok && text.isNotBlank()) {
                            val base = voiceBaseDraft.trim()
                            draftText = if (base.isEmpty()) text else "$base $text"
                            voiceEngine.markHostTranscriptionFinished(null)
                        } else {
                            val hint = when (err) {
                                "host_speech_permission_denied" -> "请在 Mac「系统设置 → 语音识别」授权 Tally，或点击键盘麦克风输入"
                                "host_speech_unavailable", "transcribe_timeout" -> "电脑端语音转写暂不可用，请点击键盘麦克风语音输入"
                                else -> "未识别到清晰语音，可重试或点击键盘麦克风输入"
                            }
                            voiceEngine.markHostTranscriptionFinished(hint)
                        }
                    }
                },
                onError = { focusReplyForImeVoice(it) }
            )
        } else {
            when (voiceEngine.detectCapability()) {
                VoiceEngineCapability.IN_APP_STREAMING -> {
                    voiceEngine.startStreaming(
                        onPartial = { partial ->
                            val base = voiceBaseDraft.trim()
                            draftText = if (base.isEmpty()) partial else "$base $partial"
                        },
                        onFinal = { finalText ->
                            val base = voiceBaseDraft.trim()
                            draftText = if (base.isEmpty()) finalText else "$base $finalText"
                        },
                        onFallbackToIntent = { focusReplyForImeVoice() }
                    )
                }
                else -> focusReplyForImeVoice()
            }
        }
    }

    val audioPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            voiceEngine.clearError()
        } else {
            voiceEngine.showPermissionDenied(L10n.t("mobile.agent.voice_perm_denied"))
        }
    }

    val sortedSessions = remember(sessions) {
        sessions.sortedWith(
            compareByDescending<MobileAgentHookSession> { it.needsAttention }
                .thenByDescending { it.isWorking }
                .thenByDescending { it.updatedAtMs }
        )
    }
    val pendingCount = remember(sortedSessions) { sortedSessions.count { it.needsAttention } }
    val runningCount = remember(sortedSessions) { sortedSessions.count { it.isWorking } }
    val filteredSessions = remember(sortedSessions, filter) {
        when (filter) {
            AgentFeedFilter.PENDING -> sortedSessions.filter { it.needsAttention }
            AgentFeedFilter.WORKING -> sortedSessions.filter { it.isWorking }
            AgentFeedFilter.ALL -> sortedSessions
        }
    }

    val activeReplySession = remember(sortedSessions, activeReplySessionId) {
        activeReplySessionId?.let { id -> sortedSessions.firstOrNull { it.sessionId == id } }
    }
    val viewingFullSession = remember(sortedSessions, viewingFullSessionId) {
        viewingFullSessionId?.let { id -> sortedSessions.firstOrNull { it.sessionId == id } }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        // Flight Deck adaptive top host bar
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(48.dp)
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Surface(
                onClick = onHostSwitchTap,
                color = colors.surface,
                shape = CircleShape,
                border = BorderStroke(0.6.dp, colors.border)
            ) {
                Row(
                    modifier = Modifier
                        .height(34.dp)
                        .padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    FlightDeckLiveDot(
                        color = if (pendingCount > 0) colors.stateAlert else colors.stateOk,
                        active = true,
                        size = 7.dp
                    )
                    Text(
                        hostName.ifBlank { tr("device.default_mac") },
                        color = colors.ink,
                        fontSize = 14.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Icon(
                        Icons.Rounded.KeyboardArrowDown,
                        contentDescription = null,
                        tint = colors.muted,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }

            Spacer(Modifier.weight(1f))

            Surface(
                onClick = {
                    viewModel.requestAgentHooksFeed()
                    viewModel.requestDingPinSnapshot()
                },
                color = colors.surface,
                shape = CircleShape,
                border = BorderStroke(0.6.dp, colors.border),
                modifier = Modifier.size(34.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        Icons.Rounded.Refresh,
                        contentDescription = tr("btn.refresh"),
                        tint = colors.ink,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }
        }

        // Segmented Triage Filter Bar on cockpit stage
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(top = 4.dp, bottom = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            FilterPill(
                label = tr("mobile.agent.filter.pending"),
                count = pendingCount,
                selected = filter == AgentFeedFilter.PENDING,
                urgent = pendingCount > 0,
                colors = colors,
                onClick = { filter = AgentFeedFilter.PENDING }
            )
            FilterPill(
                label = tr("mobile.agent.filter.working"),
                count = runningCount,
                selected = filter == AgentFeedFilter.WORKING,
                urgent = false,
                colors = colors,
                onClick = { filter = AgentFeedFilter.WORKING }
            )
            FilterPill(
                label = tr("mobile.agent.filter.all"),
                count = sortedSessions.size,
                selected = filter == AgentFeedFilter.ALL,
                urgent = false,
                colors = colors,
                onClick = { filter = AgentFeedFilter.ALL }
            )
        }

        // Notification permission / offline push guard subtle inline prompt
        if (!notifGranted) {
            Surface(
                color = colors.vermilionSoft,
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(0.6.dp, colors.vermilion.copy(alpha = 0.25f)),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 8.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(Icons.Rounded.Notifications, contentDescription = null, tint = colors.vermilion, modifier = Modifier.size(16.dp))
                    Text(
                        "未开启系统通知权限，无法弹窗提醒",
                        color = colors.ink,
                        fontSize = 12.sp,
                        modifier = Modifier.weight(1f)
                    )
                    Surface(
                        onClick = {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                notifPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            } else {
                                AndroidVoiceInputEngine.openNotificationSettings(context)
                            }
                        },
                        color = colors.ctaStart,
                        shape = CircleShape
                    ) {
                        Text(
                            "开启",
                            color = colors.ctaInk,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                        )
                    }
                }
            }
        } else if (!offlinePushGuardEnabled) {
            Surface(
                color = colors.surface,
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(0.6.dp, colors.border),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 8.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(Icons.Rounded.Notifications, contentDescription = null, tint = colors.selectedViolet, modifier = Modifier.size(15.dp))
                    Text(
                        "断开电脑后也收推送？开启离线提醒守护",
                        color = colors.muted,
                        fontSize = 12.sp,
                        modifier = Modifier.weight(1f)
                    )
                    Surface(
                        onClick = { viewModel.setOfflinePushGuardEnabled(true) },
                        color = colors.indigoSoft,
                        shape = CircleShape
                    ) {
                        Text(
                            "开启",
                            color = colors.selectedViolet,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                        )
                    }
                }
            }
        }

        // Flight Deck 28dp Rising Reading Sheet (dense hairline rows, swipe-left Delete + Clear All)
        FlightDeckRisingSheet(
            title = tr("mobile.tab.agent"),
            meta = if (pendingCount > 0) "$pendingCount 待处理" else "${filteredSessions.size} 条会话",
            headerTrailing = if (sortedSessions.isNotEmpty()) {
                {
                    Surface(
                        onClick = { showClearConfirm = true },
                        color = colors.tabWell,
                        shape = CircleShape
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Icon(
                                Icons.Rounded.Delete,
                                contentDescription = "清空",
                                tint = colors.muted,
                                modifier = Modifier.size(13.dp)
                            )
                            Text(
                                "清空",
                                color = colors.muted,
                                fontSize = 11.5.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }
            } else null,
            modifier = Modifier.weight(1f)
        ) {
            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = {
                    isRefreshing = true
                    viewModel.requestAgentHooksFeed()
                    viewModel.requestDingPinSnapshot()
                    scope.launch {
                        delay(350L)
                        isRefreshing = false
                    }
                },
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
            ) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(top = 2.dp, bottom = 108.dp)
                ) {
                    if (filteredSessions.isEmpty()) {
                        item(key = "agent_empty") {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 40.dp, horizontal = 24.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(
                                    Icons.Rounded.Terminal,
                                    contentDescription = null,
                                    tint = colors.tertiary,
                                    modifier = Modifier.size(26.dp)
                                )
                                Text(
                                    tr(if (filter == AgentFeedFilter.PENDING) "mobile.agent.empty_pending" else "mobile.agent.empty_all"),
                                    color = colors.muted,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                        }
                    } else {
                        items(filteredSessions, key = { it.sessionId.ifBlank { "${it.agent}-${it.updatedAtMs}" } }) { session ->
                            val urgent = session.needsAttention
                            val preview = remember(session.fullReplyMarkdown, session.headline) {
                                stripMarkdownForPreview(session.fullReplyMarkdown.ifBlank { session.headline })
                            }
                            val shortPath = remember(session.cwd) { shortenCwd(session.cwd) }
                            val relTime = remember(session.updatedAtMs) { formatRelativeTime(session.updatedAtMs) }

                            // Swipe-to-Action Spring Row (right = mark read, left = reveal Delete button)
                            SwipeToActionSpringRow(
                                canSwipeRight = urgent,
                                rightActionLabel = tr("mobile.agent.mark_read"),
                                rightActionIcon = Icons.Rounded.Check,
                                rightActionColor = colors.stateOk,
                                onSwipeRightAction = { viewModel.markAgentSessionHandled(session.sessionId) },
                                canSwipeLeft = true,
                                leftActionLabel = "删除",
                                leftActionIcon = Icons.Rounded.Delete,
                                leftActionColor = colors.stateAlert,
                                revealLeftButtonOnSwipe = true,
                                onSwipeLeftAction = { viewModel.dismissAgentSession(session.sessionId) }
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .background(if (colors.isDark) colors.stagePanel else colors.surface)
                                        .clickable { viewingFullSessionId = session.sessionId }
                                ) {
                                    Column(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(horizontal = 16.dp, vertical = if (urgent) 13.dp else 11.dp),
                                        verticalArrangement = Arrangement.spacedBy(5.dp)
                                    ) {
                                        // Eyebrow row: Agent · Project · dotted leader · relative time + state capsule
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                                        ) {
                                            val contextLabel = session.projectName
                                                .takeIf { it.isNotBlank() && !it.equals(session.displayAgentName, true) }
                                                ?: shortPath
                                            Text(
                                                text = buildString {
                                                    append(session.displayAgentName.uppercase())
                                                    if (contextLabel.isNotBlank()) {
                                                        append(" · ")
                                                        append(contextLabel)
                                                    }
                                                },
                                                color = colors.tertiary,
                                                fontSize = 10.5.sp,
                                                fontWeight = FontWeight.Medium,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.weight(1f, fill = false)
                                            )
                                            FlightDeckDottedLeader(
                                                modifier = Modifier
                                                    .weight(0.6f)
                                                    .padding(horizontal = 4.dp)
                                            )
                                            if (relTime.isNotBlank()) {
                                                Text(
                                                    relTime,
                                                    color = colors.tertiary,
                                                    fontSize = 11.sp,
                                                    fontFamily = FontFamily.Monospace
                                                )
                                            }
                                            FlightDeckStatePill(
                                                text = phaseLabel(session.phase),
                                                tone = when (session.phase.lowercase()) {
                                                    "failed", "error", "blocked" -> FlightDeckStateTone.ALERT
                                                    "needs_attention", "waiting_approval", "waiting_input" -> FlightDeckStateTone.CAUTION
                                                    "working", "running", "busy" -> FlightDeckStateTone.OK
                                                    else -> FlightDeckStateTone.NEUTRAL
                                                },
                                                quiet = !urgent && !session.isWorking
                                            )
                                        }

                                        // Title line
                                        val titleLine = session.sessionTitle.ifBlank { session.headline }
                                        if (titleLine.isNotBlank()) {
                                            Text(
                                                titleLine,
                                                color = colors.ink,
                                                fontSize = 15.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                lineHeight = 20.sp,
                                                maxLines = 2,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }

                                        // Clean body preview
                                        if (preview.isNotBlank() && preview != titleLine) {
                                            Text(
                                                preview,
                                                color = colors.muted,
                                                fontSize = 13.sp,
                                                lineHeight = 18.sp,
                                                maxLines = if (urgent) 3 else 2,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }

                                        // Clean pill actions ONLY for urgent sessions
                                        if (urgent) {
                                            Row(
                                                modifier = Modifier
                                                    .fillMaxWidth()
                                                    .padding(top = 5.dp),
                                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                                verticalAlignment = Alignment.CenterVertically
                                            ) {
                                                Button(
                                                    onClick = {
                                                        draftText = ""
                                                        submitOnSend = true
                                                        voiceEngine.clearError()
                                                        activeReplySessionId = session.sessionId
                                                    },
                                                    colors = ButtonDefaults.buttonColors(
                                                        containerColor = colors.ctaStart,
                                                        contentColor = colors.ctaInk
                                                    ),
                                                    shape = CircleShape,
                                                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 0.dp),
                                                    modifier = Modifier
                                                        .weight(1f)
                                                        .height(34.dp)
                                                ) {
                                                    Icon(Icons.Rounded.Mic, contentDescription = null, modifier = Modifier.size(14.dp))
                                                    Spacer(Modifier.width(5.dp))
                                                    Text(tr("mobile.agent.reply_action"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                                                }

                                                OutlinedButton(
                                                    onClick = { viewModel.openAgentSessionRemote(session) },
                                                    border = BorderStroke(0.75.dp, colors.borderStrong),
                                                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.ink),
                                                    shape = CircleShape,
                                                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp),
                                                    modifier = Modifier
                                                        .weight(1f)
                                                        .height(34.dp)
                                                ) {
                                                    Icon(Icons.Rounded.DesktopMac, contentDescription = null, modifier = Modifier.size(14.dp))
                                                    Spacer(Modifier.width(5.dp))
                                                    Text(tr("mobile.agent.locate_remote"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                                                }

                                                Surface(
                                                    onClick = { viewModel.markAgentSessionHandled(session.sessionId) },
                                                    color = colors.tabWell,
                                                    shape = CircleShape,
                                                    modifier = Modifier.size(34.dp)
                                                ) {
                                                    Box(contentAlignment = Alignment.Center) {
                                                        Icon(
                                                            Icons.Rounded.Check,
                                                            contentDescription = tr("mobile.agent.mark_read"),
                                                            tint = colors.ink,
                                                            modifier = Modifier.size(16.dp)
                                                        )
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    FlightDeckHairline(modifier = Modifier.padding(horizontal = 16.dp))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Single clean Markdown Reader Sheet (zero double collapse)
    viewingFullSession?.let { session ->
        ModalBottomSheet(
            onDismissRequest = { viewingFullSessionId = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            buildString {
                                append(session.displayAgentName)
                                if (session.projectName.isNotBlank() && !session.projectName.equals(session.displayAgentName, true)) {
                                    append(" · ")
                                    append(session.projectName)
                                }
                            },
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.ink
                        )
                        if (session.cwd.isNotBlank()) {
                            Text(
                                session.cwd,
                                fontSize = 11.sp,
                                fontFamily = FontFamily.Monospace,
                                color = colors.muted,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                    IconButton(onClick = {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                        cm?.setPrimaryClip(ClipData.newPlainText("Tally Reply", session.fullReplyMarkdown.ifBlank { session.headline }))
                        viewModel.showToast(L10n.t("mobile.agent.copied"))
                    }) {
                        Icon(Icons.Rounded.ContentCopy, contentDescription = tr("btn.copy"), tint = colors.ink, modifier = Modifier.size(18.dp))
                    }
                }

                if (session.headline.isNotBlank()) {
                    Text(
                        session.headline,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.ink
                    )
                }

                Surface(
                    color = colors.canvas,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(0.6.dp, colors.border),
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f, fill = false)
                        .heightIn(max = 420.dp)
                ) {
                    Column(
                        modifier = Modifier
                            .verticalScroll(rememberScrollState())
                            .padding(12.dp)
                    ) {
                        MobileMarkdownContent(
                            markdown = session.fullReplyMarkdown.ifBlank { session.headline },
                            colors = colors,
                            collapsible = false,
                            onCopyCode = { code ->
                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                cm?.setPrimaryClip(ClipData.newPlainText("Tally Code", code))
                                viewModel.showToast(L10n.t("mobile.agent.copied"))
                            }
                        )
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Button(
                        onClick = {
                            viewingFullSessionId = null
                            draftText = ""
                            submitOnSend = true
                            voiceEngine.clearError()
                            activeReplySessionId = session.sessionId
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = colors.ctaStart, contentColor = colors.ctaInk),
                        shape = RoundedCornerShape(9.dp),
                        modifier = Modifier
                            .weight(1f)
                            .height(40.dp)
                    ) {
                        Text(tr("mobile.agent.reply_action"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                    OutlinedButton(
                        onClick = {
                            viewingFullSessionId = null
                            viewModel.openAgentSessionRemote(session)
                        },
                        border = BorderStroke(0.7.dp, colors.borderStrong),
                        shape = RoundedCornerShape(9.dp),
                        modifier = Modifier
                            .weight(1f)
                            .height(40.dp)
                    ) {
                        Text(tr("mobile.agent.locate_remote"), color = colors.ink, fontSize = 13.sp)
                    }
                    if (onOpenTerminalAtCwd != null && session.cwd.isNotBlank()) {
                        Surface(
                            onClick = {
                                viewingFullSessionId = null
                                onOpenTerminalAtCwd(session.cwd)
                            },
                            color = colors.recessed,
                            shape = RoundedCornerShape(9.dp),
                            modifier = Modifier.size(40.dp)
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(
                                    Icons.Rounded.Terminal,
                                    contentDescription = tr("mobile.agent.open_terminal_here"),
                                    tint = colors.ink,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    }
                }
                Spacer(Modifier.height(6.dp))
            }
        }
    }

    // Reply Sheet with .imePadding() + .verticalScroll() + 3-tier Voice Engine
    activeReplySession?.let { session ->
        ModalBottomSheet(
            onDismissRequest = {
                voiceEngine.cancel()
                activeReplySessionId = null
            },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .imePadding()
                    .navigationBarsPadding()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Text(
                    buildString {
                        append(session.displayAgentName)
                        if (session.projectName.isNotBlank() && !session.projectName.equals(session.displayAgentName, true)) {
                            append(" · ")
                            append(session.projectName)
                        }
                    },
                    fontSize = 15.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.ink
                )
                if (session.headline.isNotBlank()) {
                    Text(session.headline, fontSize = 12.5.sp, color = colors.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }

                // Quick chips APPEND instead of overwriting draft
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    listOf("继续", "同意执行", "先运行测试再提交", "暂停一下").forEach { chip ->
                        Surface(
                            onClick = {
                                draftText = if (draftText.isBlank()) chip else "${draftText.trim()} $chip"
                            },
                            color = colors.recessed,
                            shape = CircleShape
                        ) {
                            Text(
                                chip,
                                color = colors.ink,
                                fontSize = 12.sp,
                                modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp)
                            )
                        }
                    }
                }

                OutlinedTextField(
                    value = draftText,
                    onValueChange = { draftText = it },
                    placeholder = {
                        Text(
                            tr(if (voiceState.isListening) "mobile.agent.voice_listening" else "mobile.agent.reply_placeholder"),
                            color = colors.muted,
                            fontSize = 13.5.sp
                        )
                    },
                    shape = RoundedCornerShape(12.dp),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = colors.canvas,
                        unfocusedContainerColor = colors.canvas,
                        focusedTextColor = colors.ink,
                        unfocusedTextColor = colors.ink,
                        focusedBorderColor = if (voiceState.isListening) colors.vermilion else colors.azure,
                        unfocusedBorderColor = if (voiceState.isListening) colors.vermilion else colors.border
                    ),
                    minLines = 3,
                    maxLines = 6,
                    modifier = Modifier
                        .fillMaxWidth()
                        .focusRequester(replyInputFocusRequester)
                )

                // Visible inline error / keyboard-mic fallback / System Settings action
                if (!voiceState.errorMessage.isNullOrBlank() || voiceState.suggestKeyboardMicFallback) {
                    Surface(
                        color = if (voiceState.needsSystemSettings) colors.vermilionSoft else colors.recessed,
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(
                            0.6.dp,
                            if (voiceState.needsSystemSettings) colors.vermilion.copy(alpha = 0.25f) else colors.border
                        ),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(
                                Icons.Rounded.Warning,
                                contentDescription = null,
                                tint = if (voiceState.needsSystemSettings) colors.vermilion else colors.amber,
                                modifier = Modifier.size(16.dp)
                            )
                            Text(
                                voiceState.errorMessage ?: tr("mobile.agent.voice_use_ime_fallback"),
                                color = colors.ink,
                                fontSize = 12.sp,
                                lineHeight = 16.sp,
                                modifier = Modifier.weight(1f)
                            )
                            if (voiceState.needsSystemSettings) {
                                Surface(
                                    onClick = { AndroidVoiceInputEngine.openAppSettings(context) },
                                    color = colors.ctaStart,
                                    shape = CircleShape
                                ) {
                                    Text(
                                        text = "去设置",
                                        color = colors.ctaInk,
                                        fontSize = 11.5.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                                    )
                                }
                            } else {
                                Surface(
                                    onClick = {
                                        runCatching { replyInputFocusRequester.requestFocus() }
                                        keyboardController?.show()
                                    },
                                    color = colors.surface,
                                    shape = CircleShape,
                                    border = BorderStroke(0.6.dp, colors.border)
                                ) {
                                    Text(
                                        text = "键盘语音",
                                        color = colors.ink,
                                        fontSize = 11.5.sp,
                                        fontWeight = FontWeight.Medium,
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                                    )
                                }
                            }
                        }
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(tr("mobile.agent.submit_enter"), color = colors.muted, fontSize = 13.sp)
                    Switch(
                        checked = submitOnSend,
                        onCheckedChange = { submitOnSend = it },
                        colors = SwitchDefaults.colors(checkedTrackColor = colors.azure)
                    )
                }

                // WeChat-style Hold-to-Talk HUD + Press-and-Hold Bar (release fills draft for review)
                var voiceCancelZone by remember { mutableStateOf(false) }
                WeChatVoiceRecordingHud(
                    isListening = voiceState.isListening,
                    isTranscribing = voiceState.isTranscribing,
                    isCancelZone = voiceCancelZone,
                    rmsLevel = voiceState.rmsLevel,
                    partialText = voiceState.partialText
                )

                // WeChat-style bottom dock: [Keyboard 44dp]  [   按住 说话 (centered)   ]  [Send edge-pinned]
                Surface(
                    color = colors.canvas,
                    shape = RoundedCornerShape(16.dp),
                    border = BorderStroke(0.6.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Surface(
                            onClick = {
                                if (voiceState.isListening) {
                                    voiceEngine.cancel()
                                }
                                runCatching { replyInputFocusRequester.requestFocus() }
                                keyboardController?.show()
                            },
                            shape = RoundedCornerShape(12.dp),
                            color = if (colors.isDark) colors.surface else colors.recessed,
                            border = BorderStroke(0.75.dp, colors.border),
                            modifier = Modifier.size(44.dp)
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(
                                    imageVector = Icons.Rounded.Keyboard,
                                    contentDescription = tr("mobile.agent.reply_placeholder"),
                                    tint = colors.ink,
                                    modifier = Modifier.size(20.dp)
                                )
                            }
                        }

                        WeChatHoldToTalkButton(
                            isListening = voiceState.isListening,
                            isTranscribing = voiceState.isTranscribing,
                            isCancelZone = voiceCancelZone,
                            hasPermission = voiceEngine.hasAudioPermission(),
                            height = 44.dp,
                            modifier = Modifier.weight(1f),
                            onCancelZoneChanged = { voiceCancelZone = it },
                            onRequestPermission = {
                                audioPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                            },
                            onStartRecording = {
                                keyboardController?.hide()
                                startVoiceCapture()
                            },
                            onFinishRecording = {
                                voiceEngine.finishListening()
                            },
                            onCancelRecording = {
                                voiceEngine.cancel()
                                draftText = voiceBaseDraft
                            }
                        )

                        SendPaperPlaneButton(
                            text = tr("mobile.agent.send_btn"),
                            enabled = draftText.isNotBlank() && !voiceState.isTranscribing,
                            height = 44.dp,
                            compactWhenDisabled = true,
                            onSend = {
                                voiceEngine.cancel()
                                viewModel.sendAgentVoiceReply(session.sessionId, session.agent, draftText, submitOnSend)
                                activeReplySessionId = null
                            }
                        )
                    }
                }
                ListeningAuroraEdgeGlow(active = voiceState.isListening && !voiceCancelZone)
                Spacer(Modifier.height(6.dp))
            }
        }
    }

    if (showClearConfirm) {
        AlertDialog(
            onDismissRequest = { showClearConfirm = false },
            title = { Text("清空 Agent 会话列表？") },
            text = { Text("将同步清除电脑端当前的会话记录，运行中的新进展后续仍会自动推送。") },
            confirmButton = {
                TextButton(
                    onClick = {
                        showClearConfirm = false
                        viewModel.clearAgentSessions(keepWorking = false)
                    }
                ) {
                    Text("全部清空", color = colors.stateAlert)
                }
            },
            dismissButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (runningCount > 0) {
                        TextButton(
                            onClick = {
                                showClearConfirm = false
                                viewModel.clearAgentSessions(keepWorking = true)
                            }
                        ) {
                            Text("仅清已完成")
                        }
                    }
                    TextButton(onClick = { showClearConfirm = false }) {
                        Text(tr("btn.cancel"))
                    }
                }
            }
        )
    }
}

@Composable
private fun FilterPill(
    label: String,
    count: Int,
    selected: Boolean,
    urgent: Boolean,
    colors: app.dingpin.remote.ui.theme.DingPinColors,
    onClick: () -> Unit
) {
    Surface(
        onClick = onClick,
        color = when {
            selected && urgent -> colors.stateAlert
            selected -> colors.ctaStart
            else -> colors.surface
        },
        shape = CircleShape,
        border = if (!selected) BorderStroke(0.6.dp, colors.border) else null
    ) {
        Row(
            modifier = Modifier
                .height(30.dp)
                .padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Text(
                label,
                color = when {
                    selected && urgent -> Color.White
                    selected -> colors.ctaInk
                    else -> colors.ink
                },
                fontSize = 12.sp,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
            )
            if (count > 0) {
                Text(
                    count.toString(),
                    color = when {
                        selected && urgent -> Color.White.copy(alpha = 0.85f)
                        selected -> colors.ctaInk.copy(alpha = 0.78f)
                        urgent -> colors.stateAlert
                        else -> colors.muted
                    },
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                    fontFamily = FontFamily.Monospace
                )
            }
        }
    }
}

@Composable
private fun PhaseDotLabel(
    phase: String,
    colors: app.dingpin.remote.ui.theme.DingPinColors,
    metal: BrushedReelTokens.Palette
) {
    val dotColor = when (phase.lowercase()) {
        "needs_attention", "waiting_approval", "waiting_input" -> metal.signal
        "failed", "error", "blocked" -> colors.vermilion
        "working", "running", "busy" -> colors.emerald
        else -> colors.muted.copy(alpha = 0.6f)
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Box(Modifier.size(6.dp).background(dotColor, CircleShape))
        Text(
            phaseLabel(phase),
            color = if (phase.lowercase() in setOf("needs_attention", "waiting_approval", "waiting_input", "failed", "error")) dotColor else colors.muted,
            fontSize = 11.sp,
            fontWeight = FontWeight.Medium
        )
    }
}

private fun shortenCwd(cwd: String): String {
    val trimmed = cwd.trim().trimEnd('/', '\\')
    if (trimmed.isEmpty()) return ""
    val parts = trimmed.split('/', '\\').filter { it.isNotEmpty() }
    return if (parts.size >= 2) parts.takeLast(2).joinToString("/") else parts.lastOrNull().orEmpty()
}

private fun formatRelativeTime(timestampMs: Long): String {
    if (timestampMs <= 0L) return ""
    val diffSec = ((System.currentTimeMillis() - timestampMs) / 1000L).coerceAtLeast(0L)
    return when {
        diffSec < 45L -> L10n.t("mobile.agent.time.just_now")
        diffSec < 3600L -> "${diffSec / 60L}m"
        diffSec < 86400L -> "${diffSec / 3600L}h"
        else -> "${diffSec / 86400L}d"
    }
}

private fun phaseLabel(phase: String): String = when (phase.lowercase()) {
    "needs_attention", "waiting_approval" -> L10n.t("agent.phase.approval")
    "waiting_input" -> L10n.t("agent.phase.input")
    "failed", "error", "blocked" -> L10n.t("agent.phase.failed")
    "completed", "done" -> L10n.t("agent.phase.done")
    "working", "running", "busy" -> L10n.t("agent.phase.working")
    "idle" -> L10n.t("agent.phase.idle")
    else -> L10n.t("agent.phase.working")
}
