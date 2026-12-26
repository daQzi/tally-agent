package app.dingpin.remote.ui.components

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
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
import app.dingpin.remote.core.diagnostics.AiTroubleshootPromptBuilder
import app.dingpin.remote.core.diagnostics.DiagHealthLevel
import app.dingpin.remote.core.diagnostics.EvaluatedLinkDiagnosis
import app.dingpin.remote.core.diagnostics.LinkDiagReport
import app.dingpin.remote.core.diagnostics.LinkDiagnosisEvaluator
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.screens.ConnectionModePicker
import ren.onekb.openuu.ConnectionMode
import ren.onekb.openuu.L10n

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LinkDiagnosticsSheet(
    isRunning: Boolean,
    progressText: String,
    report: LinkDiagReport?,
    evaluated: EvaluatedLinkDiagnosis?,
    coordUrl: String,
    relayUrl: String,
    enablePublicFallback: Boolean,
    hasActiveConnection: Boolean,
    defaultTarget: String,
    defaultPin: String,
    defaultMode: ConnectionMode = ConnectionMode.DINGPIN,
    onRunLive: () -> Unit,
    onRunTarget: (target: String, pin: String, mode: ConnectionMode) -> Unit,
    onCancel: () -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val colors = LocalDingPinColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var mode by remember(defaultMode) { mutableStateOf(defaultMode) }
    var targetInput by remember(defaultTarget) { mutableStateOf(defaultTarget) }
    var pinInput by remember(defaultPin) { mutableStateOf(defaultPin) }
    var copiedLabel by remember { mutableStateOf<String?>(null) }

    fun copyText(txt: String) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        cm?.setPrimaryClip(ClipData.newPlainText("Tally Diagnostics", txt))
        copiedLabel = L10n.t("diag.copied_btn")
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.surface,
        contentColor = colors.ink
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = L10n.t("tab.link_diagnostics"),
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                color = colors.ink
            )
            Text(
                text = L10n.t(if (!hasActiveConnection && mode == ConnectionMode.TAILSCALE)
                    "connection.diag_tailscale" else "diag.mode_probe_desc"),
                fontSize = 12.sp,
                color = colors.muted
            )

            if (hasActiveConnection) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Button(
                        onClick = onRunLive,
                        enabled = !isRunning,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.azure,
                            contentColor = Color.White
                        ),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Text(if (report == null) L10n.t("diag.live_session_tag") else L10n.t("diag.retest_btn"))
                    }
                    if (isRunning) {
                        OutlinedButton(
                            onClick = onCancel,
                            border = BorderStroke(1.dp, colors.border),
                            shape = RoundedCornerShape(12.dp)
                        ) {
                            Text(L10n.t("btn.cancel"), color = colors.ink)
                        }
                    }
                }
            } else {
                ConnectionModePicker(mode, !isRunning) {
                    mode = it
                    targetInput = if (it == defaultMode) defaultTarget else ""
                }
                val fieldColors = OutlinedTextFieldDefaults.colors(
                    focusedContainerColor = colors.recessed,
                    unfocusedContainerColor = colors.recessed,
                    focusedTextColor = colors.ink,
                    unfocusedTextColor = colors.ink,
                    focusedBorderColor = colors.azure,
                    unfocusedBorderColor = colors.border,
                    focusedLabelColor = colors.azure,
                    unfocusedLabelColor = colors.muted,
                    cursorColor = colors.azure
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    OutlinedTextField(
                        value = targetInput,
                        onValueChange = { targetInput = it },
                        label = { Text(L10n.t(if (mode == ConnectionMode.TAILSCALE) "connection.tailscale_address" else "pair.target_label"), fontSize = 11.sp) },
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        colors = fieldColors,
                        modifier = Modifier.weight(1.3f)
                    )
                    OutlinedTextField(
                        value = pinInput,
                        onValueChange = { pinInput = it },
                        label = { Text(L10n.t("diag.pw_placeholder"), fontSize = 11.sp) },
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        colors = fieldColors,
                        modifier = Modifier.weight(1f)
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { onRunTarget(targetInput.trim(), pinInput.trim(), mode) },
                        enabled = !isRunning && targetInput.isNotBlank(),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.azure,
                            contentColor = Color.White
                        ),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Text(L10n.t("diag.start_btn"))
                    }
                    if (isRunning) {
                        OutlinedButton(
                            onClick = onCancel,
                            border = BorderStroke(1.dp, colors.border),
                            shape = RoundedCornerShape(12.dp)
                        ) {
                            Text(L10n.t("btn.cancel"), color = colors.ink)
                        }
                    }
                }
            }

            if (isRunning) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp, color = colors.azure)
                    Text(
                        text = progressText.ifBlank { L10n.t("diag.running_hint") },
                        fontSize = 12.sp,
                        color = colors.azure
                    )
                }
            }

            if (report != null && evaluated != null) {
                val heroTint = when (evaluated.overallLevel) {
                    DiagHealthLevel.GOOD -> colors.emerald
                    DiagHealthLevel.WARNING -> colors.amber
                    DiagHealthLevel.CRITICAL -> colors.vermilion
                }
                val heroBg = when (evaluated.overallLevel) {
                    DiagHealthLevel.GOOD -> colors.emeraldSoft
                    DiagHealthLevel.WARNING -> colors.amberSoft
                    DiagHealthLevel.CRITICAL -> colors.vermilionSoft
                }
                Surface(
                    color = heroBg,
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(0.85.dp, heroTint.copy(alpha = 0.45f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Text(
                            text = "[${evaluated.overallLevel.badgeLabel()}] ${evaluated.heroTitle}",
                            fontSize = 13.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.ink
                        )
                        Text(
                            text = evaluated.heroSummary,
                            fontSize = 12.sp,
                            color = colors.muted
                        )
                        Text(
                            text = "${evaluated.localEnvBadge}  ·  ${evaluated.remoteEnvBadge}",
                            fontSize = 11.sp,
                            color = colors.azure,
                            fontWeight = FontWeight.Medium
                        )
                        if (evaluated.activeProxyBadge.isNotBlank()) {
                            val badgeText = if ((report.localTunDetected || report.localProxyDetected) && !report.remoteTunDetected && !report.remoteProxyDetected) {
                                L10n.t("diag.proxy_detected_badge", evaluated.activeProxyBadge)
                            } else {
                                "Proxy/TUN: ${evaluated.activeProxyBadge}"
                            }
                            Text(
                                text = badgeText,
                                fontSize = 11.sp,
                                color = colors.amber,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }

                evaluated.items.forEach { item ->
                    val itemColor = when (item.level) {
                        DiagHealthLevel.GOOD -> colors.emerald
                        DiagHealthLevel.WARNING -> colors.amber
                        DiagHealthLevel.CRITICAL -> colors.vermilion
                    }
                    Surface(
                        color = colors.recessed,
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(0.75.dp, colors.border),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(modifier = Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(
                                text = "${item.categoryTitle} · ${item.headline}",
                                color = itemColor,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = item.plainExplanation,
                                color = colors.muted,
                                fontSize = 11.5.sp
                            )
                        }
                    }
                }

                if (report.ok) {
                    val peerSegment = if (report.linkMode == "wan_relay" || report.remoteAddr.isBlank()) "" else " · ${report.remoteAddr}"
                    Text(
                        text = "${report.linkMode} · ${report.transportProtocol}$peerSegment · RTT ${report.rttMinMs}/${report.rttAvgMs}/${report.rttMaxMs} ms · Jitter ${report.jitterMs} ms · ${"%.1f".format(report.downlinkMbps)} Mbps",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 10.5.sp,
                        color = colors.muted
                    )
                }

                if (report.linkMode != "tailscale") {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = { copyText(LinkDiagnosisEvaluator.buildDirectRulesSnippet(coordUrl, relayUrl, enablePublicFallback)) },
                            border = BorderStroke(1.dp, colors.border),
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier.weight(1f)
                        ) {
                            Text(
                                L10n.t("diag.btn_copy_proxy_rules"),
                                color = colors.ink,
                                fontSize = 11.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        OutlinedButton(
                            onClick = { copyText(LinkDiagnosisEvaluator.buildProxyAiPrompt(evaluated, report)) },
                            border = BorderStroke(1.dp, colors.border),
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier.weight(1f)
                        ) {
                            Text(
                                L10n.t("diag.btn_copy_proxy_ai"),
                                color = colors.ink,
                                fontSize = 11.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (report.linkMode != "tailscale") {
                        OutlinedButton(
                            onClick = { copyText(LinkDiagnosisEvaluator.buildRouterAiPrompt(report, evaluated)) },
                            border = BorderStroke(1.dp, colors.border),
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier.weight(1f)
                        ) {
                            Text(
                                L10n.t("diag.btn_copy_router_ai"),
                                color = colors.ink,
                                fontSize = 11.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                    Button(
                        onClick = { copyText(LinkDiagnosisEvaluator.buildCopyableReport(targetInput.ifBlank { hostLabel(report) }, report, evaluated)) },
                        colors = ButtonDefaults.buttonColors(containerColor = colors.azure, contentColor = Color.White),
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Text(
                            copiedLabel ?: L10n.t("diag.copy_report_btn"),
                            fontSize = 11.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                OutlinedButton(
                    onClick = {
                        val prompt = AiTroubleshootPromptBuilder.copyToClipboard(
                            context = context,
                            scenario = "链路诊断（${report.linkMode} · RTT ${report.rttAvgMs}ms）",
                            error = evaluated.heroSummary,
                            extraStatusLines = listOf(
                                "protocol=${report.transportProtocol}, loss=${report.lossPercent}%, jitter=${report.jitterMs}ms"
                            )
                        )
                        copyText(prompt)
                    },
                    border = BorderStroke(1.dp, colors.border),
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        "复制脱敏排障信息给 AI",
                        color = colors.ink,
                        fontSize = 11.5.sp
                    )
                }
                Spacer(Modifier.height(4.dp))
            }
        }
    }
}

private fun hostLabel(r: LinkDiagReport): String = r.hostName.ifBlank { r.remoteAddr }
