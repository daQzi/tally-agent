package app.dingpin.remote.ui.screens

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import app.dingpin.remote.core.diagnostics.AiTroubleshootPromptBuilder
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
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.AlertDialog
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
import app.dingpin.remote.ui.components.FlightDeckHairline
import app.dingpin.remote.ui.components.FlightDeckRisingSheet
import app.dingpin.remote.ui.components.FlightDeckStageSurface
import app.dingpin.remote.ui.components.HoldToConfirmFillButton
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
import ren.onekb.openuu.StreamQualityPreset
import ren.onekb.openuu.tr

private enum class SettingsRoute {
    ROOT,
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
    colors: DingPinColors,
    modifier: Modifier = Modifier
) {
    // Flight Deck Floating Capsule Tab Bar (DESIGN.md §4):
    // Floats transparently with soft shadow over bottom content — no opaque slab cutting across the screen.
    Box(
        modifier = modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 10.dp)
    ) {
        Surface(
            color = colors.dockGlass,
            shape = CircleShape,
            shadowElevation = if (colors.isDark) 8.dp else 12.dp,
            border = BorderStroke(0.6.dp, colors.border),
            modifier = Modifier
                .fillMaxWidth()
                .height(62.dp)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 6.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                items.forEach { item ->
                    val fg = if (item.selected) colors.selectedViolet else colors.ink
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxSize()
                            .clip(CircleShape)
                            .background(if (item.selected) colors.tabWell else Color.Transparent)
                            .clickable(onClick = item.onClick)
                            .padding(horizontal = 6.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically)
                        ) {
                            Box(contentAlignment = Alignment.TopEnd) {
                                Icon(
                                    item.icon,
                                    contentDescription = item.label,
                                    tint = fg,
                                    modifier = Modifier.size(21.dp)
                                )
                                if (item.showBadgeDot) {
                                    Box(
                                        Modifier
                                            .size(7.dp)
                                            .clip(CircleShape)
                                            .background(colors.stateAlert)
                                    )
                                }
                            }
                            Text(
                                item.label,
                                color = fg,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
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
    val context = LocalContext.current
    val cloudUi by viewModel.cloudUiState.collectAsState()
    val quality by viewModel.streamQualityPreset.collectAsState()
    val autoReconnect by viewModel.autoReconnectLastMac.collectAsState()
    val offlinePushGuard by viewModel.offlinePushGuardEnabled.collectAsState()
    val offlineWakeBoost by viewModel.offlineWakeBoostEnabled.collectAsState()
    val alertHideDetails by viewModel.alertHideDetailsEnabled.collectAsState()
    val themeMode by viewModel.themeMode.collectAsState()
    val appLanguage by viewModel.appLanguage.collectAsState()
    val updateChannel by viewModel.updateChannel.collectAsState()
    val updateUiState by viewModel.updateUiState.collectAsState()
    val deviceBook by viewModel.deviceBook.collectAsState()
    val diagnosticDevice = deviceBook.maxByOrNull { it.lastConnectedMs }
    val diagIsRunning by viewModel.diagIsRunning.collectAsState()
    val diagProgress by viewModel.diagProgressText.collectAsState()
    val diagReport by viewModel.diagReport.collectAsState()
    val diagEvaluated by viewModel.diagEvaluated.collectAsState()

    val prefs = remember(context) { context.getSharedPreferences("tally_mobile_prefs", Context.MODE_PRIVATE) }
    var macNativeGestures by remember { mutableStateOf(prefs.getBoolean("mac_native_gestures", false)) }
    var unlimitedDirectQuality by remember { mutableStateOf(prefs.getBoolean("unlimited_direct_quality", false)) }

    var route by rememberSaveable { mutableStateOf(SettingsRoute.ROOT) }
    var showDiagSheet by rememberSaveable { mutableStateOf(false) }
    var showPushSelfCheckSheet by rememberSaveable { mutableStateOf(false) }
    var showOperations by remember { mutableStateOf(false) }
    var showLogoutConfirm by remember { mutableStateOf(false) }
    var permRefreshTick by remember { mutableStateOf(0) }
    val batchPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        permRefreshTick++
        viewModel.showToast("权限状态已更新")
    }

    BackHandler(enabled = route != SettingsRoute.ROOT) {
        route = SettingsRoute.ROOT
    }

    val themeLabel = when (themeMode) {
        DingPinThemeMode.AUTO -> tr("theme.system")
        DingPinThemeMode.LIGHT -> tr("theme.light")
        DingPinThemeMode.DARK -> tr("theme.dark")
    }

    when (route) {
        SettingsRoute.ROOT -> {
            FlightDeckStageSurface(modifier = Modifier.fillMaxSize()) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(16.dp)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp)
                            .padding(top = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = tr("mobile.tab.mine"),
                            color = colors.ink,
                            fontSize = 24.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = (-0.4).sp
                        )
                        Text(
                            text = "v${AppUpdater.currentVersion()}",
                            color = colors.tertiary,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium
                        )
                    }

                    MobileAccountPlate(viewModel = viewModel)

                    FlightDeckRisingSheet(
                        title = tr("mobile.settings.section_remote"),
                        meta = tr("settings.group_general")
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(bottom = 112.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            // Group 1: Remote Control preferences (aligned 1:1 with iOS)
                            SettingsSectionGroup(
                                title = null,
                                colors = colors
                            ) {
                                SettingsToggleRow(
                                    icon = Icons.Rounded.Bolt,
                                    iconTint = colors.ink,
                                    title = tr("pair.auto_reconnect"),
                                    subtitle = null,
                                    checked = autoReconnect,
                                    colors = colors,
                                    onCheckedChange = { viewModel.setAutoReconnectLastMac(it) }
                                )
                                SettingsRowDivider(colors)
                                SettingsInlineQualityRow(
                                    currentPreset = quality,
                                    colors = colors,
                                    onSelectPreset = { preset ->
                                        if (quality != preset) {
                                            viewModel.selectQuality(preset)
                                        }
                                    }
                                )
                                SettingsRowDivider(colors)
                                SettingsToggleRow(
                                    icon = Icons.Rounded.TouchApp,
                                    iconTint = colors.ink,
                                    title = tr("mobile.settings.mac_native_gestures"),
                                    subtitle = null,
                                    checked = macNativeGestures,
                                    colors = colors,
                                    onCheckedChange = {
                                        macNativeGestures = it
                                        prefs.edit().putBoolean("mac_native_gestures", it).apply()
                                        viewModel.refreshRemotePreferences()
                                    }
                                )
                                SettingsRowDivider(colors)
                                SettingsToggleRow(
                                    icon = Icons.Rounded.AutoAwesome,
                                    iconTint = colors.ink,
                                    title = tr("mobile.settings.unlimited_quality"),
                                    subtitle = null,
                                    checked = unlimitedDirectQuality,
                                    colors = colors,
                                    onCheckedChange = {
                                        unlimitedDirectQuality = it
                                        prefs.edit().putBoolean("unlimited_direct_quality", it).apply()
                                        viewModel.refreshRemotePreferences()
                                    }
                                )
                            }

                            // Group 2: General & Notifications
                            SettingsSectionGroup(
                                title = tr("settings.group_general"),
                                colors = colors
                            ) {
                                val pushHealth = remember(permRefreshTick, offlinePushGuard, cloudUi.isLoggedIn) {
                                    app.dingpin.remote.core.notify.PushDeliveryDiagnostics.inspect(
                                        context = context,
                                        guardServiceEnabled = offlinePushGuard,
                                        loggedIn = cloudUi.isLoggedIn
                                    )
                                }
                                SettingsToggleRow(
                                    icon = Icons.Rounded.Notifications,
                                    iconTint = colors.stateOk,
                                    title = "离线后台推送守护",
                                    subtitle = "事件驱动长连，锁屏或断开电脑后仍实时接收 Agent 提醒",
                                    checked = offlinePushGuard,
                                    colors = colors,
                                    onCheckedChange = {
                                        viewModel.setOfflinePushGuardEnabled(it)
                                        permRefreshTick++
                                    }
                                )
                                SettingsRowDivider(colors)
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.Notifications,
                                    iconTint = if (pushHealth.readyCount == pushHealth.totalChecks) colors.stateOk else colors.stateAlert,
                                    title = "通知与保活自检",
                                    value = if (pushHealth.readyCount == pushHealth.totalChecks) {
                                        "${pushHealth.readyCount}/${pushHealth.totalChecks} 就绪"
                                    } else {
                                        "待优化 · ${pushHealth.readyCount}/${pushHealth.totalChecks}"
                                    },
                                    colors = colors,
                                    onClick = { showPushSelfCheckSheet = true }
                                )
                                val hasSavedUnlock by viewModel.hasSavedUnlockCredential.collectAsState()
                                if (hasSavedUnlock) {
                                    SettingsRowDivider(colors)
                                    SettingsNavigationRow(
                                        icon = Icons.Rounded.Lock,
                                        iconTint = colors.stateAlert,
                                        title = "清除当前电脑指纹解锁密码",
                                        value = "已加密保存",
                                        colors = colors,
                                        onClick = { viewModel.clearSavedUnlockCredential() }
                                    )
                                }
                                SettingsRowDivider(colors)
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.Palette,
                                    iconTint = colors.ink,
                                    title = tr("theme.title"),
                                    value = themeLabel,
                                    colors = colors,
                                    onClick = { route = SettingsRoute.APPEARANCE }
                                )
                                SettingsRowDivider(colors)
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.Language,
                                    iconTint = colors.ink,
                                    title = tr("lang.title"),
                                    value = L10n.displayLabel(appLanguage),
                                    colors = colors,
                                    onClick = { route = SettingsRoute.LANGUAGE }
                                )
                            }

                            // Group 3: Advanced & About
                            SettingsSectionGroup(
                                title = tr("mobile.settings.section_advanced"),
                                colors = colors
                            ) {
                                val permSummary = remember(permRefreshTick) {
                                    val notifOk = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                                        ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                                    val micOk = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                                    val camOk = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
                                    val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                                    val keepAliveOk = pm?.isIgnoringBatteryOptimizations(context.packageName) ?: true
                                    val readyCount = listOf(notifOk, micOk, camOk, keepAliveOk).count { it }
                                    "$readyCount/4 已就绪"
                                }
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.Bolt,
                                    iconTint = colors.ink,
                                    title = "权限与后台保活",
                                    value = permSummary,
                                    colors = colors,
                                    onClick = {
                                        val missing = buildList {
                                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                                            ) add(Manifest.permission.POST_NOTIFICATIONS)
                                            if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                                                add(Manifest.permission.RECORD_AUDIO)
                                            }
                                            if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                                                add(Manifest.permission.CAMERA)
                                            }
                                        }
                                        if (missing.isNotEmpty()) {
                                            batchPermLauncher.launch(missing.toTypedArray())
                                        } else {
                                            runCatching {
                                                context.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                                            }.onFailure {
                                                runCatching {
                                                    context.startActivity(
                                                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                                            data = Uri.parse("package:${context.packageName}")
                                                        }
                                                    )
                                                }
                                            }
                                            permRefreshTick++
                                        }
                                    }
                                )
                                SettingsRowDivider(colors)
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.Speed,
                                    iconTint = colors.ink,
                                    title = tr("tab.link_diagnostics"),
                                    value = "",
                                    colors = colors,
                                    onClick = { showDiagSheet = true }
                                )
                                SettingsRowDivider(colors)
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.AutoAwesome,
                                    iconTint = colors.ink,
                                    title = "复制排障信息给 AI",
                                    value = "已脱敏",
                                    colors = colors,
                                    onClick = {
                                        val link = viewModel.linkQuality.value
                                        val connErr = (viewModel.connectionPhase.value as? ren.onekb.openuu.ConnectionPhase.Error)?.reason.orEmpty()
                                        AiTroubleshootPromptBuilder.copyToClipboard(
                                            context = context,
                                            scenario = "Android 权限、推送或远控连接排查",
                                            error = connErr,
                                            extraStatusLines = listOf(
                                                "连接状态: ${viewModel.connectionPhase.value}, link=${link.linkMode.ifBlank { "idle" }}, rttMs=${link.rttMs}",
                                                "已保存电脑数: ${deviceBook.size}, 后台推送保活=$offlinePushGuard"
                                            )
                                        )
                                        viewModel.showToast("已复制脱敏排障信息，可直接粘贴给 AI")
                                    }
                                )
                                SettingsRowDivider(colors)
                                SettingsNavigationRow(
                                    icon = Icons.Rounded.Info,
                                    iconTint = colors.ink,
                                    title = tr("update.about_title"),
                                    value = "v${AppUpdater.currentVersion()}",
                                    colors = colors,
                                    onClick = { route = SettingsRoute.ABOUT }
                                )
                            }

                            // Anti-misclick Hold-to-Confirm Logout (Stringers hold-to-confirm-fill-button)
                            if (cloudUi.isCloudEnabled) {
                                Box(
                                    modifier = Modifier
                                        .padding(horizontal = 16.dp)
                                        .padding(top = 12.dp)
                                ) {
                                    HoldToConfirmFillButton(
                                        text = "长按 ${tr("cloud.account.logout")}",
                                        holdingHint = "继续按住退出账号…",
                                        nudgeText = "请长按 1 秒以防误触",
                                        doneText = "正在退出…",
                                        accentColor = colors.stateAlert,
                                        onConfirmed = { viewModel.cloudAccount.logoutAsync() }
                                    )
                                }
                            }
                        }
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
                Surface(
                    color = colors.surface,
                    shape = RoundedCornerShape(16.dp),
                    border = BorderStroke(0.6.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.fillMaxWidth()) {
                        val items = listOf(
                            DingPinThemeMode.AUTO to tr("theme.system"),
                            DingPinThemeMode.LIGHT to tr("theme.light"),
                            DingPinThemeMode.DARK to tr("theme.dark")
                        )
                        items.forEachIndexed { index, (mode, title) ->
                            if (index > 0) {
                                HorizontalDivider(
                                    color = colors.border,
                                    thickness = 0.5.dp,
                                    modifier = Modifier.padding(horizontal = 16.dp)
                                )
                            }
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
        }

        SettingsRoute.LANGUAGE -> {
            SettingsSubPageContainer(
                title = tr("lang.title"),
                colors = colors,
                onBack = { route = SettingsRoute.ROOT }
            ) {
                Surface(
                    color = colors.surface,
                    shape = RoundedCornerShape(16.dp),
                    border = BorderStroke(0.6.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.fillMaxWidth()) {
                        AppLanguage.entries.forEachIndexed { index, lang ->
                            if (index > 0) {
                                HorizontalDivider(
                                    color = colors.border,
                                    thickness = 0.5.dp,
                                    modifier = Modifier.padding(horizontal = 16.dp)
                                )
                            }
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

    if (showLogoutConfirm) {
        AlertDialog(
            onDismissRequest = { showLogoutConfirm = false },
            containerColor = colors.surface,
            titleContentColor = colors.ink,
            textContentColor = colors.muted,
            title = { Text(tr("mobile.settings.logout_confirm_title"), fontWeight = FontWeight.SemiBold) },
            text = { Text(tr("mobile.settings.logout_confirm_body")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        showLogoutConfirm = false
                        viewModel.cloudAccount.logoutAsync {
                            viewModel.disconnect()
                        }
                    }
                ) {
                    Text(tr("cloud.account.logout"), color = colors.vermilion, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { showLogoutConfirm = false }) {
                    Text(tr("btn.cancel"), color = colors.ink)
                }
            }
        )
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

    if (showPushSelfCheckSheet) {
        PushDeliverySelfCheckSheet(
            viewModel = viewModel,
            offlinePushGuard = offlinePushGuard,
            offlineWakeBoost = offlineWakeBoost,
            alertHideDetails = alertHideDetails,
            isLoggedIn = cloudUi.isLoggedIn,
            refreshTick = permRefreshTick,
            onRequestRefresh = { permRefreshTick++ },
            onRequestPostNotif = {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    batchPermLauncher.launch(arrayOf(Manifest.permission.POST_NOTIFICATIONS))
                } else {
                    app.dingpin.remote.core.voice.AndroidVoiceInputEngine.openNotificationSettings(context)
                    permRefreshTick++
                }
            },
            onDismiss = {
                permRefreshTick++
                showPushSelfCheckSheet = false
            }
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
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(colors.canvas)
    ) {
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
                fontWeight = FontWeight.SemiBold
            )
        }
        FlightDeckHairline()
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 112.dp),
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
    Column(modifier = Modifier.fillMaxWidth()) {
        if (!title.isNullOrBlank()) {
            Text(
                text = title,
                color = colors.tertiary,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 6.dp)
            )
            FlightDeckHairline()
        }
        content()
        FlightDeckHairline()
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
    tint: Color
) {
    Box(
        modifier = Modifier.size(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Icon(imageVector = icon, contentDescription = null, tint = tint, modifier = Modifier.size(19.dp))
    }
}

@Composable
private fun SettingsInlineQualityRow(
    currentPreset: StreamQualityPreset,
    colors: DingPinColors,
    onSelectPreset: (StreamQualityPreset) -> Unit
) {
    val activeTier = currentPreset.compactTier
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            SettingsIconBadge(icon = Icons.Rounded.Tune, tint = colors.ink)
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = tr("ws.default_quality"),
                    color = colors.ink,
                    fontSize = 14.5.sp,
                    fontWeight = FontWeight.Medium
                )
                Text(
                    text = tr("ws.default_quality_hint"),
                    color = colors.muted,
                    fontSize = 11.5.sp,
                    lineHeight = 15.sp
                )
            }
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(CircleShape)
                .background(colors.tabWell)
                .padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            StreamQualityPreset.compactCases.forEach { preset ->
                val selected = activeTier == preset
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .clip(CircleShape)
                        .background(if (selected) colors.surface else Color.Transparent)
                        .clickable { onSelectPreset(preset) }
                        .padding(vertical = 7.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = preset.compactLabel,
                        color = if (selected) colors.ink else colors.muted,
                        fontSize = 12.5.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        maxLines = 1
                    )
                }
            }
        }
    }
}

@Composable
private fun SettingsNavigationRow(
    icon: ImageVector,
    iconTint: Color,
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
        SettingsIconBadge(icon = icon, tint = iconTint)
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
        SettingsIconBadge(icon = icon, tint = iconTint)
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, color = colors.ink, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
            if (!subtitle.isNullOrBlank()) {
                Text(text = subtitle, color = colors.muted, fontSize = 11.5.sp, lineHeight = 15.sp)
            }
        }
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(checkedTrackColor = colors.azure)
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
                tint = colors.selectedViolet,
                modifier = Modifier.size(18.dp)
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PushDeliverySelfCheckSheet(
    viewModel: OpenUUViewModel,
    offlinePushGuard: Boolean,
    offlineWakeBoost: Boolean,
    alertHideDetails: Boolean,
    isLoggedIn: Boolean,
    refreshTick: Int,
    onRequestRefresh: () -> Unit,
    onRequestPostNotif: () -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val colors = LocalDingPinColors.current
    val health = remember(refreshTick, offlinePushGuard, isLoggedIn) {
        app.dingpin.remote.core.notify.PushDeliveryDiagnostics.inspect(
            context = context,
            guardServiceEnabled = offlinePushGuard,
            loggedIn = isLoggedIn
        )
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surface,
        contentColor = colors.ink
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = "通知与保活自检",
                        color = colors.ink,
                        fontSize = 19.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        text = "已就绪 ${health.readyCount}/${health.totalChecks} 项 · ${health.oemGuide.brandName}",
                        color = if (health.readyCount == health.totalChecks) colors.stateOk else colors.muted,
                        fontSize = 12.5.sp
                    )
                }
                TextButton(onClick = onRequestRefresh) {
                    Text("重新检测", color = colors.azure, fontWeight = FontWeight.SemiBold)
                }
            }

            Surface(
                color = colors.canvas,
                shape = RoundedCornerShape(14.dp),
                border = BorderStroke(0.6.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    PushCheckItemRow(
                        title = "系统通知权限与总开关",
                        subtitle = if (health.notificationsReady) {
                            "已允许推送通知"
                        } else {
                            "未开启通知权限，锁屏和后台都无法弹出提醒"
                        },
                        passed = health.notificationsReady,
                        actionLabel = if (health.notificationsReady) "查看" else "去开启",
                        colors = colors,
                        onAction = {
                            if (!health.postPermissionGranted && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                onRequestPostNotif()
                            } else {
                                app.dingpin.remote.core.voice.AndroidVoiceInputEngine.openNotificationSettings(context)
                                onRequestRefresh()
                            }
                        }
                    )
                    HorizontalDivider(color = colors.border, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                    PushCheckItemRow(
                        title = "高优提醒通道（横幅 / 声音）",
                        subtitle = when {
                            !health.alertChannelEnabled -> "「盯屏与 AI 提醒」通道已被关闭，请前往开启"
                            !health.alertChannelHighPriority -> "当前被系统降级为静音或折叠，建议设为高优先级"
                            else -> "高优先级横幅与声音正常"
                        },
                        passed = health.channelReady,
                        actionLabel = if (health.channelReady) "设置" else "去修复",
                        colors = colors,
                        onAction = {
                            app.dingpin.remote.core.notify.WatchAlertNotifier.openAlertChannelSettings(context)
                            onRequestRefresh()
                        }
                    )
                    HorizontalDivider(color = colors.border, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                    PushCheckItemRow(
                        title = "忽略电池优化（后台存活）",
                        subtitle = if (health.ignoringBatteryOptimizations) {
                            "已加入电池白名单，降低被系统清理概率"
                        } else {
                            "锁屏后系统可能冻结后台网络，建议改为「无限制」"
                        },
                        passed = health.ignoringBatteryOptimizations,
                        actionLabel = if (health.ignoringBatteryOptimizations) "查看" else "去设置",
                        colors = colors,
                        onAction = {
                            runCatching {
                                context.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            }.onFailure {
                                runCatching {
                                    context.startActivity(
                                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                            data = Uri.parse("package:${context.packageName}")
                                        }
                                    )
                                }
                            }
                            onRequestRefresh()
                        }
                    )
                    HorizontalDivider(color = colors.border, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                    PushCheckItemRow(
                        title = "离线后台长连守护",
                        subtitle = when {
                            !health.loggedIn -> "请先登录 Tally 云端账号以启用离线收件箱"
                            !health.guardServiceEnabled -> "已关闭，仅在打开 App 时接收离线提醒"
                            else -> "事件驱动低功耗待命中，Mac 离线或切后台也能收到"
                        },
                        passed = health.guardReady,
                        actionLabel = if (health.guardServiceEnabled) "已开" else "开启",
                        colors = colors,
                        onAction = {
                            if (!health.guardServiceEnabled) {
                                viewModel.setOfflinePushGuardEnabled(true)
                                onRequestRefresh()
                            }
                        }
                    )
                }
            }

            // Extra toggles: 1-hour wake boost & lock-screen privacy
            Surface(
                color = colors.canvas,
                shape = RoundedCornerShape(14.dp),
                border = BorderStroke(0.6.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    SettingsToggleRow(
                        icon = Icons.Rounded.Bolt,
                        iconTint = colors.azure,
                        title = "锁屏加强接收（最长 1 小时）",
                        subtitle = "挂重要长任务时开启，防止深度休眠延迟推送，1 小时自动恢复省电",
                        checked = offlineWakeBoost,
                        colors = colors,
                        onCheckedChange = { viewModel.setOfflineWakeBoostEnabled(it) }
                    )
                    HorizontalDivider(color = colors.border, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                    SettingsToggleRow(
                        icon = Icons.Rounded.VisibilityOff,
                        iconTint = colors.ink,
                        title = "锁屏通知隐藏具体内容",
                        subtitle = "仅提示「有新的编程助手动态」，防止锁屏暴露项目或指令细节",
                        checked = alertHideDetails,
                        colors = colors,
                        onCheckedChange = { viewModel.setAlertHideDetailsEnabled(it) }
                    )
                }
            }

            // 1-tap test notification button
            Button(
                onClick = { viewModel.sendTestAgentNotification() },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(46.dp),
                shape = RoundedCornerShape(12.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Notifications,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text("发送一条测试通知", fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
            }

            // OEM-specific keep-alive instructions
            Surface(
                color = colors.canvas,
                shape = RoundedCornerShape(14.dp),
                border = BorderStroke(0.6.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "${health.oemGuide.brandName} · 防杀后台建议",
                        color = colors.ink,
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    health.oemGuide.steps.forEachIndexed { idx, step ->
                        Text(
                            text = "${idx + 1}. $step",
                            color = colors.muted,
                            fontSize = 12.5.sp,
                            lineHeight = 18.sp
                        )
                    }
                    OutlinedButton(
                        onClick = {
                            runCatching {
                                context.startActivity(
                                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                        data = Uri.parse("package:${context.packageName}")
                                    }
                                )
                            }
                        },
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(10.dp)
                    ) {
                        Text("打开系统「应用信息」页面", color = colors.ink, fontSize = 13.sp)
                    }
                }
            }
        }
    }
}

@Composable
private fun PushCheckItemRow(
    title: String,
    subtitle: String,
    passed: Boolean,
    actionLabel: String,
    colors: DingPinColors,
    onAction: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onAction)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Icon(
            imageVector = if (passed) Icons.Rounded.Check else Icons.Rounded.ErrorOutline,
            contentDescription = null,
            tint = if (passed) colors.stateOk else colors.stateAlert,
            modifier = Modifier.size(20.dp)
        )
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, color = colors.ink, fontSize = 14.sp, fontWeight = FontWeight.Medium)
            Text(text = subtitle, color = colors.muted, fontSize = 11.5.sp, lineHeight = 16.sp)
        }
        Text(
            text = actionLabel,
            color = if (passed) colors.muted else colors.azure,
            fontSize = 12.5.sp,
            fontWeight = FontWeight.SemiBold
        )
    }
}
