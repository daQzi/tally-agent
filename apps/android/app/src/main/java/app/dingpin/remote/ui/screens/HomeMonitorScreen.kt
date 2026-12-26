package app.dingpin.remote.ui.screens

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.components.FlightDeckControlTile
import app.dingpin.remote.ui.components.FlightDeckLiveDot
import app.dingpin.remote.ui.components.FlightDeckRisingSheet
import app.dingpin.remote.ui.components.FlightDeckStageSurface
import app.dingpin.remote.ui.components.FlightDeckStatStrip
import app.dingpin.remote.ui.components.FlightDeckStateTone
import app.dingpin.remote.ui.components.HoldToConfirmFillButton
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.LocalDingPinColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

private enum class WorkbenchBottomTab {
    AGENT,
    REMOTE,
    MINE
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeMonitorScreen(viewModel: OpenUUViewModel, isActive: Boolean) {
    val colors = LocalDingPinColors.current
    val hostName by viewModel.hostName.collectAsState()
    val allowControl by viewModel.allowControl.collectAsState()
    var appsSearchQuery by rememberSaveable { mutableStateOf("") }
    val apps by viewModel.remoteApps.collectAsState()
    var showInstalled by rememberSaveable(appsSearchQuery) { mutableStateOf(appsSearchQuery.isNotBlank()) }
    val allComputerApps = remember(apps, allowControl, appsSearchQuery) {
        val q = appsSearchQuery.trim()
        apps.filter { app ->
            (allowControl || app.windows.isNotEmpty()) &&
                (q.isEmpty() || app.name.contains(q, true) || app.bundleId.contains(q, true) || app.windows.any { it.title.contains(q, true) })
        }
    }
    val privacyCurtainEnabled by viewModel.privacyCurtainEnabled.collectAsState()
    val privacyLockOnExit by viewModel.privacyLockOnExit.collectAsState()
    val hostScreenLocked by viewModel.hostScreenLocked.collectAsState()
    val hostUnlocking by viewModel.hostUnlocking.collectAsState()
    val hostUnlockFeedback by viewModel.hostUnlockFeedback.collectAsState()
    val hasSavedUnlockCredential by viewModel.hasSavedUnlockCredential.collectAsState()
    val biometricUnlockAvailable = remember { viewModel.isBiometricUnlockAvailable() }
    val localContext = androidx.compose.ui.platform.LocalContext.current
    var showHomeUnlockDialog by rememberSaveable { mutableStateOf(false) }
    val deviceBook by viewModel.deviceBook.collectAsState()
    val probeResults by viewModel.probeResults.collectAsState()

    var activeTab by rememberSaveable { mutableStateOf(WorkbenchBottomTab.AGENT) }
    val agentSessions by viewModel.agentHookSessions.collectAsState()
    var showHostSwitcher by rememberSaveable { mutableStateOf(false) }
    var showRemoteTerminal by rememberSaveable { mutableStateOf(false) }
    var showRemoteFiles by rememberSaveable { mutableStateOf(false) }
    var terminalInitialCwd by rememberSaveable { mutableStateOf<String?>(null) }
    val coroutineScope = rememberCoroutineScope()

    BackHandler(enabled = isActive) {
        when {
            showHostSwitcher -> showHostSwitcher = false
            showRemoteTerminal -> showRemoteTerminal = false
            showRemoteFiles -> showRemoteFiles = false
            activeTab != WorkbenchBottomTab.AGENT -> activeTab = WorkbenchBottomTab.AGENT
            else -> showHostSwitcher = true
        }
    }

    val hasAgentAttention = agentSessions.any { it.needsAttention }

    FlightDeckStageSurface(Modifier.fillMaxSize()) {
        AnimatedContent(
            targetState = activeTab,
            transitionSpec = { fadeIn(tween(BrushedReelTokens.screenMs)) togetherWith fadeOut(tween(BrushedReelTokens.screenMs)) },
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding(),
            label = "Workbench tab"
        ) { tab ->
            when (tab) {
                WorkbenchBottomTab.AGENT -> {
                    AgentFeedTab(
                        viewModel = viewModel,
                        onHostSwitchTap = { showHostSwitcher = true },
                        onOpenTerminalAtCwd = { cwd ->
                            terminalInitialCwd = cwd
                            showRemoteTerminal = true
                        }
                    )
                }
                WorkbenchBottomTab.REMOTE -> {
                    val linkQuality by viewModel.linkQuality.collectAsState()
                    val linkModeText = when (linkQuality.linkMode.lowercase()) {
                        "lan" -> tr("link.lan")
                        "tailscale" -> tr("link.tailscale")
                        "wan_relay", "relay" -> tr("link.relay")
                        else -> tr("link.p2p")
                    }
                    val rttText = if (linkQuality.rttMs > 0) "${linkQuality.rttMs} ms" else "—"

                    Column(modifier = Modifier.fillMaxSize()) {
                        WorkbenchHostTopBar(
                            viewModel = viewModel,
                            hostName = hostName,
                            allowControl = allowControl,
                            privacyCurtainEnabled = privacyCurtainEnabled,
                            colors = colors,
                            onOpenSwitcher = { showHostSwitcher = true },
                            onWake = { viewModel.wakeHostDisplay() },
                            onRefresh = {
                                viewModel.requestDingPinSnapshot()
                                viewModel.requestHostAppLibrary()
                            }
                        )

                        // Flight Deck dark telemetry strip over cockpit stage
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp)
                                .padding(top = 4.dp, bottom = 12.dp)
                        ) {
                            FlightDeckStatStrip(
                                items = listOf(
                                    "链路" to linkModeText,
                                    "延迟" to rttText,
                                    "控制" to if (allowControl) "已授权" else "只读",
                                    "隐私" to if (privacyCurtainEnabled) "黑屏中" else "待命"
                                )
                            )
                        }

                        FlightDeckRisingSheet(
                            title = tr("device.full_desktop"),
                            meta = "${allComputerApps.size} 个窗口",
                            modifier = Modifier.weight(1f)
                        ) {
                            LazyColumn(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxWidth(),
                                contentPadding = PaddingValues(
                                    horizontal = 16.dp,
                                    vertical = 8.dp
                                ),
                                verticalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                if (hostScreenLocked) {
                                    item(key = "host_locked") {
                                        HostLockedBanner(
                                            colors = colors,
                                            hasSavedBiometric = hasSavedUnlockCredential && biometricUnlockAvailable,
                                            isUnlocking = hostUnlocking,
                                            onUnlock = {
                                                if (hasSavedUnlockCredential && biometricUnlockAvailable) {
                                                    app.dingpin.remote.core.security.BiometricHostVault.authenticateAndLoadPassword(
                                                        context = localContext,
                                                        hostKey = viewModel.currentHostVaultKey(),
                                                        hostLabel = hostName,
                                                        onSuccess = { pwd -> viewModel.unlockHostWithPassword(pwd, saveForBiometric = false) },
                                                        onError = { err ->
                                                            if (err == "canceled") {
                                                                showHomeUnlockDialog = true
                                                            } else {
                                                                viewModel.showToast(err)
                                                            }
                                                        }
                                                    )
                                                } else {
                                                    viewModel.clearHostUnlockFeedback()
                                                    showHomeUnlockDialog = true
                                                }
                                            }
                                        )
                                    }
                                }

                                // Flight Deck 2x2 monochrome precision control tiles
                                item(key = "quick_tiles") {
                                    Column(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                                        ) {
                                            FlightDeckControlTile(
                                                title = tr("device.full_desktop"),
                                                subtitle = "60fps · 全画幅",
                                                icon = Icons.Rounded.DesktopMac,
                                                stateTone = FlightDeckStateTone.OK,
                                                active = true,
                                                modifier = Modifier.weight(1f),
                                                onClick = { viewModel.openFullDesktopFallback() }
                                            )
                                            FlightDeckControlTile(
                                                title = tr("mobile.remote.terminal"),
                                                subtitle = "PTY · 远程终端",
                                                icon = Icons.Rounded.Terminal,
                                                stateTone = FlightDeckStateTone.INFO,
                                                modifier = Modifier.weight(1f),
                                                onClick = {
                                                    terminalInitialCwd = null
                                                    showRemoteTerminal = true
                                                }
                                            )
                                        }
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                                        ) {
                                            FlightDeckControlTile(
                                                title = tr("mobile.remote.files"),
                                                subtitle = "上传 · 下载文件",
                                                icon = Icons.Rounded.UploadFile,
                                                stateTone = FlightDeckStateTone.NEUTRAL,
                                                modifier = Modifier.weight(1f),
                                                onClick = { showRemoteFiles = true }
                                            )
                                            FlightDeckControlTile(
                                                title = tr(if (privacyCurtainEnabled) "home.privacy_on_badge" else "ws.quick_privacy"),
                                                subtitle = if (privacyCurtainEnabled) "主机已黑屏" else "一键黑屏保护",
                                                icon = if (privacyCurtainEnabled) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                                                stateTone = if (privacyCurtainEnabled) FlightDeckStateTone.OK else FlightDeckStateTone.NEUTRAL,
                                                active = privacyCurtainEnabled,
                                                modifier = Modifier.weight(1f),
                                                onClick = { viewModel.togglePrivacyCurtain(!privacyCurtainEnabled, privacyLockOnExit) }
                                            )
                                        }
                                    }
                                }

                            item(key = "search_bar") {
                                OutlinedTextField(
                                    value = appsSearchQuery,
                                    onValueChange = { appsSearchQuery = it },
                                    placeholder = {
                                        Text(
                                            tr("home.search_host_windows"),
                                            color = colors.muted,
                                            fontSize = 13.sp,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    },
                                    leadingIcon = {
                                        Icon(
                                            Icons.Rounded.Search,
                                            contentDescription = null,
                                            tint = colors.muted,
                                            modifier = Modifier.size(17.dp)
                                        )
                                    },
                                    trailingIcon = {
                                        if (appsSearchQuery.isNotEmpty()) {
                                            IconButton(onClick = { appsSearchQuery = "" }) {
                                                Icon(
                                                    Icons.Rounded.Close,
                                                    contentDescription = tr("btn.clear"),
                                                    tint = colors.muted,
                                                    modifier = Modifier.size(15.dp)
                                                )
                                            }
                                        }
                                    },
                                    singleLine = true,
                                    shape = RoundedCornerShape(10.dp),
                                    modifier = Modifier.fillMaxWidth(),
                                    colors = OutlinedTextFieldDefaults.colors(
                                        focusedContainerColor = colors.surface,
                                        unfocusedContainerColor = colors.surface,
                                        focusedTextColor = colors.ink,
                                        unfocusedTextColor = colors.ink,
                                        focusedBorderColor = colors.azure,
                                        unfocusedBorderColor = colors.border
                                    )
                                )
                            }

                            if (allComputerApps.isEmpty()) {
                                item(key = "empty_apps") {
                                    EmptyPinsCard(isSearching = appsSearchQuery.isNotBlank(), colors = colors)
                                }
                            } else {
                                for (installed in listOf(false, true)) {
                                    val section = allComputerApps.filter { it.isInstalledOnly == installed }
                                    if (section.isEmpty()) continue
                                    item(key = "hdr:${if (installed) "installed" else "running"}") {
                                        val text = tr(if (installed) "workspace.installed" else "workspace.running")
                                        if (installed) {
                                            TextButton(
                                                onClick = { showInstalled = !showInstalled },
                                                contentPadding = PaddingValues(horizontal = 2.dp, vertical = 0.dp)
                                            ) {
                                                Text(
                                                    text + if (showInstalled) "  ▴" else "  ▾",
                                                    color = colors.muted,
                                                    fontSize = 12.5.sp,
                                                    fontWeight = FontWeight.SemiBold
                                                )
                                            }
                                        } else {
                                            Text(
                                                text,
                                                color = colors.muted,
                                                fontSize = 12.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                modifier = Modifier.padding(horizontal = 2.dp, vertical = 2.dp)
                                            )
                                        }
                                    }
                                    if (installed && !showInstalled) continue
                                    val sectionPrefix = if (installed) "installed" else "running"
                                    val sectionSize = section.size
                                    itemsIndexed(
                                        items = section,
                                        key = { _, app -> "$sectionPrefix:${app.bundleId}" }
                                    ) { idx, app ->
                                        val isFirst = idx == 0
                                        val isLast = idx == sectionSize - 1
                                        val topR = if (isFirst) BrushedReelTokens.cardRadius.dp else 0.dp
                                        val botR = if (isLast) BrushedReelTokens.cardRadius.dp else 0.dp
                                        val rowShape = RoundedCornerShape(
                                            topStart = topR,
                                            topEnd = topR,
                                            bottomStart = botR,
                                            bottomEnd = botR
                                        )
                                        val preferredTitle = remember(app.bundleId, app.windows) {
                                            val id = viewModel.preferredWindow(app)
                                            app.windows.firstOrNull { it.windowId == id && it.title.isNotBlank() }?.title
                                        }
                                        Surface(
                                            color = colors.surface,
                                            shape = rowShape,
                                            border = BorderStroke(0.6.dp, colors.border),
                                            modifier = Modifier.fillMaxWidth()
                                        ) {
                                            Column(Modifier.fillMaxWidth()) {
                                                if (!isFirst) {
                                                    HorizontalDivider(
                                                        color = colors.border,
                                                        thickness = 0.5.dp,
                                                        modifier = Modifier.padding(start = 54.dp)
                                                    )
                                                }
                                                Row(
                                                    Modifier
                                                        .fillMaxWidth()
                                                        .clickable { viewModel.openHostApp(app) }
                                                        .heightIn(min = 50.dp)
                                                        .padding(horizontal = 12.dp, vertical = 7.dp),
                                                    verticalAlignment = Alignment.CenterVertically,
                                                    horizontalArrangement = Arrangement.spacedBy(11.dp)
                                                ) {
                                                    Base64AppIcon(app.iconPngB64, app.name, 32.dp)
                                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                                        Row(
                                                            verticalAlignment = Alignment.CenterVertically,
                                                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                                                        ) {
                                                            Text(
                                                                app.name,
                                                                color = colors.ink,
                                                                fontSize = 14.sp,
                                                                fontWeight = FontWeight.Medium,
                                                                maxLines = 1,
                                                                overflow = TextOverflow.Ellipsis,
                                                                modifier = Modifier.weight(1f, fill = false)
                                                            )
                                                            if (app.windowCount > 1) {
                                                                Text(
                                                                    app.windowCount.toString(),
                                                                    color = colors.muted,
                                                                    fontSize = 10.5.sp,
                                                                    fontWeight = FontWeight.SemiBold,
                                                                    modifier = Modifier
                                                                        .background(colors.recessed, CircleShape)
                                                                        .padding(horizontal = 5.dp, vertical = 1.dp)
                                                                )
                                                            }
                                                        }
                                                        if (!preferredTitle.isNullOrBlank()) {
                                                            Text(
                                                                preferredTitle,
                                                                color = colors.muted,
                                                                fontSize = 11.5.sp,
                                                                maxLines = 1,
                                                                overflow = TextOverflow.Ellipsis
                                                            )
                                                        }
                                                    }
                                                    Icon(
                                                        Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                                        contentDescription = null,
                                                        tint = colors.muted.copy(alpha = 0.65f),
                                                        modifier = Modifier.size(18.dp)
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            item(key = "apps_bottom_spacer") {
                                Spacer(Modifier.height(104.dp))
                            }
                        }
                        }
                    }
                }
                WorkbenchBottomTab.MINE -> {
                    MobileSettingsScreen(
                        viewModel = viewModel,
                        isConnected = true
                    )
                }
            }
        }

        // Floating Capsule 3-Tab Navigation Bar: Agent / 远控 / 我的
        DingPinBottomNavBar(
            items = listOf(
                DingPinNavTabItem(
                    label = tr("mobile.tab.agent"),
                    icon = Icons.Rounded.Terminal,
                    selected = activeTab == WorkbenchBottomTab.AGENT,
                    showBadgeDot = hasAgentAttention,
                    onClick = { activeTab = WorkbenchBottomTab.AGENT }
                ),
                DingPinNavTabItem(
                    label = tr("mobile.tab.remote"),
                    icon = Icons.Rounded.DesktopMac,
                    selected = activeTab == WorkbenchBottomTab.REMOTE,
                    onClick = { activeTab = WorkbenchBottomTab.REMOTE }
                ),
                DingPinNavTabItem(
                    label = tr("mobile.tab.mine"),
                    icon = Icons.Rounded.Person,
                    selected = activeTab == WorkbenchBottomTab.MINE,
                    onClick = { activeTab = WorkbenchBottomTab.MINE }
                )
            ),
            colors = colors,
            modifier = Modifier.align(Alignment.BottomCenter)
        )
    }

    if (showHostSwitcher) {
        ModalBottomSheet(
            onDismissRequest = { showHostSwitcher = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Text(
                    tr("mobile.host_switcher.title"),
                    color = colors.ink,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold
                )

                Surface(
                    color = colors.recessed,
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(0.6.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            FlightDeckLiveDot(color = colors.stateOk, active = true, size = 8.dp)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    hostName.ifBlank { tr("device.default_mac") },
                                    color = colors.ink,
                                    fontSize = 14.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                HostLinkStatusSubline(
                                    viewModel = viewModel,
                                    allowControl = allowControl,
                                    privacyCurtainEnabled = privacyCurtainEnabled,
                                    colors = colors
                                )
                            }
                        }
                        HoldToConfirmFillButton(
                            text = "长按 ${tr("btn.disconnect")}",
                            holdingHint = "继续按住断开当前主机…",
                            nudgeText = "请长按 1 秒确认断开",
                            doneText = "已断开",
                            holdDurationMs = 950L,
                            accentColor = colors.stateAlert,
                            height = 42.dp,
                            onConfirmed = {
                                showHostSwitcher = false
                                viewModel.disconnect()
                            }
                        )
                    }
                }

                val otherDevices = deviceBook.filterNot { it.displayAlias.equals(hostName, ignoreCase = true) }
                if (otherDevices.isNotEmpty()) {
                    Surface(
                        color = colors.canvas,
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(0.6.dp, colors.border),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            otherDevices.forEachIndexed { idx, entry ->
                                if (idx > 0) {
                                    HorizontalDivider(color = colors.border, thickness = 0.5.dp, modifier = Modifier.padding(start = 34.dp))
                                }
                                val online = probeResults[entry.id]?.online == true
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            showHostSwitcher = false
                                            viewModel.disconnect()
                                            coroutineScope.launch {
                                                delay(250L)
                                                viewModel.connectToDeviceBookEntry(entry)
                                            }
                                        }
                                        .padding(horizontal = 12.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Box(
                                        Modifier
                                            .size(7.dp)
                                            .background(if (online) colors.emerald else colors.muted.copy(alpha = 0.4f), CircleShape)
                                    )
                                    Text(
                                        entry.displayAlias,
                                        color = colors.ink,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f)
                                    )
                                    Text(
                                        tr(if (online) "btn.connect" else "lobby.offline"),
                                        color = if (online) colors.azure else colors.muted,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Medium
                                    )
                                }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
        }
    }

    if (showHomeUnlockDialog) {
        ren.onekb.openuu.UnlockHostPasswordDialog(
            hostName = hostName,
            biometricAvailable = biometricUnlockAvailable,
            hasSavedCredential = hasSavedUnlockCredential,
            isUnlocking = hostUnlocking,
            feedback = hostUnlockFeedback,
            onDismiss = { showHomeUnlockDialog = false },
            onSubmit = { pwd, save ->
                showHomeUnlockDialog = false
                viewModel.unlockHostWithPassword(pwd, saveForBiometric = save)
            },
            onWakeOnly = {
                showHomeUnlockDialog = false
                viewModel.wakeHostDisplay()
            },
            onClearSaved = { viewModel.clearSavedUnlockCredential() }
        )
    }

    if (showRemoteTerminal) {
        ModalBottomSheet(
            onDismissRequest = { showRemoteTerminal = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.canvas,
            contentColor = colors.ink,
            dragHandle = null
        ) {
            RemoteTerminalSheetContent(
                viewModel = viewModel,
                initialCwd = terminalInitialCwd,
                onClose = { showRemoteTerminal = false }
            )
        }
    }

    if (showRemoteFiles) {
        ModalBottomSheet(
            onDismissRequest = { showRemoteFiles = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.canvas,
            contentColor = colors.ink,
            dragHandle = null
        ) {
            RemoteFileManagerSheetContent(
                viewModel = viewModel,
                onClose = { showRemoteFiles = false }
            )
        }
    }
}

@Composable
private fun RemoteQuickTile(
    icon: ImageVector,
    label: String,
    prominent: Boolean,
    active: Boolean,
    colors: DingPinColors,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val bg = when {
        prominent -> colors.ctaStart
        active -> colors.emeraldSoft
        else -> colors.surface
    }
    val fg = when {
        prominent -> colors.ctaInk
        active -> colors.emerald
        else -> colors.ink
    }
    Surface(
        onClick = onClick,
        color = bg,
        shape = RoundedCornerShape(10.dp),
        border = if (!prominent) {
            BorderStroke(0.6.dp, if (active) colors.emerald.copy(alpha = 0.45f) else colors.border)
        } else null,
        modifier = modifier.height(48.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 4.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)
        ) {
            Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(16.dp))
            Text(
                label,
                color = fg,
                fontSize = 10.5.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun HostLinkStatusSubline(
    viewModel: OpenUUViewModel,
    allowControl: Boolean,
    privacyCurtainEnabled: Boolean,
    colors: DingPinColors
) {
    val linkQuality by viewModel.linkQuality.collectAsState()
    val mode = when (linkQuality.linkMode.lowercase()) {
        "lan" -> tr("link.lan")
        "tailscale" -> tr("link.tailscale")
        "wan_relay", "relay" -> tr("link.relay")
        else -> tr("link.p2p")
    }
    val rtt = if (linkQuality.rttMs > 0) " ${linkQuality.rttMs}ms" else ""
    val ro = if (!allowControl) " ${tr("common.readonly")}" else ""
    val linkLabel = "$mode$rtt$ro"

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Text(
            linkLabel,
            fontSize = 11.5.sp,
            color = colors.muted,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        if (privacyCurtainEnabled) {
            Text(
                tr("home.privacy_on_badge"),
                fontSize = 10.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.emerald,
                modifier = Modifier
                    .background(colors.emeraldSoft, CircleShape)
                    .padding(horizontal = 5.dp, vertical = 1.dp)
            )
        }
    }
}

@Composable
private fun WorkbenchHostTopBar(
    viewModel: OpenUUViewModel,
    hostName: String,
    allowControl: Boolean,
    privacyCurtainEnabled: Boolean,
    colors: DingPinColors,
    onOpenSwitcher: () -> Unit,
    onWake: () -> Unit,
    onRefresh: () -> Unit
) {
    val linkQuality by viewModel.linkQuality.collectAsState()
    val isRelay = linkQuality.linkMode.lowercase() in setOf("wan_relay", "relay")
    val dotColor = if (isRelay || !allowControl) colors.amber else colors.emerald

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(48.dp)
            .padding(horizontal = BrushedReelTokens.pageMargin.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Surface(
            onClick = onOpenSwitcher,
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
                FlightDeckLiveDot(color = dotColor, active = true, size = 7.dp)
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

        Box(Modifier.weight(1f)) {
            HostLinkStatusSubline(
                viewModel = viewModel,
                allowControl = allowControl,
                privacyCurtainEnabled = privacyCurtainEnabled,
                colors = colors
            )
        }

        Surface(
            onClick = onWake,
            color = colors.surface,
            shape = CircleShape,
            border = BorderStroke(0.6.dp, colors.border),
            modifier = Modifier.size(32.dp)
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Bolt, contentDescription = tr("home.wake_host"), tint = colors.ink, modifier = Modifier.size(16.dp))
            }
        }

        Surface(
            onClick = onRefresh,
            color = colors.surface,
            shape = CircleShape,
            border = BorderStroke(0.6.dp, colors.border),
            modifier = Modifier.size(32.dp)
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(Icons.Rounded.Refresh, contentDescription = tr("btn.refresh"), tint = colors.ink, modifier = Modifier.size(16.dp))
            }
        }
    }
}

@Composable
private fun HostLockedBanner(
    colors: DingPinColors,
    hasSavedBiometric: Boolean,
    isUnlocking: Boolean,
    onUnlock: () -> Unit
) {
    Surface(
        color = colors.amberSoft,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(0.8.dp, colors.amber.copy(alpha = 0.4f)),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = tr("home.locked_banner"),
                color = colors.amber,
                fontSize = 11.5.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.weight(1f)
            )
            Surface(
                onClick = { if (!isUnlocking) onUnlock() },
                color = colors.amber.copy(alpha = 0.16f),
                shape = RoundedCornerShape(8.dp),
                border = BorderStroke(0.8.dp, colors.amber.copy(alpha = 0.45f))
            ) {
                Text(
                    text = when {
                        isUnlocking -> "解锁中…"
                        hasSavedBiometric -> "指纹解锁"
                        else -> "解锁电脑"
                    },
                    color = colors.amber,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                )
            }
        }
    }
}

@Composable
private fun EmptyPinsCard(isSearching: Boolean, colors: DingPinColors) {
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(BrushedReelTokens.cardRadius.dp),
        border = BorderStroke(0.6.dp, colors.border),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 26.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = if (!isSearching) tr("home.empty_pins_title") else tr("home.empty_search"),
                color = colors.ink,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold
            )
            if (!isSearching) {
                Text(
                    text = tr("home.empty_pins_sub"),
                    color = colors.muted,
                    fontSize = 12.sp,
                    lineHeight = 17.sp
                )
            }
        }
    }
}

@Composable
internal fun WorkbenchTitle(title: String, colors: DingPinColors) {
    Column(
        Modifier
            .fillMaxWidth()
            .background(colors.canvas)
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .height(48.dp)
                .padding(horizontal = BrushedReelTokens.pageMargin.dp),
            contentAlignment = Alignment.CenterStart
        ) {
            Text(
                title,
                color = colors.ink,
                fontSize = 18.sp,
                fontWeight = FontWeight.SemiBold,
                letterSpacing = (-0.3).sp
            )
        }
        HorizontalDivider(color = colors.border, thickness = 0.5.dp)
    }
}

@Composable
internal fun Base64AppIcon(
    base64: String?,
    fallbackName: String,
    size: Dp
) {
    val colors = LocalDingPinColors.current
    val bitmap = rememberBase64Bitmap(base64)
    if (bitmap != null) {
        Image(
            bitmap = bitmap,
            contentDescription = fallbackName,
            contentScale = ContentScale.Fit,
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(size * 0.24f))
        )
    } else {
        Box(
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(size * 0.24f))
                .background(colors.azureSoft),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = fallbackName.take(1).uppercase().ifEmpty { "A" },
                color = colors.azure,
                fontSize = (size.value * 0.44f).sp,
                fontWeight = FontWeight.SemiBold
            )
        }
    }
}

private val base64BitmapCache = android.util.LruCache<String, ImageBitmap>(128)

@Composable
internal fun rememberBase64Bitmap(base64: String?): ImageBitmap? {
    return remember(base64) {
        if (base64.isNullOrBlank()) return@remember null
        base64BitmapCache.get(base64)?.let { return@remember it }
        runCatching {
            val bytes = Base64.decode(base64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
        }.getOrNull()?.also { decoded ->
            base64BitmapCache.put(base64, decoded)
        }
    }
}
