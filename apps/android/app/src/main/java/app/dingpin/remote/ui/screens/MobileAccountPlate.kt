package app.dingpin.remote.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.components.FlightDeckHairline
import app.dingpin.remote.ui.components.FlightDeckPrimaryButton
import app.dingpin.remote.ui.components.FlightDeckStatStrip
import app.dingpin.remote.ui.components.FlightDeckStatePill
import app.dingpin.remote.ui.components.FlightDeckStateTone
import app.dingpin.remote.ui.components.ProUpgradePaywallSheet
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

/**
 * Flight Deck Cockpit Account Panel (DESIGN.md):
 * - Dark stage panel (#2A2A2E, 18dp radius, 0.5dp #3A3A3F hairline) sitting cleanly in the top
 *   stage of the Mine/Settings screen with a 3-column tabular stat strip and Pro checkout trigger.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MobileAccountPlate(viewModel: OpenUUViewModel) {
    val colors = LocalDingPinColors.current
    val cloud by viewModel.cloudUiState.collectAsState()
    var showPaywallSheet by rememberSaveable { mutableStateOf(false) }

    if (!cloud.isCloudEnabled) return

    val ent = cloud.entitlement
    val displayName = cloud.user?.displayName?.ifBlank { cloud.user?.identifier.orEmpty() }.orEmpty().ifBlank { "Tally" }
    val initial = displayName.firstOrNull()?.uppercaseChar()?.toString() ?: "T"
    val boundHosts = cloud.syncedDevices.count { it.deviceRole.equals("host", ignoreCase = true) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Identity & Refresh row adapting cleanly to Light & Dark stage
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(42.dp)
                    .clip(CircleShape)
                    .background(colors.surface)
                    .border(0.75.dp, colors.border, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    initial,
                    color = colors.ink,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.Bold
                )
            }

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        displayName,
                        color = colors.ink,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    if (cloud.isPro) {
                        FlightDeckStatePill(
                            text = ent.badgeLabel,
                            tone = FlightDeckStateTone.OK
                        )
                    } else {
                        Box(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.tabWell)
                                .border(0.6.dp, colors.border, CircleShape)
                                .padding(horizontal = 8.dp, vertical = 3.dp)
                        ) {
                            Text(
                                text = ent.badgeLabel,
                                color = colors.muted,
                                fontSize = 10.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1
                            )
                        }
                    }
                }
                if (cloud.planExpiresAtText.isNotBlank()) {
                    Text(
                        cloud.planExpiresAtText,
                        color = colors.muted,
                        fontSize = 12.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            Box(
                modifier = Modifier
                    .size(36.dp)
                    .clip(CircleShape)
                    .background(colors.surface)
                    .border(0.6.dp, colors.border, CircleShape)
                    .clickable { viewModel.cloudAccount.refreshAllAsync() },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    Icons.Rounded.Refresh,
                    contentDescription = tr("btn.refresh"),
                    tint = colors.ink,
                    modifier = Modifier.size(17.dp)
                )
            }
        }

        // 3-column Flight Deck telemetry stat panel
        FlightDeckStatStrip(
            items = listOf(
                "主机配额" to "$boundHosts / ${cloud.effectiveMaxBoundHosts}",
                "全球中继" to if (ent.features.proRelay) "已开通" else "Pro 专属",
                "当前方案" to if (cloud.isPro) "PRO" else "FREE"
            )
        )

        // Primary Pro Upgrade / Renew / Redeem CTA
        FlightDeckPrimaryButton(
            text = if (cloud.isPro) "续费或兑换 Pro 权益" else "升级 Tally Pro",
            icon = Icons.Rounded.Bolt,
            containerColor = colors.ctaStart,
            contentColor = colors.ctaInk,
            minHeight = 44.dp,
            onClick = { showPaywallSheet = true }
        )

        val statusMsg = cloud.statusMessage?.takeIf { it.isNotBlank() }
        val errorMsg = cloud.errorMessage?.takeIf { it.isNotBlank() }
        if (statusMsg != null || errorMsg != null) {
            FlightDeckHairline()
            statusMsg?.let {
                Text(it, color = colors.stateOk, fontSize = 12.sp, fontWeight = FontWeight.Medium)
            }
            errorMsg?.let {
                Text(it, color = colors.stateAlert, fontSize = 12.sp, fontWeight = FontWeight.Medium)
            }
        }
    }

    if (showPaywallSheet) {
        ModalBottomSheet(
            onDismissRequest = { showPaywallSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.canvas,
            contentColor = colors.ink,
            dragHandle = null
        ) {
            ProUpgradePaywallSheet(
                viewModel = viewModel,
                onDismiss = { showPaywallSheet = false }
            )
        }
    }
}
