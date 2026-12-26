package app.dingpin.remote.ui.components

import android.content.Intent
import android.net.Uri
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.CardGiftcard
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.cloud.CloudOfferItem
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel

/**
 * Stringers-grounded Minimalist Flight Deck Pro Paywall:
 * - Zero amber static marketing pills (color means live state only).
 * - 4 crisp single-line value hooks + collapsed Free vs Pro matrix ("查看完整权益对比").
 * - One-tap 7-day free trial (no card required, non-auto-renew) when eligible.
 * - Server-driven Epay tiers (respecting recommended, badge, strikethrough original price, subtitle),
 *   largest clear payable price, clean redeem-code fallback when Epay is inactive.
 */
@Composable
fun ProUpgradePaywallSheet(
    viewModel: OpenUUViewModel,
    onDismiss: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val cloud by viewModel.cloudUiState.collectAsState()
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current

    val epayOffers = cloud.epayOffers
    var selectedOfferCode by rememberSaveable { mutableStateOf("") }
    var selectedMethod by rememberSaveable { mutableStateOf("alipay") }
    var showFullComparison by rememberSaveable { mutableStateOf(false) }
    var showRedeemInput by rememberSaveable { mutableStateOf(false) }
    var redeemCode by rememberSaveable { mutableStateOf("") }

    LaunchedEffect(Unit) {
        viewModel.cloudAccount.fetchOffersAsync()
    }
    LaunchedEffect(cloud.activeCheckoutOrder?.orderId) {
        val oid = cloud.activeCheckoutOrder?.orderId ?: return@LaunchedEffect
        repeat(60) {
            kotlinx.coroutines.delay(2500L)
            if (viewModel.cloudAccount.pollOrderPaid(oid)) {
                onDismiss()
                return@LaunchedEffect
            }
        }
    }
    LaunchedEffect(epayOffers) {
        if (selectedOfferCode.isBlank() && epayOffers.isNotEmpty()) {
            selectedOfferCode = epayOffers.firstOrNull { it.recommended }?.offerId
                ?: epayOffers.firstOrNull { it.durationDays >= 300 }?.offerId
                ?: epayOffers.first().offerId
        }
    }

    val selectedOffer: CloudOfferItem? = epayOffers.firstOrNull { it.offerId == selectedOfferCode }
        ?: epayOffers.firstOrNull { it.recommended }
        ?: epayOffers.firstOrNull()
    val availableMethods = selectedOffer?.paymentMethods?.ifEmpty { listOf("alipay", "wxpay") }
        ?: listOf("alipay", "wxpay")
    LaunchedEffect(availableMethods) {
        if (selectedMethod !in availableMethods) {
            selectedMethod = availableMethods.first()
        }
    }

    FlightDeckStageSurface(
        modifier = Modifier
            .fillMaxWidth()
            .imePadding()
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
        ) {
            // Compact Flight Deck Stage Header (4 single-line hooks + collapsible comparison)
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp, vertical = 16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    if (cloud.isPro) {
                        FlightDeckStatePill(text = "PRO 已激活", tone = FlightDeckStateTone.OK)
                    } else {
                        Box(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.selectedViolet.copy(alpha = 0.14f))
                                .border(0.6.dp, colors.selectedViolet.copy(alpha = 0.35f), CircleShape)
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        ) {
                            Text(
                                text = "TALLY PRO",
                                color = colors.selectedViolet,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                letterSpacing = 0.6.sp
                            )
                        }
                    }
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .background(colors.surface)
                            .border(0.6.dp, colors.border, CircleShape)
                            .clickable(onClick = onDismiss),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            Icons.Rounded.Close,
                            contentDescription = "关闭",
                            tint = colors.ink,
                            modifier = Modifier.size(17.dp)
                        )
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = "随时跨网接管你的电脑",
                        color = colors.ink,
                        fontSize = 23.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-0.4).sp
                    )
                    Text(
                        text = "按期买断有效期 · 不自动续费 · 四端实时同步",
                        color = colors.muted,
                        fontSize = 12.5.sp
                    )
                }

                // 4 concise value bullets (Lovable / VPN Super Unlimited pattern)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(colors.surface)
                        .border(0.6.dp, colors.border, RoundedCornerShape(14.dp))
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    listOf(
                        "最多绑定 4 台电脑主机",
                        "全球多节点高速中继，外出随时连",
                        "跨网远程终端与文件管理",
                        "离线云端推送（2000 次/天）与高帧率"
                    ).forEach { line ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(9.dp)
                        ) {
                            Icon(
                                Icons.Rounded.Check,
                                contentDescription = null,
                                tint = colors.stateOk,
                                modifier = Modifier.size(15.dp)
                            )
                            Text(
                                text = line,
                                color = colors.ink,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }

                    FlightDeckHairline()

                    // Collapsible Free vs Pro matrix (TickTick pattern)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { showFullComparison = !showFullComparison }
                            .padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "查看免费版与 Pro 完整对比",
                            color = colors.muted,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium
                        )
                        Icon(
                            if (showFullComparison) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                            contentDescription = null,
                            tint = colors.muted,
                            modifier = Modifier.size(16.dp)
                        )
                    }

                    AnimatedVisibility(visible = showFullComparison) {
                        Column(
                            modifier = Modifier.padding(top = 6.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Row(modifier = Modifier.fillMaxWidth()) {
                                Text("能力项", color = colors.tertiary, fontSize = 11.sp, modifier = Modifier.weight(1.3f))
                                Text("免费版", color = colors.tertiary, fontSize = 11.sp, modifier = Modifier.weight(0.95f))
                                Text("Pro", color = colors.stateOk, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(0.9f))
                            }
                            listOf(
                                Triple("绑定电脑", "1 台", "最多 4 台"),
                                Triple("连接方式", "局域网/TS/P2P", "多节点官方中继"),
                                Triple("远程终端/文件", "直连可用", "跨网随时可用"),
                                Triple("离线推送", "30 次/天", "2000 次/天")
                            ).forEach { (feature, freeVal, proVal) ->
                                FlightDeckHairline()
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 2.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text(feature, color = colors.ink, fontSize = 12.sp, modifier = Modifier.weight(1.3f))
                                    Text(freeVal, color = colors.muted, fontSize = 11.5.sp, modifier = Modifier.weight(0.95f))
                                    Text(proVal, color = colors.stateOk, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(0.9f))
                                }
                            }
                        }
                    }
                }
            }

            // Rising White / Panel Sheet for Trial, Epay Plans & Redemption
            FlightDeckRisingSheet(
                title = if (epayOffers.isNotEmpty()) "选择 Pro 方案" else "开通或兑换 Pro",
                meta = if (epayOffers.isNotEmpty()) "${epayOffers.size} 个档位" else "兑换码",
                showGrabber = false
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .navigationBarsPadding()
                        .padding(horizontal = 16.dp)
                        .padding(top = 4.dp, bottom = 22.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    // 7-day free trial card for eligible new accounts (zero card required)
                    if (!cloud.isPro && cloud.trialAvailable) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(colors.indigoSoft)
                                .border(0.8.dp, colors.selectedViolet.copy(alpha = 0.45f), RoundedCornerShape(14.dp))
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(2.dp)
                                ) {
                                    Text(
                                        "新用户 7 天免费体验 Pro",
                                        color = colors.ink,
                                        fontSize = 14.5.sp,
                                        fontWeight = FontWeight.Bold
                                    )
                                    Text(
                                        "零绑卡 · 到期自动回退免费版，绝不扣费",
                                        color = colors.muted,
                                        fontSize = 12.sp
                                    )
                                }
                                Text(
                                    "¥0",
                                    color = colors.selectedViolet,
                                    fontSize = 22.sp,
                                    fontWeight = FontWeight.Bold,
                                    style = TextStyle(fontFeatureSettings = "tnum")
                                )
                            }
                            FlightDeckPrimaryButton(
                                text = "免费领取 7 天 Pro",
                                icon = Icons.Rounded.CardGiftcard,
                                enabled = !cloud.isBusy,
                                loading = cloud.isBusy,
                                minHeight = 42.dp,
                                onClick = {
                                    viewModel.cloudAccount.claimFreeTrialAsync {
                                        onDismiss()
                                    }
                                }
                            )
                        }
                    }

                    // Active pending order card
                    val pendingOrder = cloud.activeCheckoutOrder
                    if (pendingOrder != null) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(colors.amberSoft)
                                .border(0.75.dp, colors.stateCaution.copy(alpha = 0.55f), RoundedCornerShape(16.dp))
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text(
                                    "等待支付结果确认",
                                    color = colors.ink,
                                    fontSize = 14.5.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                                FlightDeckStatePill(text = "核验中", tone = FlightDeckStateTone.CAUTION)
                            }
                            Text(
                                "单号 ${pendingOrder.orderId} · ¥${"%.2f".format(pendingOrder.amountMinor / 100.0)}",
                                color = colors.muted,
                                fontSize = 12.sp,
                                style = TextStyle(fontFeatureSettings = "tnum")
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                FlightDeckPrimaryButton(
                                    text = "我已完成支付",
                                    icon = Icons.Rounded.Check,
                                    loading = cloud.isBusy,
                                    onClick = {
                                        viewModel.cloudAccount.verifyActiveOrderAsync(pendingOrder.orderId) {
                                            onDismiss()
                                        }
                                    },
                                    modifier = Modifier.weight(1f),
                                    minHeight = 42.dp
                                )
                                if (pendingOrder.checkoutUrl.isNotBlank()) {
                                    FlightDeckSecondaryButton(
                                        text = "重新打开",
                                        icon = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                        onClick = {
                                            runCatching {
                                                context.startActivity(
                                                    Intent(Intent.ACTION_VIEW, Uri.parse(pendingOrder.checkoutUrl))
                                                )
                                            }
                                        },
                                        minHeight = 42.dp
                                    )
                                }
                            }
                            Text(
                                "取消等待",
                                color = colors.muted,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                modifier = Modifier.clickable { viewModel.cloudAccount.clearActiveCheckoutOrder() }
                            )
                        }
                    }

                    // Server-driven Epay Offer Cards (largest clear total price, server badge & strikethrough)
                    if (epayOffers.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            epayOffers.forEach { offer ->
                                val selected = offer.offerId == selectedOffer?.offerId
                                val badgeText = offer.badge.ifBlank { if (offer.recommended) "推荐" else "" }
                                val subText = offer.subtitle.ifBlank {
                                    val perMonth = if (offer.durationDays >= 28) (offer.amountMinor / 100.0) / (offer.durationDays / 30.0) else (offer.amountMinor / 100.0)
                                    "${offer.durationDays} 天有效期 · 折合 ¥${"%.1f".format(perMonth)}/月"
                                }
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(14.dp))
                                        .background(if (selected) colors.indigoSoft else colors.canvas)
                                        .border(
                                            width = if (selected) 1.5.dp else 0.75.dp,
                                            color = if (selected) colors.selectedViolet else colors.border,
                                            shape = RoundedCornerShape(14.dp)
                                        )
                                        .clickable { selectedOfferCode = offer.offerId }
                                        .padding(horizontal = 14.dp, vertical = 13.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Column(
                                        modifier = Modifier.weight(1f),
                                        verticalArrangement = Arrangement.spacedBy(3.dp)
                                    ) {
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                                        ) {
                                            Text(
                                                offer.title.ifBlank { "${offer.durationDays} 天 Pro" },
                                                color = colors.ink,
                                                fontSize = 15.sp,
                                                fontWeight = FontWeight.SemiBold
                                            )
                                            if (badgeText.isNotBlank()) {
                                                FlightDeckStatePill(text = badgeText, tone = FlightDeckStateTone.OK)
                                            }
                                        }
                                        Text(
                                            subText,
                                            color = colors.muted,
                                            fontSize = 12.sp,
                                            style = TextStyle(fontFeatureSettings = "tnum")
                                        )
                                    }
                                    Column(horizontalAlignment = Alignment.End) {
                                        Text(
                                            offer.displayPriceYuan,
                                            color = colors.ink,
                                            fontSize = 22.sp,
                                            fontWeight = FontWeight.Bold,
                                            style = TextStyle(fontFeatureSettings = "tnum")
                                        )
                                        offer.displayOriginalYuan?.let { orig ->
                                            Text(
                                                orig,
                                                color = colors.tertiary,
                                                fontSize = 11.5.sp,
                                                style = TextStyle(
                                                    textDecoration = TextDecoration.LineThrough,
                                                    fontFeatureSettings = "tnum"
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        // Payment method pill selector
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(CircleShape)
                                .background(colors.tabWell)
                                .padding(3.dp)
                        ) {
                            availableMethods.forEach { method ->
                                val selected = selectedMethod == method
                                val label = when (method) {
                                    "alipay" -> "支付宝"
                                    "wxpay" -> "微信支付"
                                    "qqpay" -> "QQ 钱包"
                                    else -> method.uppercase()
                                }
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(CircleShape)
                                        .background(if (selected) colors.surface else Color.Transparent)
                                        .clickable { selectedMethod = method }
                                        .padding(vertical = 8.dp),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        label,
                                        color = if (selected) colors.ink else colors.muted,
                                        fontSize = 13.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                                    )
                                }
                            }
                        }

                        FlightDeckPrimaryButton(
                            text = selectedOffer?.let {
                                "立即支付 ${it.displayPriceYuan}"
                            } ?: "立即开通 Pro",
                            icon = Icons.Rounded.Bolt,
                            enabled = selectedOffer != null && !cloud.isBusy,
                            loading = cloud.isBusy,
                            onClick = {
                                val offer = selectedOffer ?: return@FlightDeckPrimaryButton
                                viewModel.cloudAccount.createEpayOrderAsync(
                                    offerId = offer.offerId,
                                    paymentMethod = selectedMethod,
                                    onCreated = { created ->
                                        if (created.checkoutUrl.isNotBlank()) {
                                            runCatching {
                                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(created.checkoutUrl)))
                                            }
                                        }
                                    }
                                )
                            }
                        )
                    }

                    // Inline status / error feedback
                    cloud.statusMessage?.takeIf { it.isNotBlank() }?.let { msg ->
                        Text(msg, color = colors.stateOk, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                    }
                    cloud.errorMessage?.takeIf { it.isNotBlank() }?.let { err ->
                        Text(err, color = colors.stateAlert, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                    }

                    // When Epay is active, keep redeem + refresh as understated footer links;
                    // when Epay is inactive, show clean redeem form directly without alarming banner or duplicate button.
                    if (epayOffers.isNotEmpty()) {
                        FlightDeckHairline()
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = if (showRedeemInput) "收起兑换码" else "使用兑换码激活",
                                color = colors.muted,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                modifier = Modifier
                                    .clickable { showRedeemInput = !showRedeemInput }
                                    .padding(vertical = 4.dp)
                            )
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                modifier = Modifier
                                    .clickable { viewModel.cloudAccount.refreshAllAsync() }
                                    .padding(vertical = 4.dp)
                            ) {
                                Icon(Icons.Rounded.Refresh, contentDescription = null, tint = colors.muted, modifier = Modifier.size(14.dp))
                                Text("刷新权益", color = colors.muted, fontSize = 12.5.sp, fontWeight = FontWeight.Medium)
                            }
                        }
                    }

                    if (showRedeemInput || epayOffers.isEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            FlightDeckTextField(
                                value = redeemCode,
                                onValueChange = { redeemCode = it },
                                label = "使用 Pro 兑换码",
                                placeholder = "输入或粘贴 TALLY-PRO 兑换码",
                                trailing = {
                                    IconButton(
                                        onClick = {
                                            clipboard.getText()?.text?.trim()?.takeIf { it.isNotEmpty() }?.let {
                                                redeemCode = it
                                            }
                                        },
                                        modifier = Modifier.size(28.dp)
                                    ) {
                                        Icon(
                                            Icons.Rounded.ContentPaste,
                                            contentDescription = "粘贴",
                                            tint = colors.muted,
                                            modifier = Modifier.size(16.dp)
                                        )
                                    }
                                }
                            )
                            FlightDeckPrimaryButton(
                                text = "验证并激活 Pro",
                                icon = Icons.Rounded.Check,
                                enabled = redeemCode.trim().isNotEmpty() && !cloud.isBusy,
                                loading = cloud.isBusy,
                                minHeight = 42.dp,
                                onClick = {
                                    viewModel.cloudAccount.redeemCodeAsync(redeemCode)
                                    redeemCode = ""
                                }
                            )
                            if (epayOffers.isEmpty()) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.Center
                                ) {
                                    Text(
                                        text = "刷新权益状态",
                                        color = colors.muted,
                                        fontSize = 12.5.sp,
                                        fontWeight = FontWeight.Medium,
                                        modifier = Modifier
                                            .clickable { viewModel.cloudAccount.refreshAllAsync() }
                                            .padding(vertical = 4.dp, horizontal = 12.dp)
                                    )
                                }
                            }
                        }
                    }

                    Spacer(Modifier.height(2.dp))
                }
            }
        }
    }
}
