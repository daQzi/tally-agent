package app.dingpin.remote.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.HelpOutline
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.CenterFocusWeak
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.protocol.RemoteListenSessionSummary
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ListenAssistantTab(viewModel: OpenUUViewModel) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val teleprompter by viewModel.liveQATeleprompter.collectAsState()
    val sessions by viewModel.listenSessions.collectAsState()
    var inspectingSession by remember { mutableStateOf<RemoteListenSessionSummary?>(null) }

    Column(modifier = Modifier.fillMaxSize()) {
        WorkbenchTitle("听助 · 会议与实时解答", colors)

        LazyColumn(
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            // Physical Secondary-Screen Teleprompter Readout — Porcelain Deck espresso focus card
            item(key = "teleprompter_card") {
                val active = teleprompter?.active == true
                Surface(
                    color = metal.strip,
                    shape = RoundedCornerShape(BrushedReelTokens.cardRadius.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier.padding(20.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .background(if (active) metal.signal else metal.ledOff, CircleShape)
                            )
                            Text(
                                tr("listen.mode.live_qa") + " · 物理副屏",
                                color = metal.readout,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                fontFamily = FontFamily.Monospace,
                                modifier = Modifier.weight(1f)
                            )
                            val elapsed = teleprompter?.elapsedSeconds ?: 0
                            if (elapsed > 0) {
                                Text(
                                    "%02d:%02d".format(elapsed / 60, elapsed % 60),
                                    color = metal.readoutDim,
                                    fontSize = 12.sp,
                                    fontFamily = FontFamily.Monospace
                                )
                            }
                        }

                        if (active && teleprompter != null) {
                            val ev = teleprompter!!
                            if (ev.question.isNotBlank()) {
                                Text(
                                    "Q: ${ev.question}",
                                    color = metal.readoutDim,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium
                                )
                            }
                            Text(
                                ev.answerMarkdown.ifBlank { if (ev.isStreaming) "正在生成实时要点…" else "监听中，点击下方按钮随时触发解答" },
                                color = metal.readout,
                                fontSize = 18.sp,
                                lineHeight = 26.sp,
                                fontFamily = FontFamily.Serif,
                                fontWeight = FontWeight.Normal
                            )
                            if (ev.citedSources.isNotEmpty()) {
                                Text("来源：" + ev.citedSources.joinToString(" · "), color = metal.readoutDim, fontSize = 11.5.sp)
                            }
                        } else {
                            Text(
                                "电脑端开启「实时解答」并勾选同步到手机后，这里将变成防录屏物理提词副屏。",
                                color = metal.readoutDim,
                                fontSize = 13.5.sp,
                                lineHeight = 20.sp
                            )
                        }

                        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            TeleprompterTriggerChip("帮我接话", Icons.Rounded.AutoAwesome, metal) {
                                viewModel.triggerLiveQAAction("answerNow")
                            }
                            TeleprompterTriggerChip("建议反问", Icons.AutoMirrored.Rounded.HelpOutline, metal) {
                                viewModel.triggerLiveQAAction("suggestFollowUp")
                            }
                            TeleprompterTriggerChip("看图解惑", Icons.Rounded.CenterFocusWeak, metal) {
                                viewModel.triggerLiveQAAction("explainScreen")
                            }
                        }
                    }
                }
            }

            // Meeting Summary Header
            item(key = "summary_header") {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(tr("listen.mode.summary"), color = colors.ink, fontSize = 16.sp, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Normal)
                    Text("${sessions.size} 条会话", color = colors.muted, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                }
            }

            if (sessions.isEmpty()) {
                item(key = "summary_empty") {
                    Surface(
                        color = colors.surface,
                        shape = RoundedCornerShape(BrushedReelTokens.panelRadius.dp),
                        border = BorderStroke(0.8.dp, colors.border),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(vertical = 28.dp, horizontal = 20.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Surface(color = colors.recessed, shape = CircleShape, modifier = Modifier.size(44.dp)) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(Icons.Rounded.Description, contentDescription = null, tint = colors.ink, modifier = Modifier.size(20.dp))
                                }
                            }
                            Text(
                                "电脑端开启「会议总结」或「实时解答」后，纪要与提词将自动同步到此。",
                                color = colors.muted,
                                fontSize = 13.sp,
                                lineHeight = 19.sp
                            )
                        }
                    }
                }
            } else {
                items(sessions, key = { it.pinId }) { session ->
                    Surface(
                        onClick = { inspectingSession = session },
                        color = colors.surface,
                        shape = RoundedCornerShape(BrushedReelTokens.panelRadius.dp),
                        border = BorderStroke(0.8.dp, colors.border),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(18.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    session.title.ifBlank { session.appName },
                                    color = colors.ink,
                                    fontSize = 16.sp,
                                    fontFamily = FontFamily.Serif,
                                    fontWeight = FontWeight.Normal,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Surface(
                                    color = if (session.isListening) metal.chipSage else colors.recessed,
                                    shape = CircleShape
                                ) {
                                    Text(
                                        session.elapsedClockText,
                                        color = if (session.isListening) metal.chipSageInk else colors.muted,
                                        fontSize = 11.5.sp,
                                        fontFamily = FontFamily.Monospace,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                                    )
                                }
                            }
                            val preview = session.statusBanner.ifBlank { session.cards.firstOrNull()?.questionSummary.orEmpty() }
                            if (preview.isNotBlank()) {
                                Text(preview, color = colors.muted, fontSize = 13.sp, lineHeight = 19.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        }
    }

    inspectingSession?.let { session ->
        ModalBottomSheet(
            onDismissRequest = { inspectingSession = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                Text(
                    session.title.ifBlank { session.appName },
                    color = colors.ink,
                    fontSize = 20.sp,
                    fontFamily = FontFamily.Serif,
                    fontWeight = FontWeight.Normal
                )
                session.cards.forEach { card ->
                    Surface(
                        color = colors.subtle,
                        shape = RoundedCornerShape(18.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(card.questionSummary, color = colors.ink, fontSize = 15.sp, fontFamily = FontFamily.Serif)
                            Text(card.markdownAnswer, color = colors.muted, fontSize = 13.5.sp, lineHeight = 20.sp)
                        }
                    }
                }
                if (session.entries.isNotEmpty()) {
                    Text("转写摘录", color = colors.muted, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                    session.entries.takeLast(20).forEach { entry ->
                        val sec = entry.elapsedSeconds.toInt().coerceAtLeast(0)
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(
                                "${entry.speaker} · %02d:%02d".format(sec / 60, sec % 60),
                                color = colors.muted,
                                fontSize = 11.5.sp,
                                fontFamily = FontFamily.Monospace
                            )
                            Text(entry.text, color = colors.ink, fontSize = 13.sp, lineHeight = 19.sp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.TeleprompterTriggerChip(
    title: String,
    icon: ImageVector,
    metal: BrushedReelTokens.Palette,
    onClick: () -> Unit
) {
    Surface(
        onClick = onClick,
        color = metal.stripRaised,
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(0.6.dp, metal.stripDim),
        modifier = Modifier.weight(1f).heightIn(min = 52.dp)
    ) {
        Column(
            modifier = Modifier.padding(vertical = 8.dp, horizontal = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Icon(icon, contentDescription = null, tint = metal.readout, modifier = Modifier.size(16.dp))
            Text(title, color = metal.readout, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, maxLines = 1)
        }
    }
}
