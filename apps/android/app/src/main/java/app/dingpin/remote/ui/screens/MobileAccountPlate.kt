package app.dingpin.remote.ui.screens

import android.app.Activity
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CardGiftcard
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

@Composable
fun MobileAccountPlate(viewModel: OpenUUViewModel) {
    val context = LocalContext.current
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val cloud by viewModel.cloudUiState.collectAsState()
    var redeemInput by rememberSaveable { mutableStateOf("") }

    if (!cloud.isCloudEnabled) return

    val qrLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        if (res.resultCode == Activity.RESULT_OK) {
            val scanned = res.data?.getStringExtra(QrScannerActivity.EXTRA_QR_RESULT).orEmpty().trim()
            if (scanned.isNotEmpty() && !viewModel.handleCloudLoginQrIfNeeded(scanned)) {
                viewModel.connectWithScannedQr(scanned, fromScanner = true)
            }
        }
    }

    val ent = cloud.entitlement
    val displayName = cloud.user?.displayName?.ifBlank { cloud.user?.identifier.orEmpty() }.orEmpty().ifBlank { "Tally" }

    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(24.dp),
        border = BorderStroke(0.6.dp, colors.border),
        shadowElevation = if (colors.isDark) 0.dp else 3.dp,
        modifier = Modifier.fillMaxWidth().padding(horizontal = BrushedReelTokens.pageMargin.dp)
    ) {
        Column(
            modifier = Modifier.padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            displayName,
                            color = colors.ink,
                            fontSize = 21.sp,
                            fontFamily = FontFamily.Serif,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Surface(
                            color = if (cloud.isPro) metal.chipButter else metal.chipMist,
                            shape = CircleShape
                        ) {
                            Text(
                                ent.badgeLabel,
                                color = if (cloud.isPro) metal.chipButterInk else metal.chipMistInk,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                            )
                        }
                    }
                    cloud.planExpiresAtText.takeIf { it.isNotBlank() }?.let { exp ->
                        Text("Pro 有效期至 $exp", color = colors.muted, fontSize = 12.sp)
                    } ?: cloud.user?.identifier?.takeIf { it.isNotBlank() && it != displayName }?.let { id ->
                        Text(id, color = colors.muted, fontSize = 12.sp)
                    }
                }
                Surface(
                    onClick = { viewModel.cloudAccount.refreshAllAsync() },
                    color = colors.recessed,
                    shape = CircleShape,
                    modifier = Modifier.size(40.dp)
                ) {
                    IconButton(onClick = { viewModel.cloudAccount.refreshAllAsync() }) {
                        Icon(Icons.Rounded.Refresh, contentDescription = tr("btn.refresh"), tint = colors.ink, modifier = Modifier.size(18.dp))
                    }
                }
            }

            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                AccountQuotaChip("主机上限", "${ent.limits.maxSyncedHosts} 台", colors, Modifier.weight(1f))
                AccountQuotaChip("托管中继", if (ent.features.proRelay) "Pro 已开" else "自动直连", colors, Modifier.weight(1f))
                AccountQuotaChip("中继节点", "Tally 云", colors, Modifier.weight(1f))
            }

            // Android V1 Redeem Code activation — Porcelain Deck field + solid ink pill CTA
            val clipboard = LocalClipboardManager.current
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                OutlinedTextField(
                    value = redeemInput,
                    onValueChange = { redeemInput = it },
                    placeholder = { Text("输入或粘贴卡密 TALLY-PRO-...", color = colors.muted, fontSize = 12.sp) },
                    singleLine = true,
                    shape = RoundedCornerShape(14.dp),
                    trailingIcon = {
                        IconButton(onClick = {
                            clipboard.getText()?.text?.trim()?.takeIf { it.isNotEmpty() }?.let {
                                redeemInput = it
                            }
                        }) {
                            Icon(
                                Icons.Rounded.ContentPaste,
                                contentDescription = tr("ws.paste"),
                                tint = colors.muted,
                                modifier = Modifier.size(18.dp)
                            )
                        }
                    },
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = colors.recessed,
                        unfocusedContainerColor = colors.recessed,
                        focusedTextColor = colors.ink,
                        unfocusedTextColor = colors.ink,
                        focusedBorderColor = colors.ink,
                        unfocusedBorderColor = colors.border
                    ),
                    modifier = Modifier.fillMaxWidth()
                )
                Button(
                    onClick = {
                        viewModel.cloudAccount.redeemCodeAsync(redeemInput) {
                            redeemInput = ""
                        }
                    },
                    enabled = redeemInput.isNotBlank() && !cloud.isBusy,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.ctaStart,
                        contentColor = colors.ctaInk,
                        disabledContainerColor = colors.recessed,
                        disabledContentColor = colors.muted
                    ),
                    shape = CircleShape,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                ) {
                    if (cloud.isBusy) {
                        CircularProgressIndicator(
                            color = colors.ctaInk,
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(16.dp)
                        )
                    } else {
                        Icon(Icons.Rounded.CardGiftcard, contentDescription = null, modifier = Modifier.size(16.dp))
                    }
                    Spacer(Modifier.width(6.dp))
                    Text(tr("cloud.redeem.submit"), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                }
            }

            cloud.statusMessage?.takeIf { it.isNotBlank() }?.let { msg ->
                Text(msg, color = colors.emerald, fontSize = 12.5.sp)
            }
            cloud.errorMessage?.takeIf { it.isNotBlank() }?.let { err ->
                Text(err, color = colors.vermilion, fontSize = 12.5.sp)
            }

            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(
                    onClick = { qrLauncher.launch(Intent(context, QrScannerActivity::class.java)) },
                    border = BorderStroke(0.7.dp, colors.borderStrong),
                    shape = CircleShape,
                    modifier = Modifier.weight(1f).heightIn(min = 44.dp)
                ) {
                    Icon(Icons.Rounded.QrCodeScanner, contentDescription = null, tint = colors.ink, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("扫码绑定电脑", color = colors.ink, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                }
                OutlinedButton(
                    onClick = {
                        viewModel.cloudAccount.logoutAsync {
                            viewModel.disconnect()
                        }
                    },
                    border = BorderStroke(0.7.dp, colors.borderStrong),
                    shape = CircleShape,
                    modifier = Modifier.heightIn(min = 44.dp)
                ) {
                    Text(tr("cloud.account.logout"), color = colors.vermilion, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}

@Composable
private fun AccountQuotaChip(
    label: String,
    value: String,
    colors: DingPinColors,
    modifier: Modifier = Modifier
) {
    Surface(
        color = colors.recessed,
        shape = RoundedCornerShape(12.dp),
        modifier = modifier
    ) {
        Column(modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, color = colors.muted, fontSize = 11.sp, maxLines = 1)
            Text(
                value,
                color = colors.ink,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
