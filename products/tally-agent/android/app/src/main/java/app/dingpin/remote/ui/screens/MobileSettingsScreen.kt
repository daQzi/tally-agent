package app.dingpin.remote.ui.screens

import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.Hub
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Restore
import androidx.compose.material.icons.rounded.Smartphone
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.update.AppUpdater
import app.dingpin.remote.ui.components.LinkDiagnosticsSheet
import app.dingpin.remote.ui.components.UpdateSection
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.DingPinThemeMode
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.PrismBrandMark
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import ren.onekb.openuu.AppLanguage
import ren.onekb.openuu.ConnectionMode
import ren.onekb.openuu.L10n
import ren.onekb.openuu.NetworkOperationsSettings
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.RemoteBezelMode
import ren.onekb.openuu.StreamQualityPreset
import ren.onekb.openuu.TouchMode
import ren.onekb.openuu.VideoFitMode
import ren.onekb.openuu.tr

private enum class SettingsRoute {
    ROOT,
    CONNECTION,
    CONTROLS,
    BEZEL,
    APPEARANCE,
    LANGUAGE,
    ABOUT
}

internal data class DingPinNavTabItem(
    val label: String,
    val icon: ImageVector,
    val selected: Boolean,
    val showBadgeDot: Boolean = false,
    val onClick: () -> Unit
)

@Composable
internal fun DingPinBottomNavBar(
    items: List<DingPinNavTabItem>,
    colors: DingPinColors
) {
    // Porcelain Deck signature floating hairline tab capsule
    Box(
        modifier = Modifier
            .navigationBarsPadding()
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 10.dp)
    ) {
        Surface(
            color = colors.surface,
            shape = CircleShape,
            border = BorderStroke(0.6.dp, colors.border),
            shadowElevation = if (colors.isDark) 0.dp else 6.dp,
            modifier = Modifier.fillMaxWidth().height(64.dp)
        ) {
            Row(
                Modifier.fillMaxSize().padding(6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                items.forEach { item ->
                    Column(
                        Modifier
                            .weight(1f)
                            .fillMaxSize()
                            .clip(CircleShape)
                            .background(if (item.selected) colors.recessed else Color.Transparent)
                            .clickable(onClick = item.onClick),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Box(contentAlignment = Alignment.TopEnd) {
                            Icon(
                                item.icon,
                                contentDescription = null,
                                tint = if (item.selected) colors.ink else colors.muted,
                                modifier = Modifier.size(20.dp)
                            )
                            if (item.showBadgeDot) {
                                Box(
                                    Modifier
                                        .size(6.dp)
                                        .background(colors.vermilion, CircleShape)
                                )
                            }
                        }
                        Spacer(Modifier.height(2.dp))
                        Text(
                            item.label,
                            color = if (item.selected) colors.ink else colors.muted,
                            fontSize = 11.5.sp,
                            fontWeight = if (item.selected) FontWeight.SemiBold else FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun MobileSettingsScreen(
    viewModel: OpenUUViewModel,
    isConnected: Boolean,
    defaultDiagTarget: String = "",
    defaultDiagPin: String = "",
    defaultDiagMode: ConnectionMode = ConnectionMode.DINGPIN
) {
    val colors = LocalDingPinColors.current
    val quality by viewModel.streamQualityPreset.collectAsState()
    val highRefreshEnabled by viewModel.highRefreshEnabled.collectAsState()
    val videoFit by viewModel.videoFitMode.collectAsState()
    val touchMode by viewModel.touchMode.collectAsState()
    val tailscaleReady by viewModel.tailscaleReady.collectAsState()
    val virtualDisplayEnabled by viewModel.virtualDisplayEnabled.collectAsState()
    val dedicatedAvailable by viewModel.supportsVirtualDisplay.collectAsState()
    val layoutSpec by viewModel.snugSpec.collectAsState()
    val layoutControl by viewModel.allowControl.collectAsState()
    var showLayouts by remember { mutableStateOf(false) }
    val layout = if (!layoutSpec.enabled) "original" else if (dedicatedAvailable && virtualDisplayEnabled) "dedicated" else "fit"
    if (showLayouts && isConnected && layoutControl) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { showLayouts = false },
            title = { Text(tr("settings.layout")) },
            text = {
                Column {
                    val options = if (dedicatedAvailable) listOf("dedicated", "fit", "original") else listOf("fit", "original")
                    options.forEach { mode ->
                        androidx.compose.material3.TextButton(onClick = {
                            viewModel.setDisplayMode(mode)
                            showLayouts = false
                        }) { Text(tr("settings.$mode")) }
                    }
                }
            },
            confirmButton = {}
        )
    }
    val remoteBezelMode by viewModel.remoteBezelMode.collectAsState()
    val autoReconnect by viewModel.autoReconnectLastMac.collectAsState()
    val themeMode by viewModel.themeMode.collectAsState()
    val appLanguage by viewModel.appLanguage.collectAsState()
    val updateChannel by viewModel.updateChannel.collectAsState()
    val updateUiState by viewModel.updateUiState.collectAsState()
    val directOnlyNoRelay by viewModel.directOnlyNoRelay.collectAsState()
    val deviceBook by viewModel.deviceBook.collectAsState()
    val diagnosticDevice = deviceBook.maxByOrNull { it.lastConnectedMs }
    val diagIsRunning by viewModel.diagIsRunning.collectAsState()
    val diagProgress by viewModel.diagProgressText.collectAsState()
    val diagReport by viewModel.diagReport.collectAsState()
    val diagEvaluated by viewModel.diagEvaluated.collectAsState()

    var route by rememberSaveable { mutableStateOf(SettingsRoute.ROOT) }
    var showDiagSheet by rememberSaveable { mutableStateOf(false) }
    var showOperations by remember { mutableStateOf(false) }

    val themeLabel = when (themeMode) {
        DingPinThemeMode.AUTO -> tr("theme.system")
        DingPinThemeMode.LIGHT -> tr("theme.light")
        DingPinThemeMode.DARK -> tr("theme.dark")
    }

    when (route) {
        SettingsRoute.ROOT -> {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .padding(bottom = 22.dp),
                verticalArrangement = Arrangement.spacedBy(BrushedReelTokens.sectionGap.dp)
            ) {
                WorkbenchTitle(tr("mobile.tab.mine"), colors)
                MobileAccountPlate(viewModel = viewModel)

                SettingsSectionGroup(
                    title = tr("connection.device_group"),
                    colors = colors
                ) {
                    SettingsActionRow(
                        icon = Icons.Rounded.Speed,
                        iconTint = colors.ink,
                        iconBg = Color.Transparent,
                        title = tr("tab.link_diagnostics"),
                        colors = colors,
                        onClick = { showDiagSheet = true }
                    )
                    SettingsRowDivider(colors)
                    SettingsToggleRow(
                        icon = Icons.Rounded.Bolt,
                        iconTint = colors.ink,
                        iconBg = Color.Transparent,
                        title = tr("pair.auto_reconnect"),
                        subtitle = tr("connection.reconnect_method"),
                        checked = autoReconnect,
                        colors = colors,
                        onCheckedChange = { viewModel.setAutoReconnectLastMac(it) }
                    )
                }

                // Group 1: Remote Experience (streamlined: frameless default, no bezel or offline clutter)
                SettingsSectionGroup(
                    title = tr("settings.group_remote"),
                    colors = colors
                ) {
                    SettingsNavigationRow(
                        icon = Icons.Rounded.Tune,
                        iconTint = colors.ink,
                        iconBg = Color.Transparent,
                        title = tr("workspace.display_controls"),
                        value = quality.shortLabel,
                        colors = colors,
                        onClick = { route = SettingsRoute.CONTROLS }
                    )
                    if (isConnected && layoutControl) {
                        SettingsRowDivider(colors)
                        SettingsNavigationRow(
                            icon = Icons.Rounded.DesktopMac,
                            iconTint = colors.ink,
                            iconBg = Color.Transparent,
                            title = tr("settings.layout"),
                            value = tr("settings.$layout"),
                            colors = colors,
                            onClick = { showLayouts = true }
                        )
                    }
                }

                // Group 2: General
                SettingsSectionGroup(
                    title = tr("settings.group_general"),
                    colors = colors
                ) {
                    SettingsNavigationRow(
                        icon = Icons.Rounded.Palette,
                        iconTint = colors.ink,
                        iconBg = Color.Transparent,
                        title = tr("theme.title"),
                        value = themeLabel,
                        colors = colors,
                        onClick = { route = SettingsRoute.APPEARANCE }
                    )
                    SettingsRowDivider(colors)
                    SettingsNavigationRow(
                        icon = Icons.Rounded.Language,
                        iconTint = colors.ink,
                        iconBg = Color.Transparent,
                        title = tr("lang.title"),
                        value = L10n.displayLabel(appLanguage),
                        colors = colors,
                        onClick = { route = SettingsRoute.LANGUAGE }
                    )
                    SettingsRowDivider(colors)
                    SettingsNavigationRow(
                        icon = Icons.Rounded.Info,
                        iconTint = colors.ink,
                        iconBg = Color.Transparent,
                        title = tr("update.about_title"),
                        value = "v${AppUpdater.currentVersion()}",
                        colors = colors,
                        onClick = { route = SettingsRoute.ABOUT }
                    )
                }
            }
        }

        SettingsRoute.CONNECTION -> {
            SettingsSubPageContainer(
                title = diagnosticDevice?.displayAlias ?: tr("connection.mode"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                diagnosticDevice?.let { device ->
                    ConnectionModePicker(device.connectionMode) { viewModel.changeConnectionMode(device, it) }
                    if (device.connectionMode == ConnectionMode.TAILSCALE) {
                        var address by rememberSaveable(device.id, device.tailscaleAddress) {
                            mutableStateOf(device.tailscaleAddress)
                        }
                        OutlinedTextField(address, { address = it }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                            label = { Text(tr("connection.tailscale_address")) })
                        if (!tailscaleReady) Text(tr("connection.tailscale_enable_phone"), color = colors.muted)
                        Button(enabled = address != device.tailscaleAddress, onClick = {
                            viewModel.changeConnectionMode(device, ConnectionMode.TAILSCALE, address)
                        }) { Text(tr("btn.save")) }
                    } else if (!device.dingPinAvailable) {
                        Text(tr("connection.dingpin_enable_computer"), color = colors.muted)
                    }
                }
            }
        }

        SettingsRoute.CONTROLS -> {
            SettingsSubPageContainer(
                title = tr("workspace.display_controls"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                SettingsSectionGroup(title = tr("ws.quality_header"), colors = colors) {
                    StreamQualityPreset.entries.forEachIndexed { index, preset ->
                        if (index > 0) SettingsRowDivider(colors)
                        SettingsCheckOptionRow(preset.shortLabel, null, preset == quality, colors) {
                            viewModel.selectQuality(preset)
                        }
                    }
                    SettingsRowDivider(colors)
                    SettingsToggleRow(
                        icon = Icons.Rounded.Bolt,
                        iconTint = colors.emerald,
                        iconBg = colors.emeraldSoft,
                        title = tr("ws.high_refresh_title"),
                        subtitle = tr("ws.high_refresh_desc"),
                        checked = highRefreshEnabled,
                        colors = colors,
                        onCheckedChange = viewModel::setHighRefreshEnabled
                    )
                }
                SettingsSectionGroup(title = tr("ws.zoom_label"), colors = colors) {
                    VideoFitMode.entries.forEachIndexed { index, mode ->
                        if (index > 0) SettingsRowDivider(colors)
                        SettingsCheckOptionRow(mode.label, null, mode == videoFit, colors) {
                            if (mode != videoFit) viewModel.toggleVideoFitMode()
                        }
                    }
                }
                SettingsSectionGroup(title = tr("workspace.gestures"), colors = colors) {
                    TouchMode.entries.forEachIndexed { index, mode ->
                        if (index > 0) SettingsRowDivider(colors)
                        SettingsCheckOptionRow(mode.label, null, mode == touchMode, colors) { viewModel.setTouchMode(mode) }
                    }
                }
            }
        }

        SettingsRoute.BEZEL -> {
            SettingsSubPageContainer(
                title = tr("ws.display_frame_title"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                SettingsSectionGroup(title = null, colors = colors) {
                    val modes = listOf(
                        Triple(
                            RemoteBezelMode.HANDHELD_BEZEL,
                            tr("ws.bezel_mode_handheld"),
                            tr("ws.display_frame_sub")
                        ),
                        Triple(
                            RemoteBezelMode.FRAMELESS,
                            tr("ws.bezel_mode_frameless"),
                            tr("ws.bezel_frameless_desc")
                        )
                    )
                    modes.forEachIndexed { index, (mode, title, desc) ->
                        if (index > 0) SettingsRowDivider(colors)
                        SettingsCheckOptionRow(
                            title = title,
                            subtitle = desc,
                            selected = remoteBezelMode == mode,
                            colors = colors,
                            onClick = { viewModel.setRemoteBezelMode(mode) }
                        )
                    }
                }
            }
        }

        SettingsRoute.APPEARANCE -> {
            SettingsSubPageContainer(
                title = tr("theme.title"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                SettingsSectionGroup(title = null, colors = colors) {
                    val items = listOf(
                        DingPinThemeMode.AUTO to tr("theme.system"),
                        DingPinThemeMode.LIGHT to tr("theme.light"),
                        DingPinThemeMode.DARK to tr("theme.dark")
                    )
                    items.forEachIndexed { index, (mode, title) ->
                        if (index > 0) SettingsRowDivider(colors)
                        SettingsCheckOptionRow(
                            title = title,
                            subtitle = null,
                            selected = themeMode == mode,
                            colors = colors,
                            onClick = { viewModel.setThemeMode(mode) }
                        )
                    }
                }
            }
        }

        SettingsRoute.LANGUAGE -> {
            SettingsSubPageContainer(
                title = tr("lang.title"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                SettingsSectionGroup(title = null, colors = colors) {
                    AppLanguage.entries.forEachIndexed { index, lang ->
                        if (index > 0) SettingsRowDivider(colors)
                        SettingsCheckOptionRow(
                            title = L10n.displayLabel(lang),
                            subtitle = null,
                            selected = appLanguage == lang,
                            colors = colors,
                            onClick = { viewModel.setAppLanguage(lang) }
                        )
                    }
                }
            }
        }

        SettingsRoute.ABOUT -> {
            var versionTaps by remember { mutableStateOf(0) }
            var lastVersionTap by remember { mutableStateOf(0L) }
            SettingsSubPageContainer(
                title = tr("update.about_title"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                Surface(
                    color = colors.surface,
                    shape = RoundedCornerShape(18.dp),
                    border = BorderStroke(1.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 22.dp, horizontal = 16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        PrismBrandMark(size = 54.dp)
                        Text(
                            text = tr("app.name"),
                            color = colors.ink,
                            fontSize = 18.sp,
                            fontWeight = FontWeight.Medium
                        )
                        Text(tr("app.tagline"), color = colors.ink, fontSize = 16.sp)
                        Text(
                            text = tr("app.story"),
                            color = colors.muted,
                            fontSize = 15.sp
                        )
                    }
                }

                Surface(
                    color = colors.surface,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Box(modifier = Modifier.padding(14.dp)) {
                        UpdateSection(
                            updateChannel = updateChannel,
                            updateState = updateUiState,
                            colors = colors,
                            onSelectChannel = { viewModel.setUpdateChannel(it) },
                            onCheckForUpdates = { viewModel.checkForUpdates() },
                            onDownloadAndInstall = { viewModel.downloadAndInstallUpdate() },
                            onInstallApk = { viewModel.installDownloadedApk(it) },
                            onVersionTap = {
                                val now = SystemClock.elapsedRealtime()
                                if (now - lastVersionTap >= 2_000) versionTaps = 0
                                lastVersionTap = now
                                versionTaps += 1
                                if (versionTaps == 10) {
                                    versionTaps = 0
                                    showOperations = true
                                }
                            }
                        )
                    }
                }
                if (!ren.onekb.openuu.ManagedNetworkEndpoints.current.isCloudManaged) {
                    SettingsSectionGroup(title = tr("ops.network.selfhost_section"), colors = colors) {
                        Column(
                            modifier = Modifier.fillMaxWidth().padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(tr("ops.network.selfhost_desc"), fontSize = 13.sp, color = colors.muted)
                            OutlinedButton(onClick = { showOperations = true }) {
                                Text(tr("ops.network.title"))
                            }
                        }
                    }
                }
            }
        }
    }

    if (showOperations) {
        NetworkOperationsSheet(
            viewModel = viewModel,
            onOpenDiagnostics = {
                showOperations = false
                showDiagSheet = true
            },
            onDismiss = { showOperations = false }
        )
    }

    if (showDiagSheet) {
        LinkDiagnosticsSheet(
            isRunning = diagIsRunning,
            progressText = diagProgress,
            report = diagReport,
            evaluated = diagEvaluated,
            coordUrl = "",
            relayUrl = "",
            enablePublicFallback = false,
            hasActiveConnection = isConnected,
            defaultTarget = diagnosticDevice?.connectionTarget ?: defaultDiagTarget,
            defaultPin = diagnosticDevice?.savedPin ?: defaultDiagPin,
            defaultMode = diagnosticDevice?.connectionMode ?: defaultDiagMode,
            onRunLive = { if (isConnected) viewModel.startLiveLinkDiagnosis() },
            onRunTarget = { target, pin, mode -> viewModel.startTargetLinkDiagnosis(target, pin, mode) },
            onCancel = { viewModel.cancelLinkDiagnosis() },
            onDismiss = { showDiagSheet = false }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NetworkOperationsSheet(
    viewModel: OpenUUViewModel,
    onOpenDiagnostics: () -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val colors = LocalDingPinColors.current
    val scope = rememberCoroutineScope()
    var draft by remember { mutableStateOf(viewModel.networkOperationsSettings()) }
    var checking by remember { mutableStateOf(false) }
    var checkResult by remember { mutableStateOf<Int?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    val logExport = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
        if (uri != null) scope.launch {
            val log = viewModel.diagnosticLog()
            val success = withContext(Dispatchers.IO) {
                runCatching {
                    val output = context.contentResolver.openOutputStream(uri) ?: return@runCatching false
                    output.bufferedWriter().use { it.write(log) }
                    true
                }.getOrDefault(false)
            }
            message = if (success) "ops.network.exported" else "ops.network.export_failed"
        }
    }
    fun update(value: NetworkOperationsSettings) {
        draft = value
        checkResult = null
        message = null
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surface,
        contentColor = colors.ink
    ) {
        Column(
            Modifier.fillMaxWidth().imePadding().navigationBarsPadding()
                .verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            var discovering by remember { mutableStateOf(false) }
            Text(
                tr(
                    if (ren.onekb.openuu.ManagedNetworkEndpoints.current.isCloudManaged) "ops.network.title"
                    else "ops.network.selfhost_section"
                ),
                fontSize = 20.sp,
                fontWeight = FontWeight.Medium
            )
            Text(tr("ops.network.selfhost_desc"), fontSize = 12.sp, color = colors.muted)
            OutlinedTextField(
                draft.coordUrl, { update(draft.copy(coordUrl = it)) },
                modifier = Modifier.fillMaxWidth(), label = { Text(tr("ops.network.coord")) },
                singleLine = true, enabled = !checking && !discovering,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri)
            )
            OutlinedTextField(
                draft.relayUrl, { update(draft.copy(relayUrl = it)) },
                modifier = Modifier.fillMaxWidth(), label = { Text(tr("ops.network.relay")) },
                singleLine = true, enabled = !checking && !discovering,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri)
            )
            OutlinedTextField(
                draft.relayToken, { update(draft.copy(relayToken = it)) },
                modifier = Modifier.fillMaxWidth(), label = { Text(tr("ops.network.token")) },
                singleLine = true, enabled = !checking && !discovering,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                visualTransformation = PasswordVisualTransformation()
            )
            TextButton(onClick = {
                scope.launch {
                    discovering = true
                    checkResult = null
                    message = null
                    val resp = viewModel.fetchSelfHostedBootstrap(draft.coordUrl)
                    discovering = false
                    if (resp.optBoolean("ok", false)) {
                        val discoveredCoord = resp.optString("coord_url").ifBlank { draft.coordUrl.trim() }
                        val relaysArr = resp.optJSONArray("relay_urls")
                        val relays = buildList {
                            if (relaysArr != null) {
                                for (i in 0 until relaysArr.length()) {
                                    relaysArr.optString(i).trim().takeIf(String::isNotEmpty)?.let(::add)
                                }
                            }
                        }
                        draft = draft.copy(
                            coordUrl = discoveredCoord,
                            relayUrl = if (relays.isNotEmpty()) relays.joinToString(",") else draft.relayUrl
                        )
                        message = "ops.network.discover_ok"
                    } else {
                        message = "ops.network.discover_failed"
                    }
                }
            }, enabled = !checking && !discovering && draft.coordUrl.isNotBlank()) {
                Text(tr(if (discovering) "ops.network.discovering" else "ops.network.discover"))
                if (discovering) CircularProgressIndicator(Modifier.padding(start = 8.dp).size(16.dp), strokeWidth = 2.dp)
            }
            TextButton(onClick = {
                scope.launch {
                    checking = true
                    checkResult = null
                    message = null
                    val response = viewModel.checkNetworkOperations(draft)
                    checking = false
                    if (response >= 0) checkResult = response
                    else message = if (response == -3) "ops.network.invalid" else "ops.network.test_failed"
                }
            }, enabled = !checking && !discovering) {
                Text(tr("ops.network.test"))
                if (checking) CircularProgressIndicator(Modifier.padding(start = 8.dp).size(16.dp), strokeWidth = 2.dp)
            }
            checkResult?.let { result ->
                val coordConfigured = (result and 4 != 0) || draft.coordUrl.isNotBlank()
                val relayConfigured = (result and 8 != 0) || draft.relayUrl.isNotBlank()
                val coord = when {
                    !coordConfigured -> "ops.network.unconfigured"
                    result and 1 != 0 -> "ops.network.reachable"
                    else -> "ops.network.unreachable"
                }
                val relay = when {
                    !relayConfigured -> "ops.network.unconfigured"
                    result and 2 != 0 -> "ops.network.reachable"
                    else -> "ops.network.unreachable"
                }
                Text(tr("ops.network.coord") + " · " + tr(coord), color = colors.muted)
                Text(tr("ops.network.relay") + " · " + tr(relay), color = colors.muted)
            }
            TextButton(onClick = { update(NetworkOperationsSettings.defaults()) }, enabled = !checking) {
                Text(tr("ops.network.restore"))
            }
            HorizontalDivider(color = colors.border)
            TextButton(onClick = onOpenDiagnostics) { Text(tr("tab.link_diagnostics")) }
            TextButton(onClick = { logExport.launch("Tally-Diagnostics.txt") }) {
                Text(tr("ops.network.export"))
            }
            message?.let { Text(tr(it), color = colors.muted) }
            Button(onClick = {
                message = when (viewModel.saveNetworkOperations(draft)) {
                    0 -> "ops.network.saved"
                    -3 -> "ops.network.invalid"
                    else -> "ops.network.save_failed"
                }
            }, enabled = !checking, modifier = Modifier.fillMaxWidth()) {
                Text(tr("common.save"))
            }
        }
    }
}

@Composable
private fun SettingsSubPageContainer(
    title: String,
    colors: DingPinColors,
    onBack: () -> Unit,
    content: @Composable ColumnScope.() -> Unit
) {
    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            IconButton(onClick = onBack) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = tr("btn.back"),
                    tint = colors.ink
                )
            }
            Text(
                text = title,
                color = colors.ink,
                fontSize = 18.sp,
                fontWeight = FontWeight.Medium
            )
        }
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            content = content
        )
    }
}

@Composable
private fun SettingsSectionGroup(
    title: String?,
    colors: DingPinColors,
    content: @Composable ColumnScope.() -> Unit
) {
    Column(Modifier.padding(horizontal = BrushedReelTokens.pageMargin.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (!title.isNullOrBlank()) {
            Text(
                text = title,
                color = colors.muted,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
        }
        Surface(
            color = colors.surface,
            shape = RoundedCornerShape(22.dp),
            border = BorderStroke(0.6.dp, colors.border),
            shadowElevation = if (colors.isDark) 0.dp else 2.dp,
            modifier = Modifier.fillMaxWidth()
        ) {
            Column(modifier = Modifier.fillMaxWidth(), content = content)
        }
    }
}

@Composable
private fun SettingsRowDivider(colors: DingPinColors) {
    HorizontalDivider(
        color = colors.border,
        thickness = 0.5.dp,
        modifier = Modifier.padding(start = 52.dp)
    )
}

@Composable
private fun SettingsIconBadge(
    icon: ImageVector,
    tint: Color,
    bg: Color
) {
    Box(
        modifier = Modifier.size(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Icon(imageVector = icon, contentDescription = null, tint = tint, modifier = Modifier.size(19.dp))
    }
}

@Composable
private fun SettingsNavigationRow(
    icon: ImageVector,
    iconTint: Color,
    iconBg: Color,
    title: String,
    value: String,
    colors: DingPinColors,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        SettingsIconBadge(icon = icon, tint = iconTint, bg = iconBg)
        Text(
            text = title,
            color = colors.ink,
            fontSize = 14.5.sp,
            fontWeight = FontWeight.Medium,
            modifier = Modifier.weight(1f)
        )
        if (value.isNotBlank()) {
            Text(
                text = value,
                color = colors.muted,
                fontSize = 13.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
        Icon(
            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = null,
            tint = colors.muted,
            modifier = Modifier.size(18.dp)
        )
    }
}

@Composable
private fun SettingsToggleRow(
    icon: ImageVector,
    iconTint: Color,
    iconBg: Color,
    title: String,
    subtitle: String?,
    checked: Boolean,
    colors: DingPinColors,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        SettingsIconBadge(icon = icon, tint = iconTint, bg = iconBg)
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, color = colors.ink, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
            if (!subtitle.isNullOrBlank()) {
                Text(text = subtitle, color = colors.muted, fontSize = 11.5.sp, lineHeight = 15.sp)
            }
        }
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(checkedTrackColor = colors.vermilion)
        )
    }
}

@Composable
private fun SettingsActionRow(
    icon: ImageVector,
    iconTint: Color,
    iconBg: Color,
    title: String,
    colors: DingPinColors,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 52.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        SettingsIconBadge(icon = icon, tint = iconTint, bg = iconBg)
        Text(
            text = title,
            color = colors.ink,
            fontSize = 14.5.sp,
            fontWeight = FontWeight.Medium,
            modifier = Modifier.weight(1f)
        )
    }
}

@Composable
private fun SettingsCheckOptionRow(
    title: String,
    subtitle: String?,
    selected: Boolean,
    colors: DingPinColors,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 50.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, color = colors.ink, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
            if (!subtitle.isNullOrBlank()) {
                Text(text = subtitle, color = colors.muted, fontSize = 11.5.sp, lineHeight = 15.sp)
            }
        }
        if (selected) {
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = colors.azure,
                modifier = Modifier.size(18.dp)
            )
        }
    }
}
