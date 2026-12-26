package app.dingpin.remote

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import app.dingpin.remote.core.notify.WatchAlertNotifier
import app.dingpin.remote.core.update.UpdateUiState
import app.dingpin.remote.ui.components.DynamicPillToastBanner
import app.dingpin.remote.ui.components.LaunchIntroOverlay
import app.dingpin.remote.ui.screens.HomeMonitorScreen
import app.dingpin.remote.ui.screens.MobileLoginGateScreen
import app.dingpin.remote.ui.screens.PairingScreen
import app.dingpin.remote.ui.theme.DingPinTheme
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.RemoteWorkspaceView
import ren.onekb.openuu.tr

private sealed interface MainPage {
    data object Startup : MainPage
    data object LoginGate : MainPage
    data object Pairing : MainPage
    data object Home : MainPage
    data object Remote : MainPage
}

class MainActivity : ComponentActivity() {
    private val viewModel: OpenUUViewModel by viewModels()
    private var hasCheckedNotifPermission = false
    private var lastIsDarkTheme = false

    private val requestNotifPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* Best-effort notification opt-in */ }

    private val requestOnboardingPermissions = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        viewModel.markOnboardingPermissionsDone()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        WatchAlertNotifier.ensureChannel(this)
        viewModel.handleIncomingIntent(intent)

        setContent {
            val themeMode by viewModel.themeMode.collectAsState()
            val showLaunchIntro by viewModel.showLaunchIntro.collectAsState()
            val connectionPhase by viewModel.connectionPhase.collectAsState()
            val inRemoteWorkspace by viewModel.inRemoteWorkspace.collectAsState()
            val hostScreenLocked by viewModel.hostScreenLocked.collectAsState()
            val toast by viewModel.toastMessage.collectAsState()
            val remoteBanner by viewModel.remoteBanner.collectAsState()
            val needsOnboardingPermissions by viewModel.needsOnboardingPermissions.collectAsState()
            val canUseApp by viewModel.canUseApp.collectAsState()
            val cloudUiState by viewModel.cloudUiState.collectAsState()
            val requiredUpdate by viewModel.requiredUpdate.collectAsState()
            val launchUpdate by viewModel.launchUpdate.collectAsState()
            val updateState by viewModel.updateUiState.collectAsState()

            val page = when {
                !canUseApp -> MainPage.Startup
                cloudUiState.requiresLoginGate -> MainPage.LoginGate
                !connectionPhase.isConnected -> MainPage.Pairing
                inRemoteWorkspace -> MainPage.Remote
                else -> MainPage.Home
            }

            DingPinTheme(mode = themeMode) {
                val colors = LocalDingPinColors.current
                val shouldHideSystemBars = page == MainPage.Remote && !hostScreenLocked
                LaunchedEffect(colors.isDark, showLaunchIntro, shouldHideSystemBars) {
                    lastIsDarkTheme = colors.isDark
                    applySystemBars(immersive = shouldHideSystemBars, isDark = colors.isDark)
                }
                LaunchedEffect(canUseApp, needsOnboardingPermissions) {
                    if (canUseApp && !needsOnboardingPermissions && !hasCheckedNotifPermission) {
                        hasCheckedNotifPermission = true
                        maybeRequestPostNotifications()
                    }
                }

                Box(modifier = Modifier.fillMaxSize().background(colors.canvas)) {
                    AnimatedContent(
                        targetState = page,
                        contentKey = { it },
                        transitionSpec = {
                            (fadeIn(tween(320)) + slideInVertically(tween(320)) { it / 30 }) togetherWith
                                fadeOut(tween(200))
                        },
                        modifier = Modifier.fillMaxSize(),
                        label = "Main page"
                    ) { screen ->
                        when (screen) {
                            MainPage.Startup -> Box(
                                modifier = Modifier.fillMaxSize().background(colors.canvas),
                                contentAlignment = Alignment.Center
                            ) {
                                if (!showLaunchIntro && !canUseApp && requiredUpdate == null && launchUpdate == null) {
                                    CircularProgressIndicator(color = colors.azure)
                                }
                            }
                            MainPage.LoginGate -> MobileLoginGateScreen(viewModel = viewModel)
                            MainPage.Pairing -> PairingScreen(viewModel = viewModel)
                            MainPage.Remote -> RemoteWorkspaceView(
                                viewModel = viewModel,
                                onBackToMonitor = viewModel::exitRemoteToMonitor,
                                onDisconnect = viewModel::disconnect,
                                isActive = page == MainPage.Remote
                            )
                            MainPage.Home -> HomeMonitorScreen(viewModel = viewModel, isActive = page == MainPage.Home)
                        }
                    }
                    DynamicPillToastBanner(
                        message = toast,
                        modifier = Modifier
                            .align(Alignment.TopCenter)
                            .statusBarsPadding()
                            .padding(top = 10.dp, start = 20.dp, end = 20.dp)
                    )

                    // Global Flight Deck live Agent notification banner (always visible in foreground!)
                    remoteBanner?.let { banner ->
                        Surface(
                            onClick = { viewModel.dismissRemoteBanner() },
                            color = if (colors.isDark) colors.stagePanel else colors.surface,
                            shape = RoundedCornerShape(18.dp),
                            border = BorderStroke(0.8.dp, colors.stateOk.copy(alpha = 0.45f)),
                            shadowElevation = 10.dp,
                            modifier = Modifier
                                .align(Alignment.TopCenter)
                                .statusBarsPadding()
                                .padding(top = 10.dp, start = 14.dp, end = 14.dp)
                                .fillMaxWidth()
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 11.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(30.dp)
                                        .background(colors.stateOk.copy(alpha = 0.18f), CircleShape),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Icon(
                                        Icons.Rounded.Notifications,
                                        contentDescription = null,
                                        tint = colors.stateOk,
                                        modifier = Modifier.size(16.dp)
                                    )
                                }
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(2.dp)
                                ) {
                                    Text(
                                        text = banner.title.ifBlank { "Tally Agent" },
                                        color = colors.ink,
                                        fontSize = 12.5.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Text(
                                        text = banner.subtitle.ifBlank { banner.body },
                                        color = colors.muted,
                                        fontSize = 12.sp,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                Icon(
                                    Icons.Rounded.Close,
                                    contentDescription = "关闭",
                                    tint = colors.muted,
                                    modifier = Modifier
                                        .size(16.dp)
                                        .clickable { viewModel.dismissRemoteBanner() }
                                )
                            }
                        }
                    }

                    // 1-screen Unified First-Launch Permission Checklist: Notification + Mic + Camera + Battery Keep-Alive
                    val missingNotif = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    val missingMic = ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED
                    val missingCamera = ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED
                    val powerManager = remember { getSystemService(POWER_SERVICE) as? PowerManager }
                    val needsBatteryWhitelist = powerManager?.isIgnoringBatteryOptimizations(packageName) == false
                    if (!showLaunchIntro && canUseApp && !cloudUiState.requiresLoginGate &&
                        needsOnboardingPermissions && (missingNotif || missingMic || missingCamera || needsBatteryWhitelist)
                    ) {
                        AlertDialog(
                            onDismissRequest = { viewModel.markOnboardingPermissionsDone() },
                            title = { Text("一次性开启 Tally 核心权限") },
                            text = {
                                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                                        Icon(Icons.Rounded.Notifications, contentDescription = null, tint = colors.stateOk, modifier = Modifier.size(18.dp))
                                        Column {
                                            Text("消息通知", fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
                                            Text("Agent 完成、待确认或异常时第一时间推送提醒。", fontSize = 12.sp, color = colors.muted)
                                        }
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                                        Icon(Icons.Rounded.Mic, contentDescription = null, tint = colors.selectedViolet, modifier = Modifier.size(18.dp))
                                        Column {
                                            Text("麦克风", fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
                                            Text("在 Agent 回复与远程终端中直接语音输入指令。", fontSize = 12.sp, color = colors.muted)
                                        }
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                                        Icon(Icons.Rounded.QrCodeScanner, contentDescription = null, tint = colors.azure, modifier = Modifier.size(18.dp))
                                        Column {
                                            Text("相机扫码", fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
                                            Text("扫电脑端二维码一步配对直连，不作他用。", fontSize = 12.sp, color = colors.muted)
                                        }
                                    }
                                    if (needsBatteryWhitelist) {
                                        Surface(
                                            onClick = { openBatteryKeepAliveSettings() },
                                            shape = RoundedCornerShape(10.dp),
                                            color = colors.recessed,
                                            border = BorderStroke(0.6.dp, colors.border)
                                        ) {
                                            Row(
                                                modifier = Modifier
                                                    .fillMaxWidth()
                                                    .padding(horizontal = 10.dp, vertical = 8.dp),
                                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                                verticalAlignment = Alignment.CenterVertically
                                            ) {
                                                Icon(Icons.Rounded.Bolt, contentDescription = null, tint = colors.amber, modifier = Modifier.size(16.dp))
                                                Column(modifier = Modifier.weight(1f)) {
                                                    Text("后台消息保活（推荐）", fontWeight = FontWeight.SemiBold, fontSize = 12.5.sp, color = colors.ink)
                                                    Text("允许忽略电池优化，锁屏也能稳定收到 Agent 提醒。", fontSize = 11.sp, color = colors.muted)
                                                }
                                                Text("去设置", fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = colors.azure)
                                            }
                                        }
                                    }
                                }
                            },
                            confirmButton = {
                                TextButton(onClick = {
                                    val perms = buildList {
                                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && missingNotif) {
                                            add(Manifest.permission.POST_NOTIFICATIONS)
                                        }
                                        if (missingMic) {
                                            add(Manifest.permission.RECORD_AUDIO)
                                        }
                                        if (missingCamera) {
                                            add(Manifest.permission.CAMERA)
                                        }
                                    }
                                    if (perms.isNotEmpty()) {
                                        hasCheckedNotifPermission = true
                                        requestOnboardingPermissions.launch(perms.toTypedArray())
                                    } else {
                                        if (needsBatteryWhitelist) openBatteryKeepAliveSettings()
                                        viewModel.markOnboardingPermissionsDone()
                                    }
                                }) {
                                    Text("一键全部开启")
                                }
                            },
                            dismissButton = {
                                TextButton(onClick = { viewModel.markOnboardingPermissionsDone() }) {
                                    Text("稍后")
                                }
                            }
                        )
                    }

                    if (showLaunchIntro) {
                        LaunchIntroOverlay(
                            onFinished = { viewModel.dismissLaunchIntro() }
                        )
                    }

                    val update = requiredUpdate ?: launchUpdate
                    if (!showLaunchIntro && update != null) {
                        val mandatory = requiredUpdate != null
                        val busy = updateState is UpdateUiState.Checking ||
                            updateState is UpdateUiState.Downloading || updateState is UpdateUiState.Verifying
                        val detail = when (val state = updateState) {
                            is UpdateUiState.Checking -> tr("update.checking")
                            is UpdateUiState.Downloading -> tr("update.downloading", "${state.progressPercent}%")
                            is UpdateUiState.Verifying -> tr("update.verifying")
                            is UpdateUiState.ReadyToInstall -> tr("update.ready_install")
                            is UpdateUiState.Failed -> state.message
                            else -> tr(
                                if (mandatory) "update.required_message" else "update.available",
                                "v${update.version}"
                            )
                        }
                        AlertDialog(
                            onDismissRequest = { if (!mandatory) viewModel.dismissLaunchUpdate() },
                            properties = DialogProperties(
                                dismissOnBackPress = !mandatory,
                                dismissOnClickOutside = !mandatory
                            ),
                            title = { Text(tr(if (mandatory) "update.required_title" else "update.available_title")) },
                            text = { Text(detail) },
                            confirmButton = {
                                TextButton(onClick = viewModel::downloadAndInstallUpdate, enabled = !busy) {
                                    Text(tr(if (updateState is UpdateUiState.ReadyToInstall) "update.install_now" else "update.now"))
                                }
                            },
                            dismissButton = {
                                if (mandatory) {
                                    TextButton(onClick = { viewModel.checkForUpdates() }, enabled = !busy) {
                                        Text(tr("update.retry_check"))
                                    }
                                    TextButton(onClick = { finishAndRemoveTask() }) { Text(tr("update.quit")) }
                                } else {
                                    TextButton(onClick = viewModel::dismissLaunchUpdate) { Text(tr("update.remind_later")) }
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        viewModel.onAppStarted()
    }

    override fun onResume() {
        super.onResume()
        viewModel.onAppResumed()
        applyImmersiveSystemBarsIfNeeded()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            applyImmersiveSystemBarsIfNeeded()
        }
    }

    private fun applyImmersiveSystemBarsIfNeeded() {
        val immersive = viewModel.inRemoteWorkspace.value &&
            viewModel.connectionPhase.value.isConnected &&
            !viewModel.hostScreenLocked.value
        applySystemBars(immersive = immersive, isDark = lastIsDarkTheme)
    }

    private fun applySystemBars(immersive: Boolean, isDark: Boolean) {
        val ctrl = WindowCompat.getInsetsController(window, window.decorView)
        ctrl.isAppearanceLightStatusBars = !isDark && !immersive
        ctrl.isAppearanceLightNavigationBars = !isDark && !immersive
        if (immersive) {
            ctrl.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            ctrl.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            ctrl.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
            ctrl.show(WindowInsetsCompat.Type.systemBars())
            @Suppress("DEPRECATION")
            window.clearFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN)
            window.decorView.requestApplyInsets()
        }
    }

    override fun onStop() {
        viewModel.onAppStopped()
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        viewModel.handleIncomingIntent(intent)
    }

    private fun openBatteryKeepAliveSettings() {
        runCatching {
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }.onFailure {
            runCatching {
                startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                        data = Uri.parse("package:$packageName")
                    }
                )
            }
        }
    }

    private fun maybeRequestPostNotifications() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                requestNotifPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }
}
