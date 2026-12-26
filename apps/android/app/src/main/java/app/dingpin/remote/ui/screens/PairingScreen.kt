package app.dingpin.remote.ui.screens

import android.app.Activity
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Dialpad
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.cloud.CloudDeviceItem
import app.dingpin.remote.ui.components.FlightDeckOnlineSummaryPill
import app.dingpin.remote.ui.components.FlightDeckQuotaPill
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.PrismBrandMark
import app.dingpin.remote.ui.theme.brushedReel
import app.dingpin.remote.ui.theme.engravedLine
import app.dingpin.remote.ui.theme.reelKnob
import app.dingpin.remote.ui.theme.reelPlateBorder
import app.dingpin.remote.ui.theme.subtleEngravedLine
import app.dingpin.remote.ui.theme.tapeReel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import ren.onekb.openuu.ConnectionMode
import ren.onekb.openuu.ConnectionPhase
import ren.onekb.openuu.ConnectionProgressState
import ren.onekb.openuu.ConnectionStageState
import ren.onekb.openuu.DeviceBookEntry
import ren.onekb.openuu.DiscoveredPeer
import ren.onekb.openuu.OpenUUViewModel
import app.dingpin.remote.ui.components.FlightDeckLiveDot
import app.dingpin.remote.ui.components.FlightDeckPrimaryButton
import app.dingpin.remote.ui.components.FlightDeckSecondaryButton
import app.dingpin.remote.ui.components.FlightDeckStageSurface
import app.dingpin.remote.ui.components.FlightDeckStatePill
import app.dingpin.remote.ui.components.FlightDeckStateTone
import app.dingpin.remote.ui.components.ProUpgradePaywallSheet
import ren.onekb.openuu.RelayProPromptState
import ren.onekb.openuu.tr

private enum class LobbyBottomTab {
    DEVICES,
    SETTINGS
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairingScreen(viewModel: OpenUUViewModel) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val showsPairingPinPrompt by viewModel.showsPairingPinPrompt.collectAsState()
    val phase by viewModel.connectionPhase.collectAsState()
    val connectionProgress by viewModel.connectionProgress.collectAsState()
    val relayProPrompt by viewModel.relayProPrompt.collectAsState()
    val scanBindConflict by viewModel.pendingScanBindConflict.collectAsState()
    val cloudUi by viewModel.cloudUiState.collectAsState()
    val discoveredPeers by viewModel.discoveredPeers.collectAsState()
    val isNearbyScanStarting by viewModel.isNearbyScanStarting.collectAsState()
    val isRefreshingDevices by viewModel.isRefreshingDevices.collectAsState()
    val deviceBook by viewModel.deviceBook.collectAsState()
    val probeResults by viewModel.probeResults.collectAsState()
    val savedTarget by viewModel.savedTargetInput.collectAsState()
    val savedPin by viewModel.savedPinInput.collectAsState()
    val source by viewModel.connectionSource.collectAsState()
    val scanned by viewModel.scannedPairing.collectAsState()
    val tailscaleReady by viewModel.tailscaleReady.collectAsState()
    val error = (phase as? ConnectionPhase.Error)?.reason

    var activeTab by rememberSaveable { mutableStateOf(LobbyBottomTab.DEVICES) }
    var targetInput by rememberSaveable { mutableStateOf(savedTarget) }
    var pinInput by rememberSaveable { mutableStateOf(savedPin) }
    var manualMode by rememberSaveable { mutableStateOf(ConnectionMode.DINGPIN) }
    var tailscaleInput by rememberSaveable { mutableStateOf("") }
    var showPin by rememberSaveable { mutableStateOf(false) }
    var showAddDeviceSheet by rememberSaveable { mutableStateOf(false) }
    var showPaywallSheet by rememberSaveable { mutableStateOf(false) }
    var editingDeviceId by rememberSaveable { mutableStateOf<String?>(null) }
    var isPullRefreshing by remember { mutableStateOf(false) }
    val coroutineScope = rememberCoroutineScope()

    LaunchedEffect(scanned) {
        if (scanned != null) {
            activeTab = LobbyBottomTab.DEVICES
            showAddDeviceSheet = true
        }
    }
    LaunchedEffect(phase, source) {
        if (phase.isConnecting || phase is ConnectionPhase.Error) {
            activeTab = LobbyBottomTab.DEVICES
            if (source == "manual" || source == "scan") {
                showAddDeviceSheet = true
            }
        }
    }
    LaunchedEffect(savedTarget) {
        if (targetInput.isBlank() && savedTarget.isNotBlank() && !savedTarget.contains("://")) {
            targetInput = savedTarget
        }
    }
    LaunchedEffect(savedPin) {
        if (pinInput.isBlank() && savedPin.isNotBlank()) pinInput = savedPin
    }
    LaunchedEffect(cloudUi.isPro) {
        if (cloudUi.isPro && relayProPrompt != null) {
            viewModel.dismissRelayProPrompt()
        }
    }

    val context = LocalContext.current
    val qrLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            val raw = result.data?.getStringExtra(QrScannerActivity.EXTRA_QR_RESULT)?.trim().orEmpty()
            if (raw.isNotEmpty()) {
                viewModel.connectWithScannedQr(raw, fromScanner = true)
                if (viewModel.scannedPairing.value == null) {
                    showAddDeviceSheet = false
                }
            }
        }
    }

    val isConnecting = phase.isConnecting
    val textFieldColors = OutlinedTextFieldDefaults.colors(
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

    val nearbyPeers = remember(discoveredPeers, deviceBook) {
        discoveredPeers.filterNot { peer -> isPeerInDeviceBook(peer, deviceBook) }
    }
    val onlineCount = remember(deviceBook, probeResults) {
        deviceBook.count { probeResults[it.id]?.online == true }
    }
    val isCheckingInitialStatus = remember(deviceBook, probeResults) {
        deviceBook.isNotEmpty() && deviceBook.none { probeResults.containsKey(it.id) }
    }

    val editingDevice = deviceBook.firstOrNull { it.id == editingDeviceId }
    if (editingDevice != null && !isConnecting && !phase.isConnected) {
        val matchedCloudHost = findCloudHostForEntry(editingDevice, cloudUi.syncedDevices)
        SavedDeviceOptionsSheet(
            entry = editingDevice,
            cloudHost = matchedCloudHost,
            tailscaleReady = tailscaleReady,
            onSave = { mode, address -> viewModel.changeConnectionMode(editingDevice, mode, address) },
            onToggleFavorite = { viewModel.toggleFavoriteDevice(editingDevice.id) },
            onUnbindCloudHost = matchedCloudHost?.hostId?.takeIf { it.isNotBlank() }?.let { hostId ->
                { viewModel.unbindCloudHost(hostId, editingDevice.id) }
            },
            onRemove = { viewModel.deleteDeviceBookEntry(editingDevice.id) },
            onDismiss = { editingDeviceId = null }
        )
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

    if (showAddDeviceSheet && !phase.isConnected) {
        val lockSheetDismiss = isConnecting && (source == "manual" || source == "scan")
        ModalBottomSheet(
            onDismissRequest = {
                if (!lockSheetDismiss) {
                    showAddDeviceSheet = false
                    if (scanned != null) viewModel.dismissScannedPairing()
                }
            },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            AddDeviceSheetContent(
                colors = colors,
                metal = metal,
                textFieldColors = textFieldColors,
                scanned = scanned,
                tailscaleReady = tailscaleReady,
                isConnecting = isConnecting,
                source = source,
                error = error,
                manualMode = manualMode,
                targetInput = targetInput,
                tailscaleInput = tailscaleInput,
                pinInput = pinInput,
                showPin = showPin,
                onSelectManualMode = { manualMode = it },
                onTargetChange = { targetInput = it },
                onTailscaleChange = { tailscaleInput = it },
                onPinChange = { pinInput = it },
                onToggleShowPin = { showPin = !showPin },
                onScanQr = { qrLauncher.launch(Intent(context, QrScannerActivity::class.java)) },
                onConnectManual = { addr -> viewModel.connectSmart(addr, pinInput, manualMode) },
                onScannedMode = { entry, mode -> viewModel.changeConnectionMode(entry, mode) },
                onScannedAddress = { entry, addr -> viewModel.changeConnectionMode(entry, ConnectionMode.TAILSCALE, addr) },
                onScannedConnect = { entry -> viewModel.connectToDeviceBookEntry(entry) },
                onCancelConnect = viewModel::disconnect,
                onDismissScanned = {
                    viewModel.dismissScannedPairing()
                    showAddDeviceSheet = false
                },
                onClose = {
                    if (!lockSheetDismiss) {
                        showAddDeviceSheet = false
                        if (scanned != null) viewModel.dismissScannedPairing()
                    }
                }
            )
        }
    }

    if (showsPairingPinPrompt) {
        var retryPin by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = viewModel::dismissPairingPinPrompt,
            title = { Text(tr("pair.pin_label")) },
            text = {
                OutlinedTextField(
                    value = retryPin,
                    onValueChange = { retryPin = it },
                    label = { Text(tr("pair.pin_placeholder")) },
                    singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password)
                )
            },
            confirmButton = {
                TextButton(onClick = { viewModel.retryPairing(retryPin) }, enabled = retryPin.isNotBlank()) {
                    Text(tr("btn.connect"))
                }
            },
            dismissButton = {
                TextButton(onClick = viewModel::dismissPairingPinPrompt) { Text(tr("btn.cancel")) }
            }
        )
    }

    val activeConflict = scanBindConflict
    if (activeConflict != null) {
        var selectedReplaceId by remember(activeConflict) {
            mutableStateOf(activeConflict.conflict.activeHosts.firstOrNull()?.hostId.orEmpty())
        }
        AlertDialog(
            onDismissRequest = viewModel::dismissScanBindConflict,
            title = {
                Text(
                    tr(
                        "hosts.scan_quota_full_title",
                        activeConflict.conflict.activeCount.toString(),
                        activeConflict.conflict.maxBoundHosts.toString()
                    )
                )
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        text = tr("hosts.scan_quota_full_body", activeConflict.conflict.maxBoundHosts.toString()),
                        color = colors.muted,
                        fontSize = 13.sp,
                        lineHeight = 18.sp
                    )
                    activeConflict.conflict.activeHosts.forEach { hostItem ->
                        val selected = selectedReplaceId == hostItem.hostId
                        val codeFmt = hostItem.deviceCode.filter { it.isDigit() }
                            .takeIf { it.length == 9 }?.chunked(3)?.joinToString(" ").orEmpty()
                        Surface(
                            onClick = { selectedReplaceId = hostItem.hostId },
                            color = if (selected) colors.azureSoft else colors.recessed,
                            shape = RoundedCornerShape(10.dp),
                            border = BorderStroke(
                                width = if (selected) 1.2.dp else 0.7.dp,
                                color = if (selected) colors.azure else colors.border
                            ),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Icon(
                                    imageVector = if (selected) Icons.Rounded.CheckCircle else Icons.Rounded.DesktopMac,
                                    contentDescription = null,
                                    tint = if (selected) colors.azure else colors.muted,
                                    modifier = Modifier.size(18.dp)
                                )
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = hostItem.displayName,
                                        color = colors.ink,
                                        fontSize = 13.5.sp,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    if (codeFmt.isNotEmpty()) {
                                        Text(
                                            text = codeFmt,
                                            color = colors.muted,
                                            fontSize = 11.5.sp
                                        )
                                    }
                                }
                            }
                        }
                    }
                    if (!cloudUi.isPro) {
                        TextButton(
                            onClick = {
                                viewModel.dismissScanBindConflict()
                                showAddDeviceSheet = false
                                activeTab = LobbyBottomTab.SETTINGS
                            },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(tr("hosts.scan_upgrade_pro"), color = colors.azure)
                        }
                    }
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        viewModel.confirmReplaceAndBindScannedHost(selectedReplaceId)
                        showAddDeviceSheet = false
                    },
                    enabled = selectedReplaceId.isNotBlank(),
                    colors = ButtonDefaults.buttonColors(containerColor = colors.azure, contentColor = colors.ctaInk)
                ) {
                    Text(tr("hosts.scan_replace_action"))
                }
            },
            dismissButton = {
                TextButton(
                    onClick = {
                        viewModel.continueScannedAsTemporary()
                        showAddDeviceSheet = false
                    }
                ) {
                    Text(tr("hosts.scan_temp_connect"))
                }
            }
        )
    }

    FlightDeckStageSurface(modifier = Modifier.fillMaxSize()) {
        AnimatedContent(
            targetState = activeTab,
            transitionSpec = { fadeIn(tween(280)) togetherWith fadeOut(tween(180)) },
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding(),
            label = "Devices tab"
        ) { tab ->
            if (tab == LobbyBottomTab.DEVICES) {
                Column(modifier = Modifier.fillMaxSize()) {
                    LobbyReadoutHeader(
                        colors = colors,
                        metal = metal,
                        deviceCount = deviceBook.size,
                        onlineCount = onlineCount,
                        isCheckingInitialStatus = isCheckingInitialStatus,
                        canAdd = !isConnecting,
                        onAddDevice = { showAddDeviceSheet = true }
                    )

                    PullToRefreshBox(
                        isRefreshing = isPullRefreshing,
                        onRefresh = {
                            if (!isConnecting) {
                                isPullRefreshing = true
                                viewModel.refreshDiscoveryAndProbes()
                                coroutineScope.launch {
                                    viewModel.cloudAccount.refreshAll()
                                    delay(350)
                                    isPullRefreshing = false
                                }
                            }
                        },
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxSize()
                                .verticalScroll(rememberScrollState())
                                .padding(bottom = 112.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            val quotaCountText = if (cloudUi.isCloudEnabled && cloudUi.isLoggedIn) {
                                val boundCount = cloudUi.syncedDevices.count { it.deviceRole.equals("host", ignoreCase = true) }
                                tr("hosts.quota_badge", boundCount.toString(), cloudUi.effectiveMaxBoundHosts.toString())
                            } else {
                                null
                            }
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = BrushedReelTokens.pageMargin.dp)
                                    .padding(top = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                if (!quotaCountText.isNullOrBlank()) {
                                    FlightDeckQuotaPill(
                                        quotaText = quotaCountText,
                                        planLabel = cloudUi.entitlement.badgeLabel,
                                        isPro = cloudUi.isPro,
                                        onClick = { showPaywallSheet = true }
                                    )
                                }
                                Spacer(Modifier.weight(1f))
                                IconButton(
                                    onClick = viewModel::refreshDevices,
                                    enabled = !isConnecting,
                                    modifier = Modifier.size(32.dp)
                                ) {
                                    if (isRefreshingDevices && deviceBook.isNotEmpty()) {
                                        CircularProgressIndicator(
                                            modifier = Modifier.size(14.dp),
                                            strokeWidth = 2.dp,
                                            color = colors.muted
                                        )
                                    } else {
                                        Icon(
                                            imageVector = Icons.Rounded.Refresh,
                                            contentDescription = tr("btn.refresh"),
                                            tint = if (!isConnecting) colors.muted else colors.muted.copy(alpha = 0.4f),
                                            modifier = Modifier.size(17.dp)
                                        )
                                    }
                                }
                            }

                            val progressSnapshot = connectionProgress
                            if (progressSnapshot != null && (isConnecting || relayProPrompt != null)) {
                                ConnectionProgressCard(
                                    progress = progressSnapshot,
                                    isConnecting = isConnecting,
                                    colors = colors,
                                    metal = metal,
                                    onCancel = if (isConnecting) viewModel::disconnect else viewModel::dismissRelayProPrompt
                                )
                            }

                            val proPrompt = relayProPrompt
                            if (proPrompt != null) {
                                RelayRequiresProCard(
                                    prompt = proPrompt,
                                    colors = colors,
                                    metal = metal,
                                    onUpgradePro = {
                                        viewModel.dismissRelayProPrompt()
                                        showPaywallSheet = true
                                    },
                                    onSwitchTailscale = {
                                        val targetDevice = deviceBook.firstOrNull { it.id == proPrompt.deviceId }
                                        viewModel.dismissRelayProPrompt()
                                        if (targetDevice != null) {
                                            editingDeviceId = targetDevice.id
                                        } else {
                                            manualMode = ConnectionMode.TAILSCALE
                                            showAddDeviceSheet = true
                                        }
                                    },
                                    onDismiss = viewModel::dismissRelayProPrompt
                                )
                            }

                            if (deviceBook.isEmpty()) {
                                EmptyDeviceDeckCard(
                                    colors = colors,
                                    metal = metal,
                                    enabled = !isConnecting,
                                    onAddDevice = { showAddDeviceSheet = true }
                                )
                            } else {
                                deviceBook.forEach { entry ->
                                    key(entry.id) {
                                        val probe = probeResults[entry.id]
                                        val cloudHost = findCloudHostForEntry(entry, cloudUi.syncedDevices)
                                        val isFrozen = cloudHost?.isFrozenOverQuota == true
                                        val status = when {
                                            isFrozen -> tr("hosts.frozen_badge")
                                            probe?.online == true -> probe.label
                                            probe?.online == false -> tr("lobby.offline")
                                            else -> tr("lobby.checking_status")
                                        }
                                        DeviceDeckCard(
                                            name = entry.displayAlias,
                                            subtitle = savedDeviceSubtitle(entry),
                                            status = status,
                                            online = !isFrozen && probe?.online == true,
                                            frozenOverQuota = isFrozen,
                                            connecting = isConnecting && source == entry.id,
                                            canConnect = !isConnecting,
                                            error = error.takeIf { source == entry.id && relayProPrompt == null },
                                            favorite = entry.favorite,
                                            isDark = colors.isDark,
                                            metal = metal,
                                            onConnect = {
                                                val frozenHostId = cloudHost?.hostId?.takeIf { isFrozen && it.isNotBlank() }
                                                if (frozenHostId != null) {
                                                    viewModel.activateCloudHost(frozenHostId)
                                                } else {
                                                    viewModel.connectToDeviceBookEntry(entry)
                                                }
                                            },
                                            onCancel = viewModel::disconnect,
                                            onWakeLan = if (!isFrozen && probe?.online == false && entry.wolMacAddress.isNotBlank()) {
                                                { viewModel.wakeSavedDeviceOnLan(entry) }
                                            } else null,
                                            onOptions = { editingDeviceId = entry.id }
                                        )
                                    }
                                }
                            }

                            if (nearbyPeers.isNotEmpty()) {
                                SectionHeaderBar(
                                    title = tr("lobby.nearby_devices"),
                                    badgeText = tr("lobby.nearby_unlimited_hint"),
                                    metal = metal,
                                    isDark = colors.isDark,
                                    canRefresh = false,
                                    refreshing = false,
                                    onRefresh = null,
                                    modifier = Modifier.padding(top = 4.dp)
                                )
                                nearbyPeers.forEach { peer ->
                                    key(peer.deviceId, peer.primaryAddress, peer.port) {
                                        val nearbySource = "nearby:${peer.deviceId}"
                                        val name = peer.deviceName.replace("openuu", "Tally", ignoreCase = true)
                                        val code = peer.deviceCode.takeIf { it.length == 9 }?.chunked(3)?.joinToString(" ")
                                        DeviceDeckCard(
                                            name = name,
                                            subtitle = code,
                                            status = tr("online.lan"),
                                            online = true,
                                            connecting = isConnecting && source == nearbySource,
                                            canConnect = !isConnecting,
                                            error = error.takeIf { source == nearbySource },
                                            favorite = false,
                                            isDark = colors.isDark,
                                            metal = metal,
                                            onConnect = { viewModel.connectToDiscoveredPeer(peer, "") },
                                            onCancel = viewModel::disconnect,
                                            onOptions = null
                                        )
                                    }
                                }
                            } else {
                                NearbyDiscoveryFooter(
                                    hasSavedDevices = deviceBook.isNotEmpty(),
                                    isDiscovering = isNearbyScanStarting,
                                    isDark = colors.isDark,
                                    metal = metal
                                )
                            }
                        }
                    }
                }
            } else {
                MobileSettingsScreen(
                    viewModel = viewModel,
                    isConnected = false,
                    defaultDiagTarget = if (manualMode == ConnectionMode.TAILSCALE) tailscaleInput else targetInput,
                    defaultDiagPin = pinInput,
                    defaultDiagMode = manualMode
                )
            }
        }

        DingPinBottomNavBar(
            items = listOf(
                DingPinNavTabItem(
                    label = tr("mobile.tab.devices"),
                    icon = Icons.Rounded.DesktopMac,
                    selected = activeTab == LobbyBottomTab.DEVICES,
                    onClick = { activeTab = LobbyBottomTab.DEVICES }
                ),
                DingPinNavTabItem(
                    label = tr("mobile.tab.mine"),
                    icon = Icons.Rounded.Person,
                    selected = activeTab == LobbyBottomTab.SETTINGS,
                    onClick = { if (!isConnecting) activeTab = LobbyBottomTab.SETTINGS }
                )
            ),
            colors = colors,
            modifier = Modifier.align(Alignment.BottomCenter)
        )
    }
}

@Composable
private fun LobbyReadoutHeader(
    colors: DingPinColors,
    metal: BrushedReelTokens.Palette,
    deviceCount: Int,
    onlineCount: Int,
    isCheckingInitialStatus: Boolean,
    canAdd: Boolean,
    onAddDevice: () -> Unit
) {
    val addDesc = tr("lobby.add_device")
    val litOnline = deviceCount > 0 && onlineCount > 0
    val statusChip = when {
        deviceCount == 0 -> null
        isCheckingInitialStatus -> tr("lobby.checking_status")
        else -> tr("lobby.online_summary", onlineCount.toString(), deviceCount.toString())
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(52.dp)
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        PrismBrandMark(size = 24.dp)
        Text(
            text = tr("app.name"),
            color = colors.ink,
            fontSize = 20.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-0.4).sp,
            maxLines = 1
        )
        if (!statusChip.isNullOrBlank()) {
            FlightDeckOnlineSummaryPill(
                text = statusChip,
                online = litOnline
            )
        }
        Spacer(Modifier.weight(1f))
        Surface(
            onClick = onAddDevice,
            enabled = canAdd,
            color = colors.surface,
            shape = CircleShape,
            border = BorderStroke(0.6.dp, colors.border),
            modifier = Modifier
                .size(36.dp)
                .semantics { contentDescription = addDesc }
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.Rounded.Add,
                    contentDescription = null,
                    tint = if (canAdd) colors.ink else colors.tertiary,
                    modifier = Modifier.size(18.dp)
                )
            }
        }
    }
}

@Composable
private fun SectionHeaderBar(
    title: String,
    badgeText: String? = null,
    metal: BrushedReelTokens.Palette,
    isDark: Boolean,
    canRefresh: Boolean,
    refreshing: Boolean,
    onRefresh: (() -> Unit)?,
    modifier: Modifier = Modifier
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = BrushedReelTokens.pageMargin.dp)
            .padding(top = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 38.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = title,
                color = metal.label,
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                letterSpacing = 0.4.sp,
                modifier = Modifier.weight(1f)
            )
            if (!badgeText.isNullOrBlank()) {
                Surface(
                    color = metal.ink.copy(alpha = 0.08f),
                    shape = RoundedCornerShape(999.dp),
                    border = BorderStroke(0.6.dp, metal.engraveDark)
                ) {
                    Text(
                        text = badgeText,
                        color = metal.ink,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        style = TextStyle(fontFeatureSettings = "tnum"),
                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                    )
                }
            }
            if (onRefresh != null) {
                IconButton(
                    onClick = onRefresh,
                    enabled = canRefresh,
                    modifier = Modifier.size(40.dp)
                ) {
                    if (refreshing) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = metal.label
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Rounded.Refresh,
                            contentDescription = tr("btn.refresh"),
                            tint = if (canRefresh) metal.label else metal.secondary,
                            modifier = Modifier.size(19.dp)
                        )
                    }
                }
            }
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(2.dp)
                .engravedLine(isDark)
        )
    }
}

@Composable
private fun EmptyDeviceDeckCard(
    colors: DingPinColors,
    metal: BrushedReelTokens.Palette,
    enabled: Boolean,
    onAddDevice: () -> Unit
) {
    val ctaFill = colors.ctaStart
    val ctaInk = colors.ctaInk
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(BrushedReelTokens.cardRadius.dp),
        border = BorderStroke(0.8.dp, colors.border),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = BrushedReelTokens.pageMargin.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 22.dp, vertical = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(64.dp)
                    .alpha(0.65f)
                    .tapeReel(colors.isDark)
            )
            Text(
                text = tr("lobby.saved_empty"),
                color = metal.label,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                textAlign = TextAlign.Center
            )
            Button(
                onClick = onAddDevice,
                enabled = enabled,
                shape = CircleShape,
                colors = ButtonDefaults.buttonColors(containerColor = ctaFill, contentColor = ctaInk),
                modifier = Modifier.heightIn(min = 46.dp)
            ) {
                Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.size(6.dp))
                Text(tr("lobby.add_device"), fontSize = 14.sp, fontWeight = FontWeight.Medium)
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun DeviceDeckCard(
    name: String,
    subtitle: String?,
    status: String,
    online: Boolean,
    frozenOverQuota: Boolean = false,
    connecting: Boolean,
    canConnect: Boolean,
    error: String?,
    favorite: Boolean,
    isDark: Boolean,
    metal: BrushedReelTokens.Palette,
    onConnect: () -> Unit,
    onCancel: () -> Unit,
    onWakeLan: (() -> Unit)? = null,
    onOptions: (() -> Unit)?
) {
    val requester = remember { BringIntoViewRequester() }
    LaunchedEffect(connecting, error) {
        if (connecting || error != null) requester.bringIntoView()
    }
    val interactions = remember { MutableInteractionSource() }
    val pressed by interactions.collectIsPressedAsState()
    val cardColors = LocalDingPinColors.current
    val cardAlpha = if (online || connecting) 1f else 0.78f
    val deviceIcon = if (isLaptopName(name)) Icons.Rounded.LaptopMac else Icons.Rounded.DesktopMac

    Surface(
        color = if (isDark) cardColors.stagePanel else cardColors.surface,
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(0.5.dp, if (isDark) cardColors.stageHairline else cardColors.border),
        shadowElevation = if (isDark) 0.dp else 4.dp,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .bringIntoViewRequester(requester)
            .clickable(
                interactionSource = interactions,
                indication = null,
                enabled = connecting || canConnect
            ) { if (connecting) onCancel() else if (canConnect) onConnect() }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 16.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(42.dp)
                        .reelKnob(isDark),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = deviceIcon,
                        contentDescription = null,
                        tint = if (online || connecting) metal.ink else metal.secondary,
                        modifier = Modifier.size(20.dp)
                    )
                }

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(3.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        Text(
                            text = name,
                            color = if (online || connecting) metal.ink else metal.label,
                            fontSize = 15.5.sp,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        if (favorite) {
                            Icon(
                                imageVector = Icons.Rounded.Star,
                                contentDescription = null,
                                tint = metal.label,
                                modifier = Modifier.size(13.dp)
                            )
                        }
                    }
                    if (!subtitle.isNullOrBlank()) {
                        Text(
                            text = subtitle,
                            color = metal.label.copy(alpha = 0.82f),
                            fontSize = 12.sp,
                            style = TextStyle(fontFeatureSettings = "tnum"),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }

                if (onOptions != null) {
                    IconButton(
                        onClick = onOptions,
                        enabled = canConnect,
                        modifier = Modifier.size(40.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.MoreHoriz,
                            contentDescription = tr("lobby.device_options"),
                            tint = metal.label,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                }
            }

            Spacer(Modifier.height(10.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(2.dp)
                    .subtleEngravedLine(isDark, alpha = 0.45f)
            )
            Spacer(Modifier.height(10.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    modifier = Modifier.weight(1f),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(7.dp)
                ) {
                    when {
                        connecting -> {
                            CircularProgressIndicator(
                                modifier = Modifier.size(13.dp),
                                strokeWidth = 1.8.dp,
                                color = metal.ink
                            )
                            Text(
                                text = tr("btn.connecting"),
                                color = metal.ink,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        online -> {
                            FlightDeckLiveDot(color = cardColors.stateOk, active = true, size = 7.dp)
                            Text(
                                text = status,
                                color = metal.ink,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        else -> {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .border(1.3.dp, if (frozenOverQuota) cardColors.amber else metal.secondary, CircleShape)
                            )
                            Text(
                                text = status,
                                color = if (frozenOverQuota) cardColors.amber else metal.secondary,
                                fontSize = 12.5.sp,
                                fontWeight = if (frozenOverQuota) FontWeight.Medium else FontWeight.Normal,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }

                if (!online && !connecting && onWakeLan != null) {
                    Surface(
                        onClick = onWakeLan,
                        shape = RoundedCornerShape(999.dp),
                        color = if (isDark) cardColors.recessed else metal.well,
                        border = BorderStroke(0.6.dp, if (isDark) cardColors.stageHairline else cardColors.border)
                    ) {
                        Text(
                            text = "局域网唤醒",
                            color = metal.ink,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp)
                        )
                    }
                }

                MachinedConnectKey(
                    online = online,
                    connecting = connecting,
                    frozenOverQuota = frozenOverQuota,
                    isDark = isDark,
                    metal = metal
                )
            }

            if (error != null) {
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(6.dp))
                        .background(metal.strip.copy(alpha = if (isDark) 0.55f else 0.12f))
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(7.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ErrorOutline,
                        contentDescription = null,
                        tint = metal.ink,
                        modifier = Modifier.size(14.dp)
                    )
                    Text(
                        text = error,
                        color = metal.ink,
                        fontSize = 12.sp,
                        lineHeight = 16.sp
                    )
                }
            }
        }
    }
}

@Composable
private fun MachinedConnectKey(
    online: Boolean,
    connecting: Boolean,
    frozenOverQuota: Boolean = false,
    isDark: Boolean,
    metal: BrushedReelTokens.Palette
) {
    val cardColors = LocalDingPinColors.current
    val containerColor = when {
        connecting -> cardColors.recessed
        frozenOverQuota -> cardColors.stateCaution
        online -> cardColors.ctaStart
        else -> cardColors.recessed
    }
    val textColor = when {
        connecting -> cardColors.ink
        frozenOverQuota -> Color(0xFF111114)
        online -> cardColors.ctaInk
        else -> cardColors.muted
    }

    Box(
        modifier = Modifier
            .clip(CircleShape)
            .background(containerColor)
            .heightIn(min = 34.dp)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Text(
                text = when {
                    connecting -> tr("btn.cancel")
                    frozenOverQuota -> tr("hosts.activate_btn")
                    else -> tr("btn.connect")
                },
                color = textColor,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1
            )
            if (online && !connecting && !frozenOverQuota) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowForward,
                    contentDescription = null,
                    tint = textColor,
                    modifier = Modifier.size(13.dp)
                )
            }
        }
    }
}

@Composable
private fun natTypeLabel(nat: String): String = when (nat.trim().lowercase()) {
    "open", "direct", "public" -> tr("conn.nat_open")
    "cone", "easy" -> tr("conn.nat_cone")
    "symmetric", "hard" -> tr("conn.nat_symmetric")
    else -> tr("conn.nat_unknown")
}

private fun findCloudHostForEntry(entry: DeviceBookEntry, cloudDevices: List<CloudDeviceItem>): CloudDeviceItem? {
    val codeDigits = entry.deviceCode.filter { it.isDigit() }
    val ep = entry.endpointId.trim()
    return cloudDevices.firstOrNull { dev ->
        (dev.hostId.isNotBlank() && entry.cloudHostId == dev.hostId) ||
            (dev.endpointId.length == 64 && (ep.equals(dev.endpointId, ignoreCase = true) ||
                entry.target.equals(dev.endpointId, ignoreCase = true))) ||
            (codeDigits.length == 9 && dev.deviceCode.filter { it.isDigit() } == codeDigits) ||
            (dev.deviceId.isNotBlank() && entry.remoteDeviceId == dev.deviceId) ||
            (dev.hostId.isNotBlank() && entry.remoteDeviceId == dev.hostId)
    }
}

@Composable
private fun ConnectionProgressCard(
    progress: ConnectionProgressState,
    isConnecting: Boolean,
    colors: DingPinColors,
    metal: BrushedReelTokens.Palette,
    onCancel: () -> Unit
) {
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(BrushedReelTokens.cardRadius.dp),
        border = BorderStroke(0.8.dp, colors.borderStrong),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = BrushedReelTokens.pageMargin.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = tr("conn.progress_title"),
                        color = colors.ink,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    if (progress.targetLabel.isNotBlank()) {
                        Text(
                            text = progress.targetLabel,
                            color = colors.muted,
                            fontSize = 12.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                TextButton(onClick = onCancel) {
                    Text(tr(if (isConnecting) "btn.cancel" else "btn.close"), fontSize = 12.5.sp)
                }
            }

            if (progress.localNat.isNotBlank() || progress.remoteNat.isNotBlank()) {
                val localLabel = natTypeLabel(progress.localNat)
                val remoteLabel = natTypeLabel(progress.remoteNat)
                Surface(
                    color = colors.recessed,
                    shape = RoundedCornerShape(8.dp),
                    border = BorderStroke(0.5.dp, colors.border)
                ) {
                    Text(
                        text = "$localLabel  ↔  $remoteLabel",
                        color = colors.muted,
                        fontSize = 11.5.sp,
                        style = TextStyle(fontFeatureSettings = "tnum"),
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                    )
                }
            }

            ConnectionStageRow(tr("conn.step_resolve"), progress.resolve, colors, metal)
            ConnectionStageRow(tr("conn.step_lan"), progress.lan, colors, metal)
            ConnectionStageRow(tr("conn.step_p2p"), progress.p2p, colors, metal)
            ConnectionStageRow(tr("conn.step_relay"), progress.relay, colors, metal)
        }
    }
}

@Composable
private fun ConnectionStageRow(
    label: String,
    state: ConnectionStageState,
    colors: DingPinColors,
    metal: BrushedReelTokens.Palette
) {
    val stateText = when (state) {
        ConnectionStageState.PENDING -> tr("conn.state_pending")
        ConnectionStageState.ACTIVE -> tr("conn.state_active")
        ConnectionStageState.SUCCESS -> tr("conn.state_ok")
        ConnectionStageState.SKIPPED -> tr("conn.state_skipped")
        ConnectionStageState.FAILED -> tr("conn.state_failed")
        ConnectionStageState.REQUIRES_PRO -> tr("conn.state_requires_pro")
    }
    val tint = when (state) {
        ConnectionStageState.ACTIVE -> colors.azure
        ConnectionStageState.SUCCESS -> colors.emerald
        ConnectionStageState.REQUIRES_PRO -> colors.amber
        ConnectionStageState.FAILED -> colors.vermilion
        ConnectionStageState.SKIPPED, ConnectionStageState.PENDING -> metal.secondary
    }
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        when (state) {
            ConnectionStageState.ACTIVE -> CircularProgressIndicator(
                modifier = Modifier.size(15.dp),
                strokeWidth = 2.dp,
                color = colors.azure
            )
            ConnectionStageState.SUCCESS -> Icon(Icons.Rounded.CheckCircle, null, tint = tint, modifier = Modifier.size(16.dp))
            ConnectionStageState.REQUIRES_PRO -> Icon(Icons.Rounded.Lock, null, tint = tint, modifier = Modifier.size(16.dp))
            ConnectionStageState.FAILED -> Icon(Icons.Rounded.ErrorOutline, null, tint = tint, modifier = Modifier.size(16.dp))
            ConnectionStageState.SKIPPED -> Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, tint = tint, modifier = Modifier.size(14.dp))
            ConnectionStageState.PENDING -> Box(
                modifier = Modifier
                    .size(12.dp)
                    .border(1.5.dp, tint, CircleShape)
            )
        }
        Text(
            text = label,
            color = if (state == ConnectionStageState.PENDING || state == ConnectionStageState.SKIPPED) colors.muted else colors.ink,
            fontSize = 13.sp,
            fontWeight = if (state == ConnectionStageState.ACTIVE || state == ConnectionStageState.REQUIRES_PRO) FontWeight.Medium else FontWeight.Normal,
            modifier = Modifier.weight(1f)
        )
        Text(
            text = stateText,
            color = tint,
            fontSize = 12.sp,
            fontWeight = FontWeight.Medium
        )
    }
}

@Composable
private fun RelayRequiresProCard(
    prompt: RelayProPromptState,
    colors: DingPinColors,
    metal: BrushedReelTokens.Palette,
    onUpgradePro: () -> Unit,
    onSwitchTailscale: () -> Unit,
    onDismiss: () -> Unit
) {
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(0.75.dp, colors.stateCaution.copy(alpha = 0.55f)),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FlightDeckStatePill(text = "PRO 中继", tone = FlightDeckStateTone.CAUTION)
                Text(
                    text = tr("conn.relay_requires_pro_title"),
                    color = colors.ink,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f)
                )
                IconButton(onClick = onDismiss, modifier = Modifier.size(28.dp)) {
                    Icon(Icons.Rounded.Close, contentDescription = tr("btn.close"), tint = colors.muted, modifier = Modifier.size(16.dp))
                }
            }

            if (prompt.localNat.isNotBlank() || prompt.remoteNat.isNotBlank()) {
                Text(
                    text = "${natTypeLabel(prompt.localNat)} ↔ ${natTypeLabel(prompt.remoteNat)}",
                    color = colors.tertiary,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium
                )
            }

            Text(
                text = tr("conn.relay_requires_pro_body"),
                color = colors.muted,
                fontSize = 12.5.sp,
                lineHeight = 18.sp
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FlightDeckPrimaryButton(
                    text = tr("conn.upgrade_pro_relay"),
                    containerColor = colors.ctaStart,
                    contentColor = colors.ctaInk,
                    minHeight = 40.dp,
                    onClick = onUpgradePro,
                    modifier = Modifier.weight(1f)
                )
                FlightDeckSecondaryButton(
                    text = tr("conn.switch_tailscale"),
                    tintColor = colors.ink,
                    minHeight = 40.dp,
                    onClick = onSwitchTailscale,
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
private fun NearbyDiscoveryFooter(
    hasSavedDevices: Boolean,
    isDiscovering: Boolean,
    isDark: Boolean,
    metal: BrushedReelTokens.Palette
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = BrushedReelTokens.pageMargin.dp)
            .padding(top = 6.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        if (hasSavedDevices) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(2.dp)
                    .subtleEngravedLine(isDark, alpha = 0.45f)
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (isDiscovering) {
                CircularProgressIndicator(
                    modifier = Modifier.size(12.dp),
                    strokeWidth = 1.6.dp,
                    color = metal.secondary
                )
                Text(
                    text = tr("lobby.scanning_nearby"),
                    color = metal.secondary,
                    fontSize = 12.sp
                )
            } else {
                Icon(
                    imageVector = Icons.Rounded.Wifi,
                    contentDescription = null,
                    tint = metal.secondary,
                    modifier = Modifier.size(14.dp)
                )
                Text(
                    text = tr("lobby.nearby_new_empty"),
                    color = metal.secondary,
                    fontSize = 12.sp
                )
            }
        }
    }
}

@Composable
private fun AddDeviceSheetContent(
    colors: DingPinColors,
    metal: BrushedReelTokens.Palette,
    textFieldColors: androidx.compose.material3.TextFieldColors,
    scanned: DeviceBookEntry?,
    tailscaleReady: Boolean,
    isConnecting: Boolean,
    source: String,
    error: String?,
    manualMode: ConnectionMode,
    targetInput: String,
    tailscaleInput: String,
    pinInput: String,
    showPin: Boolean,
    onSelectManualMode: (ConnectionMode) -> Unit,
    onTargetChange: (String) -> Unit,
    onTailscaleChange: (String) -> Unit,
    onPinChange: (String) -> Unit,
    onToggleShowPin: () -> Unit,
    onScanQr: () -> Unit,
    onConnectManual: (String) -> Unit,
    onScannedMode: (DeviceBookEntry, ConnectionMode) -> Unit,
    onScannedAddress: (DeviceBookEntry, String) -> Unit,
    onScannedConnect: (DeviceBookEntry) -> Unit,
    onCancelConnect: () -> Unit,
    onDismissScanned: () -> Unit,
    onClose: () -> Unit
) {
    val lockClose = isConnecting && (source == "manual" || source == "scan")
    val ctaFill = if (colors.isDark) metal.ink else metal.strip
    val ctaInk = if (colors.isDark) metal.strip else metal.readout

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .imePadding()
            .navigationBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = BrushedReelTokens.pageMargin.dp)
            .padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = scanned?.displayAlias ?: tr("lobby.add_device"),
                color = metal.ink,
                fontSize = 19.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            IconButton(
                onClick = onClose,
                enabled = !lockClose,
                modifier = Modifier.size(40.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = tr("btn.close"),
                    tint = if (!lockClose) metal.label else metal.secondary
                )
            }
        }

        if (scanned != null) {
            DeviceConnectionActions(
                entry = scanned,
                tailscaleReady = tailscaleReady,
                isConnecting = isConnecting,
                isSource = source == "scan",
                error = error.takeIf { source == "scan" },
                onMode = { onScannedMode(scanned, it) },
                onAddress = { onScannedAddress(scanned, it) },
                onConnect = { onScannedConnect(scanned) },
                onCancel = onCancelConnect
            )
            if (!isConnecting) {
                TextButton(
                    onClick = onDismissScanned,
                    modifier = Modifier.align(Alignment.End)
                ) {
                    Text(tr("btn.cancel"))
                }
            }
        } else {
            Surface(
                onClick = onScanQr,
                enabled = !isConnecting,
                color = ctaFill,
                contentColor = ctaInk,
                shape = CircleShape,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 52.dp)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 18.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.QrCodeScanner,
                        contentDescription = null,
                        tint = ctaInk,
                        modifier = Modifier.size(20.dp)
                    )
                    Text(
                        text = tr("lobby.scan_cta"),
                        color = ctaInk,
                        fontSize = 15.5.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.weight(1f)
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowForward,
                        contentDescription = null,
                        tint = ctaInk.copy(alpha = 0.85f),
                        modifier = Modifier.size(16.dp)
                    )
                }
            }

            Text(
                text = tr("pair.scan_prompt"),
                color = metal.label,
                fontSize = 12.sp,
                lineHeight = 16.sp
            )

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(2.dp)
                    .engravedLine(colors.isDark)
            )

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Dialpad,
                    contentDescription = null,
                    tint = metal.label,
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    text = tr("lobby.otp_connect"),
                    color = metal.label,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.Medium
                )
            }

            ConnectionModePicker(manualMode, enabled = !isConnecting, onSelect = onSelectManualMode)
            val tailnet = manualMode == ConnectionMode.TAILSCALE
            val address = if (tailnet) tailscaleInput else targetInput
            OutlinedTextField(
                value = address,
                onValueChange = { if (tailnet) onTailscaleChange(it) else onTargetChange(it) },
                enabled = !isConnecting,
                placeholder = {
                    Text(
                        tr(if (tailnet) "connection.tailscale_address" else "lobby.otp_placeholder"),
                        color = colors.muted,
                        fontSize = 13.sp
                    )
                },
                singleLine = true,
                shape = RoundedCornerShape(BrushedReelTokens.plateRadius.dp),
                colors = textFieldColors,
                trailingIcon = {
                    if (address.isNotEmpty()) {
                        IconButton(onClick = { if (tailnet) onTailscaleChange("") else onTargetChange("") }) {
                            Icon(Icons.Rounded.Close, contentDescription = tr("btn.clear"), tint = colors.muted)
                        }
                    }
                },
                modifier = Modifier.fillMaxWidth()
            )

            OutlinedTextField(
                value = pinInput,
                onValueChange = onPinChange,
                enabled = !isConnecting,
                placeholder = { Text(tr("lobby.pin_placeholder"), color = colors.muted, fontSize = 13.sp) },
                singleLine = true,
                shape = RoundedCornerShape(BrushedReelTokens.plateRadius.dp),
                visualTransformation = if (showPin) VisualTransformation.None else PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii),
                colors = textFieldColors,
                trailingIcon = {
                    IconButton(onClick = onToggleShowPin) {
                        Icon(
                            imageVector = if (showPin) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                            contentDescription = null,
                            tint = colors.muted
                        )
                    }
                },
                modifier = Modifier.fillMaxWidth()
            )

            if (tailnet && !tailscaleReady && !isConnecting && error == null) {
                ConnectionMessage(tr("connection.tailscale_enable_phone"))
            }
            ConnectionAction(
                isConnecting = isConnecting && source == "manual",
                canConnect = address.isNotBlank() && !isConnecting,
                error = error.takeIf { source == "manual" },
                onConnect = { onConnectManual(address) },
                onCancel = onCancelConnect
            )
        }
    }
}

private fun isLaptopName(name: String): Boolean {
    val low = name.lowercase()
    return "macbook" in low || "laptop" in low || "notebook" in low || "thinkpad" in low || "matebook" in low
}

private fun savedDeviceSubtitle(entry: DeviceBookEntry): String? {
    if (entry.connectionMode == ConnectionMode.TAILSCALE && entry.tailscaleAddress.isNotBlank()) {
        return "Tailscale · ${entry.tailscaleAddress}"
    }
    if (entry.deviceCode.length == 9) {
        val formatted = entry.deviceCode.chunked(3).joinToString(" ")
        val isPasswordless = entry.savedPin.isBlank() &&
            (entry.cloudHostId.isNotBlank() || entry.endpointId.length == 64 || entry.remoteDeviceId.isNotBlank())
        return if (isPasswordless) {
            "$formatted · 免扫码直连"
        } else {
            formatted
        }
    }
    val rawTarget = entry.connectionTarget.trim()
    if (rawTarget.length == 64 && rawTarget.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) {
        return "云端已同步 · 一键免扫码直连"
    }
    val target = entry.displayTarget
    if (target.isNotBlank() && target != entry.displayAlias) {
        return target
    }
    return null
}

internal fun isPeerInDeviceBook(peer: DiscoveredPeer, book: List<DeviceBookEntry>): Boolean {
    val peerCode = peer.deviceCode.filter { it.isDigit() }
    val peerEp = peer.endpointId.trim()
    return book.any { entry ->
        (peerEp.length == 64 && (entry.endpointId.equals(peerEp, ignoreCase = true) ||
            entry.target.equals(peerEp, ignoreCase = true))) ||
            (peerCode.length == 9 && entry.deviceCode == peerCode) ||
            (peer.deviceId.isNotBlank() && entry.remoteDeviceId == peer.deviceId)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SavedDeviceOptionsSheet(
    entry: DeviceBookEntry,
    cloudHost: CloudDeviceItem? = null,
    tailscaleReady: Boolean,
    onSave: (ConnectionMode, String) -> Unit,
    onToggleFavorite: () -> Unit,
    onUnbindCloudHost: (() -> Unit)? = null,
    onRemove: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    var mode by rememberSaveable(entry.id) { mutableStateOf(entry.connectionMode) }
    var address by rememberSaveable(entry.id) { mutableStateOf(entry.tailscaleAddress) }
    var confirmRemove by rememberSaveable(entry.id) { mutableStateOf(false) }
    var confirmUnbind by rememberSaveable(entry.id) { mutableStateOf(false) }

    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = metal.plateMid, contentColor = metal.ink) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(start = 20.dp, end = 20.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text(entry.displayAlias, fontSize = 19.sp, fontWeight = FontWeight.Medium, color = colors.ink)
            Text(tr("connection.mode"), fontSize = 13.sp, color = colors.muted)
            ConnectionModePicker(mode, onSelect = { mode = it })
            if (mode == ConnectionMode.TAILSCALE) {
                OutlinedTextField(
                    value = address,
                    onValueChange = { address = it },
                    label = { Text(tr("connection.tailscale_address")) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                if (!tailscaleReady) ConnectionMessage(tr("connection.tailscale_enable_phone"))
            } else if (!entry.dingPinAvailable) {
                ConnectionMessage(tr("connection.dingpin_enable_computer"))
            } else if (entry.target.isNotBlank()) {
                Text(entry.copy(connectionMode = mode).displayTarget, fontSize = 13.sp, color = colors.muted)
            }
            val needsSave = mode != entry.connectionMode || address.trim() != entry.tailscaleAddress
            TextButton(
                onClick = {
                    onSave(mode, address)
                    onDismiss()
                },
                enabled = needsSave,
                modifier = Modifier.align(Alignment.End)
            ) { Text(tr("btn.save")) }

            HorizontalDivider(color = colors.border)
            TextButton(onClick = onToggleFavorite) {
                Text(tr(if (entry.favorite) "lobby.unfavorite" else "lobby.favorite"))
            }
            if (onUnbindCloudHost != null && cloudHost != null) {
                TextButton(onClick = { confirmUnbind = true }) {
                    Text(tr("hosts.unbind_btn"), color = colors.vermilion)
                }
            } else {
                TextButton(onClick = { confirmRemove = true }) {
                    Text(tr("btn.delete"), color = colors.vermilion)
                }
            }
        }

        if (confirmUnbind && onUnbindCloudHost != null) {
            AlertDialog(
                onDismissRequest = { confirmUnbind = false },
                title = { Text(tr("hosts.unbind_confirm_title")) },
                text = { Text("${entry.displayAlias}\n\n${tr("hosts.unbind_confirm_body")}") },
                confirmButton = {
                    TextButton(onClick = {
                        confirmUnbind = false
                        onUnbindCloudHost()
                        onDismiss()
                    }) {
                        Text(tr("hosts.unbind_btn"), color = colors.vermilion)
                    }
                },
                dismissButton = {
                    TextButton(onClick = { confirmUnbind = false }) { Text(tr("btn.cancel")) }
                }
            )
        }

        if (confirmRemove) {
            AlertDialog(
                onDismissRequest = { confirmRemove = false },
                title = { Text(tr("lobby.remove_confirm")) },
                text = { Text(entry.displayAlias) },
                confirmButton = {
                    TextButton(onClick = {
                        onRemove()
                        onDismiss()
                    }) {
                        Text(tr("btn.delete"), color = colors.vermilion)
                    }
                },
                dismissButton = {
                    TextButton(onClick = { confirmRemove = false }) { Text(tr("btn.cancel")) }
                }
            )
        }
    }
}

@Composable
internal fun ConnectionModePicker(mode: ConnectionMode, enabled: Boolean = true, onSelect: (ConnectionMode) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        ConnectionMode.entries.forEach { choice ->
            FilterChip(
                selected = choice == mode,
                onClick = { onSelect(choice) },
                enabled = enabled,
                label = { Text(choice.label) }
            )
        }
    }
}

@Composable
private fun DeviceConnectionActions(
    entry: DeviceBookEntry,
    tailscaleReady: Boolean,
    isConnecting: Boolean,
    isSource: Boolean,
    error: String?,
    onMode: (ConnectionMode) -> Unit,
    onAddress: (String) -> Unit,
    onConnect: () -> Unit,
    onCancel: () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        ConnectionModePicker(entry.connectionMode, !isConnecting, onMode)
        val tailnet = entry.connectionMode == ConnectionMode.TAILSCALE
        if (tailnet && !isConnecting) {
            var address by rememberSaveable(entry.id, entry.tailscaleAddress) { mutableStateOf(entry.tailscaleAddress) }
            OutlinedTextField(
                value = address,
                onValueChange = { address = it },
                label = { Text(tr("connection.tailscale_address")) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )
            if (!tailscaleReady && error == null) ConnectionMessage(tr("connection.tailscale_enable_phone"))
            if (address != entry.tailscaleAddress) {
                TextButton(onClick = { onAddress(address) }) { Text(tr("btn.save")) }
            }
            ConnectionAction(false, address.isNotBlank() && address == entry.tailscaleAddress, error, onConnect, onCancel)
        } else {
            if (!tailnet && !entry.dingPinAvailable && !isConnecting && error == null) {
                ConnectionMessage(tr("connection.dingpin_enable_computer"))
            }
            ConnectionAction(isConnecting && isSource, !isConnecting && entry.dingPinAvailable, error, onConnect, onCancel)
        }
    }
}

@Composable
private fun ConnectionMessage(message: String) {
    val colors = LocalDingPinColors.current
    Text(message, style = androidx.compose.material3.MaterialTheme.typography.bodySmall, color = colors.vermilion)
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ConnectionAction(
    isConnecting: Boolean,
    canConnect: Boolean,
    error: String?,
    onConnect: () -> Unit,
    onCancel: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val visibilityRequester = remember { BringIntoViewRequester() }
    LaunchedEffect(isConnecting) {
        if (isConnecting) visibilityRequester.bringIntoView()
    }
    if (isConnecting) {
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .bringIntoViewRequester(visibilityRequester),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            CircularProgressIndicator(modifier = Modifier.size(17.dp), strokeWidth = 2.dp, color = colors.azure)
            Text(tr("btn.connecting"), color = colors.ink, modifier = Modifier.weight(1f))
            TextButton(onClick = onCancel) { Text(tr("btn.cancel")) }
        }
    } else {
        error?.let { ConnectionMessage(it) }
        Button(
            onClick = onConnect,
            enabled = canConnect,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp),
            shape = CircleShape,
            colors = ButtonDefaults.buttonColors(containerColor = colors.ctaStart, contentColor = colors.ctaInk)
        ) {
            Text(tr("btn.connect"))
        }
    }
}
