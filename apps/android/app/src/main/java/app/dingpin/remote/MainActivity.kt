package app.dingpin.remote

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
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
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import app.dingpin.remote.core.protocol.CompanionPinSummary
import app.dingpin.remote.core.update.UpdateUiState
import app.dingpin.remote.ui.components.LaunchIntroOverlay
import app.dingpin.remote.ui.components.MagneticWindowIsland
import app.dingpin.remote.ui.screens.HomeMonitorScreen
import app.dingpin.remote.ui.screens.PairingScreen
import app.dingpin.remote.ui.screens.PinDetailScreen
import app.dingpin.remote.ui.theme.DingPinTheme
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.RemoteWorkspaceView
import ren.onekb.openuu.tr

private sealed interface MainPage {
    data object Startup : MainPage
    data object Pairing : MainPage
    data object Home : MainPage
    data object Remote : MainPage
    data class PinDetail(val pin: CompanionPinSummary) : MainPage
}

class MainActivity : ComponentActivity() {
    private val viewModel: OpenUUViewModel by viewModels()
    private var hasCheckedNotifPermission = false

    private val requestNotifPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* Best-effort notification opt-in */ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        WatchAlertNotifier.ensureChannel(this)
        viewModel.handleIncomingIntent(intent)

        setContent {
            val themeMode by viewModel.themeMode.collectAsState()
            val showLaunchIntro by viewModel.showLaunchIntro.collectAsState()
            val connectionPhase by viewModel.connectionPhase.collectAsState()
            val inRemoteWorkspace by viewModel.inRemoteWorkspace.collectAsState()
            val watchedPins by viewModel.watchedPins.collectAsState()
            val selectedPinId by viewModel.selectedPinId.collectAsState()
            val toast by viewModel.toastMessage.collectAsState()
            val canUseApp by viewModel.canUseApp.collectAsState()
            val requiredUpdate by viewModel.requiredUpdate.collectAsState()
            val launchUpdate by viewModel.launchUpdate.collectAsState()
            val updateState by viewModel.updateUiState.collectAsState()

            val selectedPin = remember(watchedPins, selectedPinId) {
                selectedPinId?.let { id -> watchedPins.firstOrNull { it.id == id } }
            }
            val page = when {
                !canUseApp -> MainPage.Startup
                !connectionPhase.isConnected -> MainPage.Pairing
                inRemoteWorkspace -> MainPage.Remote
                selectedPin != null -> MainPage.PinDetail(selectedPin)
                else -> MainPage.Home
            }

            DingPinTheme(mode = themeMode) {
                val colors = LocalDingPinColors.current
                LaunchedEffect(colors.isDark, showLaunchIntro, inRemoteWorkspace) {
                    val ctrl = WindowCompat.getInsetsController(window, window.decorView)
                    ctrl.isAppearanceLightStatusBars = !colors.isDark
                    ctrl.isAppearanceLightNavigationBars = !colors.isDark
                    ctrl.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                    if (inRemoteWorkspace) {
                        ctrl.hide(WindowInsetsCompat.Type.systemBars())
                    } else {
                        ctrl.show(WindowInsetsCompat.Type.systemBars())
                    }
                }
                LaunchedEffect(canUseApp) {
                    if (canUseApp && !hasCheckedNotifPermission) {
                        hasCheckedNotifPermission = true
                        maybeRequestPostNotifications()
                    }
                }

                Box(modifier = Modifier.fillMaxSize().background(colors.canvas)) {
                    AnimatedContent(
                        targetState = page,
                        contentKey = { if (it is MainPage.PinDetail) it.pin.id else it },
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
                            MainPage.Pairing -> PairingScreen(viewModel = viewModel)
                            MainPage.Remote -> RemoteWorkspaceView(
                                viewModel = viewModel,
                                onBackToMonitor = viewModel::exitRemoteToMonitor,
                                onDisconnect = viewModel::disconnect,
                                isActive = page == MainPage.Remote
                            )
                            is MainPage.PinDetail -> PinDetailScreen(
                                viewModel = viewModel,
                                pin = screen.pin,
                                isActive = (page as? MainPage.PinDetail)?.pin?.id == screen.pin.id
                            )
                            MainPage.Home -> HomeMonitorScreen(viewModel = viewModel, isActive = page == MainPage.Home)
                        }
                    }

                    if (page == MainPage.Remote) {
                        val adapt by viewModel.activeAdaptState.collectAsState()
                        val visible = watchedPins.filter {
                            adapt.bundleId.isNotEmpty() && it.bundleID.equals(adapt.bundleId, true)
                        }
                        MagneticWindowIsland(viewModel, visible, remote = true)
                    }
                    AnimatedVisibility(
                        visible = toast != null,
                        enter = fadeIn(),
                        exit = fadeOut(),
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .navigationBarsPadding()
                            .padding(bottom = 86.dp, start = 24.dp, end = 24.dp)
                    ) {
                        toast?.let { msg ->
                            Box(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(Color(0xEB141824))
                                    .padding(horizontal = 16.dp, vertical = 9.dp)
                            ) {
                                Text(msg, color = Color(0xFFF3F6FC), fontSize = 12.5.sp)
                            }
                        }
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
