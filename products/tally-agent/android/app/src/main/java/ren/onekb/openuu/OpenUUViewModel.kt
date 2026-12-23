package ren.onekb.openuu

import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.OpenableColumns
import android.util.Base64
import android.util.Log
import android.view.Surface
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.dingpin.remote.BuildConfig
import app.dingpin.remote.core.cloud.CloudAccountRepository
import app.dingpin.remote.core.cloud.CloudDeviceItem
import app.dingpin.remote.core.cloud.CloudUiState
import app.dingpin.remote.core.cloud.MobileAgentHookSession
import app.dingpin.remote.core.cloud.MobileAgentHooksFeedPayload
import app.dingpin.remote.core.diagnostics.ConnectionDebugLog
import app.dingpin.remote.core.diagnostics.EvaluatedLinkDiagnosis
import app.dingpin.remote.core.diagnostics.LinkDiagReport
import app.dingpin.remote.core.diagnostics.LinkDiagnosisEvaluator
import app.dingpin.remote.core.notify.WatchAlertNotifier
import app.dingpin.remote.core.protocol.CompanionPinSummary
import app.dingpin.remote.core.protocol.RemoteControlFrameCodec
import app.dingpin.remote.core.protocol.RemoteListenSessionSummary
import app.dingpin.remote.core.protocol.RemotePinThumbnail
import app.dingpin.remote.core.protocol.RemoteWatchAlertPush
import app.dingpin.remote.core.update.AppUpdater
import app.dingpin.remote.core.update.UpdateReleaseInfo
import app.dingpin.remote.core.update.UpdateUiState
import app.dingpin.remote.core.viewport.SnugDensityPreset
import app.dingpin.remote.core.viewport.SnugDisconnectGrace
import app.dingpin.remote.core.viewport.SnugViewportSpec
import app.dingpin.remote.ui.theme.DingPinThemeMode
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import org.json.JSONArray
import org.json.JSONObject

internal class MobileLayoutGate {
    private var width = 0
    private var height = 0
    private var changedAt = 0L

    fun ready(w: Int, h: Int, canvasWidth: Float, canvasHeight: Float, elapsed: Long): Boolean {
        if (elapsed >= 2400) return true
        if (w <= 0 || h <= 0 || canvasWidth <= 0 || canvasHeight <= 0) return false
        if (w != width || h != height) {
            width = w; height = h; changedAt = elapsed
        }
        val relative = w * canvasHeight / (h * canvasWidth)
        return elapsed >= 350 && elapsed - changedAt >= 250 && relative in 0.78f..1.28f
    }
}

enum class DingPinHomeTab {
    MONITOR,
    LISTEN
}

enum class DingPinDetailTab {
    WATCH,
    LISTEN
}

enum class DingPinSplitFocus(val labelKey: String) {
    FULL("ws.split_full"),
    LEFT_LIST("ws.split_left"),
    RIGHT_CHAT("ws.split_right");

    val label: String get() = L10n.t(labelKey)
}

@Serializable
data class DingPinAdaptState(
    val pinId: String? = null,
    val bundleId: String = "",
    val profile: String = "generic",
    val useVirtualDisplay: Boolean = true,
    val splitPaneRatio: Double? = null,
    val recommendedGesturePreset: String = "trackpad",
    val mobileStageFitActive: Boolean = false,
    val supportsMobileStageFit: Boolean = false,
    val adaptStatus: String? = null,
    val zoomSupported: Boolean? = null,
    val recommendedSplitFocus: String? = null,
    val actualWindowWidth: Double? = null,
    val actualWindowHeight: Double? = null,
    val adaptReason: String? = null
)

internal data class ChatPanes(val width: Float, val height: Float, val ratio: Float) {
    fun isConversationRow(x: Float, y: Float) =
        x * width >= 68f && x < ratio && y * height >= 72f && (1f - y) * height > 12f

    companion object {
        fun resolve(window: WindowTopologyItem?, adapt: DingPinAdaptState): ChatPanes? {
            if (window == null || window.kind != 0 || window.parentWindowId != 0 ||
                window.windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID ||
                window.width < 680f || window.height < 400f ||
                !window.bundleId.equals(adapt.bundleId, true) || adapt.recommendedSplitFocus != "right_chat") return null
            val split = adapt.splitPaneRatio?.takeIf { it in 0.2..0.55 }?.toFloat() ?: return null
            // Sidebar widths on wide Tencent windows are in logical points, not video pixels.
            val ratio = when (adapt.bundleId.lowercase()) {
                "com.tencent.xinwechat" -> minOf(split, 285f / window.width)
                "com.tencent.weworkmac", "com.tencent.qq" -> minOf(split, 310f / window.width)
                else -> if (adapt.profile == "chat") split else return null
            }
            return ChatPanes(window.width, window.height, ratio)
        }
    }
}

@Serializable
data class DingPinTouchFeedback(
    val snapped: Boolean = false,
    val controlLabel: String = "",
    val controlRole: String = "",
    val normX: Float = 0.5f,
    val normY: Float = 0.5f,
    val imeFocused: Boolean = false,
    val timestampMs: Long = 0L,
    val windowId: Long? = null
) {
    fun appliesTo(activeId: Int) = activeId != 0 && (windowId == null || windowId == activeId.toUInt().toLong())
}

@Serializable
data class DingPinSkillOption(
    val id: String,
    val name: String,
    val badge: String = "",
    val summary: String = ""
)

@Serializable
data class DingPinQuickChip(
    val id: String,
    val label: String,
    val actionKind: String
)

@Serializable
data class DingPinWatchTimelineItem(
    val unread: Boolean? = null,
    val timestampMs: Long? = null,
    val activity: String? = null,
    val evidence: String? = null,
    val id: String,
    val kind: String,
    val timeText: String = "",
    val headline: String = "",
    val summary: String = "",
    val markdown: String? = null,
    val severity: String = "info",
    val imageBase64: String? = null
) {
    val renderMarkdown: String
        get() = markdown?.trim()?.takeIf { it.isNotEmpty() } ?: summary.trim()
}

@Serializable
data class BotLive(
    val id: String, val name: String, val status: String, val focus: String, val result: String,
    val paused: Boolean, val canAsk: Boolean, val profiles: Map<String, String>, val canResume: Boolean = true,
    val pending: List<DingPinWatchTimelineItem>,
    val quickStart: String? = null,
    val canUnshare: Boolean = false,
    val notes: String? = null,
    val recentEvents: List<DingPinWatchTimelineItem> = emptyList()
)

@Serializable
data class LiveWorkspaceState(
    val bot: BotLive? = null,
    val task: String, val trigger: String, val name: String,
    val endOnly: Boolean, val agent: Boolean, val shared: Boolean,
    val prompt: String, val suggestion: String, val notes: String, val evidence: String,
    val skills: List<String>, val materials: Map<String, String>, val excluded: List<String>
)

@Serializable
data class DingPinWatchRuleState(
    val live: LiveWorkspaceState? = null,
    val focus: String? = null,
    val focusPaused: Boolean = false,
    val canUndoFocus: Boolean = false,
    val workspaceStatus: String = "",
    val canSwitchListen: Boolean = false,
    val isReplying: Boolean = false,
    val analyzing: Boolean = false,
    val errorAnomalyEnabled: Boolean = false,
    val awaitingConfirmationEnabled: Boolean = false,
    val numericOrKeywordEnabled: Boolean = false,
    val keyword: String = "",
    val idleCompletionEnabled: Boolean = false,
    val aiVisionEnabled: Boolean = false,
    val aiPrompt: String = "",
    val hasAnyActiveRule: Boolean = false,
    val strategyPreset: String = "agentSupervisor",
    val watchSkillName: String = "",
    val watchSkillAutoMatched: Boolean = true,
    val categoryBadge: String = "",
    val availableWatchSkills: List<DingPinSkillOption> = emptyList(),
    val watchQuickChips: List<DingPinQuickChip> = emptyList(),
    val timelineItems: List<DingPinWatchTimelineItem> = emptyList()
)

@Serializable
data class FollowStatus(
    val id: String,
    val bundleID: String,
    val appName: String,
    val template: String,
    val paused: Boolean,
    val canRequest: Boolean = false
) {
    fun matches(query: String) = listOf(appName, template, bundleID).any { it.contains(query.trim(), ignoreCase = true) }
}

@Serializable
data class DingPinWatchSnapshotPayload(
    val supportsVirtualDisplay: Boolean? = null,
    val allowControl: Boolean = true,
    val pins: List<CompanionPinSummary> = emptyList(),
    val watchRules: Map<String, DingPinWatchRuleState> = emptyMap(),
    val follows: List<FollowStatus>? = null,
    val hostScreenLocked: Boolean = false,
    val keepAwakeActive: Boolean = false
)

@Serializable
data class DingPinThumbnailsPayload(
    val thumbnails: List<RemotePinThumbnail> = emptyList()
)

@Serializable
data class DingPinListenMeta(
    val micEnabled: Boolean = false,
    val autoAnswerEnabled: Boolean = false,
    val activeModeId: String = "meeting",
    val activeModeName: String = "",
    val availableModes: List<DingPinSkillOption> = emptyList(),
    val quickChips: List<DingPinQuickChip> = emptyList(),
    val capturedFrameCount: Int = 0
)

@Serializable
data class DingPinListenStatePayload(
    val activeListenPinId: String? = null,
    val listenSessions: List<RemoteListenSessionSummary> = emptyList(),
    val listenMeta: Map<String, DingPinListenMeta> = emptyMap()
)

@Serializable
data class DingPinCandidateWindow(
    val windowId: Long,
    val bundleId: String = "",
    val appName: String = "",
    val title: String = "",
    val iconBase64: String? = null,
    val alreadyPinned: Boolean = false
)

@Serializable
data class DingPinCandidatesPayload(
    val windows: List<DingPinCandidateWindow> = emptyList()
)

@Serializable
data class DingPinPinCreatedPayload(
    val pinId: String
)

@Serializable
data class DingPinPrivacyStatePayload(
    val privacyEnabled: Boolean = false,
    val lockOnExit: Boolean = false,
    val message: String = ""
)

data class DingPinPairUri(
    val code: String = "",
    val pin: String = "",
    val ticket: String = "",
    val lan: String = "",
    val ts: String = "",
    val port: Int = OpenUUConstants.DEFAULT_PORT,
    val apkUrl: String = "",
    val name: String = "",
    val deviceId: String = "",
    val certFingerprint: String = "",
    val network: Boolean = true
) {
    val dingPinTarget: String
        get() = if (!network) "" else when {
            ticket.isNotBlank() -> ticket
            DeviceBookRepository.extractNineDigitCode(code).isNotEmpty() -> code
            lan.isNotBlank() && !looksLikeTailscaleAddress(lan) -> lan
            else -> ""
        }

    internal fun canReconnectFromScanner(savedId: String?, trustedFingerprint: String?): Boolean =
        deviceId.isNotBlank() && deviceId == savedId && certFingerprint.length == 64 &&
            certFingerprint.equals(trustedFingerprint, ignoreCase = true)

    val preferredTarget: String
        get() {
            val host = if (network) lan.ifBlank { ts } else ts
            val address = if (host.contains(':') && !host.startsWith('[')) "[$host]" else host
            return when {
                network && DeviceBookRepository.extractNineDigitCode(code).isNotEmpty() -> code
                network && ticket.isNotBlank() -> ticket.trim()
                address.isNotBlank() -> "$address:$port"
                else -> ""
            }
        }

    companion object {
        fun parse(rawInput: String): DingPinPairUri? {
            val trimmed = rawInput.trim()
            if (trimmed.isEmpty()) return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase() ?: return null
            if (scheme != "tally" && scheme != "dingpin" && scheme != "dingpin-uu" && scheme != "openuu") return null

            val queryMap = linkedMapOf<String, String>()
            val rawQuery = uri.rawQuery.orEmpty()
            if (rawQuery.isNotEmpty()) {
                for (pair in rawQuery.split('&')) {
                    val eq = pair.indexOf('=')
                    if (eq <= 0) continue
                    val k = URLDecoder.decode(pair.substring(0, eq), StandardCharsets.UTF_8.name()).lowercase()
                    val v = URLDecoder.decode(pair.substring(eq + 1), StandardCharsets.UTF_8.name())
                    queryMap.putIfAbsent(k, v)
                }
            }
            val codeRaw = queryMap["code"].orEmpty().trim()
            val digitsOnly = codeRaw.filter { it.isDigit() }
            val code = digitsOnly.takeIf { it.isNotEmpty() } ?: codeRaw
            val pin = queryMap["pin"].orEmpty().trim()
            val ticket = queryMap["ticket"].orEmpty().trim()
            val lan = (queryMap["lan"] ?: queryMap["ip"] ?: queryMap["host"]).orEmpty().trim()
            val ts = queryMap["ts"].orEmpty().trim()
            val port = queryMap["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: OpenUUConstants.DEFAULT_PORT
            val apkUrl = queryMap["apk"].orEmpty().trim()
            val name = queryMap["name"].orEmpty().trim()

            if (code.isEmpty() && ticket.isEmpty() && lan.isEmpty() && ts.isEmpty()) return null
            return DingPinPairUri(
                code = code,
                pin = pin,
                ticket = ticket,
                lan = lan,
                ts = ts,
                port = port,
                apkUrl = apkUrl,
                name = name,
                deviceId = queryMap["id"].orEmpty().trim(),
                certFingerprint = queryMap["fp"].orEmpty().trim(),
                network = queryMap["network"] != "0"
            )
        }
    }
}

class OpenUUViewModel(application: Application) : AndroidViewModel(application) {
    private val appContext: Context = application.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val deviceBookRepo = DeviceBookRepository(appContext.filesDir)
    private val extJson = RemoteControlFrameCodec.json
    private val transportConfigDirectory get() = File(appContext.filesDir, "openuu_cfg")
    private val connectionDebugLog = ConnectionDebugLog(appContext)

    internal fun networkOperationsSettings(): NetworkOperationsSettings = NetworkOperationsSettings.fromJson(
        OpenUUNativeBridge.nativeGetNetworkOverrideJson(transportConfigDirectory.absolutePath)
    )

    internal fun saveNetworkOperations(settings: NetworkOperationsSettings): Int =
        OpenUUNativeBridge.nativeSetNetworkOverrideJson(transportConfigDirectory.absolutePath, settings.toJson())

    internal suspend fun checkNetworkOperations(settings: NetworkOperationsSettings): Int =
        withContext(Dispatchers.IO) { OpenUUNativeBridge.nativeCheckNetworkEndpoints(settings.toJson()) }

    internal suspend fun fetchSelfHostedBootstrap(coordUrl: String): JSONObject =
        withContext(Dispatchers.IO) {
            runCatching { JSONObject(OpenUUNativeBridge.nativeFetchSelfHostedBootstrapJson(coordUrl.trim())) }
                .getOrElse { JSONObject().put("ok", false).put("error", "decode_failed") }
        }

    internal fun diagnosticLog(): String = connectionDebugLog.exportText()

    private var runtimeHandle: Long = 0L
    private var nearbyDiscoveryJob: Job? = null
    private var nearbyScanHintJob: Job? = null
    private var deviceRefreshHintJob: Job? = null
    private var peerReprobeJob: Job? = null
    private var savedDeviceMonitorJob: Job? = null
    private var lastPeerSignature: String = ""
    private var appIsVisible = false
    private var toastClearJob: Job? = null
    private var bannerClearJob: Job? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var lowLatencyWifiLock: WifiManager.WifiLock? = null
    private var nsdManager: NsdManager? = null
    private var nsdDiscoveryListener: NsdManager.DiscoveryListener? = null
    private val nsdResolveQueue = Channel<Pair<NsdManager.DiscoveryListener, NsdServiceInfo>>(Channel.UNLIMITED)
    private val nsdPeersMap = mutableMapOf<String, DiscoveredPeer>()
    private var rustPeers = emptyList<DiscoveredPeer>()

    private var lastConnectTarget: String = ""
    private var lastConnectPin: String = ""
    private var diagnosticTarget = ""
    private var diagnosticPin = ""
    private var pendingConnection: DeviceBookEntry? = null
    private var pendingCloudBindJob: Job? = null
    private val _pendingScanBindConflict = MutableStateFlow<PendingScanBindConflict?>(null)
    val pendingScanBindConflict: StateFlow<PendingScanBindConflict?> = _pendingScanBindConflict.asStateFlow()
    private val _connectionSource = MutableStateFlow("")
    val connectionSource = _connectionSource.asStateFlow()
    private val _scannedPairing = MutableStateFlow<DeviceBookEntry?>(null)
    val scannedPairing = _scannedPairing.asStateFlow()
    private val _tailscaleReady = MutableStateFlow(false)
    val tailscaleReady = _tailscaleReady.asStateFlow()
    private val probeRunning = java.util.concurrent.atomic.AtomicBoolean()
    private val probePending = java.util.concurrent.atomic.AtomicBoolean()
    private val probeGeneration = java.util.concurrent.atomic.AtomicLong(0L)
    @Volatile
    private var activeProbeGen: Long = 0L
    private var pendingDeepLinkPinId: String? = null
    private data class WatchTarget(val deviceId: String, val pinId: String, val alertId: String)
    private var pendingWatchTarget: WatchTarget? = null
    private var lastSentClipHash: String = ""
    private var clipboardListenerRegistered = false
    private val videoRouteLock = Any()
    @Volatile
    private var activeWindowIdAtomic: Int = 0
    private var pendingWindowTarget: RemoteWindowTarget? = null
    private var pendingWindowTimeout: Job? = null
    private var knownNormalWindowIds: Set<Int> = emptySet()
    private var previousWindowId: Int = 0
    private val popoverWindowIds = ConcurrentHashMap.newKeySet<Int>()
    private var dragTargetWindowId: Int = 0
    private var backgroundReleaseJob: Job? = null
    private var pausedRemoteTargetForBackground: RemoteWindowTarget? = null
    private var openGeneration = 0L
    private var openStartedMs = 0L
    private var catalogRevision = 0L
    private var dragPoint = Offset.Zero
    private var dragButton = 0
    private var dragTargetRelX: Float = 0f
    private var dragTargetRelY: Float = 0f

    private val popoverDecoders = ConcurrentHashMap<Int, VideoDecoderSurface>()

    // --- Connection, Discovery, Device Book, WAN ---
    private val _connectionPhase = MutableStateFlow<ConnectionPhase>(ConnectionPhase.Idle)
    val connectionPhase: StateFlow<ConnectionPhase> = _connectionPhase.asStateFlow()
    private val _connectionProgress = MutableStateFlow<ConnectionProgressState?>(null)
    val connectionProgress: StateFlow<ConnectionProgressState?> = _connectionProgress.asStateFlow()
    private val _relayProPrompt = MutableStateFlow<RelayProPromptState?>(null)
    val relayProPrompt: StateFlow<RelayProPromptState?> = _relayProPrompt.asStateFlow()
    private var lastCloudConnectFailure: CloudConnectFailure = CloudConnectFailure.NONE
    private val _showsPairingPinPrompt = MutableStateFlow(false)
    val showsPairingPinPrompt = _showsPairingPinPrompt.asStateFlow()


    private val _hostName = MutableStateFlow("")
    val hostName: StateFlow<String> = _hostName.asStateFlow()

    private val _linkQuality = MutableStateFlow(ControlEvent.LinkQuality("p2p", 0, ""))
    val linkQuality: StateFlow<ControlEvent.LinkQuality> = _linkQuality.asStateFlow()

    private val _discoveredPeers = MutableStateFlow<List<DiscoveredPeer>>(emptyList())
    val discoveredPeers: StateFlow<List<DiscoveredPeer>> = _discoveredPeers.asStateFlow()
    private val _isDiscoveringNearby = MutableStateFlow(false)
    val isDiscoveringNearby = _isDiscoveringNearby.asStateFlow()
    private val _isNearbyScanStarting = MutableStateFlow(false)
    val isNearbyScanStarting = _isNearbyScanStarting.asStateFlow()
    private val _isRefreshingDevices = MutableStateFlow(false)
    val isRefreshingDevices = _isRefreshingDevices.asStateFlow()

    private val _deviceBook = MutableStateFlow<List<DeviceBookEntry>>(emptyList())
    val deviceBook: StateFlow<List<DeviceBookEntry>> = _deviceBook.asStateFlow()

    private val _probeResults = MutableStateFlow<Map<String, DeviceProbeResult>>(emptyMap())
    val probeResults: StateFlow<Map<String, DeviceProbeResult>> = _probeResults.asStateFlow()

    private val _identitySnapshot = MutableStateFlow(IdentitySnapshot())
    val identitySnapshot: StateFlow<IdentitySnapshot> = _identitySnapshot.asStateFlow()

    private val _directOnlyNoRelay = MutableStateFlow(prefs.getBoolean(KEY_WAN_DIRECT_ONLY, false))
    val directOnlyNoRelay: StateFlow<Boolean> = _directOnlyNoRelay.asStateFlow()

    private val _savedTargetInput = MutableStateFlow(prefs.getString(KEY_LAST_TARGET, "").orEmpty())
    val savedTargetInput: StateFlow<String> = _savedTargetInput.asStateFlow()

    private val _savedPinInput = MutableStateFlow(prefs.getString(KEY_LAST_PIN, "").orEmpty())
    val savedPinInput: StateFlow<String> = _savedPinInput.asStateFlow()

    // --- OpenUU Workspace State ---
    private val _inRemoteWorkspace = MutableStateFlow(false)
    val inRemoteWorkspace: StateFlow<Boolean> = _inRemoteWorkspace.asStateFlow()

    private val _remoteApps = MutableStateFlow<List<RemoteAppSummary>>(emptyList())
    val remoteApps: StateFlow<List<RemoteAppSummary>> = _remoteApps.asStateFlow()

    private val _appIcons = MutableStateFlow<Map<String, ImageBitmap>>(emptyMap())
    val appIcons: StateFlow<Map<String, ImageBitmap>> = _appIcons.asStateFlow()

    private val _windowTopology = MutableStateFlow<List<WindowTopologyItem>>(emptyList())
    val windowTopology: StateFlow<List<WindowTopologyItem>> = _windowTopology.asStateFlow()

    private val _activeWindowId = MutableStateFlow(0)
    val activeWindowId: StateFlow<Int> = _activeWindowId.asStateFlow()

    private val _newWindowBanner = MutableStateFlow<NewWindowFollowBanner?>(null)
    val newWindowBanner: StateFlow<NewWindowFollowBanner?> = _newWindowBanner.asStateFlow()

    private val _pendingRemoteTitle = MutableStateFlow<String?>(null)
    val pendingRemoteTitle: StateFlow<String?> = _pendingRemoteTitle.asStateFlow()

    private val _pendingRemotePinId = MutableStateFlow<String?>(null)
    val pendingRemotePinId: StateFlow<String?> = _pendingRemotePinId.asStateFlow()

    private val _autoImeOnInputTap = MutableStateFlow(prefs.getBoolean(KEY_AUTO_IME_ON_TAP, true))
    val autoImeOnInputTap: StateFlow<Boolean> = _autoImeOnInputTap.asStateFlow()

    private val _popoverReadyIds = MutableStateFlow<Set<Int>>(emptySet())
    val popoverReadyIds: StateFlow<Set<Int>> = _popoverReadyIds.asStateFlow()

    private val _videoStage = MutableStateFlow("ws.video_waiting")
    val videoStage: StateFlow<String> = _videoStage.asStateFlow()
    private var startupRetry: Job? = null
    @Volatile private var decoderGeneration = 0L
    private val _hostVideoStats = MutableStateFlow<HostVideoStats?>(null)
    val hostVideoStats = _hostVideoStats.asStateFlow()
    private val _videoTelemetry = MutableStateFlow(VideoTelemetry())
    val videoTelemetry: StateFlow<VideoTelemetry> = _videoTelemetry.asStateFlow()

    private val _cursorPos = MutableStateFlow(Offset(0.5f, 0.5f))
    val cursorPos: StateFlow<Offset> = _cursorPos.asStateFlow()

    private val _cursorKind = MutableStateFlow("arrow")
    val cursorKind: StateFlow<String> = _cursorKind.asStateFlow()

    private val _touchMode = MutableStateFlow(savedTouchMode(0))
    val touchMode: StateFlow<TouchMode> = _touchMode.asStateFlow()

    private val _rightClickArmed = MutableStateFlow(false)
    val rightClickArmed: StateFlow<Boolean> = _rightClickArmed.asStateFlow()

    private val _videoFitMode = MutableStateFlow(
        if (prefs.getString(KEY_VIDEO_FIT, "fit") == "fill") VideoFitMode.FILL else VideoFitMode.FIT
    )
    val videoFitMode: StateFlow<VideoFitMode> = _videoFitMode.asStateFlow()

    private val _streamQualityPreset = MutableStateFlow(
        StreamQualityPreset.fromPref(prefs.getString(KEY_QUALITY_PRESET, StreamQualityPreset.STABLE.prefValue))
    )
    val streamQualityPreset: StateFlow<StreamQualityPreset> = _streamQualityPreset.asStateFlow()

    private val _highRefreshEnabled = MutableStateFlow(
        prefs.getBoolean(KEY_HIGH_REFRESH, false)
    )
    val highRefreshEnabled: StateFlow<Boolean> = _highRefreshEnabled.asStateFlow()

    private val _stickyModifiers = MutableStateFlow(0)
    val stickyModifiers: StateFlow<Int> = _stickyModifiers.asStateFlow()

    private val _remoteBanner = MutableStateFlow<RemoteNotificationBanner?>(null)
    val remoteBanner: StateFlow<RemoteNotificationBanner?> = _remoteBanner.asStateFlow()

    private val _toastMessage = MutableStateFlow<String?>(null)
    val toastMessage: StateFlow<String?> = _toastMessage.asStateFlow()

    private val _viewportLogicalSize = MutableStateFlow(Size(1280f, 800f))

    private val _touchFeedback = MutableStateFlow<DingPinTouchFeedback?>(null)
    val touchFeedback: StateFlow<DingPinTouchFeedback?> = _touchFeedback.asStateFlow()

    // --- DingPin Monitor / Listen / Privacy / Adaptation Extension State ---
    private val _homeTab = MutableStateFlow(DingPinHomeTab.MONITOR)
    val homeTab: StateFlow<DingPinHomeTab> = _homeTab.asStateFlow()

    private val _searchQuery = MutableStateFlow("")
    val searchQuery: StateFlow<String> = _searchQuery.asStateFlow()

    private val _allowControl = MutableStateFlow(true)
    val allowControl: StateFlow<Boolean> = _allowControl.asStateFlow()

    private val _follows = MutableStateFlow<List<FollowStatus>?>(null)
    val follows = _follows.asStateFlow()

    private val _watchedPins = MutableStateFlow<List<CompanionPinSummary>>(emptyList())
    val watchedPins: StateFlow<List<CompanionPinSummary>> = _watchedPins.asStateFlow()

    private val _pinThumbnails = MutableStateFlow<Map<String, RemotePinThumbnail>>(emptyMap())
    val pinThumbnails: StateFlow<Map<String, RemotePinThumbnail>> = _pinThumbnails.asStateFlow()

    private val _inAppWatchAlert = MutableStateFlow<RemoteWatchAlertPush?>(null)
    val inAppWatchAlert: StateFlow<RemoteWatchAlertPush?> = _inAppWatchAlert.asStateFlow()

    val cloudAccount = CloudAccountRepository(appContext, viewModelScope)
    val cloudUiState: StateFlow<CloudUiState> = cloudAccount.state

    private val _agentHookSessions = MutableStateFlow<List<MobileAgentHookSession>>(emptyList())
    val agentHookSessions: StateFlow<List<MobileAgentHookSession>> = _agentHookSessions.asStateFlow()

    private val _privacyCurtainEnabled = MutableStateFlow(false)
    val privacyCurtainEnabled: StateFlow<Boolean> = _privacyCurtainEnabled.asStateFlow()

    private val _privacyLockOnExit = MutableStateFlow(false)
    val privacyLockOnExit: StateFlow<Boolean> = _privacyLockOnExit.asStateFlow()

    private val _privacyStatusMessage = MutableStateFlow("")
    val privacyStatusMessage: StateFlow<String> = _privacyStatusMessage.asStateFlow()

    private val _supportsVirtualDisplay = MutableStateFlow(true)
    val supportsVirtualDisplay = _supportsVirtualDisplay.asStateFlow()
    private val _lastWatchSync = MutableStateFlow(0L)
    val lastWatchSync = _lastWatchSync.asStateFlow()
    private val notifiedEvents = linkedSetOf<String>()
    private val seenNotificationKeys = linkedSetOf<String>()
    private val awaitingAlerts = mutableListOf<RemoteWatchAlertPush>()

    private fun stillUnread(alert: RemoteWatchAlertPush): Boolean {
        if (_watchedPins.value.none { it.id == alert.pinId }) return false
        val rule = _watchRules.value[alert.pinId] ?: return false
        val keys = setOf(alert.alertId, "wa-${alert.alertId}", "wr-${alert.alertId}")
        return rule.timelineItems.orEmpty().any { it.id in keys && it.unread == true } ||
            rule.live?.bot?.pending.orEmpty().any { it.id in keys }
    }

    private fun reconcileAlerts() {
        _inAppWatchAlert.value = _inAppWatchAlert.value?.takeIf(::stillUnread)
        awaitingAlerts.filter(::stillUnread).forEach { alert ->
            _inAppWatchAlert.value = alert
            WatchAlertNotifier.notify(appContext, alert, currentHostId)
        }
        awaitingAlerts.clear()
    }

    private fun hostKey(key: String) = if (currentHostId.isBlank()) key else "$key.$currentHostId"
    private fun hostPreference(key: String) = prefs.getBoolean(hostKey(key), prefs.getBoolean(key, true))
    private val wantsDedicatedDisplay get() = _allowControl.value && _supportsVirtualDisplay.value &&
        _virtualDisplayEnabled.value && _snugSpec.value.enabled
    private val _virtualDisplayEnabled = MutableStateFlow(
        prefs.getBoolean(KEY_USE_VIRTUAL_DISPLAY, true)
    )
    val virtualDisplayEnabled: StateFlow<Boolean> = _virtualDisplayEnabled.asStateFlow()

    private val _activeAdaptState = MutableStateFlow(
        DingPinAdaptState(
            useVirtualDisplay = _virtualDisplayEnabled.value
        )
    )
    val activeAdaptState: StateFlow<DingPinAdaptState> = _activeAdaptState.asStateFlow()

    private val _activeSplitFocus = MutableStateFlow(DingPinSplitFocus.RIGHT_CHAT)
    val activeSplitFocus: StateFlow<DingPinSplitFocus> = _activeSplitFocus.asStateFlow()

    // --- DingPin v4.0 Theme, Single-Window Workbench & Sync Meta ---
    private val _themeMode = MutableStateFlow(
        DingPinThemeMode.fromPref(prefs.getString(KEY_THEME_MODE, "auto"))
    )
    val themeMode: StateFlow<DingPinThemeMode> = _themeMode.asStateFlow()

    private val _appLanguage = MutableStateFlow(
        AppLanguage.fromPref(prefs.getString(KEY_APP_LANGUAGE, AppLanguage.SYSTEM.code))
    )
    val appLanguage: StateFlow<AppLanguage> = _appLanguage.asStateFlow()

    private val _updateChannel = MutableStateFlow(
        AppUpdater.normalizeChannel(prefs.getString(KEY_UPDATE_CHANNEL, "stable"))
    )
    val updateChannel: StateFlow<String> = _updateChannel.asStateFlow()

    private val _updateUiState = MutableStateFlow<UpdateUiState>(UpdateUiState.Idle)
    val updateUiState: StateFlow<UpdateUiState> = _updateUiState.asStateFlow()

    private val _requiredUpdate = MutableStateFlow(
        AppUpdater.decodeRequiredRelease(prefs.getString(KEY_REQUIRED_UPDATE, null))
    )
    val requiredUpdate = _requiredUpdate.asStateFlow()
    private val _launchUpdate = MutableStateFlow<UpdateReleaseInfo?>(null)
    val launchUpdate = _launchUpdate.asStateFlow()
    private val _canUseApp = MutableStateFlow(false)
    val canUseApp = _canUseApp.asStateFlow()

    private var updateCheckJob: Job? = null
    private var startupCheckComplete = false
    private var pendingLaunchIntent: Intent? = null
    private var didInitializeRuntime = false
    private var pendingUpdate: UpdateReleaseInfo? = null

    private val _autoReconnectLastMac = MutableStateFlow(prefs.getBoolean(KEY_AUTO_RECONNECT, DEFAULT_AUTO_RECONNECT))
    val autoReconnectLastMac: StateFlow<Boolean> = _autoReconnectLastMac.asStateFlow()

    private val _remoteBezelMode = MutableStateFlow(
        RemoteBezelMode.fromPref(prefs.getString(KEY_REMOTE_BEZEL_MODE, RemoteBezelMode.HANDHELD_BEZEL.prefKey))
    )
    val remoteBezelMode: StateFlow<RemoteBezelMode> = _remoteBezelMode.asStateFlow()

    private val _fullDesktopViewMode = MutableStateFlow(
        FullDesktopViewMode.fromPref(prefs.getString(KEY_FULL_DESKTOP_VIEW_MODE, FullDesktopViewMode.AUTO_LANDSCAPE.prefValue))
    )
    val fullDesktopViewMode: StateFlow<FullDesktopViewMode> = _fullDesktopViewMode.asStateFlow()


    private val _showLaunchIntro = MutableStateFlow(true)
    val showLaunchIntro: StateFlow<Boolean> = _showLaunchIntro.asStateFlow()

    @Volatile
    private var userManuallyDisconnected: Boolean = false

    @Volatile
    private var didTriggerAutoReconnect: Boolean = false
    private var usedTimeoutRetry = false

    private val _selectedPinId = MutableStateFlow<String?>(null)
    val selectedPinId: StateFlow<String?> = _selectedPinId.asStateFlow()

    val workspaceDrafts = androidx.compose.runtime.mutableStateMapOf<String, String>()
    val workspaceSkills = androidx.compose.runtime.mutableStateMapOf<String, String>()
    private val _detailTab = MutableStateFlow(DingPinDetailTab.WATCH)
    val detailTab: StateFlow<DingPinDetailTab> = _detailTab.asStateFlow()

    val otherUnread = androidx.compose.runtime.mutableStateMapOf<String, Int>()
    private val _watchRules = MutableStateFlow<Map<String, DingPinWatchRuleState>>(emptyMap())
    val watchRules: StateFlow<Map<String, DingPinWatchRuleState>> = _watchRules.asStateFlow()

    private val _hostScreenLocked = MutableStateFlow(false)
    val hostScreenLocked: StateFlow<Boolean> = _hostScreenLocked.asStateFlow()

    private val _keepAwakeActive = MutableStateFlow(false)
    val keepAwakeActive: StateFlow<Boolean> = _keepAwakeActive.asStateFlow()

    private val _candidateWindows = MutableStateFlow<List<DingPinCandidateWindow>>(emptyList())
    val candidateWindows: StateFlow<List<DingPinCandidateWindow>> = _candidateWindows.asStateFlow()

    private val _isLoadingCandidates = MutableStateFlow(false)
    val isLoadingCandidates: StateFlow<Boolean> = _isLoadingCandidates.asStateFlow()

    // T4 / T5 Snug Viewport & T8 Link Diagnostics State
    private val _snugSpec = MutableStateFlow(
        SnugViewportSpec(
            enabled = prefs.getBoolean(KEY_SNUG_ENABLED, true),
            densityPreset = SnugDensityPreset.fromKey(prefs.getString(KEY_SNUG_DENSITY, "standard")),
            densityPercent = prefs.getInt(KEY_SNUG_DENSITY_PCT, 0).takeIf { it in 75..150 },
            followRotation = prefs.getBoolean(KEY_SNUG_FOLLOW_ROTATION, true),
            excludedBundleIds = (prefs.getStringSet(KEY_SNUG_EXCLUDED_BUNDLES, emptySet()) ?: emptySet())
                .map { it.lowercase() }
                .toSet(),
            preserveWidthOnOverflow = prefs.getBoolean(KEY_SNUG_PRESERVE_WIDTH, false),
            deferRestoreUntilDisconnect = prefs.getBoolean(KEY_SNUG_DEFER_RESTORE, false),
            disconnectGrace = SnugDisconnectGrace.fromSeconds(prefs.getInt(KEY_SNUG_GRACE_SECS, 0)),
            fontZoomSteps = prefs.getInt(KEY_SNUG_FONT_STEPS, 2)
        )
    )
    val snugSpec: StateFlow<SnugViewportSpec> = _snugSpec.asStateFlow()

    private val _diagIsRunning = MutableStateFlow(false)
    val diagIsRunning: StateFlow<Boolean> = _diagIsRunning.asStateFlow()

    private val _diagProgressText = MutableStateFlow("")
    val diagProgressText: StateFlow<String> = _diagProgressText.asStateFlow()

    private val _diagReport = MutableStateFlow<LinkDiagReport?>(null)
    val diagReport: StateFlow<LinkDiagReport?> = _diagReport.asStateFlow()

    private val _diagEvaluated = MutableStateFlow<EvaluatedLinkDiagnosis?>(null)
    val diagEvaluated: StateFlow<EvaluatedLinkDiagnosis?> = _diagEvaluated.asStateFlow()

    private val hasHevcDecoder by lazy {
        runCatching {
            android.media.MediaCodecList(android.media.MediaCodecList.REGULAR_CODECS).codecInfos.any { info ->
                !info.isEncoder && info.supportedTypes.any { it.equals(android.media.MediaFormat.MIMETYPE_VIDEO_HEVC, true) }
            }
        }.getOrDefault(false)
    }
    private var hevcFailedThisSession = false

    private val mainVideoDecoder = VideoDecoderSurface(
        isPopover = false,
        onTelemetry = { telemetry ->
            synchronized(videoRouteLock) {
                if (telemetry.generation == decoderGeneration && activeWindowIdAtomic != 0) _videoTelemetry.value = telemetry
            }
        },
        onHevcFailure = { generation ->
            val failedWindow = activeWindowIdAtomic
            viewModelScope.launch(Dispatchers.Main.immediate) {
                if (_connectionPhase.value.isConnected && failedWindow == activeWindowIdAtomic &&
                    generation == decoderGeneration && failedWindow != 0 && !hevcFailedThisSession) {
                    hevcFailedThisSession = true
                    sendCurrentStreamQuality()
                    requestKeyframeForWindow(failedWindow)
                }
            }
        },
        onRequestKeyframe = { requestKeyframeForWindow(_activeWindowId.value) },
        onFirstFrameRendered = { generation ->
            viewModelScope.launch(Dispatchers.Main) { firstPicture(generation) }
        }
    )

    private var layoutWait: Job? = null

    private fun firstPicture(generation: Long) {
        val id = activeWindowIdAtomic
        if (generation != decoderGeneration || id == 0 || !_inRemoteWorkspace.value) return
        layoutWait?.cancel()
        layoutWait = viewModelScope.launch {
            val gate = MobileLayoutGate()
            val start = android.os.SystemClock.elapsedRealtime()
            while (generation == decoderGeneration && activeWindowIdAtomic == id && _inRemoteWorkspace.value) {
                val spec = _snugSpec.value
                val frame = _videoTelemetry.value
                val fit = spec.enabled && id != OpenUUConstants.FULL_DESKTOP_WINDOW_ID &&
                    !isSnugBundleExcluded(_activeAdaptState.value.bundleId) &&
                    (spec.followRotation || spec.isTablet || spec.canvasWidthDp <= spec.canvasHeightDp)
                if (!fit || gate.ready(frame.width, frame.height, spec.canvasWidthDp, spec.canvasHeightDp,
                        android.os.SystemClock.elapsedRealtime() - start)) break
                _videoStage.value = "ws.video_adapting"
                delay(60)
            }
            if (generation != decoderGeneration || id != _activeWindowId.value || !_inRemoteWorkspace.value) return@launch
            startupRetry?.cancel()
            _videoStage.value = "ws.video_ready"
            val elapsed = android.os.SystemClock.elapsedRealtime() - openStartedMs
            android.util.Log.i("TallyRemote", "picture ready win=$id elapsedMs=$elapsed")
            val bundle = _activeAdaptState.value.bundleId
            if (_remoteApps.value.any { it.bundleId.equals(bundle, true) && it.windows.any { w -> w.windowId == id } }) {
                prefs.edit().putInt(lastWindowKey(bundle), id).apply()
            }
            val visit = pendingVisit ?: return@launch
            pendingVisit = null
            if (!validVisit(visit, _activeAdaptState.value.pinId, id)) return@launch
            when {
                _follows.value != null -> markEntryRead(visit.pin, visit.event)
                visit.bot != null -> updateLiveTask(visit.pin, "botHandle", visit.bot, name = visit.event)
                else -> sendDingPinExt("workspace_read_item", JSONObject().put("pinId", visit.pin).put("entryId", visit.event).toString())
            }
        }
    }

    private val nativeListener = object : NativeCallbackListener {
        override fun onControl(json: String) {
            val event = ControlEvent.parse(json)
            viewModelScope.launch(Dispatchers.Main.immediate) {
                if (_connectionPhase.value.isConnected) handleControlEvent(event)
            }
        }

        override fun onVideo(
            codec: Int,
            flags: Int,
            windowId: Int,
            timestampUs: Long,
            width: Int,
            height: Int,
            data: ByteArray
        ) {
            synchronized(videoRouteLock) {
                val activeId = activeWindowIdAtomic
                if (activeId == 0) return
                if (windowId == activeId) {
                    if (data.isNotEmpty() && !_videoStage.value.isRemoteStartupError && _videoStage.value != "ws.video_ready" && _videoStage.value != "ws.video_adapting") _videoStage.value = "ws.video_decoding"
                    mainVideoDecoder.submitFrame(codec, flags, timestampUs, width, height, data)
                } else if (windowId in popoverWindowIds && _windowTopology.value.any {
                    it.windowId == windowId && it.parentWindowId == activeId
                }) {
                    getOrCreatePopoverDecoder(windowId).submitFrame(codec, flags, timestampUs, width, height, data)
                }
            }
        }

        override fun onAudio(
            codec: Int,
            flags: Int,
            channels: Int,
            sampleRate: Int,
            timestampUs: Long,
            data: ByteArray
        ) {
            // Audio playback is intentionally omitted in DingPin remote; transcription happens via DingPin 听窗
        }

        override fun onStatus(status: String) {
            viewModelScope.launch(Dispatchers.Main.immediate) {
                handleStatusMessage(status)
            }
        }

        override fun onProbeResult(resultsJson: String) {
            val callbackGen = activeProbeGen
            val results = DeviceProbeResult.parseList(resultsJson)
            probeRunning.set(false)
            val rerunPending = probePending.getAndSet(false)
            viewModelScope.launch(Dispatchers.Main.immediate) {
                if (results.isNotEmpty() && callbackGen == activeProbeGen) {
                    val merged = _probeResults.value.toMutableMap()
                    results.forEach { result ->
                        val id = result.id.substringBeforeLast(':')
                        val entry = _deviceBook.value.firstOrNull { it.id == id }
                        if (entry == null || result.id.substringAfterLast(':') != entry.connectionMode.wireName) return@forEach
                        val res = result.copy(id = id)
                        merged[id] = res
                        if (res.remoteName.isNotBlank()) {
                            _deviceBook.value = deviceBookRepo.updateAliasIfPlaceholder(id, res.remoteName)
                        }
                    }
                    _probeResults.value = merged

                    if (appIsVisible && _canUseApp.value && _autoReconnectLastMac.value &&
                        !userManuallyDisconnected &&
                        !didTriggerAutoReconnect &&
                        _scannedPairing.value == null &&
                        _connectionPhase.value is ConnectionPhase.Idle
                    ) {
                        val lastID = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
                        val candidate = _deviceBook.value.firstOrNull { it.id == lastID }
                            ?: _deviceBook.value.maxByOrNull { it.lastConnectedMs }
                        if (candidate != null && (merged[candidate.id]?.online == true ||
                            (candidate.id == lastID && canRetryLocalPairing(candidate)))) {
                            didTriggerAutoReconnect = true
                            connectToDeviceBookEntry(candidate)
                        }
                    }
                }
                if (rerunPending && _connectionPhase.value is ConnectionPhase.Idle && _deviceBook.value.isNotEmpty()) {
                    probeSavedDevices()
                }
            }
        }

        override fun onDiagProgress(step: String) {
            connectionDebugLog.record("诊断阶段 ${ConnectionDebugLog.redact(step, "", "")}")
            val localized = when (step.trim().lowercase()) {
                "handshake", "stage_handshake" -> L10n.t("diag.stage_handshake")
                "path", "stage_path" -> L10n.t("diag.stage_path")
                "latency", "stage_latency" -> L10n.t("diag.stage_latency")
                "bandwidth", "stage_bandwidth" -> L10n.t("diag.stage_bandwidth")
                "summary", "stage_summary" -> L10n.t("diag.stage_summary")
                else -> step
            }
            _diagProgressText.value = localized
        }

        override fun onDiagResult(json: String) {
            val rep = LinkDiagReport.fromJson(json)
            val eval = rep?.let { LinkDiagnosisEvaluator.evaluate(it) }
            viewModelScope.launch(Dispatchers.Main.immediate) {
                if (rep != null) {
                    connectionDebugLog.record(
                        "诊断结果 ok=${rep.ok} route=${rep.linkMode} candidates=${rep.candidatePathsCount} " +
                            "rtt=${rep.rttAvgMs}ms ${ConnectionDebugLog.redact(rep.error, diagnosticTarget, diagnosticPin)}"
                    )
                }
                diagnosticTarget = ""
                diagnosticPin = ""
                _diagIsRunning.value = false
                _diagProgressText.value = ""
                releaseLowLatencyWifiLockIfIdle()
                if (rep != null) {
                    _diagReport.value = rep
                    _diagEvaluated.value = eval
                }
            }
        }
    }

    init {
        L10n.init(appContext)
        L10n.setLanguage(_appLanguage.value)
        // Initialize Android TLS + Iroh DNS JNI context before any startup update or network call.
        runCatching { OpenUUNativeBridge.nativeInitAndroidContext(appContext) }
        prefs.edit().remove("wan_coord").remove("wan_relay").remove("wan_token")
            .remove("wan_fallback").remove("wan_insecure").apply()
        viewModelScope.launch {
            for ((listener, service) in nsdResolveQueue) {
                resolveNsdServiceSequential(listener, service)
            }
        }
        checkForUpdates(onLaunch = true)
    }

    private fun initializeRuntime() {
        val cfgDir = transportConfigDirectory.apply { mkdirs() }
        val cacheDir = File(appContext.cacheDir, "openuu_cache").apply { mkdirs() }
        OpenUUNativeBridge.nativeInitAndroidContext(appContext)
        OpenUUNativeBridge.nativeSetAppDirs(cfgDir.absolutePath, cacheDir.absolutePath)

        val deviceLabel = Build.MODEL?.takeIf { it.isNotBlank() } ?: "DingPin-Android"
        runtimeHandle = OpenUUNativeBridge.nativeCreateRuntime(deviceLabel, nativeListener)
        connectionDebugLog.record("传输组件启动 ok=${runtimeHandle != 0L}")
        if (runtimeHandle != 0L) {
            applyNetworkPreference()
            // Inject cached coord_url / direct_domains BEFORE the initial saved-device probe fires.
            wireCloudAccountCallbacks()
            refreshIdentityAndBook()
            cloudAccount.bootstrap()
        }
    }

    private fun wireCloudAccountCallbacks() {
        cloudAccount.deviceIdentityProvider = {
            val snap = _identitySnapshot.value
            snap.deviceId to snap.endpointId
        }
        cloudAccount.onDevicesSynced = { cloudDevices ->
            viewModelScope.launch(Dispatchers.Main.immediate) {
                val (merged, removedPeerIds) = deviceBookRepo.syncFromCloudDevicesReconciled(
                    cloudDevices = cloudDevices,
                    reconcileRemovals = cloudAccount.state.value.isCloudEnabled && cloudAccount.state.value.isLoggedIn
                )
                if (runtimeHandle != 0L) {
                    removedPeerIds.forEach { peerId ->
                        OpenUUNativeBridge.nativeRemoveTrustedPeer(runtimeHandle, peerId)
                    }
                }
                _deviceBook.value = merged
                probeSavedDevices(merged)
            }
        }
        cloudAccount.onNetworkConfigUpdated = { coordUrl, directDomains ->
            if (runtimeHandle != 0L) {
                val arr = org.json.JSONArray()
                directDomains.forEach { arr.put(it) }
                val payload = JSONObject()
                    .put("coord_url", coordUrl)
                    .put("direct_domains", arr)
                    .toString()
                OpenUUNativeBridge.setRuntimeRelayAuthJsonSafe(runtimeHandle, payload)
                if (coordUrl.isNotBlank() && _connectionPhase.value is ConnectionPhase.Idle && _deviceBook.value.isNotEmpty()) {
                    viewModelScope.launch(Dispatchers.Main.immediate) {
                        probeSavedDevices()
                    }
                }
            }
        }
        cloudAccount.onSessionCleared = {
            if (runtimeHandle != 0L) {
                OpenUUNativeBridge.setRuntimeRelayAuthJsonSafe(runtimeHandle, """{"clear_all":true}""")
            }
        }
        cloudAccount.onRelayTokenUpdated = { token ->
            val payload = if (token != null) {
                JSONObject()
                    .put("relay_url", token.relayUrl)
                    .put("relay_auth_token", token.relayAuthToken)
                    .put("relay_profile", token.relayProfile)
                    .put("udp_relay_enabled", token.udpRelayEnabled)
                    .put("udp_relay_port", token.udpRelayPort)
                    .put("clear_relay", false)
                    .toString()
            } else {
                """{"clear_relay":true}"""
            }
            OpenUUNativeBridge.setRuntimeRelayAuthJsonSafe(runtimeHandle, payload)
        }
        cloudAccount.latestNetworkConfig?.let { (coordUrl, domains) ->
            cloudAccount.onNetworkConfigUpdated?.invoke(coordUrl, domains)
        }
        cloudAccount.state.value.relayToken?.let { cached ->
            cloudAccount.onRelayTokenUpdated?.invoke(cached)
        }
    }

    private fun acquireMulticastLock() {
        runCatching {
            val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            if (multicastLock == null) {
                multicastLock = wifi.createMulticastLock("dingpin-mdns-lock").apply {
                    setReferenceCounted(false)
                }
            }
            if (multicastLock?.isHeld == false) {
                multicastLock?.acquire()
            }
        }.onFailure {
            Log.w("DingPinVM", "Failed to acquire MulticastLock", it)
        }
    }

    @Suppress("DEPRECATION")
    private fun acquireLowLatencyWifiLock() {
        runCatching {
            val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            if (lowLatencyWifiLock == null) {
                val mode = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                lowLatencyWifiLock = wifi.createWifiLock(mode, "tally-low-latency-wifi-lock").apply {
                    setReferenceCounted(false)
                }
            }
            if (lowLatencyWifiLock?.isHeld == false) {
                lowLatencyWifiLock?.acquire()
            }
        }.onFailure {
            Log.w("DingPinVM", "Failed to acquire low-latency WifiLock", it)
        }
    }

    private fun releaseLowLatencyWifiLockIfIdle(force: Boolean = false) {
        if (!force && (_connectionPhase.value.isConnected || _connectionPhase.value.isConnecting || _diagIsRunning.value)) {
            return
        }
        runCatching {
            if (lowLatencyWifiLock?.isHeld == true) {
                lowLatencyWifiLock?.release()
            }
        }
    }

    private fun publishMergedPeers() {
        val merged = mergeDiscoveredPeers(rustPeers, nsdPeersMap.values)
            .filter { it.primaryAddress.isNotBlank() }
            .sortedWith(compareBy<DiscoveredPeer> { it.deviceName.lowercase() }.thenBy { it.deviceId })
        _discoveredPeers.value = merged
        val signature = merged.joinToString(";") { "${it.deviceId}|${it.primaryAddress}|${it.port}|${it.endpointId}" }
        if (signature != lastPeerSignature) {
            lastPeerSignature = signature
            if (appIsVisible && _connectionPhase.value is ConnectionPhase.Idle && _deviceBook.value.isNotEmpty()) {
                peerReprobeJob?.cancel()
                peerReprobeJob = viewModelScope.launch {
                    delay(250L)
                    if (appIsVisible && _connectionPhase.value is ConnectionPhase.Idle && _deviceBook.value.isNotEmpty()) {
                        probeSavedDevices()
                    }
                }
            }
        }
    }

    private fun startNsdDiscoveryIfNeeded() {
        if (nsdDiscoveryListener != null) return
        runCatching {
            val mgr = (nsdManager ?: (appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager))
                ?: return
            nsdManager = mgr
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {
                    Log.i("DingPinVM", "NSD discovery started: $regType")
                }

                override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                    if (serviceInfo.serviceType.contains("_openuu._udp")) {
                        nsdResolveQueue.trySend(this to serviceInfo)
                    }
                }

                override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                    val listener = this
                    viewModelScope.launch {
                        if (nsdDiscoveryListener === listener && nsdPeersMap.remove(serviceInfo.serviceName) != null) {
                            publishMergedPeers()
                        }
                    }
                }

                override fun onDiscoveryStopped(serviceType: String) {
                    Log.i("DingPinVM", "NSD discovery stopped: $serviceType")
                    val listener = this
                    viewModelScope.launch {
                        if (nsdDiscoveryListener === listener) nsdDiscoveryListener = null
                    }
                }

                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w("DingPinVM", "NSD startDiscoveryFailed: $errorCode")
                    val listener = this
                    viewModelScope.launch {
                        if (nsdDiscoveryListener === listener) nsdDiscoveryListener = null
                    }
                    runCatching { mgr.stopServiceDiscovery(listener) }
                }

                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w("DingPinVM", "NSD stopDiscoveryFailed: $errorCode")
                }
            }
            nsdDiscoveryListener = listener
            mgr.discoverServices("_openuu._udp.", NsdManager.PROTOCOL_DNS_SD, listener)
        }.onFailure {
            nsdDiscoveryListener = null
            Log.w("DingPinVM", "NSD discovery init failed", it)
        }
    }

    private fun stopNsdDiscovery() {
        val mgr = nsdManager ?: return
        val listener = nsdDiscoveryListener ?: return
        nsdDiscoveryListener = null
        runCatching { mgr.stopServiceDiscovery(listener) }
    }

    @Suppress("DEPRECATION")
    private suspend fun resolveNsdServiceSequential(listener: NsdManager.DiscoveryListener, serviceInfo: NsdServiceInfo) {
        val mgr = nsdManager ?: return
        if (nsdDiscoveryListener !== listener) return
        val deferred = CompletableDeferred<NsdServiceInfo?>()
        runCatching {
            mgr.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                    deferred.complete(null)
                }

                override fun onServiceResolved(info: NsdServiceInfo) {
                    deferred.complete(info)
                }
            })
        }.onFailure {
            deferred.complete(null)
        }
        val resolved = withTimeoutOrNull(4000L) { deferred.await() } ?: return
        if (nsdDiscoveryListener !== listener) return
        runCatching {
            val hostAddr = resolved.host?.hostAddress?.substringBefore('%')?.trim().orEmpty()
            val port = resolved.port
            if (hostAddr.isEmpty() || port <= 0) return
            val attrs = resolved.attributes
            fun txt(key: String): String =
                attrs[key]?.let { String(it, Charsets.UTF_8).trim() }.orEmpty()

            val deviceId = txt("id").ifBlank { resolved.serviceName }
            val selfId = _identitySnapshot.value.deviceId
            if (selfId.isNotBlank() && deviceId == selfId) return

            val peer = DiscoveredPeer(
                deviceId = deviceId,
                deviceName = txt("name").ifBlank { resolved.serviceName },
                os = txt("os").ifBlank { "macos" },
                addresses = listOf(hostAddr),
                port = port,
                protocolVersion = txt("v").toIntOrNull() ?: 1,
                deviceCode = txt("code"),
                endpointId = txt("pk")
            )
            nsdPeersMap[resolved.serviceName] = peer
            publishMergedPeers()
        }
    }

    private fun refreshIdentityAndBook() {
        if (runtimeHandle == 0L) return
        val raw = OpenUUNativeBridge.nativeGetIdentityJson(runtimeHandle)
        val snap = IdentitySnapshot.parse(raw)
        _identitySnapshot.value = snap
        val allowCreate = !(cloudAccount.state.value.isCloudEnabled && cloudAccount.state.value.isLoggedIn)
        val synced = deviceBookRepo.syncFromTrustedPeers(snap.trustedPeers, allowCreateNew = allowCreate)
        _deviceBook.value = synced
        probeSavedDevices(synced)
    }

    private fun startSavedDeviceMonitor() {
        if (runtimeHandle == 0L || !appIsVisible || savedDeviceMonitorJob != null) return
        refreshDiscoveryAndProbes()
        savedDeviceMonitorJob = viewModelScope.launch {
            while (isActive) {
                delay(10_000L)
                refreshTailscaleState()
                if (_connectionPhase.value is ConnectionPhase.Idle) probeSavedDevices()
            }
        }
    }

    fun refreshDiscoveryAndProbes() {
        if (runtimeHandle == 0L || !appIsVisible || _connectionPhase.value.isConnected || _connectionPhase.value.isConnecting) return
        // Keep existing discovered peers and probe results intact during refresh to prevent "WAN <-> LAN" flicker.
        if (nearbyDiscoveryJob?.isActive != true) {
            acquireMulticastLock()
            val nativeBrowsing = OpenUUNativeBridge.nativeStartDiscovery(runtimeHandle) == 0
            startNsdDiscoveryIfNeeded()
            _isDiscoveringNearby.value = true
            showNearbyScanStarting()
            nearbyDiscoveryJob = viewModelScope.launch {
                var tick = 0
                while (isActive && appIsVisible && _connectionPhase.value is ConnectionPhase.Idle) {
                    delay(if (tick < 3) 1000L else 2000L)
                    tick++
                    if (nativeBrowsing) {
                        rustPeers = DiscoveredPeer.parseList(OpenUUNativeBridge.nativeListPeersJson(runtimeHandle))
                        publishMergedPeers()
                    }
                }
                nearbyDiscoveryJob = null
            }
        } else {
            rustPeers = DiscoveredPeer.parseList(OpenUUNativeBridge.nativeListPeersJson(runtimeHandle))
            publishMergedPeers()
        }
        probeSavedDevices()
    }

    private fun showNearbyScanStarting() {
        nearbyScanHintJob?.cancel()
        _isNearbyScanStarting.value = true
        nearbyScanHintJob = viewModelScope.launch {
            delay(3_000L)
            _isNearbyScanStarting.value = false
            nearbyScanHintJob = null
        }
    }

    fun refreshDevices() {
        _isRefreshingDevices.value = true
        deviceRefreshHintJob?.cancel()
        deviceRefreshHintJob = viewModelScope.launch {
            delay(2_000L)
            _isRefreshingDevices.value = false
            deviceRefreshHintJob = null
        }
        if (_isDiscoveringNearby.value) showNearbyScanStarting()
        refreshDiscoveryAndProbes()
        cloudAccount.refreshAllAsync()
    }

    private fun finishNearbyDiscovery() {
        nearbyScanHintJob?.cancel()
        nearbyScanHintJob = null
        _isNearbyScanStarting.value = false
        deviceRefreshHintJob?.cancel()
        deviceRefreshHintJob = null
        _isRefreshingDevices.value = false
        peerReprobeJob?.cancel()
        peerReprobeJob = null
        nearbyDiscoveryJob?.cancel()
        nearbyDiscoveryJob = null
        if (!_isDiscoveringNearby.value) return
        stopNsdDiscovery()
        if (runtimeHandle != 0L) OpenUUNativeBridge.nativeStopDiscovery(runtimeHandle)
        runCatching { if (multicastLock?.isHeld == true) multicastLock?.release() }
        _isDiscoveringNearby.value = false
    }

    fun probeSavedDevices(entries: List<DeviceBookEntry> = _deviceBook.value) {
        if (runtimeHandle == 0L || entries.isEmpty()) return
        if (!probeRunning.compareAndSet(false, true)) {
            probePending.set(true)
            return
        }
        val payload = buildDeviceProbeQueriesJson(
            entries = entries,
            discoveredPeers = _discoveredPeers.value,
            trustedPeers = _identitySnapshot.value.trustedPeers,
            cloudDevices = cloudAccount.state.value.syncedDevices,
            wifiOrEthernetActive = isWifiOrEthernetActive()
        )
        activeProbeGen = probeGeneration.incrementAndGet()
        if (payload == "[]" || OpenUUNativeBridge.nativeProbeDevicesOnline(runtimeHandle, payload) != 0) {
            probeRunning.set(false)
            probePending.set(false)
        }
    }

    private fun refreshTailscaleState(): Boolean {
        val ready = runtimeHandle != 0L &&
            OpenUUNativeBridge.nativeGetTailscaleAddresses() != "[]"
        _tailscaleReady.value = ready
        return ready
    }

    fun isWifiOrEthernetActive(): Boolean {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        val active = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(active) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    // The coordinator can't confirm a LAN-only QR. Try the last paired computer
    // once on its local subnet even when Wi-Fi suppresses Bonjour announcements.
    private fun canRetryLocalPairing(entry: DeviceBookEntry): Boolean {
        if (!entry.isLanPairing || entry.remoteDeviceId.isBlank() || !isWifiOrEthernetActive()) return false
        if (_identitySnapshot.value.trustedPeers.none {
            it.deviceId == entry.remoteDeviceId && it.certFingerprint.length == 64
        }) return false
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        val active = cm.activeNetwork ?: return false
        return cm.getLinkProperties(active)?.linkAddresses?.any {
            entry.onLocalSubnet(it.address.address, it.prefixLength)
        } == true
    }

    fun isVpnTransportActive(): Boolean {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        val active = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(active) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
    }

    fun setDirectOnlyNoRelay(enabled: Boolean) {
        _directOnlyNoRelay.value = enabled
        prefs.edit().putBoolean(KEY_WAN_DIRECT_ONLY, enabled).apply()
        applyNetworkPreference()
    }

    private fun applyNetworkPreference() {
        if (runtimeHandle != 0L) {
            val json = """{"direct_only_no_relay":${_directOnlyNoRelay.value}}"""
            OpenUUNativeBridge.nativeSetWanConfigJson(runtimeHandle, json)
        }
    }

    fun onAppResumed() {
        if (!_canUseApp.value) return
        refreshTailscaleState()
        if (_connectionPhase.value is ConnectionPhase.Idle &&
            _scannedPairing.value == null &&
            _deviceBook.value.isNotEmpty()
        ) {
            // Do NOT reset `didTriggerAutoReconnect` on resume to avoid retry loops after failures.
            refreshDiscoveryAndProbes()
        }
    }

    fun onAppStarted() {
        appIsVisible = true
        backgroundReleaseJob?.cancel()
        backgroundReleaseJob = null
        if (_connectionPhase.value.isConnected) {
            acquireLowLatencyWifiLock()
            val paused = pausedRemoteTargetForBackground
            if (paused != null) {
                pausedRemoteTargetForBackground = null
                if (_inRemoteWorkspace.value && runtimeHandle != 0L) {
                    reopenTarget(paused)
                    requestDingPinSnapshot()
                }
            }
        }
        startSavedDeviceMonitor()
    }

    fun onAppStopped() {
        appIsVisible = false
        savedDeviceMonitorJob?.cancel()
        savedDeviceMonitorJob = null
        finishNearbyDiscovery()
        // Never hold the low-latency Wi-Fi lock indefinitely in background (it kept QUIC keepalives
        // running forever and trapped the Mac host's virtual display + window after leaving the app).
        releaseLowLatencyWifiLockIfIdle(force = true)
        if (_inRemoteWorkspace.value && _connectionPhase.value.isConnected && runtimeHandle != 0L) {
            backgroundReleaseJob?.cancel()
            backgroundReleaseJob = viewModelScope.launch {
                delay(5_000L)
                if (!appIsVisible && _inRemoteWorkspace.value && _connectionPhase.value.isConnected && runtimeHandle != 0L) {
                    val target = currentRemoteTarget()
                    if (!target.canResume()) {
                        exitRemoteToMonitor()
                        return@launch
                    }
                    pausedRemoteTargetForBackground = target
                    clearPendingWindowSelection()
                    resetRemoteWindowState()
                    OpenUUNativeBridge.nativeStopRemoteSession(runtimeHandle, 0)
                }
            }
        }
    }

    // --- Connection Lifecycle ---
    fun connectWithScannedQr(rawQrText: String, fromScanner: Boolean = false) {
        if (handleCloudLoginQrIfNeeded(rawQrText)) return
        if (_connectionPhase.value.isConnected || _connectionPhase.value.isConnecting) return
        didTriggerAutoReconnect = true
        val parsed = DingPinPairUri.parse(rawQrText)
        if (parsed == null) {
            if (rawQrText.trim().startsWith("openuu://")) {
                connectSmart(rawQrText, "")
            } else {
                connectionDebugLog.record("扫码内容无法识别")
                showToast(L10n.t("pair.scan_prompt"))
            }
            return
        }

        val bindingCode = runCatching { android.net.Uri.parse(rawQrText).getQueryParameter("bc").orEmpty().trim() }.getOrDefault("")
        val code = DeviceBookRepository.extractNineDigitCode(parsed.code)
        val tailnet = parsed.ts.ifBlank { parsed.lan.takeIf(::looksLikeTailscaleAddress).orEmpty() }
        val dingPinAvailable = parsed.dingPinTarget.isNotBlank()
        if (!dingPinAvailable && tailnet.isBlank()) {
            showToast(L10n.t("pair.scan_prompt"))
            return
        }
        val parsedEndpoint = parsed.dingPinTarget.trim().lowercase()
            .takeIf { DeviceBookRepository.isHexEndpointId(it) }.orEmpty()
        val known = _deviceBook.value.firstOrNull {
            (parsedEndpoint.length == 64 && (it.endpointId.equals(parsedEndpoint, ignoreCase = true) ||
                it.target.equals(parsedEndpoint, ignoreCase = true))) ||
                (code.isNotBlank() && it.deviceCode == code) ||
                (parsed.deviceId.isNotBlank() && it.remoteDeviceId == parsed.deviceId) ||
                (code.isBlank() && tailnet.isNotBlank() && it.tailscaleAddress == tailnet && parsed.port == it.port)
        }
        val directLAN = dingPinAvailable && parsed.dingPinTarget == parsed.lan && code.isBlank() && tailnet.isBlank()
        val mode = when {
            !dingPinAvailable -> ConnectionMode.TAILSCALE
            tailnet.isBlank() -> ConnectionMode.DINGPIN
            else -> known?.connectionMode ?: ConnectionMode.DINGPIN
        }
        val entry = (known ?: DeviceBookEntry(
            id = "",
            alias = parsed.name.ifBlank { L10n.t("pair.computer") },
            target = parsed.dingPinTarget.ifBlank { code }
        )).copy(
            target = parsed.dingPinTarget.ifBlank { code.ifBlank { known?.target.orEmpty() } },
            port = parsed.port,
            savedPin = parsed.pin.ifBlank { known?.savedPin.orEmpty() },
            remoteDeviceId = parsed.deviceId.ifBlank { known?.remoteDeviceId.orEmpty() },
            deviceCode = if (directLAN) "" else code.ifBlank { known?.deviceCode.orEmpty() },
            connectionMode = mode,
            dingPinAvailable = dingPinAvailable,
            tailscaleAddress = tailnet,
            lanAddress = parsed.lan.takeIf { dingPinAvailable && !looksLikeTailscaleAddress(it) }.orEmpty(),
            certFingerprint = parsed.certFingerprint.ifBlank { known?.certFingerprint.orEmpty() },
            endpointId = parsedEndpoint.ifBlank { known?.endpointId.orEmpty() },
            cloudHostId = known?.cloudHostId.orEmpty()
        )
        _connectionPhase.value = ConnectionPhase.Idle
        _connectionSource.value = "scan"

        val trusted = _identitySnapshot.value.trustedPeers.firstOrNull { it.deviceId == parsed.deviceId }
        val shouldAutoReconnect = fromScanner && parsed.canReconnectFromScanner(known?.remoteDeviceId, trusted?.certFingerprint)

        if (bindingCode.isNotEmpty() && cloudAccount.state.value.isLoggedIn) {
            pendingCloudBindJob = viewModelScope.launch {
                when (val res = cloudAccount.bindHostWithCode(bindingCode, parsed.name.ifBlank { null })) {
                    is app.dingpin.remote.core.cloud.BindHostResult.Bound -> {
                        _scannedPairing.value = entry
                        if (shouldAutoReconnect) {
                            beginConnection(entry, "scan")
                        }
                    }
                    is app.dingpin.remote.core.cloud.BindHostResult.QuotaExceeded -> {
                        _scannedPairing.value = null
                        _pendingScanBindConflict.value = PendingScanBindConflict(
                            bindingCode = bindingCode,
                            scannedEntry = entry,
                            conflict = res.conflict
                        )
                    }
                    is app.dingpin.remote.core.cloud.BindHostResult.Failed -> {
                        showToast(res.message)
                        _scannedPairing.value = entry
                    }
                }
            }
            return
        }
        _scannedPairing.value = entry
        if (shouldAutoReconnect) {
            beginConnection(entry, "scan")
        }
    }

    fun confirmReplaceAndBindScannedHost(replaceHostId: String) {
        val pending = _pendingScanBindConflict.value ?: return
        if (replaceHostId.isBlank()) return
        viewModelScope.launch {
            when (
                val res = cloudAccount.bindHostWithCode(
                    bindingCode = pending.bindingCode,
                    displayName = pending.scannedEntry.alias.ifBlank { null },
                    replaceHostId = replaceHostId
                )
            ) {
                is app.dingpin.remote.core.cloud.BindHostResult.Bound -> {
                    _pendingScanBindConflict.value = null
                    val matched = _deviceBook.value.firstOrNull {
                        (pending.scannedEntry.endpointId.length == 64 &&
                            it.endpointId.equals(pending.scannedEntry.endpointId, ignoreCase = true)) ||
                            (pending.scannedEntry.deviceCode.length == 9 &&
                                it.deviceCode == pending.scannedEntry.deviceCode)
                    }
                    val targetEntry = matched?.copy(
                        savedPin = pending.scannedEntry.savedPin.ifBlank { matched.savedPin },
                        lanAddress = pending.scannedEntry.lanAddress.ifBlank { matched.lanAddress }
                    ) ?: pending.scannedEntry
                    _scannedPairing.value = targetEntry
                    beginConnection(targetEntry, "scan")
                }
                is app.dingpin.remote.core.cloud.BindHostResult.QuotaExceeded -> {
                    _pendingScanBindConflict.value = pending.copy(conflict = res.conflict)
                }
                is app.dingpin.remote.core.cloud.BindHostResult.Failed -> {
                    showToast(res.message)
                }
            }
        }
    }

    fun continueScannedAsTemporary() {
        val pending = _pendingScanBindConflict.value ?: return
        _pendingScanBindConflict.value = null
        _scannedPairing.value = pending.scannedEntry
        beginConnection(pending.scannedEntry, "scan")
    }

    fun dismissScanBindConflict() {
        _pendingScanBindConflict.value = null
    }

    fun dismissScannedPairing() {
        _scannedPairing.value = null
        if (_connectionSource.value == "scan" && _connectionPhase.value is ConnectionPhase.Error) {
            _connectionPhase.value = ConnectionPhase.Idle
        }
    }

    fun changeConnectionMode(entry: DeviceBookEntry, mode: ConnectionMode, tailscale: String? = null) {
        didTriggerAutoReconnect = true
        val updated = entry.copy(connectionMode = mode, tailscaleAddress = tailscale?.trim() ?: entry.tailscaleAddress)
        if (_scannedPairing.value?.id == entry.id) {
            _scannedPairing.value = updated
        } else {
            _deviceBook.value = deviceBookRepo.upsert(updated)
            _probeResults.value = _probeResults.value - entry.id
            probeSavedDevices()
        }
        if (_connectionPhase.value is ConnectionPhase.Error) _connectionPhase.value = ConnectionPhase.Idle
    }

    fun connectToDiscoveredPeer(peer: DiscoveredPeer, pin: String) {
        val lanAddress = peer.addresses.firstOrNull { !looksLikeTailscaleAddress(it) }.orEmpty()
        val code = peer.deviceCode
        val known = _deviceBook.value.firstOrNull {
            (peer.endpointId.length == 64 && (it.endpointId.equals(peer.endpointId, ignoreCase = true) ||
                it.target.equals(peer.endpointId, ignoreCase = true))) ||
                (code.length == 9 && it.deviceCode == code) ||
                (peer.deviceId.isNotBlank() && it.remoteDeviceId == peer.deviceId)
        }
        if (known != null) {
            connectToDeviceBookEntry(known)
            return
        }
        val target = code.takeIf { it.length == 9 }.orEmpty().ifBlank { lanAddress }.ifBlank { peer.endpointId }
        val entry = DeviceBookEntry(
            id = "", alias = peer.deviceName, target = target, port = peer.port, savedPin = pin,
            remoteDeviceId = peer.deviceId, deviceCode = code, lanAddress = lanAddress,
            endpointId = peer.endpointId
        )
        beginConnection(entry, "nearby:${peer.deviceId}")
    }

    fun connectToDeviceBookEntry(entry: DeviceBookEntry) {
        beginConnection(entry, if (_scannedPairing.value?.id == entry.id) "scan" else entry.id)
    }

    fun connectSmart(target: String, pin: String, mode: ConnectionMode = ConnectionMode.DINGPIN) {
        val clean = DeviceBookRepository.sanitizeTargetForUse(target)
        val code = DeviceBookRepository.extractNineDigitCode(clean)
        val existing = _deviceBook.value.firstOrNull {
            if (mode == ConnectionMode.DINGPIN) it.target == clean || (code.isNotBlank() && it.deviceCode == code)
            else it.tailscaleAddress == clean
        }
        val entry = (existing ?: DeviceBookEntry(id = "", alias = clean, target = clean, deviceCode = code)).let {
            it.copy(
                connectionMode = mode,
                savedPin = pin.trim().ifBlank { it.savedPin },
                dingPinAvailable = if (existing == null) mode == ConnectionMode.DINGPIN else it.dingPinAvailable,
                tailscaleAddress = if (mode == ConnectionMode.TAILSCALE) clean else it.tailscaleAddress
            )
        }
        beginConnection(entry, "manual")
    }

    private fun beginConnection(entry: DeviceBookEntry, source: String, timeoutRetry: Boolean = false) {
        if (_connectionPhase.value.isConnecting || _connectionPhase.value.isConnected) return
        usedTimeoutRetry = timeoutRetry
        _connectionSource.value = source
        pendingConnection = entry
        _showsPairingPinPrompt.value = false
        userManuallyDisconnected = false
        didTriggerAutoReconnect = true
        val errorKey = when {
            runtimeHandle == 0L -> "pair.connection_failed"
            entry.connectionMode == ConnectionMode.TAILSCALE && entry.tailscaleAddress.isBlank() -> "connection.tailscale_enter"
            entry.connectionMode == ConnectionMode.TAILSCALE && !refreshTailscaleState() -> "connection.tailscale_enable_phone"
            entry.connectionMode == ConnectionMode.DINGPIN && !entry.dingPinAvailable -> "connection.dingpin_enable_computer"
            entry.connectionTarget.isBlank() -> "lobby.otp_placeholder"
            else -> null
        }
        if (errorKey != null) {
            _connectionPhase.value = ConnectionPhase.Error(L10n.t(errorKey))
            return
        }

        lastConnectTarget = entry.connectionTarget
        lastConnectPin = entry.savedPin
        lastCloudConnectFailure = CloudConnectFailure.NONE
        _relayProPrompt.value = null
        _connectionProgress.value = ConnectionProgressState(targetLabel = entry.displayAlias)
        _connectionPhase.value = ConnectionPhase.Connecting
        finishNearbyDiscovery()
        acquireLowLatencyWifiLock()
        connectionDebugLog.apply {
            record("开始连接 mode=${entry.connectionMode.wireName} passwordProvided=${entry.savedPin.isNotEmpty()} " +
                "directOnly=${_directOnlyNoRelay.value} ${networkSummary()}")
        }
        val options = if (source == "scan" && entry.isLanPairing) entry.connectionOptions().toString() else connectionOptions(entry)
        val shouldUseCloudSession = cloudAccount.state.value.isLoggedIn &&
            (entry.connectionMode == ConnectionMode.DINGPIN || entry.savedPin.isBlank())
        if (shouldUseCloudSession) {
            val allowRelay = entry.connectionMode == ConnectionMode.DINGPIN &&
                !entry.isLanPairing &&
                !_directOnlyNoRelay.value
            viewModelScope.launch {
                pendingCloudBindJob?.join()
                pendingCloudBindJob = null
                if (_pendingScanBindConflict.value != null) {
                    _connectionProgress.value = null
                    _connectionPhase.value = ConnectionPhase.Idle
                    releaseLowLatencyWifiLockIfIdle()
                    return@launch
                }
                val cloudAuth = cloudAccount.prepareCloudSessionForConnect(
                    targetEndpointOrCode = entry.target,
                    remoteDeviceId = entry.remoteDeviceId,
                    allowRelay = allowRelay,
                    cloudHostId = entry.cloudHostId,
                    endpointId = entry.endpointId
                )
                lastCloudConnectFailure = cloudAuth.failure
                if (cloudAuth.failure != CloudConnectFailure.NONE) {
                    connectionDebugLog.record(
                        "云端会话准备未完成 failure=${cloudAuth.failure.name} detail=${ConnectionDebugLog.redact(cloudAuth.failureDetail, "", "")}"
                    )
                }
                val effectivePin = entry.savedPin.ifBlank { cloudAuth.grantToken }
                if (_connectionPhase.value is ConnectionPhase.Connecting && pendingConnection == entry) {
                    val rc = OpenUUNativeBridge.nativeConnectInMode(
                        runtimeHandle,
                        entry.connectionTarget,
                        entry.port,
                        effectivePin,
                        options
                    )
                    if (rc != 0) {
                        connectionDebugLog.record("传输组件未接受连接请求 rc=$rc")
                        _connectionPhase.value = ConnectionPhase.Error(L10n.t("pair.connection_failed"))
                        releaseLowLatencyWifiLockIfIdle()
                    }
                }
            }
        } else {
            val rc = OpenUUNativeBridge.nativeConnectInMode(
                runtimeHandle,
                entry.connectionTarget,
                entry.port,
                entry.savedPin,
                options
            )
            if (rc != 0) {
                connectionDebugLog.record("传输组件未接受连接请求 rc=$rc")
                _connectionPhase.value = ConnectionPhase.Error(L10n.t("pair.connection_failed"))
                releaseLowLatencyWifiLockIfIdle()
            }
        }
    }

    private fun connectionOptions(entry: DeviceBookEntry): String {
        val options = entry.connectionOptions()
        if (entry.connectionMode == ConnectionMode.DINGPIN && !entry.connectionTarget.startsWith("openuu://")) {
            val peer = findMatchingLanPeer(
                _discoveredPeers.value,
                entry.connectionTarget,
                entry.remoteDeviceId,
                entry.endpointId
            )
            val address = peer?.addresses?.firstOrNull { !looksLikeTailscaleAddress(it) }
            if (peer != null && address != null) {
                options.put("lan_address", address)
                options.put("lan_port", peer.port)
                options.put("lan_discovered", true)
            }
        }
        return options.toString()
    }

    fun deleteDeviceBookEntry(id: String) {
        if (_connectionPhase.value.isConnected || _connectionPhase.value.isConnecting) return
        val entry = _deviceBook.value.firstOrNull { it.id == id } ?: return
        val peerId = entry.remoteDeviceId.ifBlank {
            _identitySnapshot.value.trustedPeers.firstOrNull { peer ->
                (entry.deviceCode.length == 9 && peer.deviceCode == entry.deviceCode) ||
                    (entry.target.isNotBlank() && peer.lastTicket == entry.target)
            }?.deviceId.orEmpty()
        }
        if (runtimeHandle != 0L && peerId.isNotBlank() &&
            OpenUUNativeBridge.nativeRemoveTrustedPeer(runtimeHandle, peerId) < 0
        ) {
            showToast(L10n.t("lobby.remove_failed"))
            return
        }
        _deviceBook.value = deviceBookRepo.delete(id)
        otherUnread.remove(id)
        _probeResults.value = _probeResults.value - id
        if (_connectionSource.value == id) {
            _connectionSource.value = ""
            pendingConnection = null
            _showsPairingPinPrompt.value = false
            _connectionPhase.value = ConnectionPhase.Idle
        }
        prefs.edit().apply {
            if (prefs.getString(KEY_LAST_DEVICE, "") == id) remove(KEY_LAST_DEVICE)
            if (entry.target.isNotBlank() && DeviceBookRepository.sanitizeTargetForUse(_savedTargetInput.value) == entry.target) {
                remove(KEY_LAST_TARGET)
                remove(KEY_LAST_PIN)
                _savedTargetInput.value = ""
                _savedPinInput.value = ""
            }
        }.apply()
    }

    fun toggleFavoriteDevice(id: String) {
        _deviceBook.value = deviceBookRepo.toggleFavorite(id)
    }

    fun dismissPairingPinPrompt() {
        _showsPairingPinPrompt.value = false
    }

    fun retryPairing(pin: String) {
        if (pin.isBlank()) return
        val entry = pendingConnection ?: return
        beginConnection(entry.copy(savedPin = pin.trim()), _connectionSource.value)
    }

    fun dismissRelayProPrompt() {
        _relayProPrompt.value = null
        if (!_connectionPhase.value.isConnecting) {
            _connectionProgress.value = null
        }
    }

    fun unbindCloudHost(hostId: String, localEntryId: String? = null) {
        if (hostId.isBlank()) return
        viewModelScope.launch {
            val ok = cloudAccount.unbindHost(hostId)
            if (ok) {
                if (!localEntryId.isNullOrBlank()) {
                    deleteDeviceBookEntry(localEntryId)
                }
                showToast(L10n.t("hosts.unbind_btn") + " ✓")
            } else {
                showToast(cloudAccount.state.value.errorMessage ?: L10n.t("lobby.remove_failed"))
            }
        }
    }

    fun activateCloudHost(hostId: String) {
        if (hostId.isBlank()) return
        viewModelScope.launch {
            val ok = cloudAccount.activateHost(hostId)
            if (ok) {
                showToast(L10n.t("hosts.activate_btn") + " ✓")
            } else {
                showToast(cloudAccount.state.value.errorMessage ?: L10n.t("pair.connection_failed"))
            }
        }
    }

    fun disconnect() {
        backgroundReleaseJob?.cancel()
        backgroundReleaseJob = null
        pausedRemoteTargetForBackground = null
        val wasConnected = _connectionPhase.value.isConnected
        if (_connectionPhase.value.isConnecting) connectionDebugLog.record("取消连接")
        dismissPairingPinPrompt()
        lastCloudConnectFailure = CloudConnectFailure.NONE
        _connectionProgress.value = null
        _relayProPrompt.value = null
        pendingConnection = null
        userManuallyDisconnected = true
        didTriggerAutoReconnect = true
        clearHostSessionState()
        if (wasConnected) _connectionSource.value = ""
        _connectionPhase.value = ConnectionPhase.Idle
        releaseLowLatencyWifiLockIfIdle()
        if (runtimeHandle != 0L) OpenUUNativeBridge.nativeDisconnect(runtimeHandle)
        cloudAccount.stopProRelayLease()
        if (wasConnected) refreshDiscoveryAndProbes()
    }

    private fun clearHostSessionState() {
        if (_connectionPhase.value.isConnected) {
            val id = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
            if (id.isNotEmpty()) otherUnread[id] = _watchedPins.value.sumOf { it.unreadAlertCount }
        }
        pendingWatchTarget = null
        pendingDeepLinkPinId = null
        _selectedEntryId.value = null
        resetRemoteSessionState()
        _hostName.value = ""
        _linkQuality.value = ControlEvent.LinkQuality("p2p", 0, "")
        _allowControl.value = true
        _lastWatchSync.value = 0L
        awaitingAlerts.clear()
        _inAppWatchAlert.value = null
        _remoteApps.value = emptyList()
        _selectedPinId.value = null
        _watchedPins.value = emptyList()
        _follows.value = null
        _watchRules.value = emptyMap()
        workspaceDrafts.clear()
        workspaceSkills.clear()
        _pinThumbnails.value = emptyMap()
        clearWindowPreviews()
        _agentHookSessions.value = emptyList()
        _privacyCurtainEnabled.value = false
        _privacyLockOnExit.value = false
        _privacyStatusMessage.value = ""
        _hostScreenLocked.value = false
        _keepAwakeActive.value = false
        _candidateWindows.value = emptyList()
        _isLoadingCandidates.value = false
        _inAppWatchAlert.value = null
        _remoteBanner.value = null
    }

    private fun resetRemoteSessionState() {
        pausedRemoteTargetForBackground = null
        backgroundReleaseJob?.cancel()
        closeRefresh?.cancel()
        _inRemoteWorkspace.value = false
        clearPendingWindowSelection()
        resetRemoteWindowState()
    }

    private fun clearPendingWindowSelection() {
        openGeneration++
        pendingWindowTimeout?.cancel()
        pendingWindowTimeout = null
        pendingWindowTarget = null
        _pendingRemoteTitle.value = null
        _pendingRemotePinId.value = null
    }

    private fun resetRemoteWindowState() {
        setRemoteFocus(0)
        knownNormalWindowIds = emptySet()
        previousWindowId = 0
        _newWindowBanner.value = null
        dragTargetWindowId = 0
        dragTargetRelX = 0f
        dragTargetRelY = 0f
        popoverWindowIds.clear()
        _windowTopology.value = emptyList()
        popoverDecoders.values.forEach { it.release() }
        popoverDecoders.clear()
        _popoverReadyIds.value = emptySet()
        _touchFeedback.value = null
    }

    private fun awaitRemoteWindow(target: RemoteWindowTarget, title: String?, pinId: String? = null) {
        sendCurrentStreamQuality()
        clearPendingWindowSelection()
        resetRemoteWindowState()
        val generation = openGeneration
        openStartedMs = android.os.SystemClock.elapsedRealtime()
        _videoStage.value = "ws.video_waiting"
        pendingWindowTarget = target
        _pendingRemoteTitle.value = title
        _activeSplitFocus.value = DingPinSplitFocus.RIGHT_CHAT
        _pendingRemotePinId.value = pinId
        _activeAdaptState.value = DingPinAdaptState(
            pinId = pinId,
            bundleId = target.bundleId,
            useVirtualDisplay = target.windowId != OpenUUConstants.FULL_DESKTOP_WINDOW_ID && wantsDedicatedDisplay
        )
        _inRemoteWorkspace.value = true
        pendingWindowTimeout = viewModelScope.launch {
            fun waiting() = generation == openGeneration && pendingWindowTarget == target &&
                _inRemoteWorkspace.value && _connectionPhase.value.isConnected && runtimeHandle != 0L
            delay(2_000L)
            if (!waiting()) return@launch
            val revision = catalogRevision
            requestHostAppLibrary(includeInstalled = false)
            // Zero asks the host to republish its topology, even without an active decoder.
            OpenUUNativeBridge.nativeRequestKeyframe(runtimeHandle, 0)
            delay(3_000L)
            if (!waiting()) return@launch
            if (pinId == null && (target.isDesktop || catalogRevision != revision) && target.stillListed(_remoteApps.value)) {
                val exact = if (target.windowId != 0) target.windowId else _remoteApps.value
                    .firstOrNull { it.bundleId.equals(target.bundleId, true) }?.windows?.singleOrNull()?.windowId
                if (exact != null && exact != 0) {
                    OpenUUNativeBridge.nativeStartRemoteSession(runtimeHandle, target.bundleId, exact)
                }
            }
            delay(5_000L)
            if (waiting()) startupFailed("ws.window_timeout")
        }
    }

    private fun currentRemoteTarget(): RemoteWindowTarget {
        pendingWindowTarget?.let { return it }
        val id = activeWindowIdAtomic
        if (id == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) return RemoteWindowTarget(OpenUUConstants.FULL_DESKTOP_BUNDLE_ID, id)
        val bundle = _windowTopology.value.firstOrNull { it.windowId == id }?.bundleId.orEmpty()
            .ifBlank { _activeAdaptState.value.bundleId }
        return RemoteWindowTarget(bundle, id)
    }

    private fun startupFailed(stage: String) {
        pendingWindowTimeout?.cancel()
        startupRetry?.cancel()
        layoutWait?.cancel()
        _videoStage.value = stage
        android.util.Log.w("TallyRemote", "startup failed stage=$stage win=${currentRemoteTarget().windowId}")
    }

    private fun reopenTarget(target: RemoteWindowTarget) {
        if (target.isDesktop) {
            openFullDesktopFallback()
            return
        }
        if (target.bundleId.isBlank() || target.bundleId == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID) {
            exitRemoteToMonitor()
            return
        }
        val app = _remoteApps.value.firstOrNull { it.bundleId.equals(target.bundleId, true) }
        if (app == null && !target.canResume()) {
            exitRemoteToMonitor()
            return
        }
        openHostApp(app ?: RemoteAppSummary(target.bundleId, target.bundleId), target.windowId)
    }

    fun retryRemoteWindow() {
        if (!_inRemoteWorkspace.value || !_videoStage.value.isRemoteStartupError ||
            !_connectionPhase.value.isConnected || runtimeHandle == 0L) return
        val pin = _pendingRemotePinId.value
        val target = currentRemoteTarget()
        OpenUUNativeBridge.nativeStopRemoteSession(runtimeHandle, 0)
        if (pin != null) openWatchedPinRemoteById(pin) else reopenTarget(target)
    }

    private fun selectPendingRemoteWindow() {
        val target = pendingWindowTarget ?: return
        val window = target.findIn(_windowTopology.value, _remoteApps.value) ?: return
        knownNormalWindowIds = _windowTopology.value.filter { it.kind != 2 }.map { it.windowId }.toSet()
        setRemoteFocus(window.windowId)
        clearPendingWindowSelection()
        requestKeyframeForWindow(window.windowId)
    }

    private fun showRemoteWindowUnavailable() {
        exitRemoteToMonitor()
        showToast(L10n.t("remote.window_unavailable"))
    }

    // --- Navigation & UI Toggles ---
    fun cycleThemeMode() {
        val next = _themeMode.value.next()
        setThemeMode(next)
        val label = when (next) {
            DingPinThemeMode.AUTO -> L10n.t("theme.system")
            DingPinThemeMode.LIGHT -> L10n.t("theme.light")
            DingPinThemeMode.DARK -> L10n.t("theme.dark")
        }
        showToast("${L10n.t("theme.title")}: $label")
    }

    fun setThemeMode(mode: DingPinThemeMode) {
        _themeMode.value = mode
        val prefVal = when (mode) {
            DingPinThemeMode.LIGHT -> "light"
            DingPinThemeMode.DARK -> "dark"
            DingPinThemeMode.AUTO -> "auto"
        }
        prefs.edit().putString(KEY_THEME_MODE, prefVal).apply()
    }

    fun setAppLanguage(language: AppLanguage) {
        _appLanguage.value = language
        L10n.setLanguage(language)
        prefs.edit().putString(KEY_APP_LANGUAGE, language.code).apply()
    }

    fun setRemoteBezelMode(mode: RemoteBezelMode) {
        _remoteBezelMode.value = mode
        prefs.edit().putString(KEY_REMOTE_BEZEL_MODE, mode.prefKey).apply()
    }

    fun toggleRemoteBezelMode() {
        val next = if (_remoteBezelMode.value == RemoteBezelMode.HANDHELD_BEZEL) {
            RemoteBezelMode.FRAMELESS
        } else {
            RemoteBezelMode.HANDHELD_BEZEL
        }
        setRemoteBezelMode(next)
    }

    fun setFullDesktopViewMode(mode: FullDesktopViewMode) {
        _fullDesktopViewMode.value = mode
        prefs.edit().putString(KEY_FULL_DESKTOP_VIEW_MODE, mode.prefValue).apply()
    }

    fun setUpdateChannel(channel: String) {
        val normalized = AppUpdater.normalizeChannel(channel)
        if (_requiredUpdate.value != null || _updateChannel.value == normalized || updateIsBusy()) return
        _updateChannel.value = normalized
        prefs.edit().putString(KEY_UPDATE_CHANNEL, normalized).apply()
        pendingUpdate = null
        _updateUiState.value = UpdateUiState.Idle
    }

    fun checkForUpdates(onLaunch: Boolean = false) {
        if (BuildConfig.BUILD_TYPE == "diagnostics") {
            if (onLaunch) startupCheckComplete = true
            continueLaunchIfAllowed()
            return
        }
        if (updateIsBusy()) return
        _updateUiState.value = UpdateUiState.Checking
        val channel = _updateChannel.value
        updateCheckJob = viewModelScope.launch {
            val result = AppUpdater.checkForUpdates(appContext, channel, forceRefresh = !onLaunch)
            result.fold(
                onSuccess = { release ->
                    pendingUpdate = release
                    val required = release?.takeIf { it.minimumVersion != null }
                    _requiredUpdate.value = required
                    if (required != null) {
                        prefs.edit().putString(KEY_REQUIRED_UPDATE, AppUpdater.encodeRequiredRelease(required)).commit()
                        val wasUsable = _canUseApp.value
                        _canUseApp.value = false
                        if (wasUsable) disconnect()
                    } else {
                        prefs.edit().remove(KEY_REQUIRED_UPDATE).apply()
                    }
                    if (onLaunch) _launchUpdate.value = release?.takeIf { required == null }
                    _updateUiState.value = release?.let { UpdateUiState.Available(it) }
                        ?: UpdateUiState.UpToDate(AppUpdater.currentVersion())
                },
                onFailure = {
                    pendingUpdate = _requiredUpdate.value
                    _updateUiState.value = if (onLaunch && pendingUpdate == null) UpdateUiState.Idle
                        else UpdateUiState.Failed(L10n.t("update.check_unavailable"))
                }
            )
            if (onLaunch) startupCheckComplete = true
            continueLaunchIfAllowed()
        }
    }

    fun dismissLaunchUpdate() {
        _launchUpdate.value = null
        continueLaunchIfAllowed()
    }

    private fun continueLaunchIfAllowed() {
        if (!startupCheckComplete || _showLaunchIntro.value || _requiredUpdate.value != null ||
            _launchUpdate.value != null) return
        _canUseApp.value = true
        if (!didInitializeRuntime) {
            didInitializeRuntime = true
            initializeRuntime()
            registerNetworkObserver()
            registerClipboardObserver()
        }
        startSavedDeviceMonitor()
        val intent = pendingLaunchIntent
        pendingLaunchIntent = null
        if (intent != null) handleIncomingIntent(intent) else onAppResumed()
    }

    private fun updateIsBusy() = when (_updateUiState.value) {
        is UpdateUiState.Checking, is UpdateUiState.Downloading, is UpdateUiState.Verifying -> true
        else -> false
    }

    fun downloadAndInstallUpdate() {
        if (updateIsBusy()) return
        val ready = _updateUiState.value as? UpdateUiState.ReadyToInstall
        if (ready != null && ready.apkFile.isFile) {
            installDownloadedApk(ready.apkFile)
            return
        }
        val release = pendingUpdate ?: _requiredUpdate.value ?: return
        _updateUiState.value = UpdateUiState.Downloading(0)
        viewModelScope.launch {
            AppUpdater.downloadAndVerifyApk(
                context = appContext,
                release = release,
                onProgress = { pct -> _updateUiState.value = UpdateUiState.Downloading(pct) },
                onVerifying = { _updateUiState.value = UpdateUiState.Verifying }
            ).fold(
                onSuccess = { apkFile ->
                    _updateUiState.value = UpdateUiState.ReadyToInstall(apkFile, release)
                    installDownloadedApk(apkFile)
                },
                onFailure = { error ->
                    _updateUiState.value = UpdateUiState.Failed(error.message ?: L10n.t("update.check_unavailable"))
                }
            )
        }
    }

    fun installDownloadedApk(apkFile: File) {
        runCatching { AppUpdater.installApk(appContext, apkFile) }.onFailure {
            _updateUiState.value = UpdateUiState.Failed(L10n.t("update.install_failed"))
        }
    }

    fun setAutoReconnectLastMac(enabled: Boolean) {
        _autoReconnectLastMac.value = enabled
        prefs.edit().putBoolean(KEY_AUTO_RECONNECT, enabled).apply()
        if (!enabled) {
            didTriggerAutoReconnect = true
        }
    }

    fun dismissLaunchIntro() {
        _showLaunchIntro.value = false
        continueLaunchIfAllowed()
    }

    private val _selectedEntryId = MutableStateFlow<String?>(null)
    val selectedEntryId = _selectedEntryId.asStateFlow()

    fun markVisibleRead(pinId: String, botId: String?, entryIds: List<String>) {
        if (!_allowControl.value || entryIds.isEmpty() || _follows.value == null) return
        WorkspaceRead.batches(entryIds).forEach { batch ->
            val payload = JSONObject().put("pinId", pinId).put("botId", botId).put("entryIds", JSONArray(batch))
            sendDingPinExt("workspace_read_items", payload.toString())
        }
    }

    fun markPinAllRead(pinId: String) {
        if (!_allowControl.value || _follows.value == null) return
        val rule = _watchRules.value[pinId]
        val ids = (rule?.live?.bot?.pending.orEmpty().map { it.id } +
            rule?.timelineItems.orEmpty().filter { it.unread == true }.map { it.id }).distinct()
        markVisibleRead(pinId, rule?.live?.bot?.id, ids)
    }

    fun markEntryRead(pinId: String, entryId: String) {
        if (!_allowControl.value || _follows.value == null || entryId.isBlank()) return
        markVisibleRead(pinId, _watchRules.value[pinId]?.live?.bot?.id, listOf(entryId))
    }

    fun openPinDetail(pinId: String, tab: DingPinDetailTab = DingPinDetailTab.WATCH, entryId: String? = null) {
        _selectedEntryId.value = entryId
        if (entryId != null && _allowControl.value && _watchRules.value[pinId]?.live?.bot?.pending?.none { it.id == entryId } != false) {
            sendDingPinExt("workspace_read_item", JSONObject().put("pinId", pinId).put("entryId", entryId).toString())
        }
        _selectedPinId.value = pinId
        _detailTab.value = tab
    }

    fun closePinDetail() {
        _selectedEntryId.value = null
        _selectedPinId.value = null
    }

    fun setDetailTab(tab: DingPinDetailTab) {
        _detailTab.value = tab
    }

    fun setHomeTab(tab: DingPinHomeTab) {
        _homeTab.value = tab
    }

    fun setSearchQuery(query: String) {
        _searchQuery.value = query
    }

    fun exitRemoteToMonitor() {
        backgroundReleaseJob?.cancel()
        backgroundReleaseJob = null
        pausedRemoteTargetForBackground = null
        val wasRemote = _inRemoteWorkspace.value
        val wasDesktop = activeWindowIdAtomic == OpenUUConstants.FULL_DESKTOP_WINDOW_ID ||
            pendingWindowTarget?.windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID
        resetRemoteSessionState()
        if (wasDesktop) {
            _selectedPinId.value = null
        }
        if (runtimeHandle != 0L && wasRemote) {
            OpenUUNativeBridge.nativeStopRemoteSession(runtimeHandle, 0)
            requestHostAppLibrary()
        }
        requestDingPinSnapshot()
    }

    fun handleIncomingIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (!_canUseApp.value) {
            pendingLaunchIntent = intent
            return
        }
        val scheme = data.scheme?.lowercase() ?: return
        when (scheme) {
            "dingpin-uu", "openuu" -> connectWithScannedQr(data.toString())
            "tally", "dingpin" -> {
                when (data.host?.lowercase()) {
                    "connect", "pair" -> connectWithScannedQr(data.toString())
                    "alert" -> {
                        val deviceId = data.getQueryParameter("device").orEmpty()
                        val pinId = data.getQueryParameter("pin").orEmpty()
                        val alertId = data.getQueryParameter("entry").orEmpty()
                        if (deviceId.isNotBlank() && pinId.isNotBlank() && alertId.isNotBlank()) {
                            val device = _deviceBook.value.firstOrNull { it.id == deviceId }
                                ?: return showToast(L10n.t("remote.window_unavailable"))
                            pendingDeepLinkPinId = null
                            pendingWatchTarget = WatchTarget(deviceId, pinId, alertId)
                            if (_connectionPhase.value.isConnected) requestDingPinSnapshot()
                            else if (!_connectionPhase.value.isConnecting) connectToDeviceBookEntry(device)
                        } else {
                            handleRemoteOrAlertDeepLink(
                                pinId = pinId.ifBlank { data.getQueryParameter("pinId").orEmpty() },
                                code = data.getQueryParameter("code").orEmpty().filter { it.isDigit() }
                            )
                        }
                    }
                    "remote" -> {
                        handleRemoteOrAlertDeepLink(
                            pinId = data.getQueryParameter("pin").orEmpty(),
                            code = data.getQueryParameter("code").orEmpty().filter { it.isDigit() }
                        )
                    }
                }
            }
        }
    }

    private fun handleRemoteOrAlertDeepLink(pinId: String, code: String) {
        pendingWatchTarget = null
        if (_connectionPhase.value.isConnected) {
            val lastId = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
            val currentCode = _deviceBook.value.firstOrNull { it.id == lastId }?.deviceCode.orEmpty()
            if (code.isBlank() || currentCode == code) {
                if (pinId.isNotBlank()) openWatchedPinRemoteById(pinId)
                return
            }
            val switchTarget = _deviceBook.value.firstOrNull { it.deviceCode == code } ?: return
            pendingDeepLinkPinId = pinId.takeIf { it.isNotBlank() }
            connectToDeviceBookEntry(switchTarget)
            return
        }
        if (pinId.isNotBlank()) pendingDeepLinkPinId = pinId
        val matchedByCode = if (code.isNotBlank()) _deviceBook.value.firstOrNull { it.deviceCode == code } else null
        val lastID = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
        val targetDevice = matchedByCode ?: if (code.isBlank()) {
            _deviceBook.value.firstOrNull { it.id == lastID } ?: _deviceBook.value.maxByOrNull { it.lastConnectedMs }
        } else {
            null
        }
        if (targetDevice != null && _connectionPhase.value is ConnectionPhase.Idle) {
            connectToDeviceBookEntry(targetDevice)
        }
    }

    private fun resolveWatchNotification() {
        val target = pendingWatchTarget ?: return
        if (!_connectionPhase.value.isConnected) return
        pendingWatchTarget = null
        val item = _watchRules.value[target.pinId]?.timelineItems?.firstOrNull {
            it.id == target.alertId || it.id == "wa-${target.alertId}" || it.id == "wr-${target.alertId}"
        }
        if (prefs.getString(KEY_LAST_DEVICE, "") != target.deviceId || item == null ||
            _watchedPins.value.none { it.id == target.pinId }) {
            showToast(L10n.t("remote.window_unavailable"))
            return
        }
        if (_inRemoteWorkspace.value) exitRemoteToMonitor()
        openPinDetail(target.pinId, entryId = item.id)
    }

    // --- DingPin Extension Actions ---
    fun requestDingPinSnapshot() {
        sendDingPinExt("watch_request_snapshot", "{}")
    }

    fun dismissInAppWatchAlert() {
        _inAppWatchAlert.value = null
    }

    fun workspaceAction(kind: String, pinId: String) {
        if (_allowControl.value) sendDingPinExt(kind, JSONObject().put("pinId", pinId).toString())
    }

    fun follow(action: String, pinId: String? = null, botId: String? = null, keyword: String = "") {
        if (!_allowControl.value) return
        val bot = _watchRules.value[pinId]?.live?.bot
        when (action) {
            "start" -> if (_hostScreenLocked.value || bot?.quickStart.isNullOrBlank() || !bot?.id.isNullOrEmpty()) return
            "request" -> if (_hostScreenLocked.value || _follows.value.orEmpty().none { it.id == botId && it.canRequest }) return
            "unshare" -> if (bot?.canUnshare != true || bot.id != botId) return
            else -> return
        }
        val payload = JSONObject().put("actionKind", action).put("pinId", pinId).put("botId", botId).put("keyword", keyword.trim())
        sendDingPinExt("workspace_follow", payload.toString())
    }

    fun updateLiveTask(pinId: String, action: String, value: String = "", enabled: Boolean? = null, name: String? = null, keyword: String? = null) {
        if (!_allowControl.value || _watchRules.value[pinId]?.live == null) return
        val payload = JSONObject().put("pinId", pinId).put("actionKind", action).put("question", value)
        enabled?.let { payload.put("enabled", it) }
        name?.let { payload.put("newName", it) }
        keyword?.let { payload.put("keyword", it) }
        sendDingPinExt("workspace_task", payload.toString())
    }

    fun requestCandidateWindows() {
        _isLoadingCandidates.value = true
        sendDingPinExt("watch_list_candidates", "{}")
    }

    fun createSingleWindowPin(windowId: Long) {
        val payload = JSONObject().apply { put("windowId", windowId) }.toString()
        sendDingPinExt("watch_pin_window", payload)
    }

    fun closeRemotePin(pinId: String) {
        val payload = JSONObject().apply { put("pinId", pinId) }.toString()
        sendDingPinExt("watch_close_pin", payload)
        if (_selectedPinId.value == pinId) {
            _selectedPinId.value = null
        }
        showToast("已通知电脑停止监控")
    }

    fun togglePinWatch(pinId: String, enabled: Boolean? = null) {
        val payload = JSONObject().apply {
            put("pinId", pinId)
            if (enabled != null) put("enabled", enabled)
        }.toString()
        sendDingPinExt("watch_toggle", payload)
    }

    fun updatePinWatchRule(
        pinId: String,
        errorAnomalyEnabled: Boolean? = null,
        awaitingConfirmationEnabled: Boolean? = null,
        numericOrKeywordEnabled: Boolean? = null,
        keyword: String? = null,
        idleCompletionEnabled: Boolean? = null,
        aiVisionEnabled: Boolean? = null,
        aiPrompt: String? = null
    ) {
        val payload = JSONObject().apply {
            put("pinId", pinId)
            errorAnomalyEnabled?.let { put("errorAnomalyEnabled", it) }
            awaitingConfirmationEnabled?.let { put("awaitingConfirmationEnabled", it) }
            numericOrKeywordEnabled?.let { put("numericOrKeywordEnabled", it) }
            keyword?.let { put("keyword", it) }
            idleCompletionEnabled?.let { put("idleCompletionEnabled", it) }
            aiVisionEnabled?.let { put("aiVisionEnabled", it) }
            aiPrompt?.let { put("aiPrompt", it) }
        }.toString()
        sendDingPinExt("watch_update_rule", payload)
    }

    fun triggerManualAIWatchAnalysis(pinId: String) {
        val payload = JSONObject().apply { put("pinId", pinId) }.toString()
        sendDingPinExt("watch_ai_analyze_once", payload)
        showToast("已请求 Mac 执行一次 AI 识屏")
    }

    fun askWatchAgent(
        pinId: String,
        question: String,
        setAsGoal: Boolean = false,
        attachFrame: Boolean = true
    ) {
        val q = question.trim()
        if (q.isEmpty() || !_allowControl.value) return
        val payload = JSONObject().apply {
            put("pinId", pinId)
            put("question", q)
            put("setAsGoal", setAsGoal)
            put("attachFrame", attachFrame)
        }.toString()
        sendDingPinExt("watch_agent_ask", payload)
    }

    fun selectWatchSkill(pinId: String, skillId: String, saveAsAppDefault: Boolean = false) {
        val payload = JSONObject().apply {
            put("pinId", pinId)
            put("skillId", skillId)
            put("saveAsAppDefault", saveAsAppDefault)
        }.toString()
        sendDingPinExt("watch_skill_select", payload)
    }

    fun togglePrivacyCurtain(enabled: Boolean = !_privacyCurtainEnabled.value, lockOnExit: Boolean = _privacyLockOnExit.value) {
        val payload = JSONObject().apply {
            put("enabled", enabled)
            put("lockOnExit", lockOnExit)
        }.toString()
        sendDingPinExt("privacy_toggle", payload)
    }

    fun wakeHostDisplay() {
        sendDingPinExt("wake_display", "{}")
        showToast(L10n.t("home.wake_host"))
    }

    fun toggleHostKeepAwake(enabled: Boolean = !_keepAwakeActive.value) {
        val payload = JSONObject().apply {
            put("enabled", enabled)
        }.toString()
        _keepAwakeActive.value = enabled
        sendDingPinExt("keep_awake_toggle", payload)
        showToast(L10n.t(if (enabled) "home.keep_awake_title" else "common.close"))
    }

    fun setAutoImeOnInputTap(enabled: Boolean) {
        _autoImeOnInputTap.value = enabled
        prefs.edit().putBoolean(KEY_AUTO_IME_ON_TAP, enabled).apply()
    }

    fun toggleVirtualDisplayAdapt() {
        if (_supportsVirtualDisplay.value) setDisplayMode(if (wantsDedicatedDisplay) "fit" else "dedicated")
    }

    fun setDisplayMode(mode: String) {
        if (!_allowControl.value || !_connectionPhase.value.isConnected) return
        val dedicated = mode == "dedicated" && _supportsVirtualDisplay.value
        val fit = mode != "original"
        _virtualDisplayEnabled.value = dedicated
        _snugSpec.value = _snugSpec.value.copy(enabled = fit)
        prefs.edit().putBoolean(hostKey(KEY_USE_VIRTUAL_DISPLAY), dedicated)
            .putBoolean(hostKey(KEY_SNUG_ENABLED), fit).apply()
        if (_inRemoteWorkspace.value) {
            sendDisplayConfig(dedicated)
            syncSnugViewport(forceRestoreAll = !fit)
        }
    }

    fun requestRestoreAllHostWindows() {
        if (runtimeHandle == 0L) return
        sendDingPinExt("restore_all_windows", "{}")
        showToast(L10n.t("settings.restore_windows_sent"))
    }

    fun setSplitFocus(focus: DingPinSplitFocus) {
        _activeSplitFocus.value = focus
    }

    fun exitFullscreenForSnug() {
        val wid = activeWindowIdAtomic
        val payload = JSONObject().apply {
            if (wid != 0) put("windowId", wid)
        }.toString()
        sendDingPinExt("exit_fullscreen_for_snug", payload)
    }

    private var pendingVisit: WorkspaceRead? = null
    private val currentHostId get() = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()

    private fun validVisit(visit: WorkspaceRead, pin: String?, window: Int): Boolean {
        if (_watchedPins.value.none { it.id == visit.pin && it.windowId?.toInt() == window }) return false
        val rule = _watchRules.value[visit.pin] ?: return false
        val bot = rule.live?.bot?.takeIf { it.pending.any { item -> item.id == visit.event } }
        val unread = bot != null || rule.timelineItems.orEmpty().any { it.id == visit.event && it.unread == true }
        return visit.matches(currentHostId, pin, window,
            _connectionPhase.value.isConnected && _allowControl.value && !_hostScreenLocked.value, unread, bot?.id)
    }

    fun openWatchedPinRemote(pin: CompanionPinSummary, entryId: String? = null) {
        openWatchedPinRemoteById(pin.id, pin, entryId)
    }

    fun openWatchedPinRemoteById(pinId: String, summaryHint: CompanionPinSummary? = null, entryId: String? = null) {
        if (runtimeHandle == 0L) return
        val pin = summaryHint ?: _watchedPins.value.firstOrNull { it.id == pinId }
        _selectedPinId.value = pinId
        if (_inAppWatchAlert.value?.pinId == pinId) _inAppWatchAlert.value = null
        val target = RemoteWindowTarget(pin?.bundleID.orEmpty(), pin?.windowId?.toInt() ?: 0)
        val title = pin?.let { if (it.title.isNotBlank()) "${it.appName} - ${it.title}" else it.appName }
        awaitRemoteWindow(target, title, pinId)
        val bot = _watchRules.value[pinId]?.live?.bot
        if (entryId != null) {
            val botId = bot?.takeIf { it.pending.any { item -> item.id == entryId } }?.id
            pendingVisit = WorkspaceRead(currentHostId, pinId, target.windowId, botId, entryId)
                .takeIf { validVisit(it, pinId, target.windowId) }
        }
        val useVd = wantsDedicatedDisplay

        val payload = JSONObject().apply {
            put("pinId", pinId)
            put("useVirtualDisplay", useVd)
        }.toString()
        val rc = OpenUUNativeBridge.nativeSendDingPinExt(runtimeHandle, "start_watch_pin_remote", payload)
        if (rc != 0) {
            startupFailed("ws.remote_busy")
            return
        }
        if (target.windowId == 0 && _remoteApps.value.none { it.bundleId.equals(target.bundleId, ignoreCase = true) && it.windows.isNotEmpty() }) {
            OpenUUNativeBridge.nativeRequestAppListEx(runtimeHandle, false)
        }
    }

    fun openFullDesktopFallback() {
        if (runtimeHandle == 0L) return
        _selectedPinId.value = null
        _inAppWatchAlert.value = null
        awaitRemoteWindow(
            RemoteWindowTarget(OpenUUConstants.FULL_DESKTOP_BUNDLE_ID, OpenUUConstants.FULL_DESKTOP_WINDOW_ID),
            L10n.t("ws.full_desktop_title")
        )
        val rc = OpenUUNativeBridge.nativeStartRemoteSession(
            runtimeHandle,
            OpenUUConstants.FULL_DESKTOP_BUNDLE_ID,
            OpenUUConstants.FULL_DESKTOP_WINDOW_ID
        )
        if (rc != 0) {
            startupFailed("ws.remote_busy")
            return
        }
    }

    private fun beginVideoStartup(windowId: Int, stage: String = "ws.video_waiting") {
        startupRetry?.cancel()
        layoutWait?.cancel()
        synchronized(videoRouteLock) {
            decoderGeneration = mainVideoDecoder.resetStream()
            activeWindowIdAtomic = windowId
            _videoStage.value = stage
            _videoTelemetry.value = VideoTelemetry()
            _hostVideoStats.value = null
        }
        if (windowId == 0 || stage == "ws.video_failed") {
            pendingVisit = null
            return
        }
        val generation = decoderGeneration
        startupRetry = viewModelScope.launch {
            // Only probe early if the selected stream is completely silent. Keep the
            // existing 2s/5s recovery deadlines for packets already in the decoder.
            delay(650L)
            if (activeWindowIdAtomic == windowId && _videoStage.value in listOf("ws.video_waiting", "ws.video_in_transit")) {
                requestKeyframeForWindow(windowId)
            }
            for (wait in listOf(1350L, 3000L)) {
                delay(wait)
                if (activeWindowIdAtomic != windowId || _videoStage.value == "ws.video_ready") break
                if (_videoStage.value != "ws.video_recovering") requestKeyframeForWindow(windowId)
            }
            delay(5_000L)
            if (generation == decoderGeneration && activeWindowIdAtomic == windowId && _inRemoteWorkspace.value &&
                _videoStage.value != "ws.video_ready") startupFailed("ws.picture_timeout")
        }
    }

    private fun releaseRemoteDrag() {
        if (dragTargetWindowId != 0 && runtimeHandle != 0L && _connectionPhase.value.isConnected) {
            OpenUUNativeBridge.nativeSendMouseEvent(runtimeHandle, dragTargetWindowId, dragPoint.x, dragPoint.y, 2, dragButton, 1, _stickyModifiers.value)
        }
        if (dragTargetWindowId != 0) _stickyModifiers.value = 0
        dragTargetWindowId = 0
    }

    private fun setRemoteFocus(windowId: Int) {
        if (pendingVisit?.window != windowId) pendingVisit = null
        if (_activeWindowId.value == windowId) return
        releaseRemoteDrag()
        _touchFeedback.value = null
        _stickyModifiers.value = 0
        _rightClickArmed.value = false
        _touchMode.value = savedTouchMode(windowId)
        beginVideoStartup(windowId)
        _activeWindowId.value = windowId
        if (_connectionPhase.value.isConnected && runtimeHandle != 0L) {
            OpenUUNativeBridge.nativeSendDingPinExt(
                runtimeHandle, "mobile_focus_window",
                JSONObject().put("windowId", windowId.toUInt().toLong()).toString()
            )
            if (windowId != 0) syncMagneticSnapMode(_touchMode.value == TouchMode.DIRECT_TOUCH)
        }
    }

    // Enqueue on the same thread as start_session / mobile_viewport so they cannot overtake it.
    private fun sendDisplayConfig(dedicated: Boolean) {
        if (runtimeHandle == 0L) return
        OpenUUNativeBridge.nativeSendDingPinExt(
            runtimeHandle, "adapt_config", JSONObject().put("useVirtualDisplay", dedicated).toString()
        )
    }

    private fun sendDingPinExt(kind: String, payloadJson: String) {
        if (runtimeHandle == 0L) return
        viewModelScope.launch(Dispatchers.IO) {
            OpenUUNativeBridge.nativeSendDingPinExt(runtimeHandle, kind, payloadJson)
        }
    }

    fun requestAgentHooksFeed() {
        sendDingPinExt("request_agent_hooks_feed", "{}")
    }

    fun sendAgentVoiceReply(sessionId: String, agent: String, text: String, submit: Boolean = true) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        val payload = JSONObject()
            .put("session_id", sessionId)
            .put("agent", agent)
            .put("text", clean)
            .put("submit", submit)
            .put("source", "voice_draft")
            .toString()
        sendDingPinExt("agent_voice_reply", payload)
        showToast("已发送到电脑端 Agent")
    }

    fun openAgentSessionRemote(session: MobileAgentHookSession) {
        val needles = listOf(session.agent, session.displayAgentName, session.projectName)
            .map { it.lowercase() }
            .filter { it.isNotBlank() }
        val match = _remoteApps.value.firstOrNull { app ->
            val hay = "${app.name} ${app.bundleId}".lowercase()
            needles.any { hay.contains(it) }
        }
        if (match != null) {
            openHostApp(match)
        } else {
            openFullDesktopFallback()
        }
    }

    fun handleCloudLoginQrIfNeeded(rawText: String): Boolean {
        val trimmed = rawText.trim()
        val ticket = when {
            trimmed.startsWith("tally-login://", ignoreCase = true) ->
                trimmed.substringAfter("://").substringBefore('?').substringBefore('/').trim()
            trimmed.startsWith("tally://login", ignoreCase = true) ->
                runCatching { Uri.parse(trimmed).getQueryParameter("ticket").orEmpty().trim() }.getOrDefault("")
            else -> ""
        }
        if (ticket.isEmpty()) return false
        viewModelScope.launch {
            val ok = cloudAccount.confirmQrLogin(ticket)
            showToast(if (ok) "已授权电脑端登录" else (cloudAccount.state.value.errorMessage ?: "扫码登录授权失败"))
        }
        return true
    }

    // --- OpenUU Video / Window / Input Controls ---
    fun attachVideoSurface(surface: Surface) {
        mainVideoDecoder.attachSurface(surface)
    }

    fun detachVideoSurface(surface: Surface, onDetached: (() -> Unit)? = null) {
        mainVideoDecoder.detachSurface(surface, onDetached)
    }

    fun detachVideoSurfaceBlocking(surface: Surface) {
        mainVideoDecoder.detachSurfaceBlocking(surface)
    }

    fun getOrCreatePopoverDecoder(windowId: Int): VideoDecoderSurface {
        return popoverDecoders.getOrPut(windowId) {
            VideoDecoderSurface(
                isPopover = true,
                onTelemetry = {},
                onRequestKeyframe = { requestKeyframeForWindow(windowId) },
                onFirstFrameRendered = {
                    _popoverReadyIds.value = _popoverReadyIds.value + windowId
                }
            )
        }
    }

    fun currentLogicalSize(): Pair<Float, Float> {
        val activeId = _activeWindowId.value
        val item = _windowTopology.value.firstOrNull { it.windowId == activeId }
        if (item != null && item.width > 10f && item.height > 10f) {
            return item.width to item.height
        }
        val t = _videoTelemetry.value
        if (t.width > 10 && t.height > 10) {
            return t.width.toFloat() to t.height.toFloat()
        }
        return _viewportLogicalSize.value.width to _viewportLogicalSize.value.height
    }

    fun updateViewportLogicalSize(size: Size) {
        _viewportLogicalSize.value = size
    }

    fun activateWindow(windowId: Int) {
        if (windowId == 0) {
            exitRemoteToMonitor()
            return
        }
        if (windowId == activeWindowIdAtomic) return
        if (!_inRemoteWorkspace.value || pendingWindowTarget != null) return
        if (_windowTopology.value.none { it.windowId == windowId }) return
        setRemoteFocus(windowId)
        if (_newWindowBanner.value?.windowId != windowId) {
            _newWindowBanner.value = null
        }
        dragTargetWindowId = 0
        dragTargetRelX = 0f
        dragTargetRelY = 0f
        requestKeyframeForWindow(windowId)
    }

    fun dismissNewWindowBanner() {
        _newWindowBanner.value = null
    }

    fun returnToPreviousWindow() {
        val target = _newWindowBanner.value?.previousWindowId?.takeIf { it != 0 }
            ?: previousWindowId.takeIf { it != 0 }
        _newWindowBanner.value = null
        if (target != null && _windowTopology.value.any { it.kind != 2 && it.windowId == target }) {
            activateWindow(target)
        }
    }

    fun cycleTopWindow(step: Int): Triple<WindowTopologyItem, Int, Int>? {
        val topWindows = _windowTopology.value.filter { it.kind != 2 }
        val result = MultiWindowNavigator.nextCycledWindow(topWindows, activeWindowIdAtomic, step)
            ?: return null
        _newWindowBanner.value = null
        activateWindow(result.first.windowId)
        return result
    }

    private var closeRefresh: Job? = null

    private var previewRequest: String? = null
    private val _windowPreviews = MutableStateFlow<Map<AppWindowBrief, String>>(emptyMap())
    val windowPreviews = _windowPreviews.asStateFlow()

    fun clearWindowPreviews() {
        previewRequest = null
        _windowPreviews.value = emptyMap()
    }

    fun requestWindowPreviews(app: RemoteAppSummary, windows: List<AppWindowBrief>) {
        clearWindowPreviews()
        if (!_allowControl.value || !_inRemoteWorkspace.value || !app.bundleId.equals(_activeAdaptState.value.bundleId, true)) return
        val targets = windows.filter { it.ownerPid > 0 && !it.isMinimized }.take(12)
        if (targets.isEmpty()) return
        previewRequest = UUID.randomUUID().toString()
        sendDingPinExt("workspace_previews", JSONObject().apply {
            put("requestId", previewRequest)
            put("bundleId", app.bundleId)
            put("previewTargets", JSONArray(targets.map { JSONObject().put("pid", it.ownerPid)
                .put("windowId", it.windowId.toUInt().toLong()) }))
        }.toString())
    }

    fun requestWindowClose(window: AppWindowBrief) {
        if (!_allowControl.value || !_inRemoteWorkspace.value || pendingWindowTarget != null || window.ownerPid <= 0) return
        val app = _remoteApps.value.firstOrNull { it.bundleId.equals(_activeAdaptState.value.bundleId, true) } ?: return
        if (window !in app.windows || _windowTopology.value.any { it.windowId == window.windowId && it.kind == 2 }) return
        // Keep the stream and window list intact while the host handles any save prompt.
        sendDingPinExt("workspace_close_window", JSONObject().apply {
            put("action", 2)
            put("bundleId", app.bundleId)
            put("pid", window.ownerPid)
            put("windowId", window.windowId.toUInt().toLong())
        }.toString())
        closeRefresh?.cancel()
        closeRefresh = viewModelScope.launch {
            delay(900L)
            requestHostAppLibrary(includeInstalled = false)
            delay(2000L)
            if (_inRemoteWorkspace.value && _activeAdaptState.value.bundleId.equals(app.bundleId, true) &&
                _remoteApps.value.any { it.bundleId == app.bundleId && it.windows.any { w -> w.windowId == window.windowId } }) {
                showToast(L10n.t("workspace.still_open"))
            }
        }
    }

    fun requestKeyframe() {
        val win = _activeWindowId.value
        if (win != 0) requestKeyframeForWindow(win)
    }

    private fun requestKeyframeForWindow(windowId: Int) {
        if (runtimeHandle != 0L && windowId != 0) {
            OpenUUNativeBridge.nativeRequestKeyframe(runtimeHandle, windowId)
        }
    }

    fun resizeActiveWindowToViewport() {
        val win = _activeWindowId.value
        if (runtimeHandle == 0L || win == 0) return
        val sz = _viewportLogicalSize.value
        OpenUUNativeBridge.nativeSendResizeWindow(runtimeHandle, win, sz.width, sz.height)
    }

    fun clearTouchFeedback() {
        _touchFeedback.value = null
    }

    fun syncMagneticSnapMode(enabled: Boolean) {
        val isDesktop = _activeWindowId.value == OpenUUConstants.FULL_DESKTOP_WINDOW_ID ||
            _activeAdaptState.value.bundleId == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID
        val payload = JSONObject().apply {
            put("magneticSnapEnabled", enabled && !isDesktop)
        }.toString()
        sendDingPinExt("touch_native_config", payload)
    }

    fun toggleMobileStageFit(
        enabled: Boolean = !_activeAdaptState.value.mobileStageFitActive,
        width: Int = 430,
        height: Int = 840
    ) {
        val winId = _activeWindowId.value
        val payload = JSONObject().apply {
            put("enabled", enabled)
            if (winId > 0) put("windowId", winId)
            put("targetWidth", width)
            put("targetHeight", height)
        }.toString()
        sendDingPinExt("mobile_stage_fit", payload)
        _activeAdaptState.value = _activeAdaptState.value.copy(mobileStageFitActive = enabled)
        showToast(if (enabled) "已开启 430px 手机画布贴合" else "已还原 Mac 窗口原始尺寸")
    }

    private fun touchModeKey(windowId: Int) =
        if (windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) KEY_DESKTOP_TOUCH_MODE else KEY_WINDOW_TOUCH_MODE

    private fun savedTouchMode(windowId: Int): TouchMode {
        val fallback = if (windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) "trackpad" else "direct"
        return if (prefs.getString(touchModeKey(windowId), fallback) == "trackpad") TouchMode.TRACKPAD else TouchMode.DIRECT_TOUCH
    }

    fun setTouchMode(mode: TouchMode) {
        _touchMode.value = mode
        if (mode == TouchMode.TRACKPAD) _rightClickArmed.value = false
        prefs.edit().putString(touchModeKey(_activeWindowId.value), if (mode == TouchMode.TRACKPAD) "trackpad" else "direct").apply()
        syncMagneticSnapMode(mode == TouchMode.DIRECT_TOUCH)
    }

    fun toggleTouchMode() {
        setTouchMode(if (_touchMode.value == TouchMode.DIRECT_TOUCH) TouchMode.TRACKPAD else TouchMode.DIRECT_TOUCH)
    }

    fun triggerOrArmRightClick() {
        if (!_allowControl.value) {
            showToast(L10n.t("ws.adapt_readonly"))
            return
        }
        if (_touchMode.value == TouchMode.TRACKPAD) {
            val pos = _cursorPos.value
            dispatchRightClickNormalized(pos.x, pos.y)
        } else {
            _rightClickArmed.value = !_rightClickArmed.value
        }
    }

    fun dispatchRightClickNormalized(nx: Float, ny: Float) {
        _rightClickArmed.value = false
        sendMouseNormalized(nx, ny, eventType = 0, button = 1, clickCount = 0, hitTestPopover = true)
        sendMouseNormalized(nx, ny, eventType = 1, button = 1, clickCount = 1, hitTestPopover = true)
        sendMouseNormalized(nx, ny, eventType = 2, button = 1, clickCount = 1)
    }

    fun requestHostAppLibrary(includeInstalled: Boolean = true) {
        if (runtimeHandle == 0L) return
        val rc = runCatching {
            OpenUUNativeBridge.nativeRequestAppListEx(runtimeHandle, includeInstalled)
        }.getOrElse { -1 }
        if (rc != 0) {
            runCatching { OpenUUNativeBridge.nativeRequestAppList(runtimeHandle) }
        }
    }

    fun performAppAction(action: Int, bundleId: String, pid: Int = 0, windowId: Int = 0) {
        if (runtimeHandle == 0L) return
        if (!_allowControl.value) {
            showToast(L10n.t("ws.adapt_readonly"))
            return
        }
        val rc = runCatching {
            OpenUUNativeBridge.nativeSendAppAction(runtimeHandle, action, bundleId, pid, windowId)
        }.getOrElse { -1 }
        if (rc != 0) {
            sendDingPinExt("app_library_action", JSONObject().apply {
                put("action", action)
                put("bundleId", bundleId)
                put("pid", pid)
                put("windowId", windowId)
            }.toString())
        }
        if (action != 0) {
            viewModelScope.launch {
                delay(350L)
                requestHostAppLibrary(includeInstalled = true)
            }
        }
    }

    private fun lastWindowKey(bundle: String) = "tally.lastWindow.${prefs.getString(KEY_LAST_DEVICE, "")}.${bundle.lowercase()}"

    fun preferredWindow(app: RemoteAppSummary): Int = app.preferredWindow(
        prefs.getInt(lastWindowKey(app.bundleId), 0),
        _watchedPins.value.filter { it.bundleID.equals(app.bundleId, true) }.mapNotNull { it.windowId?.toInt() }
    )

    fun switchAppWindow(id: Int) {
        if (id == activeWindowIdAtomic || !_inRemoteWorkspace.value || pendingWindowTarget != null) return
        val bundle = _activeAdaptState.value.bundleId
        val app = _remoteApps.value.firstOrNull { it.bundleId.equals(bundle, true) } ?: return
        if (_windowTopology.value.any { it.windowId == id && it.kind != 2 && it.bundleId.equals(bundle, true) }) {
            previousWindowId = activeWindowIdAtomic
            activateWindow(id)
        } else if (app.windows.any { it.windowId == id }) {
            val previous = activeWindowIdAtomic
            openHostApp(app, id)
            previousWindowId = previous
        }
    }

    fun openHostApp(app: RemoteAppSummary, windowId: Int = preferredWindow(app)) {
        if (runtimeHandle == 0L) return
        val matched = _watchedPins.value.firstOrNull {
            windowId != 0 && it.bundleID.equals(app.bundleId, true) && it.windowId?.toInt() == windowId
        }
        if (matched != null) {
            openWatchedPinRemote(matched)
            return
        }
        if (!_allowControl.value && (app.isInstalledOnly || windowId == 0)) return
        _selectedPinId.value = null
        awaitRemoteWindow(RemoteWindowTarget(app.bundleId, windowId), app.name)
        if (app.isInstalledOnly || windowId == 0) {
            performAppAction(action = 0, bundleId = app.bundleId, pid = app.pid.toInt(), windowId = windowId)
        }
        if (_allowControl.value && _supportsVirtualDisplay.value) {
            sendDisplayConfig(wantsDedicatedDisplay)
        }
        if (OpenUUNativeBridge.nativeStartRemoteSession(runtimeHandle, app.bundleId, windowId) != 0) {
            startupFailed("ws.remote_busy")
            return
        }
    }

    fun toggleVideoFitMode() {
        val next = if (_videoFitMode.value == VideoFitMode.FIT) VideoFitMode.FILL else VideoFitMode.FIT
        _videoFitMode.value = next
        prefs.edit().putString(KEY_VIDEO_FIT, if (next == VideoFitMode.FILL) "fill" else "fit").apply()
    }

    fun selectQuality(preset: StreamQualityPreset) {
        _streamQualityPreset.value = preset
        prefs.edit().putString(KEY_QUALITY_PRESET, preset.prefValue).apply()
        sendCurrentStreamQuality()
    }

    fun setHighRefreshEnabled(enabled: Boolean) {
        if (_highRefreshEnabled.value == enabled) return
        _highRefreshEnabled.value = enabled
        prefs.edit().putBoolean(KEY_HIGH_REFRESH, enabled).apply()
        sendCurrentStreamQuality()
    }

    private val displayFps by lazy {
        val display = appContext.getSystemService(android.hardware.display.DisplayManager::class.java)
            ?.getDisplay(android.view.Display.DEFAULT_DISPLAY)
        val max = display?.supportedModes?.maxOfOrNull { it.refreshRate } ?: 60f
        when { max >= 119f -> 120; max >= 89f -> 90; else -> 60 }
    }

    private fun sendCurrentStreamQuality() {
        if (runtimeHandle == 0L) return
        val resolved = _streamQualityPreset.value.resolveForLink(
            _linkQuality.value,
            highRefreshEnabled = _highRefreshEnabled.value && displayFps > 60
        )
        val fps = resolved.maxFps.coerceAtMost(displayFps)
        mainVideoDecoder.setTargetFrameRate(fps)
        OpenUUNativeBridge.nativeSendStreamQuality(
            runtimeHandle,
            resolved.qualityMode,
            resolved.maxLongEdge,
            fps,
            resolved.maxBitrateKbps,
            resolved.preferHevc,
            hevcFailedThisSession || !hasHevcDecoder
        )
    }

    fun updateCursorPos(next: Offset) {
        _cursorPos.value = Offset(next.x.coerceIn(0f, 1f), next.y.coerceIn(0f, 1f))
    }

    fun sendMouseNormalized(
        nx: Float,
        ny: Float,
        eventType: Int,
        button: Int,
        clickCount: Int,
        hitTestPopover: Boolean = false
    ) {
        val winId = activeWindowIdAtomic
        if (!_allowControl.value || runtimeHandle == 0L || winId == 0) return
        val (parentW, parentH) = currentLogicalSize()
        val rawPx = nx * parentW
        val rawPy = ny * parentH
        val px = nx.coerceIn(0f, 1f) * parentW
        val py = ny.coerceIn(0f, 1f) * parentH
        val mods = _stickyModifiers.value

        if ((eventType == 3 || eventType == 2) && dragTargetWindowId != 0) {
            val targetId = dragTargetWindowId
            val (lx, ly) = if (targetId != winId) {
                (rawPx - dragTargetRelX) to (rawPy - dragTargetRelY)
            } else {
                px to py
            }
            dragPoint = Offset(lx, ly)
            if (eventType == 2) {
                dragTargetWindowId = 0
                dragTargetRelX = 0f
                dragTargetRelY = 0f
                if (mods != 0) _stickyModifiers.value = 0
            }
            OpenUUNativeBridge.nativeSendMouseEvent(
                runtimeHandle,
                targetId,
                lx,
                ly,
                eventType,
                button,
                clickCount,
                mods
            )
            return
        }

        // The canvas has already hit-tested the actual, clamped popover bounds.
        // Only a standalone right click needs a fallback without a canvas hit test.
        val hitPopover = if (!hitTestPopover) null else _windowTopology.value.asReversed().firstOrNull { pop ->
            pop.kind == 2 && pop.windowId in _popoverReadyIds.value &&
                pop.parentWindowId == winId &&
                pop.width > 1f &&
                pop.height > 1f &&
                rawPx >= pop.relX &&
                rawPx <= pop.relX + pop.width &&
                rawPy >= pop.relY &&
                rawPy <= pop.relY + pop.height
        }
        if (hitPopover != null) {
            val lx = rawPx - hitPopover.relX
            val ly = rawPy - hitPopover.relY
            if (eventType == 1) {
                dragTargetWindowId = hitPopover.windowId
                dragPoint = Offset(lx, ly)
                dragButton = button
                dragTargetRelX = hitPopover.relX
                dragTargetRelY = hitPopover.relY
            } else if (eventType == 2 && mods != 0) {
                _stickyModifiers.value = 0
            }
            OpenUUNativeBridge.nativeSendMouseEvent(
                runtimeHandle,
                hitPopover.windowId,
                lx,
                ly,
                eventType,
                button,
                clickCount,
                mods
            )
            return
        }

        if (eventType == 1) {
            dragTargetWindowId = winId
            dragPoint = Offset(px, py)
            dragButton = button
            dragTargetRelX = 0f
            dragTargetRelY = 0f
        } else if (eventType == 2 && mods != 0) {
            _stickyModifiers.value = 0
        }
        OpenUUNativeBridge.nativeSendMouseEvent(
            runtimeHandle,
            winId,
            px,
            py,
            eventType,
            button,
            clickCount,
            mods
        )
    }

    fun sendPopoverMouseDirect(
        popoverWindowId: Int,
        lx: Float,
        ly: Float,
        effectiveRelX: Float,
        effectiveRelY: Float,
        eventType: Int,
        button: Int,
        clickCount: Int
    ) {
        if (!_allowControl.value || runtimeHandle == 0L || popoverWindowId == 0) return
        val mods = _stickyModifiers.value
        if (eventType == 1) {
            dragTargetWindowId = popoverWindowId
            dragPoint = Offset(lx, ly)
            dragButton = button
            dragTargetRelX = effectiveRelX
            dragTargetRelY = effectiveRelY
        } else if (eventType == 2) {
            if (dragTargetWindowId == popoverWindowId) {
                dragTargetWindowId = 0
                dragTargetRelX = 0f
                dragTargetRelY = 0f
            }
            if (mods != 0) _stickyModifiers.value = 0
        }
        OpenUUNativeBridge.nativeSendMouseEvent(
            runtimeHandle,
            popoverWindowId,
            lx,
            ly,
            eventType,
            button,
            clickCount,
            mods
        )
    }

    fun sendScrollNormalized(
        nx: Float,
        ny: Float,
        dx: Float,
        dy: Float,
        isContinuous: Boolean = true
    ) {
        val winId = activeWindowIdAtomic
        if (!_allowControl.value || runtimeHandle == 0L || winId == 0) return
        val (parentW, parentH) = currentLogicalSize()
        val px = nx.coerceIn(0f, 1f) * parentW
        val py = ny.coerceIn(0f, 1f) * parentH
        val mods = _stickyModifiers.value

        OpenUUNativeBridge.nativeSendScrollEvent(
            runtimeHandle,
            winId,
            px,
            py,
            dx,
            dy,
            isContinuous,
            mods
        )
    }

    fun sendPopoverScrollDirect(
        popoverWindowId: Int,
        lx: Float,
        ly: Float,
        dx: Float,
        dy: Float,
        scrollPhase: Int = 0,
        momentumPhase: Int = 0,
        isContinuous: Boolean = true
    ) {
        if (!_allowControl.value || runtimeHandle == 0L || popoverWindowId == 0) return
        if (scrollPhase == 0 && momentumPhase == 0 && isContinuous) {
            OpenUUNativeBridge.nativeSendScrollEvent(
                runtimeHandle,
                popoverWindowId,
                lx,
                ly,
                dx,
                dy,
                isContinuous,
                _stickyModifiers.value
            )
        } else {
            OpenUUNativeBridge.nativeSendScrollEventPhased(
                runtimeHandle,
                popoverWindowId,
                lx,
                ly,
                dx,
                dy,
                isContinuous,
                _stickyModifiers.value,
                scrollPhase,
                momentumPhase
            )
        }
    }

    fun sendScrollNormalizedPhased(
        nx: Float,
        ny: Float,
        dx: Float,
        dy: Float,
        scrollPhase: Int,
        momentumPhase: Int,
        isContinuous: Boolean = true
    ) {
        val winId = activeWindowIdAtomic
        if (!_allowControl.value || runtimeHandle == 0L || winId == 0) return
        val (parentW, parentH) = currentLogicalSize()
        val px = nx.coerceIn(0f, 1f) * parentW
        val py = ny.coerceIn(0f, 1f) * parentH
        val mods = _stickyModifiers.value

        OpenUUNativeBridge.nativeSendScrollEventPhased(
            runtimeHandle,
            winId,
            px,
            py,
            dx,
            dy,
            isContinuous,
            mods,
            scrollPhase,
            momentumPhase
        )
    }

    fun isZoomableApp(bundleId: String): Boolean {
        if (_activeAdaptState.value.zoomSupported == true) return true
        val low = bundleId.lowercase()
        if (low.isBlank()) return false
        return listOf(
            "terminal", "iterm", "warp", "ghostty", "wezterm", "alacritty",
            "kitty", "vscode", "cursor", "windsurf", "trae", "antigravity",
            "xcode", "jetbrains", "zed", "obsidian",
            "chrome", "safari", "edgemac", "firefox", "brave", "browser",
            "notion", "feishu", "lark", "slack", "discord", "dingtalk", "xinwechat", "figma"
        ).any { it in low }
    }

    fun toggleSnugEnabled() {
        val next = !_snugSpec.value.enabled
        _snugSpec.value = _snugSpec.value.copy(enabled = next)
        prefs.edit().putBoolean(hostKey(KEY_SNUG_ENABLED), next).apply()
        syncSnugViewport(forceRestoreAll = !next)
    }

    fun setSnugDensity(preset: SnugDensityPreset) {
        val cur = _snugSpec.value
        val targetSteps = when (preset) {
            SnugDensityPreset.LARGE -> 3
            SnugDensityPreset.STANDARD -> 2
            SnugDensityPreset.COMPACT -> 0
        }
        val fontDelta = targetSteps - cur.fontZoomSteps
        _snugSpec.value = cur.copy(
            densityPreset = preset,
            densityPercent = preset.percent,
            fontZoomSteps = targetSteps,
            pendingFontZoomDelta = fontDelta
        )
        prefs.edit()
            .putString(KEY_SNUG_DENSITY, preset.name.lowercase())
            .putInt(KEY_SNUG_DENSITY_PCT, preset.percent)
            .putInt(KEY_SNUG_FONT_STEPS, targetSteps)
            .apply()
        if (_snugSpec.value.enabled) syncSnugViewport(explicitFontZoomDelta = fontDelta)
    }

    fun setSnugDensityPercent(percent: Int) {
        val clamped = percent.coerceIn(75, 150)
        val matchedPreset = when (clamped) {
            85 -> SnugDensityPreset.COMPACT
            100 -> SnugDensityPreset.STANDARD
            125 -> SnugDensityPreset.LARGE
            else -> _snugSpec.value.densityPreset
        }
        _snugSpec.value = _snugSpec.value.copy(densityPreset = matchedPreset, densityPercent = clamped)
        prefs.edit()
            .putInt(KEY_SNUG_DENSITY_PCT, clamped)
            .putString(KEY_SNUG_DENSITY, matchedPreset.name.lowercase())
            .apply()
        if (_snugSpec.value.enabled) syncSnugViewport()
    }

    fun stepSnugDensityPercent(delta: Int) {
        setSnugDensityPercent(_snugSpec.value.effectiveDensityPercent + delta)
    }

    fun toggleSnugFollowRotation() {
        val next = !_snugSpec.value.followRotation
        _snugSpec.value = _snugSpec.value.copy(followRotation = next)
        prefs.edit().putBoolean(KEY_SNUG_FOLLOW_ROTATION, next).apply()
        syncSnugViewport()
    }

    fun isSnugBundleExcluded(bundleId: String): Boolean {
        val low = bundleId.trim().lowercase()
        return low.isNotEmpty() && low in _snugSpec.value.excludedBundleIds
    }

    fun toggleSnugExcludedBundle(bundleId: String) {
        val low = bundleId.trim().lowercase()
        if (low.isEmpty()) return
        val next = _snugSpec.value.excludedBundleIds.toMutableSet()
        if (!next.add(low)) next.remove(low)
        _snugSpec.value = _snugSpec.value.copy(excludedBundleIds = next)
        prefs.edit().putStringSet(KEY_SNUG_EXCLUDED_BUNDLES, next).apply()
        syncSnugViewport()
    }

    fun setSnugDisconnectGrace(grace: SnugDisconnectGrace) {
        _snugSpec.value = _snugSpec.value.copy(disconnectGrace = grace)
        prefs.edit().putInt(KEY_SNUG_GRACE_SECS, grace.seconds).apply()
        if (_snugSpec.value.enabled) syncSnugViewport()
    }

    fun toggleSnugPreserveWidth() {
        val next = !_snugSpec.value.preserveWidthOnOverflow
        _snugSpec.value = _snugSpec.value.copy(preserveWidthOnOverflow = next)
        prefs.edit().putBoolean(KEY_SNUG_PRESERVE_WIDTH, next).apply()
        if (_snugSpec.value.enabled) syncSnugViewport()
    }

    fun stepSnugFontZoom(delta: Int) {
        if (delta == 0) return
        val cur = _snugSpec.value
        val nextSteps = (cur.fontZoomSteps + delta).coerceIn(-4, 8)
        _snugSpec.value = cur.copy(fontZoomSteps = nextSteps, pendingFontZoomDelta = delta)
        prefs.edit().putInt(KEY_SNUG_FONT_STEPS, nextSteps).apply()
        syncSnugViewport(explicitFontZoomDelta = delta)
    }

    fun restoreSnugWindowsNow() {
        _snugSpec.value = _snugSpec.value.copy(enabled = false)
        prefs.edit().putBoolean(hostKey(KEY_SNUG_ENABLED), false).apply()
        syncSnugViewport(forceRestoreAll = true)
    }

    fun syncSnugViewport(
        canvasWidthDp: Float = _snugSpec.value.canvasWidthDp,
        canvasHeightDp: Float = _snugSpec.value.canvasHeightDp,
        densityScale: Float = _snugSpec.value.densityScale,
        isTablet: Boolean = _snugSpec.value.isTablet,
        explicitFontZoomDelta: Int = 0,
        forceRestoreAll: Boolean = false
    ) {
        val updated = _snugSpec.value.copy(
            canvasWidthDp = canvasWidthDp,
            canvasHeightDp = canvasHeightDp,
            densityScale = densityScale,
            isTablet = isTablet,
            targetWindowId = activeWindowIdAtomic
        )
        _snugSpec.value = updated
        if (runtimeHandle == 0L || (!_connectionPhase.value.isConnected && !forceRestoreAll)) return
        if (canvasWidthDp < 180f || canvasHeightDp < 180f) {
            if (!forceRestoreAll) return
        }
        val activeBundle = _activeAdaptState.value.bundleId.lowercase()
        val isExcluded = activeBundle.isNotEmpty() && activeBundle in updated.excludedBundleIds
        val isLandscapePhone = !updated.isTablet && updated.canvasWidthDp > updated.canvasHeightDp && updated.canvasHeightDp > 0f
        val blockedByRotation = !updated.followRotation && isLandscapePhone
        val shouldEnable = updated.enabled && !forceRestoreAll && !isExcluded && !blockedByRotation

        OpenUUNativeBridge.nativeSendMobileViewport(
            runtimeHandle,
            shouldEnable,
            canvasWidthDp.coerceAtLeast(180f),
            canvasHeightDp.coerceAtLeast(180f),
            densityScale.coerceAtLeast(1f),
            updated.preferredBaseWidth,
            updated.deviceKind,
            activeWindowIdAtomic,
            explicitFontZoomDelta,
            true,
            updated.fontZoomSteps,
            if (updated.preserveWidthOnOverflow) 1 else 0,
            updated.deferRestoreUntilDisconnect,
            true,
            updated.disconnectGrace.seconds,
            forceRestoreAll
        )
    }

    fun cycleWatchedPin(stepDelta: Int) {
        val pins = _watchedPins.value
        if (pins.isEmpty()) {
            openFullDesktopFallback()
            return
        }
        val curPinId = _activeAdaptState.value.pinId
        val curIdx = pins.indexOfFirst { it.id == curPinId }
        val nextIdx = if (curIdx < 0) 0 else ((curIdx + stepDelta) % pins.size + pins.size) % pins.size
        openWatchedPinRemote(pins[nextIdx])
    }

    fun startLiveLinkDiagnosis() {
        if (runtimeHandle == 0L) return
        acquireLowLatencyWifiLock()
        _diagIsRunning.value = true
        _diagProgressText.value = L10n.t("diag.stage_handshake")
        val rc = OpenUUNativeBridge.nativeDiagnoseActiveSession(runtimeHandle)
        if (rc != 0) {
            _diagIsRunning.value = false
            _diagProgressText.value = ""
            releaseLowLatencyWifiLockIfIdle()
        }
    }

    fun startTargetLinkDiagnosis(target: String, pin: String, mode: ConnectionMode = ConnectionMode.DINGPIN) {
        if (runtimeHandle == 0L || target.isBlank()) return
        acquireLowLatencyWifiLock()
        connectionDebugLog.apply {
            diagnosticTarget = target.trim()
            diagnosticPin = pin.trim()
            record("开始链路检测 directOnly=${_directOnlyNoRelay.value} ${networkSummary()}")
        }
        _diagIsRunning.value = true
        _diagProgressText.value = L10n.t("diag.stage_handshake")
        val clean = DeviceBookRepository.sanitizeTargetForUse(target)
        val entry = (_deviceBook.value.firstOrNull { it.connectionMode == mode && it.connectionTarget == clean }
            ?: DeviceBookEntry(id = "", alias = "", target = clean, connectionMode = mode,
                tailscaleAddress = clean.takeIf { mode == ConnectionMode.TAILSCALE }.orEmpty()))
        val rc = OpenUUNativeBridge.nativeDiagnoseTargetInMode(runtimeHandle, clean, entry.port,
            pin.trim().ifBlank { entry.savedPin }, connectionOptions(entry))
        if (rc != 0) {
            diagnosticTarget = ""
            diagnosticPin = ""
            connectionDebugLog.record("传输组件未接受检测请求 rc=$rc")
            _diagIsRunning.value = false
            _diagProgressText.value = ""
            releaseLowLatencyWifiLockIfIdle()
        }
    }

    fun cancelLinkDiagnosis() {
        diagnosticTarget = ""
        diagnosticPin = ""
        if (runtimeHandle != 0L) {
            OpenUUNativeBridge.nativeCancelDiagnosis(runtimeHandle)
        }
        _diagIsRunning.value = false
        _diagProgressText.value = ""
        releaseLowLatencyWifiLockIfIdle()
    }

    fun toggleStickyModifier(modBit: Int) {
        _stickyModifiers.value = _stickyModifiers.value xor modBit
    }

    fun sendKeyTap(keyCode: Int, explicitModifiers: Int? = null, isRepeat: Boolean = false) {
        val win = _activeWindowId.value
        if (runtimeHandle == 0L || win == 0 || !_allowControl.value || pendingWindowTarget != null ||
            _videoStage.value != "ws.video_ready") return
        val mods = explicitModifiers ?: _stickyModifiers.value
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, win, keyCode, true, isRepeat, mods)
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, win, keyCode, false, false, mods)
        if (explicitModifiers == null && _stickyModifiers.value != 0) {
            _stickyModifiers.value = 0
        }
    }

    fun sendBackspace(isRepeat: Boolean) {
        sendKeyTap(MacKeyCodes.DELETE, explicitModifiers = null, isRepeat = isRepeat)
    }

    fun commitImeText(text: String) {
        val win = activeWindowIdAtomic
        if (runtimeHandle == 0L || win == 0 || text.isEmpty() || !_allowControl.value ||
            pendingWindowTarget != null || _videoStage.value != "ws.video_ready") return

        val activeMods = _stickyModifiers.value
        if (activeMods != 0 && text.length == 1) {
            val mapped = MacKeyCodes.asciiToKeyAndShift(text[0])
            if (mapped != null) {
                val (code, extraShift) = mapped
                sendKeyTap(code, activeMods or extraShift)
                _stickyModifiers.value = 0
                return
            }
        }
        if (text == " ") {
            sendKeyTap(MacKeyCodes.SPACE)
            return
        }

        val chunk = StringBuilder()
        fun flushChunk() {
            if (chunk.isNotEmpty()) {
                OpenUUNativeBridge.nativeSendTextCommit(runtimeHandle, win, chunk.toString())
                chunk.setLength(0)
            }
        }

        var i = 0
        while (i < text.length) {
            when (val ch = text[i]) {
                '\r' -> {
                    flushChunk()
                    if (i + 1 < text.length && text[i + 1] == '\n') i++
                    sendKeyTap(MacKeyCodes.RETURN)
                }
                '\n', '\u0003' -> {
                    flushChunk()
                    sendKeyTap(MacKeyCodes.RETURN)
                }
                '\t' -> {
                    flushChunk()
                    sendKeyTap(MacKeyCodes.TAB)
                }
                else -> chunk.append(ch)
            }
            i++
        }
        flushChunk()
    }

    fun sendQuickCommand(command: String, pressReturn: Boolean = true) {
        val win = activeWindowIdAtomic
        if (runtimeHandle == 0L || win == 0 || !_allowControl.value ||
            pendingWindowTarget != null || _videoStage.value != "ws.video_ready") return
        if (command.isNotEmpty()) {
            OpenUUNativeBridge.nativeSendTextCommit(runtimeHandle, win, command)
        }
        if (pressReturn) {
            sendKeyTap(MacKeyCodes.RETURN, explicitModifiers = 0)
        }
    }

    fun pushClipboardTextToHost() {
        if (runtimeHandle == 0L) return
        val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        val text = cm.primaryClip?.getItemAt(0)?.coerceToText(appContext)?.toString().orEmpty()
        if (text.isEmpty()) {
            showToast("手机剪贴板为空")
            return
        }
        val hash = sha256Hex(text.toByteArray(Charsets.UTF_8))
        lastSentClipHash = hash
        OpenUUNativeBridge.nativeSendClipboardText(runtimeHandle, hash, text)
        showToast(L10n.t("vm.clipboard_pushed"))
    }

    fun sendFileFromUri(uri: Uri) {
        if (runtimeHandle == 0L) return
        val win = _activeWindowId.value
        viewModelScope.launch(Dispatchers.IO) {
            val resolver = appContext.contentResolver
            val displayName = resolver.query(uri, null, null, null, null)?.use { cursor ->
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && cursor.moveToFirst()) cursor.getString(idx) else null
            } ?: "upload_${System.currentTimeMillis()}"

            val safeName = displayName.replace(Regex("[^A-Za-z0-9._\\-\\u4e00-\\u9fa5]"), "_")
            val tmpDir = File(appContext.cacheDir, "uploads").apply { mkdirs() }
            val outFile = File(tmpDir, safeName)
            val copied = runCatching {
                resolver.openInputStream(uri)?.use { input ->
                    outFile.outputStream().use { output -> input.copyTo(output) }
                    true
                } ?: false
            }.getOrDefault(false)

            if (!copied) {
                showToast("读取选中文件失败")
                return@launch
            }
            val pos = _cursorPos.value
            val (parentW, parentH) = currentLogicalSize()
            val rc = OpenUUNativeBridge.nativeSendFileBlob(
                runtimeHandle,
                win,
                pos.x * parentW,
                pos.y * parentH,
                UUID.randomUUID().toString(),
                safeName,
                outFile.absolutePath
            )
            withContext(Dispatchers.Main) {
                showToast(if (rc == 0) "已传输文件到 Mac: $safeName" else "文件传输失败 (code=$rc)")
            }
        }
    }

    // --- Event / Status Dispatch ---
    private fun handleStatusMessage(raw: String) {
        val msg = raw.trim()
        if (_connectionPhase.value.isConnecting || msg.startsWith("disconnected")) {
            connectionDebugLog.record(ConnectionDebugLog.redact(msg, lastConnectTarget, lastConnectPin))
        }
        when {
            msg.startsWith("progress|") -> {
                val base = _connectionProgress.value ?: ConnectionProgressState(
                    targetLabel = pendingConnection?.displayAlias.orEmpty()
                )
                _connectionProgress.value = base.applyProgressLine(msg, isAlreadyPro = isAlreadyProAccount())
            }
            msg.startsWith("connected to host:") -> {
                if (!_connectionPhase.value.isConnecting) return
                val host = msg.removePrefix("connected to host:")
                    .substringBefore(" (")
                    .trim()
                    .ifEmpty { L10n.t("pair.computer") }
                    .replace("openuu", "Tally", ignoreCase = true)
                _hostName.value = host
                lastCloudConnectFailure = CloudConnectFailure.NONE
                _connectionProgress.value = null
                _relayProPrompt.value = null
                _connectionPhase.value = ConnectionPhase.Connected(host)
                finishNearbyDiscovery()
                storeSuccessfulConnection(host)
                _supportsVirtualDisplay.value = true
                _virtualDisplayEnabled.value = hostPreference(KEY_USE_VIRTUAL_DISPLAY)
                _snugSpec.value = _snugSpec.value.copy(enabled = hostPreference(KEY_SNUG_ENABLED))
                refreshIdentityAndBook()
                hevcFailedThisSession = false
                // Remote playback is disabled on Android. Local transcription is independent.
                OpenUUNativeBridge.nativeSendAudioControl(runtimeHandle, enabled = false, muteHost = false)
                sendCurrentStreamQuality()
                requestDingPinSnapshot()
                requestAgentHooksFeed()
                pendingDeepLinkPinId?.let { deepPin ->
                    pendingDeepLinkPinId = null
                    openWatchedPinRemoteById(deepPin)
                }
            }
            msg.startsWith("connect failed:") -> {
                val rawReason = msg.removePrefix("connect failed:").trim()
                if (!_connectionPhase.value.isConnecting) return
                val probeOnline = pendingConnection?.id?.let { _probeResults.value[it]?.online }
                when (val resolution = ConnectionFailurePolicy.resolveRelayRequiresPro(
                    rawReason = rawReason,
                    isAlreadyPro = isAlreadyProAccount(),
                    cloudFailure = lastCloudConnectFailure,
                    probeOnline = probeOnline,
                    deviceId = pendingConnection?.id.orEmpty(),
                    targetLabel = pendingConnection?.displayAlias.orEmpty()
                )) {
                    is RelayRequiresProResolution.ShowProUpgrade -> {
                        val proPrompt = resolution.prompt
                        _relayProPrompt.value = proPrompt
                        val base = _connectionProgress.value ?: ConnectionProgressState(targetLabel = proPrompt.targetLabel)
                        _connectionProgress.value = base.copy(
                            relay = ConnectionStageState.REQUIRES_PRO,
                            localNat = proPrompt.localNat.ifBlank { base.localNat },
                            remoteNat = proPrompt.remoteNat.ifBlank { base.remoteNat }
                        )
                        resetRemoteSessionState()
                        _connectionPhase.value = ConnectionPhase.Error(L10n.t("conn.relay_requires_pro_title"))
                        releaseLowLatencyWifiLockIfIdle()
                        return
                    }
                    is RelayRequiresProResolution.ShowError -> {
                        _relayProPrompt.value = null
                        _connectionProgress.value = null
                        if (resolution.markHostOffline) {
                            markPendingHostOffline()
                        }
                        resetRemoteSessionState()
                        _connectionPhase.value = ConnectionPhase.Error(L10n.t(resolution.reasonKey))
                        releaseLowLatencyWifiLockIfIdle()
                        return
                    }
                    null -> Unit
                }
                val reasonKey = ConnectionFailurePolicy.classifyConnectionFailureKey(
                    reason = rawReason,
                    cloudFailure = lastCloudConnectFailure,
                    hasSavedPin = lastConnectPin.isNotEmpty(),
                    isLanPairing = pendingConnection?.isLanPairing == true
                )
                if (reasonKey == "conn.error_host_offline") {
                    markPendingHostOffline()
                    _showsPairingPinPrompt.value = false
                } else if (reasonKey == "home.error_bad_code_or_pin" &&
                    (lastConnectPin.isEmpty() || _connectionSource.value.startsWith("nearby:"))
                ) {
                    _showsPairingPinPrompt.value = true
                }
                _connectionProgress.value = null
                resetRemoteSessionState()
                _connectionPhase.value = ConnectionPhase.Error(L10n.t(reasonKey))
                releaseLowLatencyWifiLockIfIdle()
            }
            msg.startsWith("disconnected") || msg.startsWith("closed") -> {
                val wasConnecting = _connectionPhase.value.isConnecting
                val wasConnected = _connectionPhase.value.isConnected
                if (wasConnected) clearHostSessionState() else resetRemoteSessionState()
                if (wasConnecting && _relayProPrompt.value == null) {
                    _connectionProgress.value = null
                }
                _connectionPhase.value = if (wasConnecting) {
                    ConnectionPhase.Error(L10n.t("pair.connection_failed"))
                } else {
                    ConnectionPhase.Idle
                }
                releaseLowLatencyWifiLockIfIdle()
                if (wasConnected) {
                    _connectionSource.value = ""
                    // Only a transport timeout may restart an established session. Do not
                    // fall back to a different device or retry an explicit host disconnect.
                    if (msg == "disconnected from host: timeout" && !usedTimeoutRetry &&
                        appIsVisible && _canUseApp.value && _autoReconnectLastMac.value &&
                        !userManuallyDisconnected && _scannedPairing.value == null) {
                        val lastId = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
                        val saved = _deviceBook.value.firstOrNull {
                            it.id == lastId && it.remoteDeviceId.isNotBlank() &&
                                it.remoteDeviceId == pendingConnection?.remoteDeviceId && it.port == pendingConnection?.port &&
                                it.connectionTarget == pendingConnection?.connectionTarget &&
                                it.connectionMode == pendingConnection?.connectionMode
                        }
                        if (saved != null) {
                            beginConnection(saved, saved.id, timeoutRetry = true)
                            return
                        }
                    }
                    showToast(L10n.t("common.disconnected"))
                    refreshDiscoveryAndProbes()
                }
            }
        }
    }

    private fun storeSuccessfulConnection(host: String) {
        val pending = pendingConnection ?: return
        val snap = IdentitySnapshot.parse(OpenUUNativeBridge.nativeGetIdentityJson(runtimeHandle))
        val peer = snap.trustedPeers.firstOrNull { it.deviceId == snap.lastConnectedPeer }
        val resolvedEndpoint = peer?.endpointId.orEmpty().ifBlank { pending.endpointId }
        val resolvedCode = peer?.deviceCode.orEmpty().ifBlank { pending.deviceCode }
        val resolvedRemoteId = snap.lastConnectedPeer.ifBlank { pending.remoteDeviceId }
            .takeUnless { DeviceBookRepository.isCloudRecordId(it) }.orEmpty()
        val entry = pending.copy(
            alias = host,
            remoteDeviceId = resolvedRemoteId,
            deviceCode = resolvedCode,
            endpointId = resolvedEndpoint,
            certFingerprint = peer?.certFingerprint.orEmpty().ifBlank { pending.certFingerprint },
            lastConnectedMs = System.currentTimeMillis()
        )
        pendingConnection = entry
        val isCloudManaged = cloudAccount.state.value.isCloudEnabled && cloudAccount.state.value.isLoggedIn
        val existingBound = _deviceBook.value.firstOrNull { existing ->
            (entry.id.isNotBlank() && existing.id == entry.id) ||
                (entry.cloudHostId.isNotBlank() && existing.cloudHostId == entry.cloudHostId) ||
                (resolvedEndpoint.length == 64 && existing.endpointId.equals(resolvedEndpoint, ignoreCase = true)) ||
                (resolvedCode.length == 9 && existing.deviceCode == resolvedCode) ||
                (resolvedRemoteId.isNotBlank() && existing.remoteDeviceId == resolvedRemoteId)
        }
        // In cloud-account mode, Zone 1 ("My Bound Devices") is strictly cloud-authoritative:
        // update an existing bound host in-place, but do NOT insert unbound temporary LAN/QR sessions into Zone 1.
        if (!isCloudManaged || existingBound != null) {
            _deviceBook.value = deviceBookRepo.upsert(entry)
            val saved = _deviceBook.value.firstOrNull { it.remoteDeviceId.isNotBlank() && it.remoteDeviceId == entry.remoteDeviceId }
                ?: _deviceBook.value.firstOrNull { it.endpointId.isNotBlank() && it.endpointId.equals(resolvedEndpoint, ignoreCase = true) }
                ?: _deviceBook.value.firstOrNull { it.connectionTarget == entry.connectionTarget }
            prefs.edit().putString(KEY_LAST_DEVICE, saved?.id.orEmpty()).apply()
        }
        if (pending.connectionMode == ConnectionMode.DINGPIN) {
            _savedTargetInput.value = DeviceBookRepository.formatTargetInput(pending.target)
            _savedPinInput.value = pending.savedPin
            prefs.edit().putString(KEY_LAST_TARGET, _savedTargetInput.value)
                .putString(KEY_LAST_PIN, pending.savedPin).apply()
        }
        _scannedPairing.value = null
    }

    private fun isAlreadyProAccount(): Boolean =
        cloudAccount.state.value.isPro || cloudAccount.state.value.entitlement.features.proRelay

    private fun markPendingHostOffline() {
        val entry = pendingConnection ?: return
        if (entry.id.isBlank()) return
        val existing = _probeResults.value[entry.id]
        _probeResults.value = _probeResults.value + (
            entry.id to DeviceProbeResult(
                id = entry.id,
                online = false,
                via = "offline",
                remoteName = existing?.remoteName.orEmpty()
            )
        )
    }

    private fun connectionFailureKey(reason: String): String =
        ConnectionFailurePolicy.classifyConnectionFailureKey(
            reason = reason,
            cloudFailure = lastCloudConnectFailure,
            hasSavedPin = lastConnectPin.isNotEmpty(),
            isLanPairing = pendingConnection?.isLanPairing == true
        )

    private fun handleControlEvent(event: ControlEvent) {
        when (event) {
            is ControlEvent.ListAppsResp -> {
                catalogRevision++
                _remoteApps.value = RemoteAppSummary.grouped(event.apps)
                decodeIconsFromApps(event.apps)
                // A partial app list during an exit/reopen is not a close notification.
                selectPendingRemoteWindow()
            }
            is ControlEvent.WindowTopology -> {
                if (!_inRemoteWorkspace.value || pausedRemoteTargetForBackground != null) return
                val prevActive = activeWindowIdAtomic
                val previousTopologyWindow = _windowTopology.value.firstOrNull { it.windowId == prevActive }
                val normalizedWindows = event.windows.map { item ->
                    if (item.kind == 1 &&
                        item.parentWindowId != 0 &&
                        item.iconPngB64.isBlank() &&
                        (item.width < 200f || item.height < 200f)
                    ) {
                        item.copy(kind = 2, iconPngB64 = "")
                    } else {
                        item
                    }
                }
                popoverWindowIds.clear()
                normalizedWindows.filter { it.kind == 2 }.forEach { popoverWindowIds.add(it.windowId) }
                _windowTopology.value = normalizedWindows
                val activeWindows = normalizedWindows.filter { it.kind != 2 }
                val activePopIds = popoverWindowIds.toSet()
                popoverDecoders.keys.toList().forEach { popId ->
                    if (popId !in activePopIds) {
                        popoverDecoders.remove(popId)?.release()
                        _popoverReadyIds.value = _popoverReadyIds.value - popId
                    }
                }
                if (pendingWindowTarget != null) {
                    selectPendingRemoteWindow()
                    return
                }
                val transition = MultiWindowNavigator.evaluateTopologyUpdate(
                    activeWindows = activeWindows,
                    currentActiveWindowId = prevActive,
                    knownNormalWindowIds = knownNormalWindowIds,
                    currentPreviousWindowId = previousWindowId,
                    currentBanner = _newWindowBanner.value,
                    previousTopologyWindow = previousTopologyWindow
                )
                if (!transition.knownNormalWindowIds.containsAll(knownNormalWindowIds)) requestHostAppLibrary(false)
                knownNormalWindowIds = transition.knownNormalWindowIds
                previousWindowId = transition.nextPreviousWindowId
                _newWindowBanner.value = transition.followBanner
                if (transition.nextActiveWindowId != prevActive) {
                    if (transition.nextActiveWindowId == 0) {
                        val bundleId = previousTopologyWindow?.bundleId.orEmpty().ifBlank { _activeAdaptState.value.bundleId }
                        // Wait for the same window or an explicit close from the host.
                        awaitRemoteWindow(RemoteWindowTarget(bundleId, prevActive), previousTopologyWindow?.displayTitle)
                        requestHostAppLibrary(includeInstalled = false)
                        return
                    }
                    setRemoteFocus(transition.nextActiveWindowId)
                    requestKeyframeForWindow(transition.nextActiveWindowId)
                }
            }
            is ControlEvent.LinkQuality -> {
                val previous = _linkQuality.value
                val next = event.following(previous)
                _linkQuality.value = next
                val preset = _streamQualityPreset.value
                val highRefresh = _highRefreshEnabled.value
                if (preset.resolveForLink(previous, highRefresh) != preset.resolveForLink(next, highRefresh)) {
                    sendCurrentStreamQuality()
                }
            }
            is ControlEvent.Cursor -> {
                _cursorKind.value = event.kind
            }
            is ControlEvent.ClipboardSync -> {
                if (event.clipKind == 1 && event.text.isNotEmpty() && event.contentHash != lastSentClipHash) {
                    lastSentClipHash = event.contentHash
                    val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    cm?.setPrimaryClip(ClipData.newPlainText("Tally", event.text))
                }
            }
            is ControlEvent.Notification -> {
                showRemoteBanner(
                    RemoteNotificationBanner(
                        appBundleId = event.appBundleId,
                        title = event.title,
                        subtitle = event.subtitle,
                        body = event.body
                    )
                )
                val isAgent = event.appBundleId == "app.tally.agent"
                if (isAgent || event.title.isNotBlank() || event.body.isNotBlank()) {
                    val dedupKey = "$currentHostId:${event.timestampMs}:${event.title}:${event.subtitle}"
                    if (seenNotificationKeys.add(dedupKey)) {
                        if (seenNotificationKeys.size > 256) {
                            seenNotificationKeys.remove(seenNotificationKeys.first())
                        }
                        WatchAlertNotifier.notifyAgentAlert(
                            appContext,
                            title = event.title,
                            subtitle = event.subtitle,
                            body = event.body,
                            timestampMs = event.timestampMs
                        )
                    }
                    if (isAgent) {
                        requestAgentHooksFeed()
                    }
                }
            }
            is ControlEvent.DingPinExt -> handleDingPinExtension(event.kind, event.payloadJson)
            else -> Unit
        }
    }

    private fun handleDingPinExtension(kind: String, payloadJson: String) {
        when (kind) {
            "session_target_unavailable" -> {
                if (!_inRemoteWorkspace.value) return
                val response = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val failedId = response.optLong("windowId").toInt()
                val failedPinId = response.optString("pinId", "")
                val failedBundleId = response.optString("bundleId", "")
                val pending = pendingWindowTarget
                val matches = when {
                    failedPinId.isNotBlank() -> failedPinId == _pendingRemotePinId.value
                    failedId != 0 -> failedId == (pending?.windowId ?: activeWindowIdAtomic)
                    failedBundleId.isNotBlank() -> failedBundleId.equals(pending?.bundleId, ignoreCase = true)
                    else -> false
                }
                if (!matches) return
                if (pending == null && failedId != 0 && response.optBoolean("closed")) {
                    val app = _remoteApps.value.firstOrNull { it.bundleId.equals(_activeAdaptState.value.bundleId, true) }
                    val remaining = app?.windows.orEmpty().filter { it.windowId != failedId }
                    val next = remaining.firstOrNull { it.windowId == previousWindowId } ?: remaining.firstOrNull()
                    if (app != null && next != null) {
                        requestHostAppLibrary(includeInstalled = false)
                        openHostApp(app, next.windowId)
                    } else {
                        _selectedPinId.value = null
                        exitRemoteToMonitor()
                    }
                    return
                }
                if (response.optBoolean("closed")) showRemoteWindowUnavailable() else startupFailed("ws.remote_busy")
            }
            "watch_pins_snapshot" -> {
                val snap = runCatching {
                    extJson.decodeFromString(DingPinWatchSnapshotPayload.serializer(), payloadJson)
                }.getOrNull() ?: return
                val appOnlyPins = filterAppWindowPins(snap.pins)
                if (!snap.allowControl) releaseRemoteDrag()
                _supportsVirtualDisplay.value = snap.supportsVirtualDisplay ?: true
                _lastWatchSync.value = System.currentTimeMillis()
                _allowControl.value = snap.allowControl
                _follows.value = snap.follows
                _watchedPins.value = appOnlyPins
                val visible = appOnlyPins.map { it.id }.toSet()
                _pinThumbnails.value = _pinThumbnails.value.filterKeys { it in visible }
                if (_inAppWatchAlert.value?.pinId !in visible) _inAppWatchAlert.value = null
                _watchRules.value = snap.watchRules
                reconcileAlerts()
                otherUnread.remove(prefs.getString(KEY_LAST_DEVICE, "").orEmpty())
                workspaceDrafts.keys.retainAll(snap.watchRules.keys)
                workspaceSkills.keys.retainAll(snap.watchRules.keys)
                _hostScreenLocked.value = snap.hostScreenLocked
                pendingVisit = pendingVisit?.takeIf { validVisit(it, it.pin, it.window) }
                _keepAwakeActive.value = snap.keepAwakeActive
                val curSel = _selectedPinId.value
                if (curSel != null && appOnlyPins.none { it.id == curSel }) {
                    _selectedPinId.value = null
                }
                resolveWatchNotification()
                decodeIconsFromPins(appOnlyPins)
                if (pendingWindowTarget?.bundleId?.isBlank() == true) {
                    val pin = appOnlyPins.firstOrNull { it.id == _pendingRemotePinId.value } ?: return
                    pendingWindowTarget = RemoteWindowTarget(pin.bundleID, pin.windowId?.toInt() ?: 0)
                    selectPendingRemoteWindow()
                }
            }
            "watch_candidates" -> {
                val payload = runCatching {
                    extJson.decodeFromString(DingPinCandidatesPayload.serializer(), payloadJson)
                }.getOrNull()
                _isLoadingCandidates.value = false
                if (payload != null) {
                    _candidateWindows.value = payload.windows
                }
            }
            "workspace_studio_state" -> {}
            "workspace_follow_result" -> {
                val status = runCatching { JSONObject(payloadJson).getString("status") }.getOrNull() ?: return
                if (status in setOf("started", "unshared", "requested", "shared", "declined", "unavailable")) {
                    showToast(L10n.t("follow.$status"))
                }
            }
            "watch_pin_created" -> {
                val payload = runCatching {
                    extJson.decodeFromString(DingPinPinCreatedPayload.serializer(), payloadJson)
                }.getOrNull() ?: return
                _selectedPinId.value = payload.pinId
                _detailTab.value = DingPinDetailTab.WATCH
                requestDingPinSnapshot()
            }
            "workspace_preview" -> {
                if (!_allowControl.value || !_inRemoteWorkspace.value) return
                val payload = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val bundle = payload.optString("bundleId")
                if (payload.optString("requestId") != previewRequest || !bundle.equals(_activeAdaptState.value.bundleId, true)) return
                val id = payload.optLong("windowId").toInt()
                val pid = payload.optLong("pid")
                val image = payload.optString("imageBase64")
                val win = _remoteApps.value.firstOrNull { it.bundleId.equals(bundle, true) }?.windows
                    ?.firstOrNull { it.windowId == id && it.ownerPid == pid && pid > 0 } ?: return
                if (image.length in 1..60000) _windowPreviews.value += win to image
            }
            "watch_thumbnails" -> {
                val thumbs = runCatching {
                    extJson.decodeFromString(DingPinThumbnailsPayload.serializer(), payloadJson)
                }.getOrNull() ?: return
                if (thumbs.thumbnails.isEmpty()) return
                val next = _pinThumbnails.value.toMutableMap()
                val visible = _watchedPins.value.map { it.id }.toSet()
                thumbs.thumbnails.forEach { t -> if (t.pinId in visible) next[t.pinId] = t }
                _pinThumbnails.value = next
            }
            "watch_alert_push" -> {
                val alert = runCatching {
                    extJson.decodeFromString(RemoteWatchAlertPush.serializer(), payloadJson)
                }.getOrNull() ?: return
                val key = "$currentHostId:${alert.pinId}:${alert.alertId}"
                if (alert.alertId.isBlank() || !notifiedEvents.add(key)) return
                if (notifiedEvents.size > 512) notifiedEvents.remove(notifiedEvents.first())
                if (awaitingAlerts.size == 120) awaitingAlerts.removeAt(0)
                awaitingAlerts.add(alert)
                requestDingPinSnapshot()
            }
            "agent_hooks_feed" -> {
                val feed = runCatching {
                    extJson.decodeFromString(MobileAgentHooksFeedPayload.serializer(), payloadJson)
                }.getOrNull() ?: return
                _agentHookSessions.value = feed.sessions
            }
            "privacy_state" -> {
                val state = runCatching {
                    extJson.decodeFromString(DingPinPrivacyStatePayload.serializer(), payloadJson)
                }.getOrNull() ?: return
                _privacyCurtainEnabled.value = state.privacyEnabled
                _privacyLockOnExit.value = state.lockOnExit
                _privacyStatusMessage.value = state.message
            }
            "video_stats" -> {
                val sample = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                if (activeWindowIdAtomic == 0 || sample.optLong("windowId").toInt() != activeWindowIdAtomic) return
                _hostVideoStats.value = HostVideoStats(
                    sample.optInt("captureFps"), sample.optInt("encodeFps"), sample.optInt("encodeMs"),
                    sample.optInt("writeFps"), sample.optInt("queueMs")
                )
            }
            "capture_state" -> {
                val state = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val id = state.optLong("windowId").toInt()
                if (id == 0 || id != activeWindowIdAtomic) return
                when (state.optString("state")) {
                    "recovering" -> beginVideoStartup(id, "ws.video_recovering")
                    "failed" -> beginVideoStartup(id, "ws.video_failed")
                    "streaming" -> {
                        // Video and control can arrive in either order. Never cover an already rendered frame.
                        val stage = _videoStage.value
                        if (stage in setOf("ws.video_waiting", "ws.video_recovering", "ws.video_failed") &&
                            _videoStage.compareAndSet(stage, "ws.video_in_transit") && stage != "ws.video_waiting"
                        ) requestKeyframeForWindow(id)
                    }
                }
            }
            "adapt_state" -> {
                val adapt = runCatching {
                    extJson.decodeFromString(DingPinAdaptState.serializer(), payloadJson)
                }.getOrNull() ?: return
                val selectedBundle = pendingWindowTarget?.bundleId
                    ?: _windowTopology.value.firstOrNull { it.windowId == activeWindowIdAtomic }?.bundleId
                if (!selectedBundle.isNullOrEmpty() && !selectedBundle.equals(adapt.bundleId, ignoreCase = true)) return
                if (_inRemoteWorkspace.value && _allowControl.value && adapt.adaptStatus == "permission_missing") {
                    if (_activeAdaptState.value.adaptStatus != adapt.adaptStatus) showToast(L10n.t("ws.adapt_perm"))
                } else if (wantsDedicatedDisplay && _activeAdaptState.value.useVirtualDisplay && !adapt.useVirtualDisplay &&
                    adapt.bundleId != OpenUUConstants.FULL_DESKTOP_BUNDLE_ID && _inRemoteWorkspace.value) {
                    showToast(L10n.t("settings.fallback"))
                }
                _activeAdaptState.value = adapt
            }
            "touch_native_feedback" -> {
                val feedback = runCatching {
                    extJson.decodeFromString(DingPinTouchFeedback.serializer(), payloadJson)
                }.getOrNull() ?: return
                if (_inRemoteWorkspace.value && _allowControl.value && feedback.appliesTo(activeWindowIdAtomic)) {
                    _touchFeedback.value = feedback
                }
            }
        }
    }

    private fun decodeIconsFromApps(apps: List<RemoteAppSummary>) {
        if (apps.isEmpty()) return
        viewModelScope.launch(Dispatchers.Default) {
            val next = _appIcons.value.toMutableMap()
            var changed = false
            apps.forEach { app ->
                if (app.iconPngB64.isNotBlank() && !next.containsKey(app.bundleId)) {
                    decodeB64Bitmap(app.iconPngB64)?.let {
                        next[app.bundleId] = it
                        changed = true
                    }
                }
            }
            if (changed) _appIcons.value = next
        }
    }

    private fun decodeIconsFromPins(pins: List<CompanionPinSummary>) {
        if (pins.isEmpty()) return
        viewModelScope.launch(Dispatchers.Default) {
            val next = _appIcons.value.toMutableMap()
            var changed = false
            pins.forEach { pin ->
                val b64 = pin.iconBase64.orEmpty()
                if (b64.isNotBlank() && !next.containsKey(pin.bundleID)) {
                    decodeB64Bitmap(b64)?.let {
                        next[pin.bundleID] = it
                        changed = true
                    }
                }
            }
            if (changed) _appIcons.value = next
        }
    }

    private fun decodeB64Bitmap(base64: String): ImageBitmap? {
        return runCatching {
            val bytes = Base64.decode(base64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
        }.getOrNull()
    }

    private fun showRemoteBanner(banner: RemoteNotificationBanner) {
        _remoteBanner.value = banner
        bannerClearJob?.cancel()
        bannerClearJob = viewModelScope.launch {
            delay(4200L)
            if (_remoteBanner.value?.id == banner.id) {
                _remoteBanner.value = null
            }
        }
    }

    fun showToast(message: String) {
        if (message.isBlank()) return
        _toastMessage.value = message
        toastClearJob?.cancel()
        toastClearJob = viewModelScope.launch {
            delay(2800L)
            if (_toastMessage.value == message) {
                _toastMessage.value = null
            }
        }
    }

    private fun registerNetworkObserver() {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                viewModelScope.launch {
                    refreshNetworkState()
                    refreshDiscoveryAndProbes()
                }
            }

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                viewModelScope.launch { refreshNetworkState() }
            }

            private fun refreshNetworkState() {
                refreshTailscaleState()
                if (runtimeHandle != 0L) OpenUUNativeBridge.nativeNotifyNetworkChange(runtimeHandle)
            }
        }
        runCatching {
            cm.registerDefaultNetworkCallback(cb)
            networkCallback = cb
        }
    }

    private fun registerClipboardObserver() {
        if (clipboardListenerRegistered) return
        val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        runCatching {
            cm.addPrimaryClipChangedListener {
                if (runtimeHandle == 0L || !_connectionPhase.value.isConnected) return@addPrimaryClipChangedListener
                val text = cm.primaryClip?.getItemAt(0)?.coerceToText(appContext)?.toString().orEmpty()
                if (text.isNotBlank() && text.length <= 16_000) {
                    val hash = sha256Hex(text.toByteArray(Charsets.UTF_8))
                    if (hash != lastSentClipHash) {
                        lastSentClipHash = hash
                        OpenUUNativeBridge.nativeSendClipboardText(runtimeHandle, hash, text)
                    }
                }
            }
            clipboardListenerRegistered = true
        }
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }

    override fun onCleared() {
        backgroundReleaseJob?.cancel()
        backgroundReleaseJob = null
        if (runtimeHandle != 0L && _inRemoteWorkspace.value) {
            runCatching { OpenUUNativeBridge.nativeStopRemoteSession(runtimeHandle, 0) }
        }
        onAppStopped()
        nsdResolveQueue.close()
        stopNsdDiscovery()
        runCatching {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        }
        multicastLock = null
        releaseLowLatencyWifiLockIfIdle(force = true)
        lowLatencyWifiLock = null
        updateCheckJob?.cancel()
        toastClearJob?.cancel()
        bannerClearJob?.cancel()
        networkCallback?.let { cb ->
            val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            runCatching { cm?.unregisterNetworkCallback(cb) }
        }
        mainVideoDecoder.release()
        popoverDecoders.values.forEach { it.release() }
        popoverDecoders.clear()
        if (runtimeHandle != 0L) {
            OpenUUNativeBridge.nativeDestroyRuntime(runtimeHandle)
            runtimeHandle = 0L
        }
        super.onCleared()
    }

    companion object {
        private const val PREFS_NAME = "dingpin_openuu_prefs"
        private const val KEY_LAST_TARGET = "last_target"
        private const val KEY_LAST_PIN = "last_pin"
        private const val KEY_WAN_DIRECT_ONLY = "wan_direct_only"
        // Keep the old shared choice for desktop only; windows start with direct touch as in 1.5.
        private const val KEY_DESKTOP_TOUCH_MODE = "touch_mode"
        private const val KEY_WINDOW_TOUCH_MODE = "touch_mode.window"
        private const val KEY_VIDEO_FIT = "video_fit"
        private const val KEY_QUALITY_PRESET = "quality_preset"
        private const val KEY_HIGH_REFRESH = "stream_high_refresh_enabled"
        private const val KEY_USE_VIRTUAL_DISPLAY = "use_virtual_display_smart_v2"
        private const val KEY_AUTO_IME_ON_TAP = "auto_ime_on_tap"
        private const val KEY_THEME_MODE = "theme_mode"
        private const val KEY_APP_LANGUAGE = "app_language"
        private const val KEY_UPDATE_CHANNEL = "update_channel"
        private const val KEY_REQUIRED_UPDATE = "required_update"
        private const val KEY_LAST_DEVICE = "last_connected_device_id"
        private const val KEY_AUTO_RECONNECT = "auto_reconnect_last_mac"
        private const val KEY_REMOTE_BEZEL_MODE = "remote_bezel_mode"
        private const val KEY_FULL_DESKTOP_VIEW_MODE = "full_desktop_view_mode"
        private const val KEY_SNUG_ENABLED = "snug_viewport_enabled"
        private const val KEY_SNUG_DENSITY = "snug_viewport_density"
        private const val KEY_SNUG_DENSITY_PCT = "snug_viewport_density_pct"
        private const val KEY_SNUG_FOLLOW_ROTATION = "snug_follow_rotation"
        private const val KEY_SNUG_EXCLUDED_BUNDLES = "snug_excluded_bundles"
        private const val KEY_SNUG_PRESERVE_WIDTH = "snug_preserve_width"
        private const val KEY_SNUG_DEFER_RESTORE = "snug_defer_restore"
        private const val KEY_SNUG_GRACE_SECS = "snug_grace_secs"
        private const val KEY_SNUG_FONT_STEPS = "snug_font_steps"

        fun filterAppWindowPins(pins: List<CompanionPinSummary>): List<CompanionPinSummary> =
            pins.filter { it.sourceKind == "window" && !it.isFullDesktop }

        fun mergeDiscoveredPeers(
            rustPeers: List<DiscoveredPeer>,
            nsdPeers: Collection<DiscoveredPeer>
        ): List<DiscoveredPeer> {
            val merged = LinkedHashMap<String, DiscoveredPeer>()
            for (peer in rustPeers) {
                val key = peer.deviceId.ifBlank { "${peer.primaryAddress}:${peer.port}" }
                merged[key] = peer
            }
            for (peer in nsdPeers) {
                val key = peer.deviceId.ifBlank { "${peer.primaryAddress}:${peer.port}" }
                val existing = merged[key]
                if (existing == null) {
                    merged[key] = peer
                } else {
                    val combinedAddrs = (existing.addresses + peer.addresses)
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                        .distinct()
                    merged[key] = existing.copy(
                        deviceName = existing.deviceName.ifBlank { peer.deviceName },
                        addresses = combinedAddrs,
                        deviceCode = existing.deviceCode.ifBlank { peer.deviceCode },
                        endpointId = existing.endpointId.ifBlank { peer.endpointId }
                    )
                }
            }
            return merged.values.toList()
        }

        internal const val DEFAULT_AUTO_RECONNECT = false

        internal data class DeviceProbeQuerySpec(
            val id: String,
            val target: String,
            val pin: String,
            val port: Int,
            val mode: ConnectionMode,
            val peerHint: String,
            val deviceCode: String,
            val endpointId: String,
            val certFingerprint: String,
            val lanAddress: String,
            val lanPort: Int
        )

        internal fun buildDeviceProbeQueries(
            entries: List<DeviceBookEntry>,
            discoveredPeers: List<DiscoveredPeer>,
            trustedPeers: List<TrustedPeer>,
            cloudDevices: List<CloudDeviceItem>,
            wifiOrEthernetActive: Boolean
        ): List<DeviceProbeQuerySpec> = entries
            .filter { it.connectionTarget.isNotBlank() }
            .map { entry ->
                val cleanCode = entry.deviceCode.filter { it.isDigit() }
                    .takeIf { it.length == 9 }
                    ?: DeviceBookRepository.extractNineDigitCode(entry.target)
                val trusted = trustedPeers.firstOrNull { tp ->
                    (entry.endpointId.length == 64 && tp.endpointId.equals(entry.endpointId, ignoreCase = true)) ||
                        (entry.remoteDeviceId.isNotBlank() && tp.deviceId == entry.remoteDeviceId) ||
                        (cleanCode.length == 9 && tp.deviceCode == cleanCode)
                }
                val cloudMatch = cloudDevices.firstOrNull { cd ->
                    (entry.cloudHostId.isNotBlank() && cd.hostId == entry.cloudHostId) ||
                        (entry.endpointId.length == 64 && cd.endpointId.equals(entry.endpointId, ignoreCase = true)) ||
                        (cleanCode.length == 9 && cd.deviceCode == cleanCode) ||
                        (entry.remoteDeviceId.isNotBlank() && cd.deviceId == entry.remoteDeviceId)
                }
                val resolvedEndpointId = entry.endpointId.takeIf { it.length == 64 }
                    ?: trusted?.endpointId?.takeIf { it.length == 64 }
                    ?: cloudMatch?.endpointId?.takeIf { it.length == 64 }
                    ?: ""
                val resolvedFingerprint = entry.certFingerprint.trim().takeIf { it.length == 64 }
                    ?: trusted?.certFingerprint?.trim()?.takeIf { it.length == 64 }
                    ?: ""
                val lanPeer = if (entry.connectionMode != ConnectionMode.TAILSCALE) {
                    findMatchingLanPeer(
                        peers = discoveredPeers,
                        target = entry.connectionTarget,
                        remoteDeviceId = entry.remoteDeviceId,
                        endpointId = resolvedEndpointId
                    )
                } else null
                val fallbackLanIp = if (lanPeer == null && entry.connectionMode != ConnectionMode.TAILSCALE &&
                    wifiOrEthernetActive && resolvedFingerprint.length == 64
                ) {
                    entry.lanAddress.trim().takeIf { it.isNotEmpty() }
                        ?: entry.target.trim().takeIf { DeviceBookRepository.isRawLanIp(it) }
                        ?: ""
                } else ""
                val lanAddress = lanPeer?.primaryAddress ?: fallbackLanIp
                val lanPort = lanPeer?.port ?: if (fallbackLanIp.isNotEmpty()) entry.port else 0

                DeviceProbeQuerySpec(
                    id = "${entry.id}:${entry.connectionMode.wireName}",
                    target = entry.connectionTarget,
                    pin = entry.savedPin,
                    port = entry.port,
                    mode = entry.connectionMode,
                    peerHint = entry.peerHint,
                    deviceCode = entry.deviceCode,
                    endpointId = resolvedEndpointId,
                    certFingerprint = resolvedFingerprint,
                    lanAddress = lanAddress,
                    lanPort = lanPort
                )
            }

        fun buildDeviceProbeQueriesJson(
            entries: List<DeviceBookEntry>,
            discoveredPeers: List<DiscoveredPeer>,
            trustedPeers: List<TrustedPeer>,
            cloudDevices: List<CloudDeviceItem>,
            wifiOrEthernetActive: Boolean
        ): String {
            val arr = JSONArray()
            buildDeviceProbeQueries(entries, discoveredPeers, trustedPeers, cloudDevices, wifiOrEthernetActive)
                .forEach { spec ->
                    arr.put(
                        JSONObject().apply {
                            put("id", spec.id)
                            put("target", spec.target)
                            put("pin", spec.pin)
                            put("port", spec.port)
                            put("mode", spec.mode.wireName)
                            put("peer_hint", spec.peerHint)
                            put("device_code", spec.deviceCode)
                            put("endpoint_id", spec.endpointId)
                            put("cert_fingerprint", spec.certFingerprint)
                            put("lan_address", spec.lanAddress)
                            put("lan_port", spec.lanPort)
                        }
                    )
                }
            return arr.toString()
        }

        fun findMatchingLanPeer(
            peers: List<DiscoveredPeer>,
            target: String,
            remoteDeviceId: String = "",
            endpointId: String = ""
        ): DiscoveredPeer? {
            val cleanTarget = DeviceBookRepository.sanitizeTargetForUse(target)
            val targetDigits = DeviceBookRepository.extractNineDigitCode(cleanTarget)
            val cleanEp = endpointId.trim()
            return peers.firstOrNull { peer ->
                peer.primaryAddress.isNotBlank() && (
                    (cleanEp.length == 64 && peer.endpointId.equals(cleanEp, ignoreCase = true)) ||
                        (remoteDeviceId.isNotBlank() && peer.deviceId == remoteDeviceId) ||
                        (targetDigits.length == 9 && peer.deviceCode == targetDigits) ||
                        (cleanTarget.isNotBlank() && (peer.deviceId == cleanTarget || peer.endpointId.equals(cleanTarget, ignoreCase = true)))
                    )
            }
        }
    }
}
