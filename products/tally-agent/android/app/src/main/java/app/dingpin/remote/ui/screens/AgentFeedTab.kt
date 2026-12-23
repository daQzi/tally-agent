package app.dingpin.remote.ui.screens

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.speech.RecognizerIntent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.cloud.MobileAgentHookSession
import app.dingpin.remote.ui.components.MobileMarkdownContent
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AgentFeedTab(
    viewModel: OpenUUViewModel,
    onDisconnectTap: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val hostName by viewModel.hostName.collectAsState()
    val cloud by viewModel.cloudUiState.collectAsState()
    val sessions by viewModel.agentHookSessions.collectAsState()

    val context = LocalContext.current
    var activeReplySession by remember { mutableStateOf<MobileAgentHookSession?>(null) }
    var viewingFullSession by remember { mutableStateOf<MobileAgentHookSession?>(null) }
    var draftText by remember { mutableStateOf("") }
    var submitOnSend by remember { mutableStateOf(true) }

    val speechLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        if (res.resultCode == Activity.RESULT_OK) {
            val matches = res.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
            val spoken = matches?.firstOrNull()?.trim().orEmpty()
            if (spoken.isNotEmpty()) {
                draftText = if (draftText.isBlank()) spoken else "${draftText.trim()} $spoken"
            }
        }
    }

    val attentionCount = sessions.count { it.needsAttention }
    val runningCount = sessions.count { it.isWorking }

    Column(modifier = Modifier.fillMaxSize()) {
        // Porcelain Deck top bar — circular hairline buttons, serif title, single terracotta dot
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Surface(
                onClick = onDisconnectTap,
                color = colors.surface,
                shape = CircleShape,
                border = BorderStroke(0.8.dp, colors.border),
                modifier = Modifier.size(44.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = tr("btn.back"),
                        tint = colors.ink,
                        modifier = Modifier.size(19.dp)
                    )
                }
            }
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        hostName.ifBlank { tr("device.default_mac") },
                        color = colors.ink,
                        fontSize = 21.sp,
                        fontFamily = FontFamily.Serif,
                        fontWeight = FontWeight.Normal,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    if (cloud.isCloudEnabled) {
                        Surface(
                            color = if (cloud.isPro) metal.chipButter else colors.recessed,
                            shape = CircleShape
                        ) {
                            Text(
                                cloud.entitlement.badgeLabel,
                                color = if (cloud.isPro) metal.chipButterInk else colors.muted,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.SemiBold,
                                fontFamily = FontFamily.Monospace,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                            )
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(
                        modifier = Modifier
                            .size(7.dp)
                            .background(if (attentionCount > 0) metal.signal else colors.emerald, CircleShape)
                    )
                    Text(
                        when {
                            attentionCount > 0 -> "$attentionCount 条会话待处理"
                            runningCount > 0 -> "$runningCount 个会话运行中"
                            else -> "Agent 伴侣在线 · ${sessions.size} 个会话"
                        },
                        color = colors.muted,
                        fontSize = 12.5.sp
                    )
                }
            }
            Surface(
                onClick = {
                    viewModel.requestAgentHooksFeed()
                    viewModel.requestDingPinSnapshot()
                },
                color = colors.surface,
                shape = CircleShape,
                border = BorderStroke(0.8.dp, colors.border),
                modifier = Modifier.size(44.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        Icons.Rounded.Refresh,
                        contentDescription = tr("btn.refresh"),
                        tint = colors.ink,
                        modifier = Modifier.size(19.dp)
                    )
                }
            }
        }

        LazyColumn(
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 6.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            if (sessions.isEmpty()) {
                item(key = "agent_empty") {
                    Surface(
                        color = colors.surface,
                        shape = RoundedCornerShape(BrushedReelTokens.cardRadius.dp),
                        border = BorderStroke(0.8.dp, colors.border),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(vertical = 32.dp, horizontal = 22.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Surface(
                                color = colors.recessed,
                                shape = CircleShape,
                                modifier = Modifier.size(48.dp)
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(Icons.Rounded.Terminal, contentDescription = null, tint = colors.ink, modifier = Modifier.size(22.dp))
                                }
                            }
                            Text(
                                "暂无活跃的 Coding Agent 会话",
                                color = colors.ink,
                                fontSize = 17.sp,
                                fontFamily = FontFamily.Serif,
                                fontWeight = FontWeight.Normal
                            )
                            Text(
                                "在电脑端运行 Claude Code、Codex、Cursor 或 Gemini CLI 时，阻塞审批与完成动态会自动推送到此。",
                                color = colors.muted,
                                fontSize = 13.sp,
                                lineHeight = 19.sp
                            )
                        }
                    }
                }
            } else {
                items(sessions, key = { it.sessionId.ifBlank { "${it.agent}-${it.updatedAtMs}" } }) { session ->
                    val urgent = session.needsAttention
                    val showProject = session.projectName.isNotBlank() && session.projectName != session.displayAgentName
                    val fullReply = session.fullReplyMarkdown
                    val isLongReply = fullReply.length > 260 || fullReply.count { it == '\n' } >= 4
                    val (chipBg, chipFg) = when (session.phase.lowercase()) {
                        "needs_attention", "waiting_approval", "waiting_input" -> metal.chipButter to metal.chipButterInk
                        "failed", "error", "blocked" -> colors.vermilionSoft to metal.signal
                        "working", "running", "busy" -> metal.chipSage to metal.chipSageInk
                        else -> metal.chipMist to metal.chipMistInk
                    }
                    Surface(
                        color = colors.surface,
                        shape = RoundedCornerShape(BrushedReelTokens.cardRadius.dp),
                        border = BorderStroke(
                            if (urgent) 1.dp else 0.8.dp,
                            if (urgent) metal.signal.copy(alpha = 0.45f) else colors.border
                        ),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(20.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Surface(
                                    color = if (urgent) colors.vermilionSoft else metal.chipMist,
                                    shape = CircleShape
                                ) {
                                    Text(
                                        session.displayAgentName.uppercase(),
                                        color = if (urgent) metal.signal else metal.chipMistInk,
                                        fontSize = 10.5.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        fontFamily = FontFamily.Monospace,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                                    )
                                }
                                if (showProject) {
                                    Text(
                                        session.projectName,
                                        color = colors.ink,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f)
                                    )
                                } else {
                                    Spacer(Modifier.weight(1f))
                                }
                                Surface(
                                    color = chipBg,
                                    shape = CircleShape
                                ) {
                                    Text(
                                        phaseLabel(session.phase),
                                        color = chipFg,
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                                    )
                                }
                            }

                            if (session.headline.isNotBlank()) {
                                Text(
                                    session.headline,
                                    color = colors.ink,
                                    fontSize = 18.sp,
                                    lineHeight = 25.sp,
                                    fontFamily = FontFamily.Serif,
                                    fontWeight = FontWeight.Normal
                                )
                            }
                            if (fullReply.isNotBlank()) {
                                Surface(
                                    color = colors.subtle,
                                    shape = RoundedCornerShape(16.dp),
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    MobileMarkdownContent(
                                        markdown = fullReply,
                                        colors = colors,
                                        collapsible = true,
                                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                                        onCopyCode = { code ->
                                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                            cm?.setPrimaryClip(ClipData.newPlainText("Tally Code", code))
                                            viewModel.showToast("已复制代码")
                                        }
                                    )
                                }
                                if (isLongReply) {
                                    TextButton(
                                        onClick = { viewingFullSession = session },
                                        contentPadding = PaddingValues(horizontal = 4.dp, vertical = 0.dp)
                                    ) {
                                        Text(
                                            "查看完整回复",
                                            color = colors.azure,
                                            fontSize = 12.5.sp,
                                            fontWeight = FontWeight.SemiBold
                                        )
                                    }
                                }
                            }

                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                                Button(
                                    onClick = {
                                        draftText = ""
                                        submitOnSend = true
                                        activeReplySession = session
                                    },
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = colors.ctaStart,
                                        contentColor = colors.ctaInk
                                    ),
                                    shape = CircleShape,
                                    modifier = Modifier.weight(1f).heightIn(min = 44.dp)
                                ) {
                                    Icon(Icons.Rounded.Mic, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text("语音/文字回复", fontSize = 13.sp, fontWeight = FontWeight.Medium)
                                }
                                OutlinedButton(
                                    onClick = { viewModel.openAgentSessionRemote(session) },
                                    border = BorderStroke(0.9.dp, colors.borderStrong),
                                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.ink),
                                    shape = CircleShape,
                                    modifier = Modifier.weight(1f).heightIn(min = 44.dp)
                                ) {
                                    Icon(Icons.Rounded.DesktopMac, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text("一键远控", fontSize = 13.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                        }
                    }
                }
            }

            item(key = "quick_full_desktop") {
                Surface(
                    onClick = { viewModel.openFullDesktopFallback() },
                    color = colors.surface,
                    shape = RoundedCornerShape(BrushedReelTokens.panelRadius.dp),
                    border = BorderStroke(0.8.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 18.dp, vertical = 16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Surface(
                            color = colors.recessed,
                            shape = CircleShape,
                            modifier = Modifier.size(40.dp)
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(Icons.Rounded.DesktopMac, contentDescription = null, tint = colors.ink, modifier = Modifier.size(19.dp))
                            }
                        }
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(tr("device.full_desktop"), color = colors.ink, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                            Text("随时接管电脑完整桌面或开启防窥黑屏", color = colors.muted, fontSize = 12.5.sp)
                        }
                    }
                }
            }
        }
    }

    viewingFullSession?.let { session ->
        val projectSuffix = if (session.projectName.isNotBlank() && session.projectName != session.displayAgentName) {
            " · ${session.projectName}"
        } else {
            ""
        }
        ModalBottomSheet(
            onDismissRequest = { viewingFullSession = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        "${session.displayAgentName}$projectSuffix · ${phaseLabel(session.phase)}",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.muted,
                        modifier = Modifier.weight(1f)
                    )
                    IconButton(onClick = {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                        cm?.setPrimaryClip(ClipData.newPlainText("Tally Reply", session.fullReplyMarkdown))
                        viewModel.showToast("已复制完整回复")
                    }) {
                        Icon(Icons.Rounded.ContentCopy, contentDescription = "复制完整回复", tint = colors.ink)
                    }
                }
                if (session.headline.isNotBlank()) {
                    Text(
                        session.headline,
                        fontSize = 18.sp,
                        fontFamily = FontFamily.Serif,
                        color = colors.ink
                    )
                }
                Surface(
                    color = colors.subtle,
                    shape = RoundedCornerShape(16.dp),
                    modifier = Modifier.fillMaxWidth().heightIn(max = 460.dp)
                ) {
                    Column(modifier = Modifier.verticalScroll(rememberScrollState()).padding(14.dp)) {
                        MobileMarkdownContent(
                            markdown = session.fullReplyMarkdown,
                            colors = colors,
                            collapsible = false,
                            onCopyCode = { code ->
                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                cm?.setPrimaryClip(ClipData.newPlainText("Tally Code", code))
                                viewModel.showToast("已复制代码")
                            }
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
        }
    }

    activeReplySession?.let { session ->
        val projectSuffix = if (session.projectName.isNotBlank() && session.projectName != session.displayAgentName) {
            " · ${session.projectName}"
        } else {
            ""
        }
        ModalBottomSheet(
            onDismissRequest = { activeReplySession = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                Text(
                    "${session.displayAgentName}$projectSuffix",
                    fontSize = 18.sp,
                    fontFamily = FontFamily.Serif,
                    fontWeight = FontWeight.Normal,
                    color = colors.ink
                )
                if (session.headline.isNotBlank()) {
                    Text(session.headline, fontSize = 13.sp, color = colors.muted, maxLines = 2)
                }
                if (session.fullReplyMarkdown.isNotBlank()) {
                    Surface(
                        color = colors.subtle,
                        shape = RoundedCornerShape(14.dp),
                        modifier = Modifier.fillMaxWidth().heightIn(max = 150.dp)
                    ) {
                        Column(modifier = Modifier.verticalScroll(rememberScrollState()).padding(12.dp)) {
                            MobileMarkdownContent(
                                markdown = session.fullReplyMarkdown,
                                colors = colors,
                                collapsible = false
                            )
                        }
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    listOf("同意执行", "继续下一步", "只运行单测", "先解释修改方案").forEach { chip ->
                        Surface(
                            onClick = { draftText = chip },
                            color = colors.recessed,
                            shape = CircleShape
                        ) {
                            Text(
                                chip,
                                color = colors.ink,
                                fontSize = 12.5.sp,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)
                            )
                        }
                    }
                }

                OutlinedTextField(
                    value = draftText,
                    onValueChange = { draftText = it },
                    label = { Text(tr("mobile.agent.voice_draft_hint")) },
                    shape = RoundedCornerShape(18.dp),
                    minLines = 3,
                    maxLines = 6,
                    modifier = Modifier.fillMaxWidth()
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text("发送后自动回车提交", color = colors.muted, fontSize = 13.sp)
                    Switch(checked = submitOnSend, onCheckedChange = { submitOnSend = it })
                }

                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(
                        onClick = {
                            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                                putExtra(RecognizerIntent.EXTRA_PROMPT, "说出要发给 Agent 的指令")
                            }
                            runCatching { speechLauncher.launch(intent) }
                                .onFailure { viewModel.showToast("当前设备未安装系统语音识别，请直接输入草稿") }
                        },
                        border = BorderStroke(0.9.dp, colors.borderStrong),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.ink),
                        shape = CircleShape,
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp)
                    ) {
                        Icon(Icons.Rounded.Mic, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("语音转草稿", fontSize = 13.sp)
                    }
                    Button(
                        onClick = {
                            viewModel.sendAgentVoiceReply(session.sessionId, session.agent, draftText, submitOnSend)
                            activeReplySession = null
                        },
                        enabled = draftText.isNotBlank(),
                        colors = ButtonDefaults.buttonColors(containerColor = colors.ctaStart, contentColor = colors.ctaInk),
                        shape = CircleShape,
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp)
                    ) {
                        Icon(Icons.AutoMirrored.Rounded.Send, contentDescription = null, modifier = Modifier.size(15.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("发送给 Agent", fontSize = 13.sp, fontWeight = FontWeight.Medium)
                    }
                }
                Spacer(Modifier.height(10.dp))
            }
        }
    }
}

private fun phaseLabel(phase: String): String = when (phase.lowercase()) {
    "needs_attention", "waiting_approval" -> "待确认"
    "waiting_input" -> "待回复"
    "failed", "error", "blocked" -> "执行异常"
    "completed", "done" -> "已完成"
    "working", "running", "busy" -> "运行中"
    "idle" -> "空闲"
    else -> "运行中"
}
