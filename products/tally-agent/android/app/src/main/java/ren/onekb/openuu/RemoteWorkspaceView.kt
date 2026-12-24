package ren.onekb.openuu

import app.dingpin.remote.core.viewport.DisplayRect
import app.dingpin.remote.core.viewport.MobileViewportSyncGate
import app.dingpin.remote.core.viewport.ViewportMapper
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.BitmapFactory
import android.graphics.SurfaceTexture
import android.os.Build
import android.os.SystemClock
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.util.Base64
import android.view.Gravity
import android.view.KeyEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.TextureView
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.displayCutoutPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.HelpOutline
import androidx.compose.material.icons.rounded.AdsClick
import androidx.compose.material.icons.rounded.AspectRatio
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.LockOpen
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Mouse
import androidx.compose.material.icons.rounded.PanTool
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.ZoomOutMap
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.focusable
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathOperation
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.isTertiaryPressed
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import app.dingpin.remote.core.gesture.InertialScrollEngine
import app.dingpin.remote.core.viewport.SnugDensityPreset
import app.dingpin.remote.core.viewport.SnugViewportSpec
import app.dingpin.remote.ui.components.RemoteKeyboardStrip
import app.dingpin.remote.ui.components.LinkDiagnosticsSheet
import app.dingpin.remote.ui.theme.LocalDingPinColors
import java.util.Locale
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val MIN_ZOOM = 1f
private const val MAX_ZOOM = 4f
private const val MOUSE_MOVE = 0
private const val MOUSE_DOWN = 1
private const val MOUSE_UP = 2
private const val MOUSE_DRAG = 3
private const val BUTTON_LEFT = 0
private const val BUTTON_RIGHT = 1

private enum class ZoomSingleFingerMode {
    SCROLL_PAGE,
    PAN_VIEW
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

private enum class GestureSubMode {
    PENDING_SINGLE,
    REMOTE_DRAG,
    DIRECT_SCROLL,
    VIEWPORT_PAN,
    TRACKPAD_MOVE,
    TWO_FINGER_PENDING,
    TWO_FINGER_PINCH,
    TWO_FINGER_SCROLL,
    THREE_FINGER,
    CONSUMED_WAIT_UP
}

private data class GestureVisualState(
    val persistentBadge: String? = null,
    val isDragging: Boolean = false,
    val isLongPressArmed: Boolean = false,
    val longPressProgress: Float = 0f,
    val directTouchRingPos: Offset? = null,
    val loupePos: Offset? = null,
    val snapLabel: String? = null
)

private data class PlacedPopoverVisual(
    val item: WindowTopologyItem,
    val leftPx: Float,
    val topPx: Float,
    val widthPx: Float,
    val heightPx: Float,
    val normLeft: Float,
    val normTop: Float,
    val normRight: Float,
    val normBottom: Float,
    val effRelX: Float,
    val effRelY: Float
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteWorkspaceView(
    viewModel: OpenUUViewModel,
    onBackToMonitor: () -> Unit,
    onDisconnect: () -> Unit,
    isActive: Boolean = true
) {
    val colors = LocalDingPinColors.current
    val hostName by viewModel.hostName.collectAsState()
    val linkQuality by viewModel.linkQuality.collectAsState()
    val windowTopology by viewModel.windowTopology.collectAsState()
    val apps by viewModel.remoteApps.collectAsState()
    var showWindows by remember { mutableStateOf(false) }
    val activeWindowId by viewModel.activeWindowId.collectAsState()
    val newWindowBanner by viewModel.newWindowBanner.collectAsState()
    val popoverReadyIds by viewModel.popoverReadyIds.collectAsState()
    val telemetry by viewModel.videoTelemetry.collectAsState()
    val videoStage by viewModel.videoStage.collectAsState()
    val cursorPos by viewModel.cursorPos.collectAsState()
    val cursorKind by viewModel.cursorKind.collectAsState()
    val touchMode by viewModel.touchMode.collectAsState()
    val videoFitMode by viewModel.videoFitMode.collectAsState()
    val streamQualityPreset by viewModel.streamQualityPreset.collectAsState()
    val highRefreshEnabled by viewModel.highRefreshEnabled.collectAsState()
    val stickyModifiers by viewModel.stickyModifiers.collectAsState()
    val allowControl by viewModel.allowControl.collectAsState()

    val watchedPins by viewModel.watchedPins.collectAsState()
    val pinThumbnails by viewModel.pinThumbnails.collectAsState()
    val activeAdaptState by viewModel.activeAdaptState.collectAsState()
    val activeSplitFocus by viewModel.activeSplitFocus.collectAsState()
    val pendingRemoteTitle by viewModel.pendingRemoteTitle.collectAsState()
    val pendingRemotePinId by viewModel.pendingRemotePinId.collectAsState()
    val autoImeOnInputTap by viewModel.autoImeOnInputTap.collectAsState()
    val privacyCurtainEnabled by viewModel.privacyCurtainEnabled.collectAsState()
    val privacyLockOnExit by viewModel.privacyLockOnExit.collectAsState()
    val privacyStatusMessage by viewModel.privacyStatusMessage.collectAsState()
    val touchFeedback by viewModel.touchFeedback.collectAsState()
    val snugSpec by viewModel.snugSpec.collectAsState()
    val diagIsRunning by viewModel.diagIsRunning.collectAsState()
    val diagProgressText by viewModel.diagProgressText.collectAsState()
    val diagReport by viewModel.diagReport.collectAsState()
    val diagEvaluated by viewModel.diagEvaluated.collectAsState()
    val remoteBezelMode by viewModel.remoteBezelMode.collectAsState()
    val fullDesktopViewMode by viewModel.fullDesktopViewMode.collectAsState()

    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    val cfg = LocalConfiguration.current
    val imeBottomPx = WindowInsets.ime.getBottom(density)
    val isSystemImeVisible = imeBottomPx > 0
    val isLandscape = cfg.orientation == Configuration.ORIENTATION_LANDSCAPE
    val isTabletLayout = cfg.smallestScreenWidthDp >= 600
    val isHandheldBezel = remoteBezelMode == RemoteBezelMode.HANDHELD_BEZEL

    var showControlSheet by rememberSaveable { mutableStateOf(false) }
    var showDiagSheet by rememberSaveable { mutableStateOf(false) }
    var viewportSizeDp by remember { mutableStateOf(0f to 0f) }
    var showKeyboardDock by rememberSaveable(activeWindowId) { mutableStateOf(false) }
    var snapFeedbackLabel by remember { mutableStateOf<String?>(null) }
    var imeRequested by rememberSaveable(activeWindowId) { mutableStateOf(false) }
    var imeRequestSeq by remember { mutableLongStateOf(0L) }
    var sawImeVisibleForRequest by remember { mutableStateOf(false) }
    var focusedInputNormY by remember { mutableFloatStateOf(0.88f) }
    var composingPreview by remember(activeWindowId) { mutableStateOf("") }
    var showDebugHud by rememberSaveable { mutableStateOf(false) }
    var showGestureGuide by rememberSaveable { mutableStateOf(false) }

    val hintPrefs = remember(context) { context.getSharedPreferences("dingpin_remote_ui_prefs", Context.MODE_PRIVATE) }
    var showFirstGestureHint by remember {
        mutableStateOf(!hintPrefs.getBoolean("dingpin_remote_gesture_hint_v1", false))
    }

    var zoom by rememberSaveable { mutableFloatStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }
    var zoomLocked by rememberSaveable { mutableStateOf(false) }
    var zoomSingleFingerMode by rememberSaveable { mutableStateOf(ZoomSingleFingerMode.SCROLL_PAGE) }
    var fullBleedCanvas by rememberSaveable { mutableStateOf(hintPrefs.getBoolean("dingpin_full_bleed_canvas", false)) }
    var fullDesktopToolbarExpanded by rememberSaveable { mutableStateOf(false) }
    var manualFullDesktopLandscape by rememberSaveable(activeWindowId) { mutableStateOf<Boolean?>(null) }
    var wasFullDesktopOrientationApplied by remember { mutableStateOf(false) }
    var appliedSmartZoomKey by remember { mutableStateOf<String?>(null) }
    val snugSyncGate = remember { MobileViewportSyncGate() }
    var transientToast by remember { mutableStateOf<String?>(null) }
    val hostActivity = remember(context) { context.findActivity() }

    DisposableEffect(hostActivity) {
        onDispose {
            hostActivity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    LaunchedEffect(transientToast) {
        if (transientToast != null) {
            delay(1200L)
            transientToast = null
        }
    }

    LaunchedEffect(newWindowBanner) {
        if (newWindowBanner != null) {
            delay(3500L)
            viewModel.dismissNewWindowBanner()
        }
    }

    LaunchedEffect(isSystemImeVisible, imeRequestSeq) {
        if (isSystemImeVisible) {
            sawImeVisibleForRequest = true
        } else if (sawImeVisibleForRequest && imeRequested) {
            sawImeVisibleForRequest = false
            imeRequested = false
            showKeyboardDock = false
            composingPreview = ""
        }
    }

    val chatPanes = if (!isLandscape && !isTabletLayout && snugSpec.enabled &&
        activeAdaptState.bundleId.lowercase() !in snugSpec.excludedBundleIds) {
        ChatPanes.resolve(windowTopology.firstOrNull { it.windowId == activeWindowId }, activeAdaptState)
    } else null
    val visiblePane = if (chatPanes != null) activeSplitFocus else DingPinSplitFocus.FULL
    LaunchedEffect(activeWindowId, visiblePane) {
        if (chatPanes != null && touchMode == TouchMode.TRACKPAD) {
            val x = if (visiblePane == DingPinSplitFocus.LEFT_LIST) chatPanes.ratio / 2 else (1 + chatPanes.ratio) / 2
            viewModel.updateCursorPos(Offset(x, cursorPos.y))
        }
        zoom = 1f
        pan = Offset.Zero
        zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
    }

    LaunchedEffect(zoom <= 1.03f) {
        if (zoom <= 1.03f && zoomSingleFingerMode != ZoomSingleFingerMode.SCROLL_PAGE) {
            zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
        }
    }

    LaunchedEffect(activeWindowId) {
        snapFeedbackLabel = null
    }

    LaunchedEffect(touchFeedback) {
        val fb = touchFeedback ?: return@LaunchedEffect
        if (!fb.appliesTo(activeWindowId) || showWindows || showControlSheet || showDiagSheet || showGestureGuide) return@LaunchedEffect
        val tag = fb.controlLabel.ifBlank { fb.controlRole.ifBlank { L10n.t("ws.controls") } }
        if (fb.snapped) {
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            snapFeedbackLabel = tag
            transientToast = "${L10n.t("ws.smart_align")} · $tag"
        }
        if (fb.imeFocused) {
            focusedInputNormY = fb.normY.takeIf { it in 0.01f..0.99f } ?: focusedInputNormY
        }
        if (autoImeOnInputTap) {
            if (fb.imeFocused) {
                sawImeVisibleForRequest = false
                imeRequested = true
                imeRequestSeq++
            } else if (imeRequested && !showKeyboardDock) {
                sawImeVisibleForRequest = false
                imeRequested = false
            }
        }
    }

    val filePickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            viewModel.sendFileFromUri(uri)
        }
    }

    val topWindows = remember(windowTopology) { windowTopology.filter { it.kind != 2 } }
    val activePopovers = remember(windowTopology, activeWindowId) {
        windowTopology.filter { it.kind == 2 && it.parentWindowId == activeWindowId }
    }
    val hasActiveWindow = activeWindowId != 0
    val isFullDesktop = activeWindowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID ||
        activeAdaptState.bundleId == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID
    LaunchedEffect(isLandscape) {
        if (!isFullDesktop && !zoomLocked) {
            zoom = 1f
            pan = Offset.Zero
            zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
        }
    }
    LaunchedEffect(isActive, isFullDesktop) {
        if (isActive && !isFullDesktop) {
            while (true) {
                viewModel.requestHostAppLibrary(includeInstalled = false)
                kotlinx.coroutines.delay(12_000)
            }
        }
    }
    val isKeyboardUiVisible = hasActiveWindow && (showKeyboardDock || imeRequested || isSystemImeVisible)
    val stripHeightPx = with(density) { (if (composingPreview.isNotBlank()) 62.dp else 38.dp).toPx() }
    val imeOcclusionPx = if (isKeyboardUiVisible) imeBottomPx.toFloat() + stripHeightPx else 0f

    LaunchedEffect(activeWindowId, fullDesktopViewMode) {
        manualFullDesktopLandscape = null
        appliedSmartZoomKey = null
        snugSyncGate.reset()
        zoomLocked = false
    }

    LaunchedEffect(imeOcclusionPx == 0f) {
        if (imeOcclusionPx == 0f && zoom <= 1.02f && !zoomLocked && pan.y != 0f) {
            pan = Offset(pan.x, 0f)
        }
    }

    LaunchedEffect(showFirstGestureHint, hasActiveWindow) {
        if (showFirstGestureHint && hasActiveWindow) {
            delay(3500L)
            hintPrefs.edit().putBoolean("dingpin_remote_gesture_hint_v1", true).apply()
            showFirstGestureHint = false
        }
    }

    val activeLocale = L10n.resolvedLocaleCode
    val linkBadge = remember(linkQuality, telemetry.fps, activeLocale) {
        val mode = when (linkQuality.linkMode.lowercase()) {
            "lan" -> L10n.t("link.lan")
            "tailscale" -> L10n.t("link.tailscale")
            "wan_relay", "relay" -> L10n.t("link.relay")
            else -> L10n.t("link.p2p")
        }
        buildList {
            add(mode)
            if (telemetry.fps > 0.5) add("${telemetry.fps.toInt()}fps")
            if (linkQuality.rttMs > 0) add("${linkQuality.rttMs}ms")
        }.joinToString(" · ")
    }

    val currentSyncSignature = remember(
        snugSpec.enabled,
        snugSpec.densityPreset,
        snugSpec.densityPercent,
        snugSpec.followRotation,
        snugSpec.excludedBundleIds,
        activeAdaptState.bundleId,
        snugSpec.disconnectGrace,
        snugSpec.preserveWidthOnOverflow,
        isTabletLayout
    ) {
        "${snugSpec.enabled}|${snugSpec.densityPreset}|${snugSpec.densityPercent}|${snugSpec.followRotation}|${snugSpec.excludedBundleIds.sorted().joinToString(",")}|${activeAdaptState.bundleId}|${snugSpec.disconnectGrace}|${snugSpec.preserveWidthOnOverflow}|$isTabletLayout"
    }

    LaunchedEffect(isActive, isFullDesktop, fullDesktopViewMode, manualFullDesktopLandscape) {
        val activity = hostActivity ?: return@LaunchedEffect
        if (!isActive || !isFullDesktop) {
            if (wasFullDesktopOrientationApplied) {
                activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                wasFullDesktopOrientationApplied = false
            }
            return@LaunchedEffect
        }
        val targetLandscape = manualFullDesktopLandscape ?: when (fullDesktopViewMode) {
            FullDesktopViewMode.AUTO_LANDSCAPE -> true
            FullDesktopViewMode.PORTRAIT_FOCUS -> false
            FullDesktopViewMode.FIT_OVERVIEW -> null
        }
        activity.requestedOrientation = when (targetLandscape) {
            true -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            false -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            null -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        wasFullDesktopOrientationApplied = true
    }

    val (fdVideoW, fdVideoH) = if (telemetry.width > 0 && telemetry.height > 0) {
        telemetry.width.toFloat() to telemetry.height.toFloat()
    } else {
        viewModel.currentLogicalSize()
    }
    LaunchedEffect(isActive, isFullDesktop, activeWindowId, fullDesktopViewMode, isLandscape, manualFullDesktopLandscape, viewportSizeDp, fdVideoW, fdVideoH) {
        if (!isActive || !isFullDesktop || !hasActiveWindow) return@LaunchedEffect
        val (wDp, hDp) = viewportSizeDp
        if (wDp < 180f || hDp < 180f) return@LaunchedEffect
        val shouldPortraitFocus = !isLandscape && (
            fullDesktopViewMode == FullDesktopViewMode.PORTRAIT_FOCUS ||
                (fullDesktopViewMode == FullDesktopViewMode.AUTO_LANDSCAPE && manualFullDesktopLandscape == false)
        )
        if (!shouldPortraitFocus) {
            if (appliedSmartZoomKey != null && !zoomLocked && zoom > 1.03f) {
                zoom = 1f
                pan = Offset.Zero
            }
            appliedSmartZoomKey = null
            return@LaunchedEffect
        }
        val key = "$activeWindowId|$isLandscape|${fullDesktopViewMode.prefValue}"
        if (appliedSmartZoomKey == key || zoomLocked) return@LaunchedEffect
        val targetZoom = ViewportMapper.computeFullDesktopInitialZoom(wDp, hDp, fdVideoW, fdVideoH)
        appliedSmartZoomKey = key
        if (targetZoom > 1.05f && zoom <= 1.03f) {
            zoom = targetZoom
            pan = Offset.Zero
        }
    }

    LaunchedEffect(
        activeWindowId,
        viewportSizeDp,
        currentSyncSignature,
        isFullDesktop,
        isKeyboardUiVisible,
        zoom > 1.03f
    ) {
        val (wDp, hDp) = viewportSizeDp
        if (!hasActiveWindow) return@LaunchedEffect
        if (!snugSyncGate.shouldSync(
                windowId = activeWindowId,
                widthDp = wDp,
                heightDp = hDp,
                isFullDesktop = isFullDesktop,
                isKeyboardVisible = isKeyboardUiVisible,
                isZoomed = zoom > 1.03f,
                specSignature = currentSyncSignature
            )
        ) {
            return@LaunchedEffect
        }
        // Debounce rapid container ticks (rotation / split-screen settling) so host encoder never rebuilds repeatedly.
        delay(350L)
        val (settledW, settledH) = viewportSizeDp
        if (!snugSyncGate.shouldSync(
                windowId = activeWindowId,
                widthDp = settledW,
                heightDp = settledH,
                isFullDesktop = isFullDesktop,
                isKeyboardVisible = isKeyboardUiVisible,
                isZoomed = zoom > 1.03f,
                specSignature = currentSyncSignature
            )
        ) {
            return@LaunchedEffect
        }
        viewModel.syncSnugViewport(
            canvasWidthDp = settledW,
            canvasHeightDp = settledH,
            densityScale = density.density,
            isTablet = isTabletLayout
        )
        snugSyncGate.markSynced(activeWindowId, settledW, settledH, currentSyncSignature)
    }

    LaunchedEffect(
        activeWindowId,
        currentSyncSignature,
        activeAdaptState.mobileStageFitActive,
        activeAdaptState.adaptStatus,
        isFullDesktop,
        isKeyboardUiVisible,
        zoom > 1.03f,
        allowControl
    ) {
        if (!hasActiveWindow || isFullDesktop || !allowControl || !snugSpec.enabled || isKeyboardUiVisible || zoom > 1.03f) {
            return@LaunchedEffect
        }
        val status = activeAdaptState.adaptStatus.orEmpty()
        if (activeAdaptState.mobileStageFitActive ||
            status == "permission_missing" ||
            status == "read_only_mode" ||
            status == "fullscreen_locked"
        ) {
            return@LaunchedEffect
        }
        if (activeAdaptState.bundleId.isNotEmpty() && viewModel.isSnugBundleExcluded(activeAdaptState.bundleId)) {
            return@LaunchedEffect
        }
        for (delayMs in listOf(700L, 1100L)) {
            delay(delayMs)
            val (retryW, retryH) = viewportSizeDp
            if (retryW < 180f || retryH < 180f) return@LaunchedEffect
            val curAdapt = viewModel.activeAdaptState.value
            val curStatus = curAdapt.adaptStatus.orEmpty()
            if (curAdapt.mobileStageFitActive ||
                curStatus == "permission_missing" ||
                curStatus == "read_only_mode" ||
                curStatus == "fullscreen_locked"
            ) {
                return@LaunchedEffect
            }
            viewModel.syncSnugViewport(
                canvasWidthDp = retryW,
                canvasHeightDp = retryH,
                densityScale = density.density,
                isTablet = isTabletLayout
            )
        }
    }

    BackHandler(enabled = isActive) {
        when {
            showDiagSheet -> showDiagSheet = false
            showControlSheet -> showControlSheet = false
            showGestureGuide -> showGestureGuide = false
            imeRequested -> {
                sawImeVisibleForRequest = false
                imeRequested = false
                composingPreview = ""
            }
            showKeyboardDock -> {
                sawImeVisibleForRequest = false
                showKeyboardDock = false
                composingPreview = ""
            }
            else -> onBackToMonitor()
        }
    }

    val fullDesktopLabel = tr("ws.full_desktop_title")
    val currentWindowLabel = tr("ws.current_window")
    val activeRemoteTitle = remember(isFullDesktop, activeAdaptState, apps, watchedPins, topWindows, activeWindowId, fullDesktopLabel, currentWindowLabel) {
        when {
            isFullDesktop -> fullDesktopLabel
            else -> topWindows.firstOrNull { it.windowId == activeWindowId }?.title
                ?.takeIf { it.isNotBlank() }
                ?: apps.firstOrNull { it.bundleId.equals(activeAdaptState.bundleId, true) }?.windows
                    ?.firstOrNull { it.windowId == activeWindowId && it.title.isNotBlank() }?.title
                ?: watchedPins.firstOrNull { it.id == activeAdaptState.pinId }?.let { "${it.appName} - ${it.title}" }
                ?: currentWindowLabel
        }
    }

    val toggleSessionOrientation: () -> Unit = {
        val targetLandscape = !isLandscape
        if (isFullDesktop) {
            manualFullDesktopLandscape = targetLandscape
        }
        hostActivity?.requestedOrientation = if (targetLandscape) {
            ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        } else {
            ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        }
        zoom = 1f
        pan = Offset.Zero
        zoomLocked = false
        zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
        transientToast = if (targetLandscape) {
            L10n.t("ws.overlay_rotate_landscape")
        } else {
            L10n.t("ws.overlay_rotate_portrait")
        }
    }

    val toggleKeyboardDockAction: () -> Unit = {
        val next = !isKeyboardUiVisible
        showKeyboardDock = next
        imeRequested = next
        sawImeVisibleForRequest = false
        if (next) imeRequestSeq++ else composingPreview = ""
    }

    @Composable
    fun BezelViewportBox(roundedBezel: Boolean, modifier: Modifier = Modifier) {
        val focus = remember { FocusRequester() }
        val keyboardActive = isActive && activeWindowId != 0 && !imeRequested && !isKeyboardUiVisible &&
            !showControlSheet && !showDiagSheet && !showGestureGuide
        LaunchedEffect(keyboardActive, activeWindowId) {
            if (keyboardActive) focus.requestFocus()
        }
        Box(modifier = modifier.focusRequester(focus).onPreviewKeyEvent {
            keyboardActive && forwardHardwareKey(it.nativeKeyEvent, viewModel)
        }.focusable(enabled = keyboardActive)) {
            RemoteVideoCanvas(
                viewModel = viewModel,
                activeWindowId = activeWindowId,
                activePopovers = activePopovers,
                popoverReadyIds = popoverReadyIds,
                touchMode = touchMode,
                videoFitMode = if (chatPanes == null) videoFitMode else VideoFitMode.FIT,
                isFullDesktop = isFullDesktop,
                chatPanes = chatPanes,
                splitFocus = visiblePane,
                zoom = zoom,
                pan = pan,
                zoomLocked = zoomLocked,
                zoomSingleFingerMode = zoomSingleFingerMode,
                allowControl = allowControl && videoStage == "ws.video_ready",
                onZoomPanChanged = { z, p ->
                    zoom = z
                    pan = p
                },
                cursorPos = cursorPos,
                cursorKind = cursorKind,
                telemetry = telemetry,
                linkBadge = linkBadge,
                showDebugHud = showDebugHud,
                transientToast = transientToast,
                onTransientToast = { transientToast = it },
                imeOcclusionPx = imeOcclusionPx,
                focusedInputNormY = focusedInputNormY,
                onFocusedInputNormYChanged = { ny -> focusedInputNormY = ny.coerceIn(0.02f, 0.98f) },
                onThreeFingerTap = {
                    val next = !isKeyboardUiVisible
                    showKeyboardDock = next
                    imeRequested = next
                    sawImeVisibleForRequest = false
                    if (next) imeRequestSeq++ else composingPreview = ""
                    transientToast = if (next) {
                        L10n.t("ws.toast_kbd_open")
                    } else {
                        L10n.t("ws.toast_kbd_close")
                    }
                },
                onThreeFingerVerticalSwipe = { _ -> },
                onViewportLogicalSizeChanged = { sz ->
                    viewModel.updateViewportLogicalSize(sz)
                },
                onViewportDpSizeChanged = { wDp, hDp ->
                    if (viewportSizeDp.first != wDp || viewportSizeDp.second != hDp) {
                        viewportSizeDp = wDp to hDp
                    }
                },
                snapLabel = snapFeedbackLabel,
                onEdgeSplitSwipe = {},
                cornerRadiusDp = if (roundedBezel) 24f else 0f
            )

            // 首次进入远控 3.5 秒轻提示
            AnimatedVisibility(
                visible = showFirstGestureHint,
                enter = fadeIn(tween(180)),
                exit = fadeOut(tween(240)),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .let { mod -> if (roundedBezel) mod else mod.statusBarsPadding() }
                    .padding(
                        start = 16.dp,
                        end = 16.dp,
                        top = 14.dp
                    )
            ) {
                Surface(
                    onClick = {
                        hintPrefs.edit().putBoolean("dingpin_remote_gesture_hint_v1", true).apply()
                        showFirstGestureHint = false
                    },
                    color = colors.elevated.copy(alpha = 0.98f),
                    shape = RoundedCornerShape(999.dp),
                    border = BorderStroke(0.75.dp, colors.border),
                    shadowElevation = 6.dp
                ) {
                    Text(
                        text = tr("ws.first_gesture_hint"),
                        color = colors.ink,
                        fontSize = 11.5.sp,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 7.dp)
                    )
                }
            }

            // 新子窗口自动切入轻胶囊（3.5s 后自动淡出，提供返回原窗/关闭子窗）
            val followBanner = newWindowBanner
            AnimatedVisibility(
                visible = followBanner != null && !isFullDesktop && !showFirstGestureHint,
                enter = fadeIn(tween(180)) + slideInVertically { -it / 2 },
                exit = fadeOut(tween(220)) + slideOutVertically { -it / 2 },
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .let { mod -> if (roundedBezel) mod else mod.statusBarsPadding() }
                    .padding(
                        start = 12.dp,
                        end = 12.dp,
                        top = 12.dp
                    )
            ) {
                if (followBanner != null) {
                    Surface(
                        color = colors.elevated.copy(alpha = 0.98f),
                        shape = RoundedCornerShape(999.dp),
                        border = BorderStroke(0.75.dp, colors.border),
                        shadowElevation = 8.dp
                    ) {
                        Row(
                            modifier = Modifier.padding(start = 12.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                text = L10n.t("remote.window_follow_banner", followBanner.title),
                                color = colors.ink,
                                fontSize = 11.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.widthIn(max = 172.dp)
                            )
                            Surface(
                                onClick = { viewModel.returnToPreviousWindow() },
                                color = colors.elevated,
                                shape = RoundedCornerShape(999.dp),
                                border = BorderStroke(0.5.dp, colors.borderStrong)
                            ) {
                                Text(
                                    text = tr("remote.window_return_prev"),
                                    color = colors.ink,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                                )
                            }
                            if (allowControl) Surface(
                                onClick = { viewModel.requestHostAppLibrary(false); showWindows = true },
                                color = colors.vermilionSoft,
                                shape = RoundedCornerShape(999.dp),
                                border = BorderStroke(0.5.dp, colors.vermilion.copy(alpha = 0.35f))
                            ) {
                                Text(
                                    text = tr("workspace.windows"),
                                    color = colors.vermilion,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                                )
                            }
                        }
                    }
                }
            }

            if (roundedBezel) {
                // Opaque corner mask punches rounded corners cleanly over the remote video viewport across all Android API levels
                Canvas(modifier = Modifier.fillMaxSize()) {
                    val radiusPx = 24.dp.toPx()
                    val outer = Path().apply { addRect(Rect(0f, 0f, size.width, size.height)) }
                    val inner = Path().apply {
                        addRoundRect(
                            RoundRect(
                                left = 0f,
                                top = 0f,
                                right = size.width,
                                bottom = size.height,
                                cornerRadius = CornerRadius(radiusPx, radiusPx)
                            )
                        )
                    }
                    val mask = Path.combine(PathOperation.Difference, outer, inner)
                    drawPath(path = mask, color = colors.canvas)
                    drawRoundRect(
                        color = colors.border,
                        cornerRadius = CornerRadius(radiusPx, radiusPx),
                        style = Stroke(width = 1.dp.toPx())
                    )
                }
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(colors.canvas)
    ) {
        if (!hasActiveWindow) {
            RemoteConnectingBackdrop(
                title = pendingRemoteTitle ?: activeRemoteTitle,
                thumbnailBase64 = pendingRemotePinId?.let { pinThumbnails[it]?.imageBase64 },
                onBack = onBackToMonitor,
                error = videoStage.takeIf { it.isRemoteStartupError },
                onRetry = viewModel::retryRemoteWindow
            )
        } else if (isFullDesktop) {
            Box(Modifier.fillMaxSize()) {
                BezelViewportBox(
                    roundedBezel = false,
                    modifier = Modifier.fillMaxSize()
                )
                FullDesktopFloatingToolbar(
                    expanded = fullDesktopToolbarExpanded,
                    title = activeRemoteTitle,
                    touchMode = touchMode,
                    isLandscape = isLandscape,
                    zoom = zoom,
                    zoomLocked = zoomLocked,
                    onToggleExpanded = { fullDesktopToolbarExpanded = !fullDesktopToolbarExpanded },
                    onBack = onBackToMonitor,
                    onToggleFocusZoom = {
                        if (zoom > 1.03f) {
                            zoom = 1f
                            pan = Offset.Zero
                            zoomLocked = false
                            zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
                        } else {
                            val (wDp, hDp) = viewportSizeDp
                            val smart = ViewportMapper.computeFullDesktopInitialZoom(wDp, hDp, fdVideoW, fdVideoH)
                            zoom = if (smart > 1.05f) smart else 1.8f
                            pan = Offset.Zero
                        }
                    },
                    onRotate = toggleSessionOrientation,
                    onToggleKeyboard = toggleKeyboardDockAction,
                    onToggleZoomLock = {
                        zoomLocked = !zoomLocked
                        transientToast = L10n.t(if (zoomLocked) "ws.zoom_locked" else "ws.zoom_unlocked")
                    },
                    onToggleTouchMode = viewModel::toggleTouchMode,
                    onOpenSettings = {
                        showControlSheet = true
                    },
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .statusBarsPadding()
                        .displayCutoutPadding()
                        .padding(horizontal = 10.dp, vertical = 6.dp)
                )
            }
        } else {
            val app = apps.firstOrNull { it.bundleId.equals(activeAdaptState.bundleId, true) }
            val windows = remember(app, windowTopology) {
                val siblings = windowTopology.filter { it.bundleId.equals(app?.bundleId, true) }
                val popups = siblings.filter { it.kind == 2 }.map { it.windowId }.toSet()
                (app?.windows.orEmpty() + siblings.map { AppWindowBrief(it.windowId, it.displayTitle) })
                    .filterNot { it.windowId in popups }.distinctBy { it.windowId }
            }
            val fullBleed = !isHandheldBezel && fullBleedCanvas
            Box(
                Modifier.fillMaxSize()
                    .then(if (isHandheldBezel || !fullBleedCanvas) Modifier.displayCutoutPadding() else Modifier)
            ) {
                // Keep canvas dimensions stable across dock / IME toggles so host never rebuilds encoder.
                BezelViewportBox(
                    roundedBezel = isHandheldBezel,
                    modifier = Modifier
                        .fillMaxSize()
                        .then(
                            if (fullBleed) {
                                Modifier
                            } else {
                                Modifier
                                    .statusBarsPadding()
                                    .navigationBarsPadding()
                                    .padding(
                                        top = 54.dp,
                                        bottom = 62.dp,
                                        start = if (isHandheldBezel) 9.dp else 0.dp,
                                        end = if (isHandheldBezel) 9.dp else 0.dp
                                    )
                            }
                        )
                )

                Column(
                    Modifier
                        .align(Alignment.TopCenter)
                        .fillMaxWidth()
                        .background(if (fullBleed) colors.surface.copy(alpha = 0.86f) else Color.Transparent)
                        .statusBarsPadding()
                ) {
                    RemoteSessionHeader(activeRemoteTitle, hostName, onBackToMonitor, windows, activeWindowId, allowControl, null) {
                        viewModel.requestHostAppLibrary(false)
                        showWindows = true
                    }
                    if (chatPanes != null && !isKeyboardUiVisible) {
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            DingPinSplitFocus.entries.forEach { pane ->
                                val selected = pane == visiblePane
                                Surface(
                                    onClick = { viewModel.setSplitFocus(pane) },
                                    color = if (selected) colors.azureSoft else colors.elevated,
                                    modifier = Modifier.weight(1f).heightIn(min = 44.dp),
                                    shape = RoundedCornerShape(10.dp)
                                ) {
                                    Box(Modifier.padding(6.dp), contentAlignment = Alignment.Center) {
                                        Text(pane.label, color = if (selected) colors.azure else colors.ink, fontSize = 13.sp)
                                    }
                                }
                            }
                        }
                    }
                }

                if (showWindows && app != null) {
                    val previews by viewModel.windowPreviews.collectAsState()
                    val thumbs by viewModel.pinThumbnails.collectAsState()
                    DisposableEffect(app.bundleId, windows.map { it.windowId to it.ownerPid }, allowControl) {
                        viewModel.requestWindowPreviews(app, windows)
                        onDispose { viewModel.clearWindowPreviews() }
                    }
                    AppWindowSheet(app.name, windows, activeWindowId, allowControl,
                        preview = { win -> previews[win] ?: watchedPins.firstOrNull {
                            it.windowId?.toInt() == win.windowId && it.bundleID.equals(app.bundleId, true)
                        }?.let { thumbs[it.id]?.imageBase64 } },
                        tracked = watchedPins.filter { it.isWatching || it.isListening }.mapNotNull { it.windowId?.toInt() }.toSet(),
                        onDismiss = { showWindows = false }, onSelect = viewModel::switchAppWindow,
                        onClose = viewModel::requestWindowClose)
                }

                if (!isKeyboardUiVisible) {
                    Column(
                        Modifier
                            .align(Alignment.BottomCenter)
                            .fillMaxWidth()
                            .background(if (fullBleed) colors.surface else colors.canvas)
                            .navigationBarsPadding()
                    ) {
                        RemoteFrameDock(
                            touchMode = touchMode,
                            isLandscape = isLandscape,
                            zoomed = zoom > 1.03f,
                            onTouch = viewModel::toggleTouchMode,
                            onKeyboard = toggleKeyboardDockAction,
                            onRotate = toggleSessionOrientation,
                            onZoom = {
                                if (zoom > 1.03f) {
                                    zoom = 1f
                                    pan = Offset.Zero
                                    zoomLocked = false
                                    zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
                                } else {
                                    zoom = 1.7f
                                    pan = Offset.Zero
                                }
                            },
                            onSettings = {
                                showControlSheet = true
                            }
                        )
                    }
                }
            }
        }

        // 只有直接触摸模式需要切换单指行为；触控板和只读仍可锁定/还原缩放。
        if (hasActiveWindow && !isKeyboardUiVisible && (zoom > 1.03f || zoomLocked)) {
            Surface(
                color = colors.surface.copy(alpha = 0.98f),
                shape = RoundedCornerShape(999.dp),
                border = BorderStroke(0.75.dp, colors.borderStrong),
                shadowElevation = 10.dp,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(
                        start = 12.dp,
                        end = 12.dp,
                        bottom = if (isFullDesktop) 16.dp else 62.dp
                    )
            ) {
                Row(
                    modifier = Modifier.padding(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    if (touchMode == TouchMode.DIRECT_TOUCH && allowControl && zoom > 1.03f) {
                        val scrollSelected = zoomSingleFingerMode == ZoomSingleFingerMode.SCROLL_PAGE
                        Surface(
                            onClick = { zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE },
                            color = if (scrollSelected) colors.azureSoft else Color.Transparent,
                            shape = RoundedCornerShape(999.dp),
                            modifier = Modifier.defaultMinSize(minHeight = 40.dp)
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 11.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Icon(Icons.Rounded.SwapVert, contentDescription = null, tint = colors.ink, modifier = Modifier.size(15.dp))
                                Text(tr("ws.zoom_mode_scroll"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                            }
                        }

                        val panSelected = zoomSingleFingerMode == ZoomSingleFingerMode.PAN_VIEW
                        Surface(
                            onClick = { zoomSingleFingerMode = ZoomSingleFingerMode.PAN_VIEW },
                            color = if (panSelected) colors.azureSoft else Color.Transparent,
                            shape = RoundedCornerShape(999.dp),
                            modifier = Modifier.defaultMinSize(minHeight = 40.dp)
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 11.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Icon(Icons.Rounded.PanTool, contentDescription = null, tint = colors.ink, modifier = Modifier.size(14.dp))
                                Text(tr("ws.zoom_mode_pan"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                            }
                        }
                    }

                    Surface(
                        onClick = {
                            zoomLocked = !zoomLocked
                            transientToast = L10n.t(if (zoomLocked) "ws.zoom_locked" else "ws.zoom_unlocked")
                        },
                        color = if (zoomLocked) colors.amberSoft else Color.Transparent,
                        shape = RoundedCornerShape(999.dp),
                        modifier = Modifier.defaultMinSize(minHeight = 40.dp)
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Icon(
                                imageVector = if (zoomLocked) Icons.Rounded.Lock else Icons.Rounded.LockOpen,
                                contentDescription = null,
                                tint = if (zoomLocked) colors.amber else colors.ink,
                                modifier = Modifier.size(14.dp)
                            )
                            Text(
                                text = tr(if (zoomLocked) "ws.zoom_locked" else "ws.zoom_lock"),
                                fontSize = 11.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (zoomLocked) colors.amber else colors.ink
                            )
                        }
                    }

                    if (zoom > 1.03f) {
                        Surface(
                            onClick = {
                                zoom = 1f
                                pan = Offset.Zero
                                zoomLocked = false
                                zoomSingleFingerMode = ZoomSingleFingerMode.SCROLL_PAGE
                            },
                            color = colors.recessed,
                            shape = RoundedCornerShape(999.dp),
                            modifier = Modifier.defaultMinSize(minHeight = 40.dp)
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 11.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = String.format(Locale.US, "%.1f×", zoom),
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = colors.azure
                                )
                                Text(tr("ws.zoom_reset_short"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                            }
                        }
                    }
                }
            }
        }

        RemoteKeyboardStrip(
            visible = isKeyboardUiVisible,
            stickyModifiers = stickyModifiers,
            composingPreview = composingPreview,
            showRefocusInput = isKeyboardUiVisible && pan.y != 0f,
            onRefocusInput = { pan = Offset(pan.x, 0f) },
            onToggleStickyModifier = { bit -> viewModel.toggleStickyModifier(bit) },
            onKeyTap = { code -> viewModel.sendKeyTap(code, null, false) },
            onKeyCombo = { code, mods -> viewModel.sendKeyTap(code, mods, false) },
            onQuickCommand = { cmd -> viewModel.sendQuickCommand(cmd) },
            onPasteClipboard = { viewModel.pushClipboardTextToHost() },
            onDismissKeyboard = {
                imeRequested = false
                showKeyboardDock = false
                sawImeVisibleForRequest = false
                composingPreview = ""
            },
            modifier = Modifier.align(Alignment.BottomCenter)
        )

        // Invisible IME responder enabling Pinyin/English/Emoji text commit directly to Mac
        DirectRemoteImeHost(
            imeRequested = imeRequested,
            imeRequestSeq = imeRequestSeq,
            onCommitText = { text -> viewModel.commitImeText(text) },
            onBackspace = { isRepeat -> viewModel.sendBackspace(isRepeat) },
            onKeyTap = { code, isRepeat -> viewModel.sendKeyTap(code, null, isRepeat) },
            onComposingPreviewChanged = { composingPreview = it },
            modifier = Modifier.size(1.dp)
        )
    }

    if (showControlSheet) {
        SessionControlSheet(
            touchMode = touchMode,
            onSelectTouchMode = viewModel::setTouchMode,
            onRightClick = viewModel::triggerOrArmRightClick,
            streamQualityPreset = streamQualityPreset,
            highRefreshEnabled = highRefreshEnabled,
            videoTelemetry = telemetry,
            hostStats = viewModel.hostVideoStats.collectAsState().value,
            linkBadge = linkBadge,
            videoStage = videoStage,
            videoFitMode = videoFitMode,
            zoom = zoom,
            showDebugHud = showDebugHud,
            hasActiveWindow = hasActiveWindow,
            adaptState = activeAdaptState,
            snugSpec = snugSpec,
            isFullDesktop = isFullDesktop,
            privacyCurtainEnabled = privacyCurtainEnabled,
            privacyLockOnExit = privacyLockOnExit,
            privacyStatusMessage = privacyStatusMessage,
            autoImeOnInputTap = autoImeOnInputTap,
            fullBleedCanvas = fullBleedCanvas,
            remoteBezelMode = remoteBezelMode,
            fullDesktopViewMode = fullDesktopViewMode,
            zoomLocked = zoomLocked,
            onDismiss = { showControlSheet = false },
            onSelectBezelMode = { mode -> viewModel.setRemoteBezelMode(mode) },
            onSelectFullDesktopViewMode = { mode -> viewModel.setFullDesktopViewMode(mode) },
            onToggleZoomLocked = {
                zoomLocked = !zoomLocked
                transientToast = L10n.t(if (zoomLocked) "ws.zoom_locked" else "ws.zoom_unlocked")
            },
            onToggleFullBleedCanvas = {
                fullBleedCanvas = !fullBleedCanvas
                hintPrefs.edit().putBoolean("dingpin_full_bleed_canvas", fullBleedCanvas).apply()
            },
            onToggleAutoIme = { viewModel.setAutoImeOnInputTap(!autoImeOnInputTap) },
            onSelectQuality = { preset ->
                viewModel.selectQuality(preset)
                transientToast = L10n.t("ws.toast_quality", preset.shortLabel)
            },
            onToggleHighRefresh = { enabled ->
                viewModel.setHighRefreshEnabled(enabled)
            },
            onToggleFitMode = { viewModel.toggleVideoFitMode() },
            onZoomReset = {
                zoom = 1f
                pan = Offset.Zero
                zoomLocked = false
            },
            onToggleVirtualDisplay = { viewModel.toggleVirtualDisplayAdapt() },
            onToggleSnug = { viewModel.toggleSnugEnabled() },
            onSelectSnugDensity = { preset -> viewModel.setSnugDensity(preset) },
            onToggleSnugFollowRotation = { viewModel.toggleSnugFollowRotation() },
            onRestoreSnugWindowsNow = {
                viewModel.restoreSnugWindowsNow()
                transientToast = L10n.t("snug.restore_all_now")
                showControlSheet = false
            },
            onTogglePrivacyCurtain = { enabled, lockOnExit ->
                viewModel.togglePrivacyCurtain(enabled, lockOnExit)
            },
            onToggleDebugHud = { showDebugHud = !showDebugHud },
            onPickFile = {
                showControlSheet = false
                filePickerLauncher.launch(arrayOf("*/*"))
            },
            onPushClipboard = {
                viewModel.pushClipboardTextToHost()
                showControlSheet = false
            },
            onRefreshKeyframe = {
                viewModel.requestKeyframe()
                transientToast = L10n.t("ws.toast_keyframe")
                showControlSheet = false
            },
            onResizeToViewport = {
                viewModel.resizeActiveWindowToViewport()
                showControlSheet = false
            },
            onOpenGestureGuide = {
                showControlSheet = false
                showGestureGuide = true
            },
            onOpenLinkDiagnostics = {
                showControlSheet = false
                showDiagSheet = true
            },
            onDisconnect = {
                showControlSheet = false
                onDisconnect()
            }
        )
    }

    if (showGestureGuide) {
        GestureGuideDialog(onDismiss = { showGestureGuide = false })
    }

    if (showDiagSheet) {
        LinkDiagnosticsSheet(
            isRunning = diagIsRunning,
            progressText = diagProgressText,
            report = diagReport,
            evaluated = diagEvaluated,
            coordUrl = "",
            relayUrl = "",
            enablePublicFallback = false,
            hasActiveConnection = true,
            defaultTarget = "",
            defaultPin = "",
            onRunLive = { viewModel.startLiveLinkDiagnosis() },
            onRunTarget = { target, pin, mode -> viewModel.startTargetLinkDiagnosis(target, pin, mode) },
            onCancel = { viewModel.cancelLinkDiagnosis() },
            onDismiss = { showDiagSheet = false }
        )
    }
}

@Composable
private fun RemoteSessionHeader(title: String, host: String, onBack: () -> Unit,
                                windows: List<AppWindowBrief>, active: Int, allowControl: Boolean, onChat: (() -> Unit)?, onWindows: () -> Unit) {
    val colors = LocalDingPinColors.current
    Row(
        Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        IconButton(onClick = onBack) {
            Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("ws.overlay_back"), tint = colors.ink)
        }
        Column(Modifier.weight(1f)) {
            Text(title, color = colors.ink, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (host.isNotBlank()) Text(host, color = colors.muted, fontSize = 11.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (onChat != null) TextButton(onClick = onChat) { Text(tr("studio.chat"), color = colors.azure) }
        val index = windows.indexOfFirst { it.windowId == active }
        if (index >= 0 && (windows.size > 1 || allowControl)) {
            TextButton(onClick = onWindows) {
                Text("${index + 1}/${windows.size}  ▾", color = colors.ink)
            }
        } else {
            Box(Modifier.size(6.dp).clip(CircleShape).background(colors.emerald))
            Text(tr("common.connected"), color = colors.muted, fontSize = 11.sp)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AppWindowSheet(
    name: String, windows: List<AppWindowBrief>, active: Int, allowControl: Boolean, tracked: Set<Int>,
    preview: (AppWindowBrief) -> String?, onDismiss: () -> Unit, onSelect: (Int) -> Unit, onClose: (AppWindowBrief) -> Unit
) {
    val colors = LocalDingPinColors.current
    var menu by remember { mutableStateOf<Int?>(null) }
    var confirming by remember { mutableStateOf<AppWindowBrief?>(null) }
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = colors.surface) {
        Column(Modifier.navigationBarsPadding().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            Text(name, color = colors.ink, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
            windows.forEach { win ->
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    val prefix = if (win.windowId == active) "✓  " else ""
                    Row(Modifier.weight(1f).clickable { onDismiss(); onSelect(win.windowId) }.padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        val bitmap = app.dingpin.remote.ui.screens.rememberBase64Bitmap(preview(win))
                        Box(Modifier.size(80.dp, 52.dp).clip(RoundedCornerShape(6.dp)).background(colors.ink.copy(alpha = 0.08f)),
                            contentAlignment = Alignment.Center) {
                            if (bitmap != null) Image(bitmap, null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
                            else Icon(Icons.Rounded.DesktopWindows, null, tint = colors.muted)
                        }
                        Text(prefix + win.title.ifBlank { "#${win.windowId.toUInt()}" }, color = colors.ink,
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    if (allowControl && win.ownerPid > 0) Box {
                        IconButton(onClick = { menu = win.windowId }) {
                            Icon(Icons.Rounded.MoreHoriz, tr("workspace.close_window"), tint = colors.ink)
                        }
                        DropdownMenu(expanded = menu == win.windowId, onDismissRequest = { menu = null }) {
                            DropdownMenuItem(text = { Text(tr("workspace.close_window"), color = colors.vermilion) },
                                onClick = { menu = null; confirming = win })
                        }
                    }
                }
            }
        }
    }
    confirming?.let { win ->
        AlertDialog(onDismissRequest = { confirming = null },
            title = { Text(tr("workspace.close_window") + " · " + win.title.ifBlank { "#${win.windowId.toUInt()}" }) },
            text = { Text(tr(if (win.windowId in tracked) "workspace.close_tracked" else "workspace.close_notice")) },
            confirmButton = {
                TextButton(enabled = allowControl && win in windows, onClick = { onClose(win); onDismiss() }) {
                    Text(tr("btn.close"), color = colors.vermilion)
                }
            }, dismissButton = { TextButton(onClick = { confirming = null }) { Text(tr("btn.cancel")) } })
    }
}

@Composable
private fun FullDesktopFloatingToolbar(
    expanded: Boolean,
    title: String,
    touchMode: TouchMode,
    isLandscape: Boolean,
    zoom: Float,
    zoomLocked: Boolean,
    onToggleExpanded: () -> Unit,
    onBack: () -> Unit,
    onToggleFocusZoom: () -> Unit,
    onRotate: () -> Unit,
    onToggleKeyboard: () -> Unit,
    onToggleZoomLock: () -> Unit,
    onToggleTouchMode: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    Surface(
        color = colors.surface.copy(alpha = 0.90f),
        shape = RoundedCornerShape(999.dp),
        border = BorderStroke(0.75.dp, colors.borderStrong),
        shadowElevation = 8.dp,
        modifier = modifier
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            IconButton(onClick = onBack, modifier = Modifier.size(36.dp)) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("ws.overlay_back"), tint = colors.ink, modifier = Modifier.size(18.dp))
            }
            if (expanded) {
                Text(
                    text = title,
                    color = colors.ink,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.widthIn(max = 120.dp).padding(horizontal = 4.dp)
                )
            }
            Surface(
                onClick = onToggleFocusZoom,
                color = if (zoom > 1.03f) colors.azureSoft else Color.Transparent,
                shape = RoundedCornerShape(999.dp)
            ) {
                Text(
                    text = tr(if (zoom > 1.03f) "ws.overview_short" else "ws.focus_short"),
                    color = if (zoom > 1.03f) colors.azure else colors.ink,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp)
                )
            }
            IconButton(onClick = onRotate, modifier = Modifier.size(36.dp)) {
                Icon(
                    Icons.Rounded.ScreenRotation,
                    tr(if (isLandscape) "ws.overlay_rotate_portrait" else "ws.overlay_rotate_landscape"),
                    tint = colors.ink,
                    modifier = Modifier.size(18.dp)
                )
            }
            IconButton(onClick = onToggleKeyboard, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Rounded.Keyboard, tr("remote.pod.keyboard"), tint = colors.ink, modifier = Modifier.size(18.dp))
            }
            if (expanded) {
                IconButton(onClick = onToggleZoomLock, modifier = Modifier.size(36.dp)) {
                    Icon(
                        if (zoomLocked) Icons.Rounded.Lock else Icons.Rounded.LockOpen,
                        tr(if (zoomLocked) "ws.zoom_locked" else "ws.zoom_lock"),
                        tint = if (zoomLocked) colors.amber else colors.ink,
                        modifier = Modifier.size(18.dp)
                    )
                }
                IconButton(onClick = onToggleTouchMode, modifier = Modifier.size(36.dp)) {
                    Icon(
                        if (touchMode == TouchMode.DIRECT_TOUCH) Icons.Rounded.TouchApp else Icons.Rounded.Mouse,
                        tr(if (touchMode == TouchMode.DIRECT_TOUCH) "remote.pod.touch_direct" else "remote.pod.touch_trackpad"),
                        tint = colors.ink,
                        modifier = Modifier.size(18.dp)
                    )
                }
                IconButton(onClick = onOpenSettings, modifier = Modifier.size(36.dp)) {
                    Icon(Icons.Rounded.MoreHoriz, tr("common.more"), tint = colors.ink, modifier = Modifier.size(18.dp))
                }
            } else {
                IconButton(onClick = onOpenSettings, modifier = Modifier.size(34.dp)) {
                    Icon(Icons.Rounded.Tune, tr("common.more"), tint = colors.ink, modifier = Modifier.size(17.dp))
                }
            }
            IconButton(onClick = onToggleExpanded, modifier = Modifier.size(34.dp)) {
                Icon(
                    if (expanded) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                    tr(if (expanded) "ws.toolbar_collapse" else "ws.toolbar_expand"),
                    tint = colors.muted,
                    modifier = Modifier.size(18.dp)
                )
            }
        }
    }
}

@Composable
private fun RemoteFrameDock(
    touchMode: TouchMode,
    isLandscape: Boolean,
    zoomed: Boolean,
    onTouch: () -> Unit,
    onKeyboard: () -> Unit,
    onRotate: () -> Unit,
    onZoom: () -> Unit,
    onSettings: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 9.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        RemoteFrameTool(
            if (touchMode == TouchMode.DIRECT_TOUCH) Icons.Rounded.TouchApp else Icons.Rounded.Mouse,
            tr(if (touchMode == TouchMode.DIRECT_TOUCH) "remote.pod.touch_direct" else "remote.pod.touch_trackpad"),
            touchMode == TouchMode.TRACKPAD, Modifier.weight(1f), onTouch
        )
        RemoteFrameTool(Icons.Rounded.Keyboard, tr("remote.pod.keyboard"), false, Modifier.weight(1f), onKeyboard)
        RemoteFrameTool(
            Icons.Rounded.ScreenRotation,
            tr(if (isLandscape) "ws.overlay_rotate_portrait" else "ws.overlay_rotate_landscape"),
            false, Modifier.weight(1f), onRotate
        )
        RemoteFrameTool(
            if (zoomed) Icons.Rounded.ZoomOutMap else Icons.Rounded.Fullscreen,
            tr(if (zoomed) "ws.zoom_reset_short" else "workspace.zoom_in"), zoomed, Modifier.weight(1f), onZoom
        )
        RemoteFrameTool(Icons.Rounded.MoreHoriz, tr("common.more"), false, Modifier.weight(1f), onSettings)
    }
}

@Composable
private fun RemoteFrameTool(icon: ImageVector, label: String, active: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val colors = LocalDingPinColors.current
    val ink = if (active) colors.azure else colors.ink
    Surface(
        onClick = onClick,
        color = if (active) colors.azureSoft else Color.Transparent,
        shape = RoundedCornerShape(12.dp),
        modifier = modifier.heightIn(min = 52.dp)
    ) {
        Column(
            Modifier.padding(vertical = 5.dp, horizontal = 3.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically)
        ) {
            Icon(icon, contentDescription = null, tint = ink, modifier = Modifier.size(20.dp))
            Text(label, color = ink, fontSize = 11.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun RemoteTouchOptions(mode: TouchMode, onSelect: (TouchMode) -> Unit) {
    val colors = LocalDingPinColors.current
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        TouchMode.entries.forEach { option ->
            val selected = mode == option
            Surface(
                onClick = { onSelect(option) },
                color = if (selected) colors.azureSoft else colors.elevated,
                modifier = Modifier.weight(1f).heightIn(min = 44.dp),
                shape = RoundedCornerShape(10.dp)
            ) {
                Box(Modifier.padding(6.dp), contentAlignment = Alignment.Center) {
                    Text(option.label, color = if (selected) colors.azure else colors.ink, fontSize = 13.sp)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SessionControlSheet(
    touchMode: TouchMode,
    onSelectTouchMode: (TouchMode) -> Unit,
    onRightClick: () -> Unit,
    streamQualityPreset: StreamQualityPreset,
    highRefreshEnabled: Boolean,
    videoTelemetry: VideoTelemetry,
    hostStats: HostVideoStats?,
    linkBadge: String,
    videoStage: String,
    videoFitMode: VideoFitMode,
    zoom: Float,
    showDebugHud: Boolean,
    hasActiveWindow: Boolean,
    adaptState: DingPinAdaptState,
    snugSpec: SnugViewportSpec,
    isFullDesktop: Boolean,
    privacyCurtainEnabled: Boolean,
    privacyLockOnExit: Boolean,
    privacyStatusMessage: String,
    autoImeOnInputTap: Boolean,
    fullBleedCanvas: Boolean,
    remoteBezelMode: RemoteBezelMode,
    fullDesktopViewMode: FullDesktopViewMode,
    zoomLocked: Boolean,
    onDismiss: () -> Unit,
    onSelectBezelMode: (RemoteBezelMode) -> Unit,
    onSelectFullDesktopViewMode: (FullDesktopViewMode) -> Unit,
    onToggleZoomLocked: () -> Unit,
    onToggleFullBleedCanvas: () -> Unit,
    onToggleAutoIme: () -> Unit,
    onSelectQuality: (StreamQualityPreset) -> Unit,
    onToggleHighRefresh: (Boolean) -> Unit,
    onToggleFitMode: () -> Unit,
    onZoomReset: () -> Unit,
    onToggleVirtualDisplay: () -> Unit,
    onToggleSnug: () -> Unit,
    onSelectSnugDensity: (SnugDensityPreset) -> Unit,
    onToggleSnugFollowRotation: () -> Unit,
    onRestoreSnugWindowsNow: () -> Unit,
    onTogglePrivacyCurtain: (enabled: Boolean, lockOnExit: Boolean) -> Unit,
    onToggleDebugHud: () -> Unit,
    onPickFile: () -> Unit,
    onPushClipboard: () -> Unit,
    onRefreshKeyframe: () -> Unit,
    onResizeToViewport: () -> Unit,
    onOpenGestureGuide: () -> Unit,
    onOpenLinkDiagnostics: () -> Unit,
    onDisconnect: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var showAllQuality by rememberSaveable { mutableStateOf(false) }
    var showMore by rememberSaveable { mutableStateOf(false) }
    var showDiagnostics by rememberSaveable { mutableStateOf(false) }
    val adaptMode = when {
        adaptState.useVirtualDisplay -> "dedicated"
        snugSpec.enabled -> "fit"
        else -> "original"
    }
    fun applyAdaptMode(mode: String) {
        val wantVirtual = mode == "dedicated"
        val wantSnug = mode == "fit"
        if (adaptState.useVirtualDisplay != wantVirtual) onToggleVirtualDisplay()
        if (snugSpec.enabled != wantSnug) onToggleSnug()
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.canvas,
        contentColor = colors.ink
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                tr("workspace.settings"),
                modifier = Modifier.weight(1f),
                style = MaterialTheme.typography.titleLarge,
                color = colors.ink
            )
            Text(
                linkBadge,
                fontSize = 10.sp,
                color = colors.emerald,
                modifier = Modifier
                    .background(colors.emeraldSoft, RoundedCornerShape(999.dp))
                    .padding(horizontal = 8.dp, vertical = 4.dp)
            )
            TextButton(onClick = onDismiss) { Text("×", fontSize = 20.sp, color = colors.muted) }
        }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f, fill = false)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                SheetQuickTile(Icons.Rounded.Lock, tr("ws.quick_privacy"), active = privacyCurtainEnabled, modifier = Modifier.weight(1f)) {
                    onTogglePrivacyCurtain(!privacyCurtainEnabled, privacyLockOnExit)
                }
                SheetQuickTile(Icons.Rounded.UploadFile, tr("ws.action_send_file"), modifier = Modifier.weight(1f)) {
                    onPickFile()
                }
                SheetQuickTile(Icons.Rounded.ContentPaste, tr("ws.quick_clipboard"), modifier = Modifier.weight(1f)) {
                    onPushClipboard()
                }
                SheetQuickTile(Icons.Rounded.AspectRatio, tr("ws.quick_restore"), modifier = Modifier.weight(1f)) {
                    onResizeToViewport()
                }
            }
            if (privacyCurtainEnabled) {
                Surface(
                    color = colors.elevated,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(0.5.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    SheetSwitchRow(tr("ws.privacy_lock_exit"), privacyLockOnExit, {
                        onTogglePrivacyCurtain(true, !privacyLockOnExit)
                    })
                }
            }

            Surface(
                color = colors.elevated,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(0.5.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(tr("ws.quality_header"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .background(colors.recessed)
                            .padding(3.dp),
                        horizontalArrangement = Arrangement.spacedBy(3.dp)
                    ) {
                        StreamQualityPreset.compactCases.forEach { preset ->
                            val selected = streamQualityPreset.compactTier == preset
                            Surface(
                                onClick = { onSelectQuality(preset) },
                                color = if (selected) colors.azureSoft else Color.Transparent,
                                shape = RoundedCornerShape(6.dp),
                                border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                                modifier = Modifier.weight(1f)
                            ) {
                                Box(modifier = Modifier.padding(vertical = 7.dp), contentAlignment = Alignment.Center) {
                                    Text(
                                        text = preset.compactLabel,
                                        fontSize = 12.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                        color = if (selected) colors.azure else colors.muted,
                                        maxLines = 1
                                    )
                                }
                            }
                        }
                    }
                    Text(streamQualityPreset.detailLabel, fontSize = 11.sp, color = colors.muted)
                    TextButton(onClick = { showAllQuality = !showAllQuality }) {
                        Text(
                            if (showAllQuality) tr("ws.quality_advanced_collapse") else tr("ws.quality_advanced"),
                            fontSize = 12.sp,
                            color = colors.azure
                        )
                    }
                    if (showAllQuality) {
                        StreamQualityPreset.entries.chunked(3).forEach { rowPresets ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                rowPresets.forEach { preset ->
                                    val selected = streamQualityPreset == preset
                                    Surface(
                                        onClick = { onSelectQuality(preset) },
                                        color = if (selected) colors.azureSoft else colors.surface,
                                        shape = RoundedCornerShape(6.dp),
                                        border = BorderStroke(0.5.dp, if (selected) colors.borderStrong else colors.border),
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Box(modifier = Modifier.padding(vertical = 7.dp), contentAlignment = Alignment.Center) {
                                            Text(
                                                text = preset.shortLabel,
                                                fontSize = 11.sp,
                                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                                color = if (selected) colors.azure else colors.muted,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }
                                    }
                                }
                                repeat((3 - rowPresets.size).coerceAtLeast(0)) { Spacer(Modifier.weight(1f)) }
                            }
                        }
                        SheetSwitchRow(tr("ws.high_refresh_title"), highRefreshEnabled, { onToggleHighRefresh(!highRefreshEnabled) })
                    }
                }
            }

            Surface(
                color = colors.elevated,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(0.5.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(if (isFullDesktop) tr("ws.desktop_view_title") else tr("ws.adapt_header"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                    if (isFullDesktop) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .background(colors.recessed)
                                .padding(3.dp),
                            horizontalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            FullDesktopViewMode.entries.forEach { mode ->
                                val selected = fullDesktopViewMode == mode
                                Surface(
                                    onClick = { onSelectFullDesktopViewMode(mode) },
                                    color = if (selected) colors.azureSoft else Color.Transparent,
                                    shape = RoundedCornerShape(6.dp),
                                    border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Box(modifier = Modifier.padding(vertical = 7.dp), contentAlignment = Alignment.Center) {
                                        Text(
                                            text = mode.label,
                                            fontSize = 11.5.sp,
                                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                            color = if (selected) colors.azure else colors.muted,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }
                            }
                        }
                        Text(tr("ws.desktop_view_hint"), fontSize = 11.sp, color = colors.muted)
                    } else {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .background(colors.recessed)
                                .padding(3.dp),
                            horizontalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            listOf(
                                "dedicated" to tr("settings.dedicated"),
                                "fit" to tr("settings.fit"),
                                "original" to tr("settings.original")
                            ).forEach { (mode, label) ->
                                val selected = adaptMode == mode
                                Surface(
                                    onClick = { applyAdaptMode(mode) },
                                    color = if (selected) colors.azureSoft else Color.Transparent,
                                    shape = RoundedCornerShape(6.dp),
                                    border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Box(modifier = Modifier.padding(vertical = 7.dp), contentAlignment = Alignment.Center) {
                                        Text(
                                            text = label,
                                            fontSize = 11.5.sp,
                                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                            color = if (selected) colors.azure else colors.muted,
                                            maxLines = 1
                                        )
                                    }
                                }
                            }
                        }
                        if (snugSpec.enabled) {
                            Text(tr("ws.text_size_label"), fontSize = 11.5.sp, color = colors.muted)
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(colors.recessed)
                                    .padding(2.dp),
                                horizontalArrangement = Arrangement.spacedBy(2.dp)
                            ) {
                                listOf(
                                    SnugDensityPreset.COMPACT,
                                    SnugDensityPreset.STANDARD,
                                    SnugDensityPreset.LARGE
                                ).forEach { preset ->
                                    val selected = snugSpec.densityPreset == preset
                                    Surface(
                                        onClick = { onSelectSnugDensity(preset) },
                                        color = if (selected) colors.azureSoft else Color.Transparent,
                                        shape = RoundedCornerShape(6.dp),
                                        border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Box(modifier = Modifier.padding(vertical = 6.dp), contentAlignment = Alignment.Center) {
                                            Text(
                                                text = tr(preset.labelKey),
                                                fontSize = 11.sp,
                                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                                color = if (selected) colors.azure else colors.muted,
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
            }

            Surface(
                color = colors.elevated,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(0.5.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    SheetActionRow(Icons.Rounded.Tune, tr("ws.more_diagnostics")) { showMore = !showMore }
                    if (showMore) {
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetSwitchRow(tr("ws.zoom_lock"), zoomLocked, onToggleZoomLocked)
                        SheetSwitchRow(tr("workspace.show_frame"), remoteBezelMode == RemoteBezelMode.HANDHELD_BEZEL, {
                            onSelectBezelMode(
                                if (remoteBezelMode == RemoteBezelMode.HANDHELD_BEZEL) RemoteBezelMode.FRAMELESS
                                else RemoteBezelMode.HANDHELD_BEZEL
                            )
                        })
                        if (remoteBezelMode == RemoteBezelMode.FRAMELESS) {
                            SheetSwitchRow(tr("ws.full_bleed_canvas"), fullBleedCanvas, onToggleFullBleedCanvas)
                        }
                        SheetSwitchRow(tr("ws.auto_ime_title"), autoImeOnInputTap, onToggleAutoIme)
                        if (hasActiveWindow) {
                            SheetSwitchRow(tr("ws.hidpi_virtual_display"), adaptState.useVirtualDisplay, onToggleVirtualDisplay)
                        }
                        if (snugSpec.enabled) {
                            SheetSwitchRow(tr("snug.follow_rotation"), snugSpec.followRotation, onToggleSnugFollowRotation)
                            SheetActionRow(Icons.Rounded.AspectRatio, tr("snug.restore_all_now"), onRestoreSnugWindowsNow)
                        }
                        SheetSwitchRow(tr("ws.toggle_hud"), showDebugHud, onToggleDebugHud)
                        SheetActionRow(Icons.Rounded.Speed, tr("tab.link_diagnostics"), onOpenLinkDiagnostics)
                        SheetActionRow(Icons.AutoMirrored.Rounded.HelpOutline, tr("ws.action_gestures"), onOpenGestureGuide)
                        SheetActionRow(Icons.Rounded.AdsClick, tr("remote.longpress_rightclick")) {
                            onRightClick()
                            onDismiss()
                        }
                        if (hasActiveWindow) {
                            SheetActionRow(Icons.Rounded.Refresh, tr("ws.action_keyframe"), onRefreshKeyframe)
                        }
                        SheetActionRow(Icons.Rounded.Tune, tr("ws.diagnostics")) { showDiagnostics = !showDiagnostics }
                        if (showDiagnostics) {
                            Column(
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(linkBadge, fontSize = 11.sp, color = colors.ink, fontFamily = FontFamily.Monospace)
                                hostStats?.let {
                                    Text(tr("ws.stats_host", it.captureFps, it.encodeFps, it.writeFps), fontSize = 11.sp, color = colors.ink, fontFamily = FontFamily.Monospace)
                                    Text(tr("ws.stats_delay", it.encodeMs, it.queueMs), fontSize = 11.sp, color = colors.ink, fontFamily = FontFamily.Monospace)
                                }
                                Text(tr("ws.stats_display", videoTelemetry.decodeFps, videoTelemetry.decodeMs, videoTelemetry.fps), fontSize = 11.sp, color = colors.ink, fontFamily = FontFamily.Monospace)
                            }
                        }
                    }
                }
            }

            Surface(
                onClick = onDisconnect,
                color = colors.vermilionSoft,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(0.5.dp, colors.vermilion.copy(alpha = 0.35f)),
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center
                ) {
                    Icon(Icons.Rounded.PowerSettingsNew, contentDescription = null, tint = colors.vermilion, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(7.dp))
                    Text(tr("lobby.back_to_devices"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = colors.vermilion)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LegacySessionControlSheet(
    touchMode: TouchMode,
    onSelectTouchMode: (TouchMode) -> Unit,
    onRightClick: () -> Unit,
    streamQualityPreset: StreamQualityPreset,
    highRefreshEnabled: Boolean,
    videoTelemetry: VideoTelemetry,
    hostStats: HostVideoStats?,
    linkBadge: String,
    videoStage: String,
    videoFitMode: VideoFitMode,
    zoom: Float,
    showDebugHud: Boolean,
    hasActiveWindow: Boolean,
    adaptState: DingPinAdaptState,
    snugSpec: SnugViewportSpec,
    isFullDesktop: Boolean,
    privacyCurtainEnabled: Boolean,
    privacyLockOnExit: Boolean,
    privacyStatusMessage: String,
    autoImeOnInputTap: Boolean,
    fullBleedCanvas: Boolean,
    remoteBezelMode: RemoteBezelMode,
    fullDesktopViewMode: FullDesktopViewMode,
    zoomLocked: Boolean,
    onDismiss: () -> Unit,
    onSelectBezelMode: (RemoteBezelMode) -> Unit,
    onSelectFullDesktopViewMode: (FullDesktopViewMode) -> Unit,
    onToggleZoomLocked: () -> Unit,
    onToggleFullBleedCanvas: () -> Unit,
    onToggleAutoIme: () -> Unit,
    onSelectQuality: (StreamQualityPreset) -> Unit,
    onToggleHighRefresh: (Boolean) -> Unit,
    onToggleFitMode: () -> Unit,
    onZoomReset: () -> Unit,
    onToggleVirtualDisplay: () -> Unit,
    onToggleSnug: () -> Unit,
    onSelectSnugDensity: (SnugDensityPreset) -> Unit,
    onToggleSnugFollowRotation: () -> Unit,
    onRestoreSnugWindowsNow: () -> Unit,
    onTogglePrivacyCurtain: (enabled: Boolean, lockOnExit: Boolean) -> Unit,
    onToggleDebugHud: () -> Unit,
    onPickFile: () -> Unit,
    onPushClipboard: () -> Unit,
    onRefreshKeyframe: () -> Unit,
    onResizeToViewport: () -> Unit,
    onOpenGestureGuide: () -> Unit,
    onOpenLinkDiagnostics: () -> Unit,
    onDisconnect: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var showDiagnostics by rememberSaveable { mutableStateOf(false) }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.canvas,
        contentColor = colors.ink
    ) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onDismiss) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("btn.back"))
                }
                Text(tr("workspace.settings"), modifier = Modifier.padding(start = 12.dp),
                    style = MaterialTheme.typography.titleMedium, color = colors.ink)
            }
        }
        Column(
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false)
                .verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Surface(
                color = colors.elevated,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(0.5.dp, colors.border),
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(tr("ws.quality_header"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                        val liveW = if (videoTelemetry.actualWidth > 0) videoTelemetry.actualWidth else videoTelemetry.width
                        val liveH = if (videoTelemetry.actualHeight > 0) videoTelemetry.actualHeight else videoTelemetry.height
                        if (hasActiveWindow && liveW > 0 && liveH > 0) {
                            Text(
                                text = String.format(
                                    Locale.US,
                                    "%s · %dx%d · %dfps · %.1fMbps",
                                    videoTelemetry.codec,
                                    liveW,
                                    liveH,
                                    videoTelemetry.fps,
                                    videoTelemetry.bitrateMbps
                                ),
                                fontFamily = FontFamily.Monospace,
                                fontSize = 10.5.sp,
                                color = colors.emerald
                            )
                        }
                    }

                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .background(colors.recessed)
                            .padding(4.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        StreamQualityPreset.entries.chunked(3).forEach { rowPresets ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                rowPresets.forEach { preset ->
                                    val selected = streamQualityPreset == preset
                                    Surface(
                                        onClick = { onSelectQuality(preset) },
                                        color = if (selected) colors.azureSoft else Color.Transparent,
                                        shape = RoundedCornerShape(6.dp),
                                        border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Box(modifier = Modifier.padding(vertical = 7.dp), contentAlignment = Alignment.Center) {
                                            Text(
                                                text = preset.shortLabel,
                                                fontSize = 12.sp,
                                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                                color = if (selected) colors.azure else colors.muted,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }
                                    }
                                }
                                repeat((3 - rowPresets.size).coerceAtLeast(0)) {
                                    Spacer(Modifier.weight(1f))
                                }
                            }
                        }
                    }

                    Text(streamQualityPreset.detailLabel, fontSize = 11.sp, color = colors.muted)

                    HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
                            Text(tr("ws.high_refresh_title"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                            Text(tr("ws.high_refresh_desc"), fontSize = 11.sp, color = colors.muted)
                        }
                        Switch(
                            checked = highRefreshEnabled,
                            onCheckedChange = onToggleHighRefresh
                        )
                    }
                }
            }

            // Fit/Fill + Reset Zoom row
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Surface(
                    onClick = onToggleFitMode,
                    color = colors.elevated,
                    shape = RoundedCornerShape(9.dp),
                    border = BorderStroke(0.5.dp, colors.border),
                    modifier = Modifier.weight(1f)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(tr("ws.zoom_label"), fontSize = 13.sp, color = colors.muted)
                        Text(videoFitMode.label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                    }
                }

                Surface(
                    onClick = onZoomReset,
                    color = colors.elevated,
                    shape = RoundedCornerShape(9.dp),
                    border = BorderStroke(0.5.dp, colors.border)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        Icon(Icons.Rounded.ZoomOutMap, contentDescription = null, tint = colors.ink, modifier = Modifier.size(15.dp))
                        Text(
                            text = tr("ws.zoom_reset_btn", zoom),
                            fontFamily = FontFamily.Monospace,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = colors.ink
                        )
                    }
                }
            }

            Text(tr("ws.desktop_view_title"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .background(colors.recessed)
                    .padding(4.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                FullDesktopViewMode.entries.forEach { mode ->
                    val selected = fullDesktopViewMode == mode
                    Surface(
                        onClick = { onSelectFullDesktopViewMode(mode) },
                        color = if (selected) colors.azureSoft else Color.Transparent,
                        shape = RoundedCornerShape(6.dp),
                        border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                        modifier = Modifier.weight(1f)
                    ) {
                        Box(modifier = Modifier.padding(vertical = 7.dp, horizontal = 4.dp), contentAlignment = Alignment.Center) {
                            Text(
                                text = mode.label,
                                fontSize = 11.5.sp,
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                color = if (selected) colors.azure else colors.muted,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
            Text(tr("ws.desktop_view_hint"), fontSize = 11.sp, color = colors.muted)

            SheetSwitchRow(tr("ws.zoom_lock"), zoomLocked, onToggleZoomLocked)

            if (hasActiveWindow && remoteBezelMode == RemoteBezelMode.FRAMELESS) {
                Surface(
                    color = colors.elevated,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(0.5.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SheetSwitchRow(tr("ws.full_bleed_canvas"), fullBleedCanvas, onToggleFullBleedCanvas)
                    }
                }
            }

            Text(tr("workspace.gestures"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
            RemoteTouchOptions(touchMode, onSelectTouchMode)
            SheetSwitchRow(tr("workspace.show_frame"), remoteBezelMode == RemoteBezelMode.HANDHELD_BEZEL, {
                onSelectBezelMode(if (remoteBezelMode == RemoteBezelMode.HANDHELD_BEZEL) RemoteBezelMode.FRAMELESS else RemoteBezelMode.HANDHELD_BEZEL)
            })

            var showAdvanced by rememberSaveable { mutableStateOf(false) }
            SheetActionRow(Icons.Rounded.Tune, tr("workspace.more_controls")) { showAdvanced = !showAdvanced }
            if (showAdvanced) {
                // DingPin 专属控制区 (分栏焦点 + 虚拟屏重排 + 熄屏防窥 + 听窗联动)
                Surface(
                    color = colors.elevated,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(0.5.dp, colors.borderStrong),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text("Tally · ${tr("ws.controls")}", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = colors.azure)

                        SheetSwitchRow(
                            label = tr("ws.hidpi_virtual_display"),
                            checked = adaptState.useVirtualDisplay,
                            onToggle = onToggleVirtualDisplay
                        )
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetSwitchRow(
                            label = tr("ws.auto_ime_title"),
                            checked = autoImeOnInputTap,
                            onToggle = onToggleAutoIme
                        )
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetSwitchRow(
                            label = tr("ws.privacy_curtain_title"),
                            checked = privacyCurtainEnabled,
                            onToggle = { onTogglePrivacyCurtain(!privacyCurtainEnabled, privacyLockOnExit) }
                        )
                        if (privacyCurtainEnabled) {
                            HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                            SheetSwitchRow(
                                label = tr("ws.privacy_lock_exit"),
                                checked = privacyLockOnExit,
                                onToggle = { onTogglePrivacyCurtain(true, !privacyLockOnExit) }
                            )
                            Text(
                                text = tr("ws.privacy_lock_exit_sub"),
                                fontSize = 11.sp,
                                color = colors.amber
                            )
                            if (privacyStatusMessage.isNotBlank()) {
                                Text(privacyStatusMessage, fontSize = 11.sp, color = colors.emerald)
                            }
                        }
                    }
                }

                if (!isFullDesktop && hasActiveWindow) {
                    Surface(
                        color = colors.elevated,
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(0.5.dp, colors.borderStrong),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            SheetSwitchRow(
                                label = if (snugSpec.enabled) tr("snug.layout_fit") else tr("snug.layout_original"),
                                checked = snugSpec.enabled,
                                onToggle = onToggleSnug
                            )
                            if (snugSpec.enabled) {
                                Text(tr("ws.text_size_label"), fontSize = 11.5.sp, color = colors.muted)
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(colors.recessed)
                                        .padding(2.dp),
                                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                                ) {
                                    listOf(
                                        SnugDensityPreset.COMPACT,
                                        SnugDensityPreset.STANDARD,
                                        SnugDensityPreset.LARGE
                                    ).forEach { preset ->
                                        val selected = snugSpec.densityPreset == preset
                                        Surface(
                                            onClick = { onSelectSnugDensity(preset) },
                                            color = if (selected) colors.azureSoft else Color.Transparent,
                                            shape = RoundedCornerShape(6.dp),
                                            border = if (selected) BorderStroke(0.5.dp, colors.borderStrong) else null,
                                            modifier = Modifier.weight(1f)
                                        ) {
                                            Box(modifier = Modifier.padding(vertical = 6.dp), contentAlignment = Alignment.Center) {
                                                Text(
                                                    text = tr(preset.labelKey),
                                                    fontSize = 11.sp,
                                                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                                    color = if (selected) colors.azure else colors.muted,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis
                                                )
                                            }
                                        }
                                    }
                                }
                                HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                                SheetSwitchRow(
                                    label = tr("snug.follow_rotation"),
                                    checked = snugSpec.followRotation,
                                    onToggle = onToggleSnugFollowRotation
                                )
                                HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                                SheetActionRow(Icons.Rounded.AspectRatio, tr("snug.restore_all_now"), onRestoreSnugWindowsNow)
                            }
                        }
                    }
                }

                    // Core Actions group
                Surface(
                    color = colors.elevated,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(0.5.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column {
                        SheetActionRow(Icons.Rounded.Speed, tr("tab.link_diagnostics"), onOpenLinkDiagnostics)
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetActionRow(Icons.Rounded.UploadFile, tr("ws.action_send_file"), onPickFile)
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetActionRow(Icons.Rounded.ContentPaste, tr("ws.action_push_clip"), onPushClipboard)
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetActionRow(Icons.AutoMirrored.Rounded.HelpOutline, tr("ws.action_gestures"), onOpenGestureGuide)
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                        SheetActionRow(Icons.Rounded.AdsClick, tr("remote.longpress_rightclick")) {
                            onRightClick()
                            onDismiss()
                        }
                    }
                }

                // Collapsible Diagnostics & Calibration
                Surface(
                    color = colors.elevated,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(0.5.dp, colors.border),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(modifier = Modifier.fillMaxWidth()) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { showDiagnostics = !showDiagnostics }
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(tr("ws.diagnostics"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                                Text(tr(if (hasActiveWindow) videoStage else "ws.diagnostics_sub"), fontSize = 11.sp, color = colors.muted)
                            }
                            Icon(
                                imageVector = if (showDiagnostics) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                                contentDescription = null,
                                tint = colors.muted,
                                modifier = Modifier.size(18.dp)
                            )
                        }
                        AnimatedVisibility(visible = showDiagnostics) {
                            Column {
                                HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                                if (hasActiveWindow) {
                                    Column(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                        @Composable fun line(value: String) {
                                            Text(value, fontSize = 11.sp, color = colors.ink, fontFamily = FontFamily.Monospace)
                                        }
                                        line(linkBadge)
                                        hostStats?.let {
                                            line(tr("ws.stats_host", it.captureFps, it.encodeFps, it.writeFps))
                                            line(tr("ws.stats_delay", it.encodeMs, it.queueMs))
                                        }
                                        line(tr("ws.stats_display", videoTelemetry.decodeFps, videoTelemetry.decodeMs, videoTelemetry.fps))
                                        line(tr("ws.stats_queue", videoTelemetry.pendingFrames, videoTelemetry.skippedFrames, videoTelemetry.worstGapMs))
                                    }
                                }
                                SheetSwitchRow(tr("ws.toggle_hud"), showDebugHud, onToggleDebugHud)
                                if (hasActiveWindow) {
                                    HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                                    SheetActionRow(Icons.Rounded.AspectRatio, tr("ws.action_resize_win"), onResizeToViewport)
                                    HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                                    SheetActionRow(Icons.Rounded.Refresh, tr("ws.action_keyframe"), onRefreshKeyframe)
                                }
                            }
                        }
                    }
                }

            }
            // Disconnect
            Surface(
                onClick = onDisconnect,
                color = colors.vermilionSoft,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(0.5.dp, colors.vermilion.copy(alpha = 0.35f)),
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center
                ) {
                    Icon(Icons.Rounded.PowerSettingsNew, contentDescription = null, tint = colors.vermilion, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(7.dp))
                    Text(tr("lobby.back_to_devices"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = colors.vermilion)
                }
            }
        }
    }
}

@Composable
private fun SheetSwitchRow(label: String, checked: Boolean, onToggle: () -> Unit, enabled: Boolean = true) {
    val colors = LocalDingPinColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(enabled = enabled, onClick = onToggle)
            .padding(horizontal = 14.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Text(label, fontSize = 13.sp, color = if (enabled) colors.ink else colors.muted, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = { onToggle() }, enabled = enabled)
    }
}

@Composable
private fun SheetActionRow(icon: ImageVector, label: String, onClick: () -> Unit) {
    val colors = LocalDingPinColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Icon(icon, contentDescription = null, tint = colors.muted, modifier = Modifier.size(18.dp))
        Text(label, fontSize = 13.sp, color = colors.ink)
    }
}

@Composable
private fun SheetQuickTile(
    icon: ImageVector,
    label: String,
    active: Boolean = false,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val colors = LocalDingPinColors.current
    Surface(
        onClick = onClick,
        color = if (active) colors.azureSoft else colors.elevated,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(0.5.dp, if (active) colors.azure else colors.border),
        modifier = modifier
    ) {
        Column(
            modifier = Modifier.padding(vertical = 9.dp, horizontal = 2.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Icon(
                icon,
                contentDescription = null,
                tint = if (active) colors.azure else colors.ink,
                modifier = Modifier.size(16.dp)
            )
            Text(
                label,
                fontSize = 10.sp,
                color = if (active) colors.azure else colors.ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun RemoteVideoCanvas(
    viewModel: OpenUUViewModel,
    activeWindowId: Int,
    activePopovers: List<WindowTopologyItem>,
    popoverReadyIds: Set<Int>,
    touchMode: TouchMode,
    videoFitMode: VideoFitMode,
    isFullDesktop: Boolean = false,
    chatPanes: ChatPanes?,
    splitFocus: DingPinSplitFocus,
    zoom: Float,
    pan: Offset,
    zoomLocked: Boolean,
    zoomSingleFingerMode: ZoomSingleFingerMode,
    allowControl: Boolean,
    onZoomPanChanged: (Float, Offset) -> Unit,
    cursorPos: Offset,
    cursorKind: String,
    telemetry: VideoTelemetry,
    linkBadge: String,
    showDebugHud: Boolean,
    transientToast: String?,
    onTransientToast: (String) -> Unit,
    imeOcclusionPx: Float = 0f,
    focusedInputNormY: Float = 0.88f,
    onFocusedInputNormYChanged: (Float) -> Unit = {},
    onThreeFingerTap: () -> Unit,
    onThreeFingerVerticalSwipe: (Boolean) -> Unit,
    onViewportLogicalSizeChanged: (Size) -> Unit,
    onViewportDpSizeChanged: (Float, Float) -> Unit = { _, _ -> },
    snapLabel: String? = null,
    onEdgeSplitSwipe: (Boolean) -> Unit = {},
    cornerRadiusDp: Float = 0f
) {
    val colors = LocalDingPinColors.current
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val scrollScope = rememberCoroutineScope()
    var gestureVisual by remember(activeWindowId) { mutableStateOf(GestureVisualState()) }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(if (isFullDesktop) Color.Black else colors.canvas)
            .clipToBounds()
    ) {
        val containerW = constraints.maxWidth.toFloat().coerceAtLeast(1f)
        val containerH = constraints.maxHeight.toFloat().coerceAtLeast(1f)

        val dpW = with(density) { containerW.toDp().value }
        val dpH = with(density) { containerH.toDp().value }
        val logicalW = (dpW * 1.4f).coerceIn(600f, 1600f)
        val logicalH = (dpH * 1.4f).coerceIn(400f, 1200f)
        LaunchedEffect(logicalW, logicalH) { onViewportLogicalSizeChanged(Size(logicalW, logicalH)) }
        LaunchedEffect(dpW, dpH) { onViewportDpSizeChanged(dpW, dpH) }

        val (streamW, streamH) = if (telemetry.width > 0 && telemetry.height > 0) {
            telemetry.width.toFloat() to telemetry.height.toFloat()
        } else {
            viewModel.currentLogicalSize()
        }
        val aspect = (streamW / streamH.coerceAtLeast(1f)).coerceIn(0.35f, 3.5f)
        val containerAspect = containerW / containerH

        val fittedW: Float
        val fittedH: Float
        if (containerAspect > aspect) {
            fittedH = containerH
            fittedW = containerH * aspect
        } else {
            fittedW = containerW
            fittedH = containerW / aspect
        }
        val offsetX = (containerW - fittedW) / 2f
        val offsetY = (containerH - fittedH) / 2f
        val baseRect = Rect(offsetX, offsetY, offsetX + fittedW, offsetY + fittedH)

        // Combine VideoFitMode & DingPin Split-Pane Focus (all coordinates stay consistent across Video, Popovers & Touch)
        val useSplitFocus = chatPanes != null && splitFocus != DingPinSplitFocus.FULL
        val leftList = splitFocus == DingPinSplitFocus.LEFT_LIST
        val splitBaseScale = if (chatPanes != null && useSplitFocus) {
            val fraction = if (leftList) chatPanes.ratio + 0.06f else 1f - chatPanes.ratio
            min(containerW / (fittedW * fraction).coerceAtLeast(1f), containerH / fittedH.coerceAtLeast(1f))
                .coerceAtLeast(1f)
        } else if (videoFitMode == VideoFitMode.FILL) {
            max(containerW / fittedW.coerceAtLeast(1f), containerH / fittedH.coerceAtLeast(1f))
        } else 1f
        val effectiveScale = zoom * splitBaseScale
        val rawSplitPanX = if (useSplitFocus) {
            (if (leftList) 1f else -1f) * (fittedW * splitBaseScale - containerW).coerceAtLeast(0f) * zoom * 0.5f
        } else 0f
        val maxPanX = ((fittedW * effectiveScale - containerW) / 2f).coerceAtLeast(0f)
        val maxPanY = ((fittedH * effectiveScale - containerH) / 2f).coerceAtLeast(0f)
        val safeLiftReserve = imeOcclusionPx.coerceAtLeast(0f)
        val minPanY = -(maxPanY + safeLiftReserve)
        val visibleBottomY = (containerH - safeLiftReserve - with(density) { 20.dp.toPx() }).coerceAtLeast(containerH * 0.25f)
        val focusScreenY = (baseRect.top + focusedInputNormY * fittedH - baseRect.center.y) * effectiveScale + baseRect.center.y
        val rawImeLiftY = if (safeLiftReserve > 0f && focusScreenY > visibleBottomY) {
            -(focusScreenY - visibleBottomY)
        } else {
            0f
        }
        val targetImeLiftY = rawImeLiftY.coerceIn(minPanY, 0f)
        val animatedImeLiftY by animateFloatAsState(
            targetValue = targetImeLiftY,
            animationSpec = spring(stiffness = Spring.StiffnessMediumLow),
            label = "imeLiftY"
        )
        val effectivePan = Offset(
            x = (rawSplitPanX + pan.x).coerceIn(-maxPanX, maxPanX),
            y = (pan.y + animatedImeLiftY).coerceIn(minPanY, maxPanY)
        )

        val (parentW, parentH) = viewModel.currentLogicalSize()
        val safeParentW = parentW.coerceAtLeast(1f)
        val safeParentH = parentH.coerceAtLeast(1f)

        val placedPopovers = remember(activePopovers, fittedW, fittedH, containerW, containerH, safeParentW, safeParentH) {
            activePopovers.mapNotNull { pop ->
                if (pop.width <= 1f || pop.height <= 1f) return@mapNotNull null
                val popWPx = ((pop.width / safeParentW) * fittedW).coerceIn(1f, containerW)
                val popHPx = ((pop.height / safeParentH) * fittedH).coerceIn(1f, containerH)
                val rawLeftPx = (pop.relX / safeParentW) * fittedW
                val rawTopPx = (pop.relY / safeParentH) * fittedH
                val clampedLeftPx = rawLeftPx.coerceIn(-offsetX, max(-offsetX, fittedW + offsetX - popWPx))
                val clampedTopPx = rawTopPx.coerceIn(-offsetY, max(-offsetY, fittedH + offsetY - popHPx))
                val safeFittedW = fittedW.coerceAtLeast(1f)
                val safeFittedH = fittedH.coerceAtLeast(1f)
                PlacedPopoverVisual(
                    item = pop,
                    leftPx = clampedLeftPx,
                    topPx = clampedTopPx,
                    widthPx = popWPx,
                    heightPx = popHPx,
                    normLeft = clampedLeftPx / safeFittedW,
                    normTop = clampedTopPx / safeFittedH,
                    normRight = (clampedLeftPx + popWPx) / safeFittedW,
                    normBottom = (clampedTopPx + popHPx) / safeFittedH,
                    effRelX = (clampedLeftPx / safeFittedW) * safeParentW,
                    effRelY = (clampedTopPx / safeFittedH) * safeParentH
                )
            }
        }

        val currentZoom by rememberUpdatedState(zoom)
        val currentZoomLocked by rememberUpdatedState(zoomLocked)
        val currentZoomSingleFingerMode by rememberUpdatedState(zoomSingleFingerMode)
        val currentPan by rememberUpdatedState(pan)
        val currentEffectivePan by rememberUpdatedState(effectivePan)
        val currentBaseRect by rememberUpdatedState(baseRect)
        val currentFillScale by rememberUpdatedState(splitBaseScale)
        val currentList by rememberUpdatedState(if (leftList) chatPanes else null)
        val currentUseSplitFocus by rememberUpdatedState(useSplitFocus)
        val currentRawSplitPanX by rememberUpdatedState(rawSplitPanX)
        val currentImeOcclusionPx by rememberUpdatedState(safeLiftReserve)
        val currentAnimatedImeLiftY by rememberUpdatedState(animatedImeLiftY)
        val currentContainerSize by rememberUpdatedState(Size(containerW, containerH))
        val currentParentLogicalSize by rememberUpdatedState(safeParentW to safeParentH)
        // Keep the decoder surfaces mounted, but don't intercept touches before the first frame.
        val visiblePopovers = remember(placedPopovers, popoverReadyIds) {
            placedPopovers.filter { it.item.windowId in popoverReadyIds }
        }
        val currentPlacedPopovers by rememberUpdatedState(visiblePopovers)
        val isRightClickArmed by viewModel.rightClickArmed.collectAsState()
        val currentRightClickArmed by rememberUpdatedState(isRightClickArmed)
        val currentTouchMode by rememberUpdatedState(touchMode)
        val onZoomPanLatest by rememberUpdatedState(onZoomPanChanged)
        val onFocusedInputNormYLatest by rememberUpdatedState(onFocusedInputNormYChanged)
        val onTransientToastLatest by rememberUpdatedState(onTransientToast)
        val onThreeFingerTapLatest by rememberUpdatedState(onThreeFingerTap)
        val onThreeFingerSwipeLatest by rememberUpdatedState(onThreeFingerVerticalSwipe)
        val edgeMarginPx = with(density) { 64.dp.toPx() }
        val inertialScroll = remember(activeWindowId) {
            InertialScrollEngine(scrollScope) { nx, ny, dx, dy, scrollPhase, momentumPhase ->
                if (viewModel.activeWindowId.value != activeWindowId) return@InertialScrollEngine
                val hit = currentPlacedPopovers.asReversed().firstOrNull { p ->
                    nx >= p.normLeft && nx <= p.normRight && ny >= p.normTop && ny <= p.normBottom
                }
                if (hit != null) {
                    val lx = ((nx - hit.normLeft) / (hit.normRight - hit.normLeft).coerceAtLeast(0.0001f)) * hit.item.width
                    val ly = ((ny - hit.normTop) / (hit.normBottom - hit.normTop).coerceAtLeast(0.0001f)) * hit.item.height
                    viewModel.sendPopoverScrollDirect(hit.item.windowId, lx, ly, dx, dy, scrollPhase, momentumPhase)
                } else {
                    viewModel.sendScrollNormalizedPhased(nx, ny, dx, dy, scrollPhase, momentumPhase)
                }
            }
        }
        DisposableEffect(inertialScroll, touchMode, allowControl) {
            onDispose { inertialScroll.cancelMomentumAndBrake() }
        }

        fun clampUserPanFor(raw: Offset, targetZoom: Float): Offset {
            val rect = currentBaseRect
            val cSize = currentContainerSize
            val eff = targetZoom * currentFillScale
            val maxX = ((rect.width * eff - cSize.width) / 2f).coerceAtLeast(0f)
            val maxY = ((rect.height * eff - cSize.height) / 2f).coerceAtLeast(0f)
            val minManualY = -(maxY + currentImeOcclusionPx) - currentAnimatedImeLiftY
            val maxManualY = maxY - currentAnimatedImeLiftY
            val clampedY = raw.y.coerceIn(min(minManualY, maxManualY), max(minManualY, maxManualY))
            return if (currentUseSplitFocus) {
                val baseSplitX = currentRawSplitPanX * (targetZoom / currentZoom.coerceAtLeast(0.01f))
                val minUserX = -maxX - baseSplitX
                val maxUserX = maxX - baseSplitX
                Offset(raw.x.coerceIn(min(minUserX, maxUserX), max(minUserX, maxUserX)), clampedY)
            } else {
                Offset(raw.x.coerceIn(-maxX, maxX), clampedY)
            }
        }

        fun projectTouch(pt: Offset, allowOutside: Boolean): Offset {
            val rect = currentBaseRect
            val (x, y) = ViewportMapper.touchInRenderedVideo(
                screenX = pt.x,
                screenY = pt.y,
                baseRect = DisplayRect(rect.left, rect.top, rect.width, rect.height),
                scale = currentZoom * currentFillScale,
                offsetX = currentEffectivePan.x,
                offsetY = currentEffectivePan.y,
                allowOutside = allowOutside,
            )
            return Offset(x, y)
        }

        fun screenToNormalized(pt: Offset) = projectTouch(pt, currentPlacedPopovers.isNotEmpty())

        fun canStartInput(pt: Offset): Boolean {
            if (currentTouchMode == TouchMode.TRACKPAD) return true
            val n = projectTouch(pt, true)
            return (n.x in 0f..1f && n.y in 0f..1f) || currentPlacedPopovers.any { pop ->
                n.x in pop.normLeft..pop.normRight && n.y in pop.normTop..pop.normBottom
            }
        }

        fun dispatchMouseEvent(n: Offset, eventType: Int, button: Int, clickCount: Int) {
            if (viewModel.activeWindowId.value != activeWindowId) return
            if (eventType == MOUSE_MOVE || eventType == MOUSE_DOWN) {
                val hit = currentPlacedPopovers.asReversed().firstOrNull { p ->
                    n.x >= p.normLeft && n.x <= p.normRight && n.y >= p.normTop && n.y <= p.normBottom
                }
                if (hit != null) {
                    val lx = ((n.x - hit.normLeft) / (hit.normRight - hit.normLeft).coerceAtLeast(0.0001f)) * hit.item.width
                    val ly = ((n.y - hit.normTop) / (hit.normBottom - hit.normTop).coerceAtLeast(0.0001f)) * hit.item.height
                    viewModel.sendPopoverMouseDirect(
                        popoverWindowId = hit.item.windowId,
                        lx = lx,
                        ly = ly,
                        effectiveRelX = hit.effRelX,
                        effectiveRelY = hit.effRelY,
                        eventType = eventType,
                        button = button,
                        clickCount = clickCount
                    )
                    return
                }
            }
            viewModel.sendMouseNormalized(n.x, n.y, eventType, button, clickCount)
        }

        fun dispatchScrollEvent(n: Offset, dx: Float, dy: Float, isContinuous: Boolean = true) {
            val hit = currentPlacedPopovers.asReversed().firstOrNull { p ->
                n.x >= p.normLeft && n.x <= p.normRight && n.y >= p.normTop && n.y <= p.normBottom
            }
            if (hit != null) {
                val lx = ((n.x - hit.normLeft) / (hit.normRight - hit.normLeft).coerceAtLeast(0.0001f)) * hit.item.width
                val ly = ((n.y - hit.normTop) / (hit.normBottom - hit.normTop).coerceAtLeast(0.0001f)) * hit.item.height
                viewModel.sendPopoverScrollDirect(hit.item.windowId, lx, ly, dx, dy, isContinuous = isContinuous)
                return
            }
            viewModel.sendScrollNormalized(n.x, n.y, dx, dy, isContinuous = isContinuous)
        }

        fun autoPanForTrackpadCursor(nextCursor: Offset) {
            val z = currentZoom
            if (z <= 1.03f && currentFillScale <= 1.03f) return
            val rect = currentBaseRect
            val cSize = currentContainerSize
            val eff = z * currentFillScale
            val effPan = currentEffectivePan
            val sx = (rect.left + nextCursor.x * rect.width - rect.center.x) * eff + rect.center.x + effPan.x
            val sy = (rect.top + nextCursor.y * rect.height - rect.center.y) * eff + rect.center.y + effPan.y
            val mx = min(cSize.width * 0.16f, edgeMarginPx)
            val my = min(cSize.height * 0.16f, edgeMarginPx)
            val dx = when {
                sx < mx -> mx - sx
                sx > cSize.width - mx -> (cSize.width - mx) - sx
                else -> 0f
            }
            val dy = when {
                sy < my -> my - sy
                sy > cSize.height - my -> (cSize.height - my) - sy
                else -> 0f
            }
            if (dx != 0f || dy != 0f) {
                val updated = clampUserPanFor(currentPan + Offset(dx, dy), z)
                if (updated != currentPan) onZoomPanLatest(z, updated)
            }
        }

        LaunchedEffect(containerW, containerH, videoFitMode, splitFocus, zoom, safeLiftReserve) {
            val clamped = clampUserPanFor(pan, zoom)
            if (clamped != pan) onZoomPanChanged(zoom, clamped)
        }

        val fittedWDp = with(density) { fittedW.toDp() }
        val fittedHDp = with(density) { fittedH.toDp() }

        // Main video renders directly via SurfaceView (lowest compositor latency on Android).
        // Sizing/translation/clipBounds are updated directly on the View inside a full-size FrameLayout
        // so zoomed HWC layers never bleed outside the viewport on OEM compositors.
        key(activeWindowId) {
            val mainSurfaceRef = remember(activeWindowId) { arrayOfNulls<Surface>(1) }
            DisposableEffect(activeWindowId) {
                onDispose {
                    val s = mainSurfaceRef[0]
                    mainSurfaceRef[0] = null
                    if (s != null) {
                        viewModel.detachVideoSurfaceBlocking(s)
                    }
                }
            }
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { ctx ->
                    val surfaceView = SurfaceView(ctx).apply {
                        setZOrderOnTop(false)
                        setZOrderMediaOverlay(false)
                        holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) {
                                val s = holder.surface
                                mainSurfaceRef[0] = s
                                viewModel.attachVideoSurface(s)
                            }

                            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

                            override fun surfaceDestroyed(holder: SurfaceHolder) {
                                val s = holder.surface
                                if (mainSurfaceRef[0] === s) {
                                    mainSurfaceRef[0] = null
                                }
                                viewModel.detachVideoSurfaceBlocking(s)
                            }
                        })
                    }
                    FrameLayout(ctx).apply {
                        clipChildren = true
                        clipToPadding = true
                        addView(
                            surfaceView,
                            FrameLayout.LayoutParams(
                                fittedW.roundToInt().coerceAtLeast(1),
                                fittedH.roundToInt().coerceAtLeast(1),
                                Gravity.CENTER
                            )
                        )
                    }
                },
                update = { container ->
                    val sv = container.getChildAt(0) as SurfaceView
                    val scaledW = (fittedW * effectiveScale).roundToInt().coerceAtLeast(1)
                    val scaledH = (fittedH * effectiveScale).roundToInt().coerceAtLeast(1)
                    val lp = sv.layoutParams as FrameLayout.LayoutParams
                    if (lp.width != scaledW || lp.height != scaledH) {
                        lp.width = scaledW
                        lp.height = scaledH
                        lp.gravity = Gravity.CENTER
                        sv.layoutParams = lp
                    }
                    sv.translationX = effectivePan.x
                    sv.translationY = effectivePan.y
                    val svLeft = (containerW - scaledW) / 2f + effectivePan.x
                    val svTop = (containerH - scaledH) / 2f + effectivePan.y
                    val clipLeft = (-svLeft).roundToInt().coerceIn(0, scaledW)
                    val clipTop = (-svTop).roundToInt().coerceIn(0, scaledH)
                    val clipRight = (containerW - svLeft).roundToInt().coerceIn(clipLeft, scaledW)
                    val clipBottom = (containerH - svTop).roundToInt().coerceIn(clipTop, scaledH)
                    val cached = sv.tag as? android.graphics.Rect
                    if (cached == null ||
                        cached.left != clipLeft ||
                        cached.top != clipTop ||
                        cached.right != clipRight ||
                        cached.bottom != clipBottom
                    ) {
                        val next = (cached ?: android.graphics.Rect()).apply {
                            set(clipLeft, clipTop, clipRight, clipBottom)
                        }
                        sv.tag = next
                        sv.clipBounds = next
                    }
                },
                onRelease = {
                    val s = mainSurfaceRef[0]
                    mainSurfaceRef[0] = null
                    if (s != null) {
                        viewModel.detachVideoSurfaceBlocking(s)
                    }
                }
            )
        }

        // Translucent floating popovers stay on TextureView overlays in the app window above the SurfaceView.
        Box(
            modifier = Modifier
                .align(Alignment.Center)
                .size(width = fittedWDp, height = fittedHDp)
                .graphicsLayer {
                    scaleX = effectiveScale
                    scaleY = effectiveScale
                    translationX = effectivePan.x
                    translationY = effectivePan.y
                }
        ) {
            for (placed in placedPopovers) {
                val pop = placed.item
                val isPopReady = pop.windowId in popoverReadyIds
                key(pop.windowId) {
                    val popDecoder = remember(pop.windowId) { viewModel.getOrCreatePopoverDecoder(pop.windowId) }
                    DisposableEffect(pop.windowId) {
                        onDispose { popDecoder.attachSurface(null) }
                    }
                    val popLeftDp = with(density) { placed.leftPx.toDp() }
                    val popTopDp = with(density) { placed.topPx.toDp() }
                    val popWDp = with(density) { placed.widthPx.toDp() }
                    val popHDp = with(density) { placed.heightPx.toDp() }
                    val popShape = RoundedCornerShape(8.dp)
                    Box(
                        modifier = Modifier
                            .offset(x = popLeftDp, y = popTopDp)
                            .size(width = popWDp, height = popHDp)
                            .graphicsLayer { alpha = if (isPopReady) 1f else 0f }
                            .shadow(if (isPopReady) 8.dp else 0.dp, popShape)
                            .clip(popShape)
                            .border(0.5.dp, Color.White.copy(alpha = 0.14f), popShape)
                    ) {
                        AndroidView(
                            modifier = Modifier.fillMaxSize(),
                            factory = { ctx ->
                                TextureView(ctx).apply {
                                    isOpaque = false
                                    surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                                        private var boundSurface: Surface? = null

                                        override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
                                            boundSurface?.release()
                                            val s = Surface(st)
                                            boundSurface = s
                                            popDecoder.attachSurface(s)
                                        }

                                        override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) = Unit

                                        override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                                            popDecoder.attachSurface(null)
                                            boundSurface?.release()
                                            boundSurface = null
                                            return true
                                        }

                                        override fun onSurfaceTextureUpdated(st: SurfaceTexture) = Unit
                                    }
                                }
                            }
                        )
                    }
                }
            }
        }

        Box(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(touchMode, activeWindowId, allowControl) {
                    if (!allowControl) return@pointerInput
                    coroutineScope {
                        val wheelAccumulator = MouseWheelScrollAccumulator()
                        var wheelFlushJob: Job? = null
                        var latestWheelAnchor = Offset(0.5f, 0.5f)
                        var lastHoverMoveMs = 0L
                        var pressedButton: Int? = null
                        var lastMouse = Offset.Zero

                        try {
                            awaitPointerEventScope {
                                while (true) {
                                    val event = awaitPointerEvent()
                                    when (event.type) {
                                        PointerEventType.Press, PointerEventType.Release -> {
                                            val mouse = event.changes.firstOrNull { it.type == PointerType.Mouse } ?: continue
                                            mouse.consume()
                                            lastMouse = screenToNormalized(mouse.position)
                                            if (event.type == PointerEventType.Press && pressedButton == null) {
                                                inertialScroll.cancelMomentumAndBrake()
                                                val button = when {
                                                    event.buttons.isSecondaryPressed -> BUTTON_RIGHT
                                                    event.buttons.isTertiaryPressed -> 2
                                                    else -> BUTTON_LEFT
                                                }
                                                pressedButton = button
                                                dispatchMouseEvent(lastMouse, MOUSE_DOWN, button, 1)
                                            } else if (event.type == PointerEventType.Release) {
                                                pressedButton?.let { dispatchMouseEvent(lastMouse, MOUSE_UP, it, 1) }
                                                pressedButton = null
                                            }
                                        }

                                        PointerEventType.Scroll -> {
                                            val firstChange = event.changes.firstOrNull() ?: continue
                                            inertialScroll.cancelMomentumAndBrake()

                                            var rawDx = 0f
                                            var rawDy = 0f
                                            for (change in event.changes) {
                                                rawDx += change.scrollDelta.x
                                                rawDy += change.scrollDelta.y
                                                change.consume()
                                            }
                                            if (rawDx == 0f && rawDy == 0f) continue

                                            latestWheelAnchor = if (touchMode == TouchMode.TRACKPAD) {
                                                viewModel.cursorPos.value
                                            } else {
                                                screenToNormalized(firstChange.position)
                                            }

                                            val nowMs = System.currentTimeMillis()
                                            wheelAccumulator.add(rawDx, rawDy, nowMs)
                                            val ready = wheelAccumulator.drainReady(nowMs, force = false)
                                            if (ready != null) {
                                                wheelFlushJob?.cancel()
                                                wheelFlushJob = null
                                                dispatchScrollEvent(
                                                    latestWheelAnchor,
                                                    ready.deltaX,
                                                    ready.deltaY,
                                                    isContinuous = false
                                                )
                                            } else if (wheelAccumulator.hasWholeLinePending() && wheelFlushJob?.isActive != true) {
                                                val waitMs = wheelAccumulator.remainingFlushDelayMs(nowMs)
                                                wheelFlushJob = launch {
                                                    if (waitMs > 0L) delay(waitMs)
                                                    val flushNow = System.currentTimeMillis()
                                                    val pending = wheelAccumulator.drainReady(flushNow, force = true)
                                                    if (pending != null) {
                                                        dispatchScrollEvent(
                                                            latestWheelAnchor,
                                                            pending.deltaX,
                                                            pending.deltaY,
                                                            isContinuous = false
                                                        )
                                                    }
                                                }
                                            }
                                        }

                                        PointerEventType.Move -> {
                                            val mouseChange = event.changes.firstOrNull { it.type == PointerType.Mouse }
                                                ?: continue
                                            val button = pressedButton
                                            if (button != null) {
                                                mouseChange.consume()
                                                lastMouse = screenToNormalized(mouseChange.position)
                                                dispatchMouseEvent(lastMouse, MOUSE_DRAG, button, 1)
                                                continue
                                            }
                                            val nowMs = System.currentTimeMillis()
                                            if (nowMs - lastHoverMoveMs < 16L) continue
                                            lastHoverMoveMs = nowMs

                                            val n = screenToNormalized(mouseChange.position)
                                            if (touchMode == TouchMode.TRACKPAD) {
                                                viewModel.updateCursorPos(n)
                                                autoPanForTrackpadCursor(n)
                                            }
                                            dispatchMouseEvent(n, MOUSE_MOVE, BUTTON_LEFT, 0)
                                        }

                                        else -> Unit
                                    }
                                }
                            }
                        } finally {
                            wheelFlushJob?.cancel()
                            if (viewModel.activeWindowId.value == activeWindowId) {
                                pressedButton?.let { dispatchMouseEvent(lastMouse, MOUSE_UP, it, 1) }
                            }
                        }
                    }
                }
                .pointerInput(touchMode, activeWindowId, allowControl) {
                    detectRemoteWorkspaceGestures(
                        touchMode = touchMode,
                        canControl = allowControl,
                        haptic = haptic,
                        hasSplitPane = false,
                        getBaseRect = { currentBaseRect },
                        getZoom = { currentZoom },
                        getEffectiveScale = { currentZoom * currentFillScale },
                        getParentLogicalSize = { currentParentLogicalSize },
                        getZoomLocked = { currentZoomLocked },
                        getZoomSingleFingerMode = { currentZoomSingleFingerMode },
                        getPan = { currentPan },
                        getCursor = { viewModel.cursorPos.value },
                        screenToNormalized = ::screenToNormalized,
                        canStartInput = ::canStartInput,
                        onUpdateZoomPan = { newZoom, newPan ->
                            val z = newZoom.coerceIn(MIN_ZOOM, MAX_ZOOM)
                            val p = if (z <= 1.01f && currentFillScale <= 1.01f && currentImeOcclusionPx <= 1f) Offset.Zero else clampUserPanFor(newPan, z)
                            onZoomPanLatest(z, p)
                        },
                        onToggleLocalDoubleTapZoom = { tapPos ->
                            val curZ = currentZoom
                            if (curZ > 1.03f) {
                                onZoomPanLatest(1f, Offset.Zero)
                            } else {
                                val nextZ = 2.0f
                                val rect = currentBaseRect
                                val ratio = nextZ / curZ.coerceAtLeast(0.01f)
                                val rel = tapPos - rect.center
                                val targetPan = (currentPan - rel) * ratio + rel
                                onZoomPanLatest(nextZ, clampUserPanFor(targetPan, nextZ))
                            }
                        },
                        onUpdateCursorAndAutoPan = { next ->
                            viewModel.updateCursorPos(next)
                            autoPanForTrackpadCursor(next)
                        },
                        onMove = { n -> dispatchMouseEvent(n, MOUSE_MOVE, BUTTON_LEFT, 0) },
                        onLeftClick = { n, clicks ->
                            onFocusedInputNormYLatest(n.y)
                            if (currentRightClickArmed && currentTouchMode == TouchMode.DIRECT_TOUCH) {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                viewModel.dispatchRightClickNormalized(n.x, n.y)
                            } else {
                                dispatchMouseEvent(n, MOUSE_MOVE, BUTTON_LEFT, 0)
                                dispatchMouseEvent(n, MOUSE_DOWN, BUTTON_LEFT, clicks)
                                dispatchMouseEvent(n, MOUSE_UP, BUTTON_LEFT, clicks)
                                if (clicks == 1 && currentList?.isConversationRow(n.x, n.y) == true &&
                                    currentPlacedPopovers.isEmpty() && viewModel.activeWindowId.value == activeWindowId) {
                                    viewModel.setSplitFocus(DingPinSplitFocus.RIGHT_CHAT)
                                }
                            }
                        },
                        onRightClick = { n ->
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            dispatchMouseEvent(n, MOUSE_MOVE, BUTTON_RIGHT, 0)
                            dispatchMouseEvent(n, MOUSE_DOWN, BUTTON_RIGHT, 1)
                            dispatchMouseEvent(n, MOUSE_UP, BUTTON_RIGHT, 1)
                            onTransientToastLatest(L10n.t("ws.toast_right_click"))
                        },
                        onDragStart = { n ->
                            dispatchMouseEvent(n, MOUSE_MOVE, BUTTON_LEFT, 0)
                            dispatchMouseEvent(n, MOUSE_DOWN, BUTTON_LEFT, 1)
                        },
                        onDragMove = { n -> dispatchMouseEvent(n, MOUSE_DRAG, BUTTON_LEFT, 1) },
                        onDragEnd = { n -> dispatchMouseEvent(n, MOUSE_UP, BUTTON_LEFT, 1) },
                        scroll = inertialScroll,
                        onEdgeSplitSwipe = { toContacts -> onEdgeSplitSwipe(toContacts) },
                        onThreeFingerTap = { onThreeFingerTapLatest() },
                        onThreeFingerVerticalSwipe = { onThreeFingerSwipeLatest(it) },
                        onVisualStateChange = { gestureVisual = it }
                    )
                }
        )

        if (gestureVisual.directTouchRingPos != null) {
            val ringPos = gestureVisual.directTouchRingPos!!
            val ringColor = when {
                gestureVisual.isDragging -> colors.emerald
                gestureVisual.longPressProgress >= 1f -> colors.amber
                else -> Color(0xFFFBBF24)
            }
            Canvas(modifier = Modifier.fillMaxSize()) {
                val outerR = 23.dp.toPx()
                drawCircle(
                    color = ringColor.copy(alpha = if (gestureVisual.longPressProgress >= 1f) 0.24f else 0.14f),
                    radius = outerR,
                    center = ringPos
                )
                drawCircle(
                    color = Color.White.copy(alpha = 0.22f),
                    radius = outerR,
                    center = ringPos,
                    style = Stroke(width = 2.dp.toPx())
                )
                if (gestureVisual.longPressProgress > 0f && !gestureVisual.isDragging) {
                    drawArc(
                        color = ringColor,
                        startAngle = -90f,
                        sweepAngle = 360f * gestureVisual.longPressProgress.coerceIn(0f, 1f),
                        useCenter = false,
                        topLeft = Offset(ringPos.x - outerR, ringPos.y - outerR),
                        size = Size(outerR * 2f, outerR * 2f),
                        style = Stroke(width = 3.dp.toPx(), cap = StrokeCap.Round)
                    )
                } else {
                    drawCircle(ringColor, radius = outerR, center = ringPos, style = Stroke(width = 2.dp.toPx()))
                }
                drawCircle(Color.White, radius = 5.5.dp.toPx(), center = ringPos)
            }
        }

        if (touchMode == TouchMode.DIRECT_TOUCH && gestureVisual.loupePos != null) {
            TouchLoupeOverlay(
                loupePos = gestureVisual.loupePos!!,
                snapLabel = gestureVisual.snapLabel ?: snapLabel,
                isDragging = gestureVisual.isDragging,
                containerW = containerW,
                containerH = containerH
            )
        }

        if (touchMode == TouchMode.TRACKPAD) {
            MacCursorOverlay(
                cursorPos = cursorPos,
                cursorKind = cursorKind,
                videoRect = baseRect,
                effectiveScale = effectiveScale,
                pan = effectivePan,
                isDragging = gestureVisual.isDragging,
                isLongPressArmed = gestureVisual.isLongPressArmed
            )
        }

        val videoStage by viewModel.videoStage.collectAsState()
        if (videoStage != "ws.video_ready") {
            // Keep the decoder surface attached underneath the opaque loading state.
            Surface(color = colors.surface.copy(alpha = 1f), modifier = Modifier.matchParentSize()) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    if (!videoStage.isRemoteStartupError) CircularProgressIndicator(modifier = Modifier.size(24.dp))
                    Text(tr(videoStage), style = MaterialTheme.typography.bodySmall, color = colors.ink,
                        modifier = Modifier.padding(12.dp))
                    if (videoStage.isRemoteStartupError) {
                        TextButton(onClick = viewModel::retryRemoteWindow) { Text(tr("ws.retry_window")) }
                    }
                }
            }
        }

        val badgeText = gestureVisual.persistentBadge ?: transientToast
        AnimatedVisibility(
            visible = badgeText != null,
            enter = fadeIn(tween(120)),
            exit = fadeOut(tween(180)),
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 16.dp)
        ) {
            badgeText?.let { label ->
                val dotColor = when {
                    gestureVisual.isDragging -> colors.emerald
                    gestureVisual.isLongPressArmed -> colors.amber
                    else -> colors.ink
                }
                Surface(
                    color = colors.elevated.copy(alpha = 0.98f),
                    shape = RoundedCornerShape(999.dp),
                    border = BorderStroke(0.5.dp, colors.borderStrong)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 11.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
                        Text(label, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                    }
                }
            }
        }

        if (isRightClickArmed && touchMode == TouchMode.DIRECT_TOUCH) {
            Surface(
                onClick = { viewModel.triggerOrArmRightClick() },
                color = Color(0xE82A1D06),
                shape = RoundedCornerShape(999.dp),
                border = BorderStroke(0.75.dp, Color(0xFFF59E0B)),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 12.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.AdsClick,
                        contentDescription = null,
                        tint = Color(0xFFF59E0B),
                        modifier = Modifier.size(14.dp)
                    )
                    Text(
                        text = tr("ws.right_click_armed"),
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color(0xFFFDE68A)
                    )
                }
            }
        }

        if (showDebugHud) {
            DebugTelemetryHud(
                telemetry = telemetry,
                linkBadge = linkBadge,
                touchMode = touchMode,
                videoFitMode = videoFitMode,
                zoom = zoom,
                modifier = Modifier.align(Alignment.TopStart).padding(10.dp)
            )
        }
    }
}

internal fun scaleScrollDeltaToLogical(
    deltaX: Float,
    deltaY: Float,
    renderedWidth: Float,
    renderedHeight: Float,
    logicalWidth: Float,
    logicalHeight: Float,
    gain: Float = 1f
): Pair<Float, Float> {
    val sx = (logicalWidth / renderedWidth.coerceAtLeast(1f)).coerceIn(0.15f, 3.0f)
    val sy = (logicalHeight / renderedHeight.coerceAtLeast(1f)).coerceIn(0.15f, 3.0f)
    return (deltaX * sx * gain) to (deltaY * sy * gain)
}

internal fun computeTrackpadCursor(
    current: Offset,
    delta: Offset,
    baseWidth: Float,
    baseHeight: Float,
    effectiveScale: Float,
): Offset {
    val scale = effectiveScale.coerceAtLeast(1f)
    val denomW = (baseWidth * scale).coerceAtLeast(1f)
    val denomH = (baseHeight * scale).coerceAtLeast(1f)
    return Offset(
        (current.x + (delta.x * 1.35f) / denomW).coerceIn(0f, 1f),
        (current.y + (delta.y * 1.35f) / denomH).coerceIn(0f, 1f),
    )
}

private suspend fun PointerInputScope.detectRemoteWorkspaceGestures(
    touchMode: TouchMode,
    canControl: Boolean,
    haptic: HapticFeedback,
    hasSplitPane: Boolean,
    getBaseRect: () -> Rect,
    getZoom: () -> Float,
    getEffectiveScale: () -> Float,
    getParentLogicalSize: () -> Pair<Float, Float>,
    getZoomLocked: () -> Boolean,
    getZoomSingleFingerMode: () -> ZoomSingleFingerMode,
    getPan: () -> Offset,
    getCursor: () -> Offset,
    screenToNormalized: (Offset) -> Offset,
    canStartInput: (Offset) -> Boolean,
    onUpdateZoomPan: (Float, Offset) -> Unit,
    onToggleLocalDoubleTapZoom: (Offset) -> Unit,
    onUpdateCursorAndAutoPan: (Offset) -> Unit,
    onMove: (Offset) -> Unit,
    onLeftClick: (Offset, Int) -> Unit,
    onRightClick: (Offset) -> Unit,
    onDragStart: (Offset) -> Unit,
    onDragMove: (Offset) -> Unit,
    onDragEnd: (Offset) -> Unit,
    scroll: InertialScrollEngine,
    onEdgeSplitSwipe: (Boolean) -> Unit,
    onThreeFingerTap: () -> Unit,
    onThreeFingerVerticalSwipe: (Boolean) -> Unit,
    onVisualStateChange: (GestureVisualState) -> Unit
) {
    val touchSlop = viewConfiguration.touchSlop
    val edgeSwipePx = 34.dp.toPx()
    val longPressArmMs = 300L
    val longPressRightClickMs = 420L
    val doubleTapTimeoutMs = 300L
    val doubleTapSlopPx = max(60f, touchSlop * 3f)
    val twoFingerTapMaxMs = 350L
    val twoFingerTapMaxMovePx = touchSlop * 1.6f
    val threeFingerTapMaxMs = 350L
    val threeFingerSwipeThresholdPx = max(48f, touchSlop * 2.4f)

    var lastSingleTapTimeMs = 0L
    var lastSingleTapPos = Offset.Zero

    fun trackpadNextCursor(delta: Offset): Offset {
        val rect = getBaseRect()
        return computeTrackpadCursor(
            current = getCursor(),
            delta = delta,
            baseWidth = rect.width,
            baseHeight = rect.height,
            effectiveScale = getEffectiveScale(),
        )
    }

    awaitEachGesture {
        val firstDown = awaitFirstDown(requireUnconsumed = false)
        if (firstDown.type == PointerType.Mouse) return@awaitEachGesture
        val brakedMomentum = scroll.cancelMomentumAndBrake() && touchMode == TouchMode.DIRECT_TOUCH
        val downTimeMs = firstDown.uptimeMillis
        val downPos = firstDown.position
        val validDown = canControl && canStartInput(downPos)
        val firstPointerId: PointerId = firstDown.id

        val isDoubleTapCandidate = lastSingleTapTimeMs != 0L && if (touchMode == TouchMode.DIRECT_TOUCH) {
            (downTimeMs - lastSingleTapTimeMs) <= doubleTapTimeoutMs &&
                hypot((downPos.x - lastSingleTapPos.x).toDouble(), (downPos.y - lastSingleTapPos.y).toDouble()).toFloat() <= doubleTapSlopPx
        } else {
            (downTimeMs - lastSingleTapTimeMs) <= doubleTapTimeoutMs
        }

        lastSingleTapTimeMs = 0L
        var mode = GestureSubMode.PENDING_SINGLE
        var longPressArmed = false
        var rightClickArmed = false
        var lastSinglePos = downPos
        var currentDragNorm = if (touchMode == TouchMode.DIRECT_TOUCH) screenToNormalized(downPos) else getCursor()
        var scrollAnchorNorm = if (touchMode == TouchMode.DIRECT_TOUCH) screenToNormalized(downPos) else getCursor()

        var twoFingerEntered = false
        var initialSpan = 0f
        var twoFingerStartTimeMs = 0L
        var twoFingerStartCentroid = Offset.Zero
        var twoFingerTotalCentroidMove = 0f
        var secondFingerId: PointerId? = null
        var secondFingerDownTimeMs = 0L
        var secondFingerDownPos = Offset.Zero
        var secondFingerMaxDisp = 0f
        var secondFingerRightClickFired = false

        var threeFingerStartTimeMs = 0L
        var threeFingerTotalDeltaY = 0f
        var threeFingerTotalMove = 0f
        var threeFingerSwipeTriggered = false

        // Scale pointer deltas from rendered screen pixels into host logical points for 1:1 finger tracking across DPIs & zoom.
        fun sendScroll(delta: Offset, gain: Float, timeMs: Long) {
            val rect = getBaseRect()
            val eff = getEffectiveScale().coerceAtLeast(1f)
            val (logicalW, logicalH) = getParentLogicalSize()
            val (dx, dy) = scaleScrollDeltaToLogical(
                deltaX = delta.x,
                deltaY = delta.y,
                renderedWidth = rect.width * eff,
                renderedHeight = rect.height * eff,
                logicalWidth = logicalW,
                logicalHeight = logicalH,
                gain = gain
            )
            scroll.onScrollDelta(scrollAnchorNorm.x, scrollAnchorNorm.y, dx, dy, timeMs * 1_000_000L)
        }

        fun clearVisual() = onVisualStateChange(GestureVisualState())

        try {
            while (true) {
                val event = if (validDown && mode == GestureSubMode.PENDING_SINGLE && !rightClickArmed) {
                    val elapsedMs = SystemClock.uptimeMillis() - downTimeMs
                    val nextStepMs = when {
                        elapsedMs < 160L -> 160L
                        elapsedMs < longPressArmMs -> minOf(longPressArmMs, elapsedMs + 24L)
                        elapsedMs < longPressRightClickMs -> minOf(longPressRightClickMs, elapsedMs + 24L)
                        else -> longPressRightClickMs
                    }
                    val remaining = (nextStepMs - elapsedMs).coerceAtLeast(1L)
                    val awaited = withTimeoutOrNull(remaining) { awaitPointerEvent() }
                    if (awaited == null) {
                        val curElapsed = SystemClock.uptimeMillis() - downTimeMs
                        val progress = ((curElapsed - 160L).toFloat() / (longPressRightClickMs - 160L).toFloat()).coerceIn(0f, 1f)
                        if (curElapsed >= longPressRightClickMs) {
                            longPressArmed = true
                            rightClickArmed = true
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            onVisualStateChange(
                                GestureVisualState(
                                    persistentBadge = L10n.t("ws.badge_drag_or_right"),
                                    isLongPressArmed = true,
                                    longPressProgress = 1f,
                                    directTouchRingPos = lastSinglePos,
                                    loupePos = if (touchMode == TouchMode.DIRECT_TOUCH) lastSinglePos else null
                                )
                            )
                        } else if (curElapsed >= longPressArmMs) {
                            if (!longPressArmed) {
                                longPressArmed = true
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            }
                            onVisualStateChange(
                                GestureVisualState(
                                    persistentBadge = L10n.t("ws.badge_drag_ready"),
                                    isLongPressArmed = true,
                                    longPressProgress = progress,
                                    directTouchRingPos = lastSinglePos,
                                    loupePos = if (touchMode == TouchMode.DIRECT_TOUCH) lastSinglePos else null
                                )
                            )
                        } else if (curElapsed >= 160L && progress > 0f) {
                            onVisualStateChange(
                                GestureVisualState(
                                    longPressProgress = progress,
                                    directTouchRingPos = lastSinglePos
                                )
                            )
                        }
                        continue
                    }
                    awaited
                } else {
                    awaitPointerEvent()
                }

                val now = event.changes.first().uptimeMillis
                val pressed = event.changes.filter { it.pressed }

                if (pressed.isEmpty()) {
                    when (mode) {
                        GestureSubMode.REMOTE_DRAG -> {
                            mode = GestureSubMode.CONSUMED_WAIT_UP
                            onDragEnd(currentDragNorm)
                            lastSingleTapTimeMs = 0L
                        }
                        GestureSubMode.DIRECT_SCROLL, GestureSubMode.TWO_FINGER_SCROLL -> {
                            scroll.onScrollEnded(now * 1_000_000L)
                            mode = GestureSubMode.CONSUMED_WAIT_UP
                        }
                        GestureSubMode.PENDING_SINGLE -> {
                            val heldMs = now - downTimeMs
                            val anchor = if (touchMode == TouchMode.DIRECT_TOUCH) screenToNormalized(lastSinglePos) else getCursor()
                            when {
                                !validDown || !canStartInput(lastSinglePos) || (brakedMomentum && heldMs < longPressRightClickMs) -> {
                                    if (!canControl && !getZoomLocked() && isDoubleTapCandidate && !(brakedMomentum && heldMs < longPressRightClickMs)) {
                                        onToggleLocalDoubleTapZoom(lastSinglePos)
                                        lastSingleTapTimeMs = 0L
                                    } else {
                                        lastSingleTapTimeMs = if (!canControl) now else 0L
                                        lastSingleTapPos = lastSinglePos
                                    }
                                }
                                heldMs >= longPressRightClickMs -> { onRightClick(anchor); lastSingleTapTimeMs = 0L }
                                isDoubleTapCandidate -> { onLeftClick(anchor, 2); lastSingleTapTimeMs = 0L }
                                else -> { onLeftClick(anchor, 1); lastSingleTapTimeMs = now; lastSingleTapPos = lastSinglePos }
                            }
                        }
                        GestureSubMode.TWO_FINGER_PENDING -> {
                            val elapsed = now - twoFingerStartTimeMs
                            if (canControl && canStartInput(twoFingerStartCentroid) && !secondFingerRightClickFired && elapsed <= twoFingerTapMaxMs && twoFingerTotalCentroidMove <= twoFingerTapMaxMovePx) {
                                val anchor = if (touchMode == TouchMode.DIRECT_TOUCH) screenToNormalized(twoFingerStartCentroid) else getCursor()
                                onRightClick(anchor)
                            }
                        }
                        GestureSubMode.THREE_FINGER -> {
                            if (canControl && !threeFingerSwipeTriggered && (now - threeFingerStartTimeMs) <= threeFingerTapMaxMs && threeFingerTotalMove <= touchSlop * 2.4f) {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onThreeFingerTap()
                            }
                        }
                        else -> Unit
                    }
                    clearVisual()
                    break
                }

                if (pressed.size >= 3) {
                    if (mode == GestureSubMode.REMOTE_DRAG) onDragEnd(currentDragNorm)
                    if (mode == GestureSubMode.DIRECT_SCROLL || mode == GestureSubMode.TWO_FINGER_SCROLL) {
                        scroll.onScrollEnded(cancelled = true)
                    }
                    if (mode != GestureSubMode.THREE_FINGER) {
                        mode = GestureSubMode.THREE_FINGER
                        threeFingerStartTimeMs = now
                        threeFingerTotalDeltaY = 0f
                        threeFingerTotalMove = 0f
                        threeFingerSwipeTriggered = false
                        clearVisual()
                    } else {
                        val panChange = event.calculatePan()
                        threeFingerTotalDeltaY += panChange.y
                        threeFingerTotalMove += hypot(panChange.x.toDouble(), panChange.y.toDouble()).toFloat()
                        if (!canControl || (touchMode == TouchMode.TRACKPAD && getZoom() > 1.03f)) {
                            if (!threeFingerSwipeTriggered && threeFingerTotalMove > touchSlop) threeFingerSwipeTriggered = true
                            if (threeFingerSwipeTriggered) onUpdateZoomPan(getZoom(), getPan() + panChange)
                        } else if (!threeFingerSwipeTriggered && abs(threeFingerTotalDeltaY) >= threeFingerSwipeThresholdPx) {
                            threeFingerSwipeTriggered = true
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            onThreeFingerVerticalSwipe(threeFingerTotalDeltaY > 0f)
                        }
                    }
                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                    continue
                }

                if (mode == GestureSubMode.THREE_FINGER) {
                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                    continue
                }

                if (pressed.size == 2) {
                    if (mode == GestureSubMode.REMOTE_DRAG) onDragEnd(currentDragNorm)
                    if (mode == GestureSubMode.DIRECT_SCROLL) {
                        scroll.onScrollEnded(cancelled = true)
                    }
                    val p0 = pressed[0].position
                    val p1 = pressed[1].position
                    val span = hypot((p1.x - p0.x).toDouble(), (p1.y - p0.y).toDouble()).toFloat()
                    val centroid = Offset((p0.x + p1.x) / 2f, (p0.y + p1.y) / 2f)

                    if (!twoFingerEntered || (mode != GestureSubMode.TWO_FINGER_PENDING && mode != GestureSubMode.TWO_FINGER_PINCH && mode != GestureSubMode.TWO_FINGER_SCROLL)) {
                        twoFingerEntered = true
                        mode = GestureSubMode.TWO_FINGER_PENDING
                        initialSpan = span
                        twoFingerStartTimeMs = now
                        twoFingerStartCentroid = centroid
                        twoFingerTotalCentroidMove = 0f
                        secondFingerRightClickFired = false
                        val sec = pressed.firstOrNull { it.id != firstPointerId } ?: pressed[1]
                        secondFingerId = sec.id
                        secondFingerDownTimeMs = now
                        secondFingerDownPos = sec.position
                        secondFingerMaxDisp = 0f
                        clearVisual()
                        event.changes.forEach { if (it.positionChanged()) it.consume() }
                        continue
                    }

                    pressed.firstOrNull { it.id == secondFingerId }?.let { sec ->
                        val disp = hypot((sec.position.x - secondFingerDownPos.x).toDouble(), (sec.position.y - secondFingerDownPos.y).toDouble()).toFloat()
                        if (disp > secondFingerMaxDisp) secondFingerMaxDisp = disp
                    }

                    val zoomChange = event.calculateZoom()
                    var panChange = event.calculatePan()
                    twoFingerTotalCentroidMove += hypot(panChange.x.toDouble(), panChange.y.toDouble()).toFloat()
                    val spanDelta = abs(span - initialSpan)

                    if (mode == GestureSubMode.TWO_FINGER_PENDING) {
                        val travel = (centroid - twoFingerStartCentroid).getDistance()
                        when (
                            twoFingerIntent(
                                touchMode == TouchMode.TRACKPAD,
                                getZoom() > 1.03f,
                                spanDelta,
                                travel,
                                touchSlop * 1.15f,
                                canControl && canStartInput(twoFingerStartCentroid),
                                zoomLocked = getZoomLocked()
                            )
                        ) {
                            TwoFingerIntent.TRANSFORM -> mode = GestureSubMode.TWO_FINGER_PINCH
                            TwoFingerIntent.SCROLL -> {
                                mode = GestureSubMode.TWO_FINGER_SCROLL
                                scrollAnchorNorm = if (touchMode == TouchMode.DIRECT_TOUCH) screenToNormalized(twoFingerStartCentroid) else getCursor()
                                scroll.onScrollBegan(scrollAnchorNorm.x, scrollAnchorNorm.y, now * 1_000_000L)
                            }
                            TwoFingerIntent.PENDING -> Unit
                        }
                    }

                    when (mode) {
                        GestureSubMode.TWO_FINGER_PINCH -> {
                            val curZ = getZoom()
                            val nextZ = if (getZoomLocked()) curZ else (curZ * zoomChange).coerceIn(MIN_ZOOM, MAX_ZOOM)
                            val ratio = if (curZ > 0f) nextZ / curZ else 1f
                            val rel = centroid - getBaseRect().center
                            onUpdateZoomPan(nextZ, (getPan() - rel) * ratio + rel + panChange)
                            onVisualStateChange(GestureVisualState(persistentBadge = L10n.t("ws.badge_zoom", nextZ)))
                        }
                        GestureSubMode.TWO_FINGER_SCROLL -> if (panChange != Offset.Zero) {
                            sendScroll(panChange, 1.0f, now)
                        }
                        else -> Unit
                    }
                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                    continue
                }

                val change = pressed.first()
                if (mode == GestureSubMode.TWO_FINGER_PENDING) {
                    if (canControl && change.id == firstPointerId && canStartInput(change.position) && !secondFingerRightClickFired &&
                        (now - secondFingerDownTimeMs) <= twoFingerTapMaxMs &&
                        secondFingerMaxDisp <= twoFingerTapMaxMovePx
                    ) {
                        val anchor = if (touchMode == TouchMode.DIRECT_TOUCH) screenToNormalized(change.position) else getCursor()
                        onRightClick(anchor)
                        secondFingerRightClickFired = true
                        mode = GestureSubMode.CONSUMED_WAIT_UP
                        clearVisual()
                    }
                    lastSinglePos = change.position
                    if (change.positionChanged()) change.consume()
                    continue
                }

                if (mode == GestureSubMode.TWO_FINGER_PINCH || mode == GestureSubMode.TWO_FINGER_SCROLL || mode == GestureSubMode.CONSUMED_WAIT_UP) {
                    if (mode == GestureSubMode.TWO_FINGER_SCROLL) scroll.onScrollEnded(now * 1_000_000L)
                    mode = GestureSubMode.CONSUMED_WAIT_UP
                    clearVisual()
                    if (change.positionChanged()) change.consume()
                    continue
                }

                val curPos = change.position
                val delta = curPos - lastSinglePos
                lastSinglePos = curPos

                when (mode) {
                    GestureSubMode.PENDING_SINGLE -> {
                        val dist = hypot((curPos.x - downPos.x).toDouble(), (curPos.y - downPos.y).toDouble()).toFloat()
                        if (dist > touchSlop) {
                            if (!canControl) {
                                mode = GestureSubMode.VIEWPORT_PAN
                                onUpdateZoomPan(getZoom(), getPan() + (curPos - downPos))
                                change.consume()
                                continue
                            }
                            val startDrag = longPressArmed || isDoubleTapCandidate
                            if (touchMode == TouchMode.DIRECT_TOUCH) {
                                val dxTotal = curPos.x - downPos.x
                                val dyTotal = curPos.y - downPos.y
                                val isLeftEdgeSwipe = !startDrag && hasSplitPane && downPos.x <= edgeSwipePx &&
                                    abs(dxTotal) > abs(dyTotal) * 1.15f && dxTotal > touchSlop
                                val isRightEdgeReturnSwipe = !startDrag && hasSplitPane && downPos.x >= getBaseRect().right - edgeSwipePx &&
                                    abs(dxTotal) > abs(dyTotal) * 1.15f && dxTotal < -touchSlop
                                when {
                                    isLeftEdgeSwipe -> {
                                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                        onEdgeSplitSwipe(true)
                                        mode = GestureSubMode.CONSUMED_WAIT_UP
                                        clearVisual()
                                    }
                                    isRightEdgeReturnSwipe -> {
                                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                        onEdgeSplitSwipe(false)
                                        mode = GestureSubMode.CONSUMED_WAIT_UP
                                        clearVisual()
                                    }
                                    !validDown -> mode = GestureSubMode.CONSUMED_WAIT_UP
                                    startDrag -> {
                                        mode = GestureSubMode.REMOTE_DRAG
                                        if (!longPressArmed) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        val startN = screenToNormalized(downPos)
                                        val moveN = screenToNormalized(curPos)
                                        currentDragNorm = moveN
                                        onDragStart(startN)
                                        onDragMove(moveN)
                                        onVisualStateChange(
                                            GestureVisualState(
                                                persistentBadge = L10n.t("ws.badge_dragging"),
                                                isDragging = true,
                                                directTouchRingPos = curPos,
                                                loupePos = curPos
                                            )
                                        )
                                    }
                                    getZoom() > 1.03f && getZoomSingleFingerMode() == ZoomSingleFingerMode.PAN_VIEW -> {
                                        mode = GestureSubMode.VIEWPORT_PAN
                                        clearVisual()
                                        onUpdateZoomPan(getZoom(), getPan() + (curPos - downPos))
                                    }
                                    else -> {
                                        mode = GestureSubMode.DIRECT_SCROLL
                                        scrollAnchorNorm = screenToNormalized(downPos)
                                        clearVisual()
                                        scroll.onScrollBegan(scrollAnchorNorm.x, scrollAnchorNorm.y, now * 1_000_000L)
                                        if (delta != Offset.Zero) {
                                            sendScroll(delta, 1.0f, now)
                                        }
                                    }
                                }
                            } else if (startDrag) {
                                mode = GestureSubMode.REMOTE_DRAG
                                if (!longPressArmed) haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                val startC = getCursor()
                                val nextC = trackpadNextCursor(curPos - downPos)
                                currentDragNorm = nextC
                                onDragStart(startC)
                                onUpdateCursorAndAutoPan(nextC)
                                onDragMove(nextC)
                                onVisualStateChange(GestureVisualState(L10n.t("ws.badge_dragging"), isDragging = true))
                            } else {
                                mode = GestureSubMode.TRACKPAD_MOVE
                                clearVisual()
                                val nextC = trackpadNextCursor(curPos - downPos)
                                onUpdateCursorAndAutoPan(nextC)
                                onMove(nextC)
                            }
                            change.consume()
                        }
                    }
                    GestureSubMode.REMOTE_DRAG -> if (delta != Offset.Zero) {
                        if (touchMode == TouchMode.DIRECT_TOUCH) {
                            val nextN = screenToNormalized(curPos)
                            currentDragNorm = nextN
                            onDragMove(nextN)
                            onVisualStateChange(
                                GestureVisualState(
                                    persistentBadge = L10n.t("ws.badge_dragging"),
                                    isDragging = true,
                                    directTouchRingPos = curPos,
                                    loupePos = curPos
                                )
                            )
                        } else {
                            val nextC = trackpadNextCursor(delta)
                            currentDragNorm = nextC
                            onUpdateCursorAndAutoPan(nextC)
                            onDragMove(nextC)
                        }
                        change.consume()
                    }
                    GestureSubMode.DIRECT_SCROLL -> if (delta != Offset.Zero) {
                        sendScroll(delta, 1.0f, now)
                        change.consume()
                    }
                    GestureSubMode.VIEWPORT_PAN -> if (delta != Offset.Zero) {
                        onUpdateZoomPan(getZoom(), getPan() + delta)
                        change.consume()
                    }
                    GestureSubMode.TRACKPAD_MOVE -> if (delta != Offset.Zero) {
                        val nextC = trackpadNextCursor(delta)
                        onUpdateCursorAndAutoPan(nextC)
                        onMove(nextC)
                        change.consume()
                    }
                    else -> Unit
                }
            }
        } finally {
            if (mode == GestureSubMode.REMOTE_DRAG) onDragEnd(currentDragNorm)
            if (mode == GestureSubMode.DIRECT_SCROLL || mode == GestureSubMode.TWO_FINGER_SCROLL) {
                scroll.onScrollEnded(cancelled = true)
            }
            clearVisual()
        }
    }
}

@Composable
private fun MacCursorOverlay(
    cursorPos: Offset,
    cursorKind: String,
    videoRect: Rect,
    effectiveScale: Float,
    pan: Offset,
    isDragging: Boolean = false,
    isLongPressArmed: Boolean = false
) {
    val colors = LocalDingPinColors.current
    Canvas(modifier = Modifier.fillMaxSize()) {
        val x = (videoRect.left + cursorPos.x * videoRect.width - videoRect.center.x) * effectiveScale + videoRect.center.x + pan.x
        val y = (videoRect.top + cursorPos.y * videoRect.height - videoRect.center.y) * effectiveScale + videoRect.center.y + pan.y

        if (isDragging || isLongPressArmed) {
            val halo = if (isDragging) colors.emerald else colors.amber
            val r = 15.dp.toPx()
            drawCircle(halo.copy(alpha = 0.24f), radius = r, center = Offset(x, y))
            drawCircle(halo, radius = r, center = Offset(x, y), style = Stroke(width = 2.dp.toPx()))
        }

        when (cursorKind.lowercase()) {
            "ibeam", "text" -> {
                val h = 18.dp.toPx()
                val s = 4.dp.toPx()
                drawLine(Color.White, Offset(x, y - h / 2f), Offset(x, y + h / 2f), strokeWidth = 4.5f, cap = StrokeCap.Round)
                drawLine(Color.Black, Offset(x, y - h / 2f), Offset(x, y + h / 2f), strokeWidth = 2.2f, cap = StrokeCap.Round)
                drawLine(Color.White, Offset(x - s, y - h / 2f), Offset(x + s, y - h / 2f), strokeWidth = 4f)
                drawLine(Color.Black, Offset(x - s, y - h / 2f), Offset(x + s, y - h / 2f), strokeWidth = 2f)
                drawLine(Color.White, Offset(x - s, y + h / 2f), Offset(x + s, y + h / 2f), strokeWidth = 4f)
                drawLine(Color.Black, Offset(x - s, y + h / 2f), Offset(x + s, y + h / 2f), strokeWidth = 2f)
            }
            "pointing_hand", "hand", "pointer" -> {
                val r = 5.5.dp.toPx()
                drawCircle(Color.White.copy(alpha = 0.3f), radius = r * 1.9f, center = Offset(x, y))
                drawCircle(Color.White, radius = r, center = Offset(x, y))
                drawCircle(colors.emerald, radius = r * 0.6f, center = Offset(x, y))
            }
            else -> {
                val s = 18.dp.toPx()
                val path = Path().apply {
                    moveTo(x, y)
                    lineTo(x, y + s)
                    lineTo(x + s * 0.32f, y + s * 0.72f)
                    lineTo(x + s * 0.56f, y + s * 1.08f)
                    lineTo(x + s * 0.74f, y + s * 0.96f)
                    lineTo(x + s * 0.50f, y + s * 0.62f)
                    lineTo(x + s * 0.85f, y + s * 0.58f)
                    close()
                }
                drawPath(path, Color.Black)
                drawPath(path, Color.White, style = Stroke(width = 2.2f, join = StrokeJoin.Round))
            }
        }
    }
}

@Composable
private fun DebugTelemetryHud(
    telemetry: VideoTelemetry,
    linkBadge: String,
    touchMode: TouchMode,
    videoFitMode: VideoFitMode,
    zoom: Float,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    Surface(
        color = colors.surface.copy(alpha = 0.96f),
        shape = RoundedCornerShape(8.dp),
        border = BorderStroke(0.5.dp, colors.borderStrong),
        modifier = modifier
    ) {
        Column(modifier = Modifier.padding(horizontal = 9.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            val dispW = if (telemetry.actualWidth > 0) telemetry.actualWidth else telemetry.width
            val dispH = if (telemetry.actualHeight > 0) telemetry.actualHeight else telemetry.height
            Text(
                text = "${telemetry.codec}  ${dispW}×${dispH}  ${telemetry.fps} FPS",
                color = colors.emerald,
                fontFamily = FontFamily.Monospace,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold
            )
            Text(
                text = tr("ws.hud_stats", telemetry.bitrateMbps, telemetry.decodedFrames, touchMode.label, videoFitMode.label),
                color = colors.ink,
                fontFamily = FontFamily.Monospace,
                fontSize = 10.sp
            )
            Text(
                text = buildString {
                    append(linkBadge.ifBlank { "Link: -" })
                    if (zoom > 1.01f) append(String.format(Locale.US, " · %.1fx", zoom))
                },
                color = colors.muted,
                fontFamily = FontFamily.Monospace,
                fontSize = 10.sp
            )
        }
    }
}

// Only the focused canvas handles hardware keys. The input dock owns composing text.
private val letterKeys = intArrayOf(
    MacKeyCodes.A, MacKeyCodes.B, MacKeyCodes.C, MacKeyCodes.D, MacKeyCodes.E, MacKeyCodes.F,
    MacKeyCodes.G, MacKeyCodes.H, MacKeyCodes.I, MacKeyCodes.J, MacKeyCodes.K, MacKeyCodes.L,
    MacKeyCodes.M, MacKeyCodes.N, MacKeyCodes.O, MacKeyCodes.P, MacKeyCodes.Q, MacKeyCodes.R,
    MacKeyCodes.S, MacKeyCodes.T, MacKeyCodes.U, MacKeyCodes.V, MacKeyCodes.W, MacKeyCodes.X,
    MacKeyCodes.Y, MacKeyCodes.Z
)

private fun forwardHardwareKey(event: KeyEvent, model: OpenUUViewModel): Boolean {
    if (event.device?.isVirtual != false || event.device?.keyboardType != android.view.InputDevice.KEYBOARD_TYPE_ALPHABETIC) return false
    val key = when (event.keyCode) {
        in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> letterKeys[event.keyCode - KeyEvent.KEYCODE_A]
        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> MacKeyCodes.RETURN
        KeyEvent.KEYCODE_ESCAPE -> MacKeyCodes.ESCAPE
        KeyEvent.KEYCODE_SPACE -> MacKeyCodes.SPACE
        KeyEvent.KEYCODE_TAB -> MacKeyCodes.TAB
        KeyEvent.KEYCODE_DEL -> MacKeyCodes.DELETE
        KeyEvent.KEYCODE_FORWARD_DEL -> MacKeyCodes.FORWARD_DELETE
        KeyEvent.KEYCODE_DPAD_LEFT -> MacKeyCodes.LEFT
        KeyEvent.KEYCODE_DPAD_RIGHT -> MacKeyCodes.RIGHT
        KeyEvent.KEYCODE_DPAD_UP -> MacKeyCodes.UP
        KeyEvent.KEYCODE_DPAD_DOWN -> MacKeyCodes.DOWN
        KeyEvent.KEYCODE_MOVE_HOME -> MacKeyCodes.HOME
        KeyEvent.KEYCODE_MOVE_END -> MacKeyCodes.END
        KeyEvent.KEYCODE_PAGE_UP -> MacKeyCodes.PAGE_UP
        KeyEvent.KEYCODE_PAGE_DOWN -> MacKeyCodes.PAGE_DOWN
        else -> null
    }
    val character = event.unicodeChar
    if (!event.isCtrlPressed && !event.isMetaPressed && !event.isAltPressed && character >= 32 &&
        Character.isValidCodePoint(character) && !Character.isISOControl(character)) {
        if (event.action == KeyEvent.ACTION_DOWN) model.commitImeText(String(Character.toChars(character)))
        return true
    }
    if (key == null) return false
    if (event.action == KeyEvent.ACTION_DOWN) {
        var modifiers = 0
        if (event.isShiftPressed) modifiers = modifiers or MacModifiers.SHIFT
        if (event.isCtrlPressed) modifiers = modifiers or MacModifiers.CONTROL
        if (event.isAltPressed) modifiers = modifiers or MacModifiers.OPTION
        if (event.isMetaPressed) modifiers = modifiers or MacModifiers.COMMAND
        model.sendKeyTap(key, modifiers, event.repeatCount > 0)
    }
    return true
}

private const val IME_SENTINEL = "\u200B\u200B\u200B\u200B"

@Composable
private fun DirectRemoteImeHost(
    imeRequested: Boolean,
    imeRequestSeq: Long,
    onCommitText: (String) -> Unit,
    onBackspace: (isRepeat: Boolean) -> Unit,
    onKeyTap: (keyCode: Int, isRepeat: Boolean) -> Unit,
    onComposingPreviewChanged: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val currentOnCommit by rememberUpdatedState(onCommitText)
    val currentOnBackspace by rememberUpdatedState(onBackspace)
    val currentOnKeyTap by rememberUpdatedState(onKeyTap)
    val currentOnComposing by rememberUpdatedState(onComposingPreviewChanged)

    var hostEditText by remember { mutableStateOf<DirectRemoteImeEditText?>(null) }

    DisposableEffect(Unit) {
        onDispose {
            hostEditText?.let { et ->
                val imm = et.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                imm?.hideSoftInputFromWindow(et.windowToken, 0)
                et.clearFocus()
            }
            currentOnComposing("")
        }
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            DirectRemoteImeEditText(ctx).apply {
                onCommitCallback = { currentOnCommit(it) }
                onBackspaceCallback = { currentOnBackspace(it) }
                onKeyTapCallback = { code, rep -> currentOnKeyTap(code, rep) }
                onComposingCallback = { currentOnComposing(it) }
                hostEditText = this
            }
        },
        update = { et ->
            et.onCommitCallback = { currentOnCommit(it) }
            et.onBackspaceCallback = { currentOnBackspace(it) }
            et.onKeyTapCallback = { code, rep -> currentOnKeyTap(code, rep) }
            et.onComposingCallback = { currentOnComposing(it) }

            if (imeRequested) {
                if (et.lastShownSeq != imeRequestSeq) {
                    et.lastShownSeq = imeRequestSeq
                    et.wasRequested = true
                    et.post {
                        if (!et.wasRequested || et.lastShownSeq != imeRequestSeq || !et.isAttachedToWindow) return@post
                        if (!et.hasFocus()) et.requestFocus()
                        et.ensureCursorAtEndIfIdle()
                        val imm = et.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                        imm?.showSoftInput(et, 0)
                    }
                }
            } else if (et.wasRequested) {
                et.wasRequested = false
                et.post {
                    if (et.wasRequested) return@post
                    val imm = et.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                    imm?.hideSoftInputFromWindow(et.windowToken, 0)
                    et.clearFocus()
                }
            }
        }
    )
}

private class DirectRemoteImeEditText(context: Context) : EditText(context) {
    var onCommitCallback: ((String) -> Unit)? = null
    var onBackspaceCallback: ((Boolean) -> Unit)? = null
    var onKeyTapCallback: ((Int, Boolean) -> Unit)? = null
    var onComposingCallback: ((String) -> Unit)? = null

    var lastShownSeq: Long = -1L
    var wasRequested: Boolean = false
    private var internalMutation: Boolean = false

    init {
        background = null
        isCursorVisible = false
        setPadding(0, 0, 0, 0)
        textSize = 1f
        setTextColor(android.graphics.Color.TRANSPARENT)
        isFocusable = true
        isFocusableInTouchMode = true
        isSingleLine = false
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        resetToSentinel()

        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                if (internalMutation || s == null) return
                val compStart = BaseInputConnection.getComposingSpanStart(s)
                val compEnd = BaseInputConnection.getComposingSpanEnd(s)
                if (compStart >= 0 && compEnd > compStart && compEnd <= s.length) {
                    val preview = s.subSequence(compStart, compEnd).toString().replace("\u200B", "")
                    onComposingCallback?.invoke(preview)
                    return
                }
                onComposingCallback?.invoke("")

                val raw = s.toString()
                var sentinelCount = 0
                val committed = StringBuilder()
                for (ch in raw) {
                    if (ch == '\u200B') sentinelCount++ else committed.append(ch)
                }

                if (committed.isNotEmpty()) {
                    resetToSentinel()
                    onCommitCallback?.invoke(committed.toString())
                } else if (sentinelCount < IME_SENTINEL.length) {
                    val deletes = (IME_SENTINEL.length - sentinelCount).coerceIn(1, 8)
                    resetToSentinel()
                    for (i in 0 until deletes) {
                        onBackspaceCallback?.invoke(i > 0 || deletes > 1)
                    }
                } else if (raw != IME_SENTINEL) {
                    resetToSentinel()
                }
            }
        })
    }

    fun resetToSentinel() {
        internalMutation = true
        try {
            setText(IME_SENTINEL)
            setSelection(IME_SENTINEL.length)
        } finally {
            internalMutation = false
        }
    }

    fun ensureCursorAtEndIfIdle() {
        val s = text ?: return
        val compStart = BaseInputConnection.getComposingSpanStart(s)
        if (compStart < 0 && selectionStart != s.length) {
            internalMutation = true
            try {
                setSelection(s.length)
            } finally {
                internalMutation = false
            }
        }
    }

    override fun onSelectionChanged(selStart: Int, selEnd: Int) {
        super.onSelectionChanged(selStart, selEnd)
        if (internalMutation) return
        val s = text ?: return
        val compStart = BaseInputConnection.getComposingSpanStart(s)
        if (compStart < 0 && (selStart != s.length || selEnd != s.length)) {
            internalMutation = true
            try {
                setSelection(s.length)
            } finally {
                internalMutation = false
            }
        }
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val base = super.onCreateInputConnection(outAttrs) ?: return null
        outAttrs.imeOptions = outAttrs.imeOptions or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        return object : InputConnectionWrapper(base, true) {
            private fun isComposingNow(): Boolean {
                val s = text ?: return false
                val cs = BaseInputConnection.getComposingSpanStart(s)
                val ce = BaseInputConnection.getComposingSpanEnd(s)
                return cs >= 0 && ce > cs
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (!isComposingNow()) {
                    val isRepeat = event.repeatCount > 0
                    when (event.keyCode) {
                        KeyEvent.KEYCODE_DEL -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onBackspaceCallback?.invoke(isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_FORWARD_DEL -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.FORWARD_DELETE, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.RETURN, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_TAB -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.TAB, isRepeat)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_ESCAPE -> {
                            if (event.action == KeyEvent.ACTION_DOWN) {
                                resetToSentinel()
                                onKeyTapCallback?.invoke(MacKeyCodes.ESCAPE, false)
                            }
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_LEFT -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.LEFT, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_RIGHT -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.RIGHT, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_UP -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.UP, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_DOWN -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.DOWN, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_MOVE_HOME -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.HOME, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_MOVE_END -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.END, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_PAGE_UP -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.PAGE_UP, isRepeat)
                            return true
                        }
                        KeyEvent.KEYCODE_PAGE_DOWN -> {
                            if (event.action == KeyEvent.ACTION_DOWN) onKeyTapCallback?.invoke(MacKeyCodes.PAGE_DOWN, isRepeat)
                            return true
                        }
                    }
                }
                return super.sendKeyEvent(event)
            }
        }
    }
}

@Composable
private fun GestureGuideDialog(onDismiss: () -> Unit) {
    val colors = LocalDingPinColors.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = colors.surface,
        title = { Text(tr("gesture.title"), style = MaterialTheme.typography.titleMedium, color = colors.ink) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val items = listOf(
                    tr("gesture.g1_t") to tr("gesture.g1_d"),
                    tr("gesture.g2_t") to tr("gesture.g2_d"),
                    tr("gesture.g3_t") to tr("gesture.g3_d"),
                    tr("gesture.g4_t") to tr("gesture.g4_d"),
                    tr("gesture.g5_t") to tr("gesture.g5_d"),
                    tr("gesture.g6_t") to tr("gesture.g6_d")
                )
                items.forEach { (gesture, desc) ->
                    Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(gesture, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.ink)
                        Text(desc, fontSize = 12.sp, color = colors.muted)
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text(tr("btn.got_it"), color = colors.ink, fontWeight = FontWeight.SemiBold)
            }
        }
    )
}

@Composable
private fun TouchLoupeOverlay(
    loupePos: Offset,
    snapLabel: String?,
    isDragging: Boolean,
    containerW: Float,
    containerH: Float
) {
    val colors = LocalDingPinColors.current
    val density = LocalDensity.current
    val pillW = 148.dp
    val pillH = 54.dp
    val pillWPx = with(density) { pillW.toPx() }
    val pillHPx = with(density) { pillH.toPx() }
    val gapPx = with(density) { 46.dp.toPx() }

    val clampedX = (loupePos.x - pillWPx / 2f).coerceIn(12f, max(12f, containerW - pillWPx - 12f))
    val preferAboveY = loupePos.y - pillHPx - gapPx
    val clampedY = if (preferAboveY >= 16f) preferAboveY else (loupePos.y + gapPx).coerceAtMost(max(16f, containerH - pillHPx - 16f))
    val offsetXInt = clampedX.roundToInt()
    val offsetYInt = clampedY.roundToInt()

    val accent = if (isDragging) colors.emerald else colors.azure

    Box(modifier = Modifier.fillMaxSize()) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            drawCircle(accent.copy(alpha = 0.24f), radius = 14.dp.toPx(), center = loupePos)
            drawCircle(accent, radius = 14.dp.toPx(), center = loupePos, style = Stroke(width = 1.6.dp.toPx()))
            drawLine(
                color = accent,
                start = Offset(loupePos.x - 10.dp.toPx(), loupePos.y),
                end = Offset(loupePos.x + 10.dp.toPx(), loupePos.y),
                strokeWidth = 1.2.dp.toPx()
            )
            drawLine(
                color = accent,
                start = Offset(loupePos.x, loupePos.y - 10.dp.toPx()),
                end = Offset(loupePos.x, loupePos.y + 10.dp.toPx()),
                strokeWidth = 1.2.dp.toPx()
            )
        }

        Surface(
            color = colors.elevated.copy(alpha = 0.98f),
            shape = RoundedCornerShape(14.dp),
            border = BorderStroke(1.dp, accent.copy(alpha = 0.72f)),
            modifier = Modifier
                .offset { androidx.compose.ui.unit.IntOffset(offsetXInt, offsetYInt) }
                .width(pillW)
                .shadow(12.dp, RoundedCornerShape(14.dp))
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(28.dp)
                        .clip(CircleShape)
                        .background(accent.copy(alpha = 0.16f))
                        .border(1.dp, accent.copy(alpha = 0.75f), CircleShape),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = "2.2×",
                        fontSize = 9.5.sp,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.Bold,
                        color = accent
                    )
                }
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = if (isDragging) tr("ws.badge_dragging") else tr("ws.smart_align"),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.ink,
                        maxLines = 1
                    )
                    Text(
                        text = snapLabel?.takeIf { it.isNotBlank() }?.let { "AX · $it" } ?: tr("ws.controls"),
                        fontSize = 9.5.sp,
                        color = colors.muted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
    }
}

@Composable
private fun RemoteConnectingBackdrop(
    title: String,
    thumbnailBase64: String?,
    onBack: () -> Unit,
    error: String?,
    onRetry: () -> Unit
) {
    val colors = LocalDingPinColors.current
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(colors.canvas)
    ) {
        if (!thumbnailBase64.isNullOrBlank()) {
            val bmp = remember(thumbnailBase64) {
                runCatching {
                    val bytes = Base64.decode(thumbnailBase64, Base64.DEFAULT)
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
                }.getOrNull()
            }
            if (bmp != null) {
                Image(
                    bitmap = bmp,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    alpha = 0.16f,
                    modifier = Modifier.fillMaxSize()
                )
            }
        }

        Surface(
            onClick = onBack,
            shape = CircleShape,
            color = colors.surface,
            border = BorderStroke(0.75.dp, colors.border),
            modifier = Modifier
                .align(Alignment.TopStart)
                .statusBarsPadding()
                .displayCutoutPadding()
                .padding(12.dp)
                .size(48.dp)
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = tr("btn.back"),
                    tint = colors.ink,
                    modifier = Modifier.size(20.dp)
                )
            }
        }

        Surface(
            color = colors.surface,
            shape = RoundedCornerShape(20.dp),
            border = BorderStroke(0.75.dp, colors.border),
            modifier = Modifier
                .align(Alignment.Center)
                .padding(horizontal = 32.dp)
        ) {
            Column(
                modifier = Modifier.padding(horizontal = 24.dp, vertical = 20.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                if (error == null) CircularProgressIndicator(
                    modifier = Modifier.size(26.dp),
                    strokeWidth = 2.4.dp,
                    color = colors.ink
                )
                if (title.isNotBlank()) {
                    Text(
                        text = title,
                        color = colors.ink,
                        fontSize = 14.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Text(
                    text = tr(error ?: "ws.connecting_window"),
                    color = colors.muted,
                    fontSize = 12.sp
                )
                if (error != null) TextButton(onClick = onRetry) { Text(tr("ws.retry_window")) }
            }
        }
    }
}
