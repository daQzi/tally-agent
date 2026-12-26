package ren.onekb.openuu

import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.OpenableColumns
import android.util.Log
import android.view.Surface
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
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
import app.dingpin.remote.core.viewport.LayoutCapabilities
import app.dingpin.remote.core.viewport.LayoutChoice
import app.dingpin.remote.core.viewport.LayoutReport
import app.dingpin.remote.core.viewport.SnugDensityPreset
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
    val splitPaneRatio: Double? = null,
    val recommendedGesturePreset: String = "trackpad",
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
    val isSecure: Boolean = false,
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
    val windowLayout: LayoutCapabilities? = null,
    val allowControl: Boolean = true,
    val pins: List<CompanionPinSummary> = emptyList(),
    val watchRules: Map<String, DingPinWatchRuleState> = emptyMap(),
    val follows: List<FollowStatus>? = null,
    val hostScreenLocked: Boolean = false,
    val hostDisplayAsleep: Boolean = false,
    val keepAwakeActive: Boolean = false,
    val wolMacAddress: String = ""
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

    private val _savedTargetInput = MutableStateFlow(prefs.getString(KEY_LAST_TARGET, "").orEmpty())
    val savedTargetInput: StateFlow<String> = _savedTargetInput.asStateFlow()

    private val _savedPinInput = MutableStateFlow(prefs.getString(KEY_LAST_PIN, "").orEmpty())
    val savedPinInput: StateFlow<String> = _savedPinInput.asStateFlow()

    // --- OpenUU Workspace State ---
    private val _inRemoteWorkspace = MutableStateFlow(false)
    val inRemoteWorkspace: StateFlow<Boolean> = _inRemoteWorkspace.asStateFlow()

    private val _remoteApps = MutableStateFlow<List<RemoteAppSummary>>(emptyList())
    val remoteApps: StateFlow<List<RemoteAppSummary>> = _remoteApps.asStateFlow()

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
    private val _videoDimensions = MutableStateFlow(0 to 0)
    val videoDimensions: StateFlow<Pair<Int, Int>> = _videoDimensions.asStateFlow()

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

    // --- Phase 6: Remote Terminal (PTY/ConPTY) & Remote File Manager ---
    private var remoteTermSessionId: String = ""
    private val _remoteTermConnected = MutableStateFlow(false)
    val remoteTermConnected: StateFlow<Boolean> = _remoteTermConnected.asStateFlow()
    private val _remoteTermConnecting = MutableStateFlow(false)
    val remoteTermConnecting: StateFlow<Boolean> = _remoteTermConnecting.asStateFlow()
    private val _remoteTermCwd = MutableStateFlow("")
    val remoteTermCwd: StateFlow<String> = _remoteTermCwd.asStateFlow()
    private val _remoteTermOutput = MutableStateFlow("")
    val remoteTermOutput: StateFlow<String> = _remoteTermOutput.asStateFlow()
    private val _remoteTermError = MutableStateFlow<String?>(null)
    val remoteTermError: StateFlow<String?> = _remoteTermError.asStateFlow()

    private val _remoteFsPath = MutableStateFlow("")
    val remoteFsPath: StateFlow<String> = _remoteFsPath.asStateFlow()
    private val _remoteFsParentPath = MutableStateFlow("")
    val remoteFsParentPath: StateFlow<String> = _remoteFsParentPath.asStateFlow()
    private val _remoteFsEntries = MutableStateFlow<List<RemoteFsEntry>>(emptyList())
    val remoteFsEntries: StateFlow<List<RemoteFsEntry>> = _remoteFsEntries.asStateFlow()
    private val _remoteFsLoading = MutableStateFlow(false)
    val remoteFsLoading: StateFlow<Boolean> = _remoteFsLoading.asStateFlow()
    private val _remoteFsError = MutableStateFlow<String?>(null)
    val remoteFsError: StateFlow<String?> = _remoteFsError.asStateFlow()
    private val _remoteFsTransferLabel = MutableStateFlow<String?>(null)
    val remoteFsTransferLabel: StateFlow<String?> = _remoteFsTransferLabel.asStateFlow()
    private val _remoteFsTransferProgress = MutableStateFlow(0f)
    val remoteFsTransferProgress: StateFlow<Float> = _remoteFsTransferProgress.asStateFlow()
    private val pendingFsResponses = java.util.concurrent.ConcurrentHashMap<String, CompletableDeferred<ControlEvent.FsResponse>>()
    @Volatile private var latestFsListRequestId: String = ""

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

    private val _pendingOpenAgentSessionId = MutableStateFlow<String?>(null)
    val pendingOpenAgentSessionId: StateFlow<String?> = _pendingOpenAgentSessionId.asStateFlow()

    private val _offlinePushGuardEnabled = MutableStateFlow(
        prefs.getBoolean(KEY_OFFLINE_PUSH_GUARD, true)
    )
    val offlinePushGuardEnabled: StateFlow<Boolean> = _offlinePushGuardEnabled.asStateFlow()

    private val _offlineWakeBoostEnabled = MutableStateFlow(
        prefs.getBoolean(KEY_OFFLINE_WAKE_BOOST, false)
    )
    val offlineWakeBoostEnabled: StateFlow<Boolean> = _offlineWakeBoostEnabled.asStateFlow()

    private val _alertHideDetailsEnabled = MutableStateFlow(
        prefs.getBoolean(KEY_ALERT_HIDE_DETAILS, false)
    )
    val alertHideDetailsEnabled: StateFlow<Boolean> = _alertHideDetailsEnabled.asStateFlow()

    private var foregroundInboxPollJob: Job? = null

    private val _needsOnboardingPermissions = MutableStateFlow(
        !prefs.getBoolean(KEY_ONBOARDING_PERMISSIONS_DONE, false)
    )
    val needsOnboardingPermissions: StateFlow<Boolean> = _needsOnboardingPermissions.asStateFlow()

    private val hostTranscribeCallbacks = java.util.concurrent.ConcurrentHashMap<String, (Boolean, String, String) -> Unit>()
    private var lastAgentFeedHydratedHostId: String = ""
    private var lastAgentFeedNotifiedMs: Long = 0L
    private var lastOfflineInboxSyncMs: Long = 0L

    private val _privacyCurtainEnabled = MutableStateFlow(false)
    val privacyCurtainEnabled: StateFlow<Boolean> = _privacyCurtainEnabled.asStateFlow()

    private val _privacyLockOnExit = MutableStateFlow(false)
    val privacyLockOnExit: StateFlow<Boolean> = _privacyLockOnExit.asStateFlow()

    private val _privacyStatusMessage = MutableStateFlow("")
    val privacyStatusMessage: StateFlow<String> = _privacyStatusMessage.asStateFlow()

    private val _supportsVirtualDisplay = MutableStateFlow(false)
    val supportsVirtualDisplay = _supportsVirtualDisplay.asStateFlow()
    private val _supportsWindowMaximize = MutableStateFlow(false)
    val supportsWindowMaximize = _supportsWindowMaximize.asStateFlow()
    private val _maximizeWindow = MutableStateFlow(false)
    val maximizeWindow = _maximizeWindow.asStateFlow()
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

    private val _activeAdaptState = MutableStateFlow(DingPinAdaptState())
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
        RemoteBezelMode.fromPref(prefs.getString(KEY_REMOTE_BEZEL_MODE, RemoteBezelMode.FRAMELESS.prefKey))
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

    private val _hostUnlocking = MutableStateFlow(false)
    val hostUnlocking: StateFlow<Boolean> = _hostUnlocking.asStateFlow()

    private val _hostUnlockFeedback = MutableStateFlow<String?>(null)
    val hostUnlockFeedback: StateFlow<String?> = _hostUnlockFeedback.asStateFlow()

    private val _hasSavedUnlockCredential = MutableStateFlow(false)
    val hasSavedUnlockCredential: StateFlow<Boolean> = _hasSavedUnlockCredential.asStateFlow()

    private var pendingUnlockRequestId: String? = null
    private var pendingUnlockSavePassword: String? = null
    private var unlockTimeoutJob: Job? = null

    private val _hostDisplayAsleep = MutableStateFlow(false)
    val hostDisplayAsleep: StateFlow<Boolean> = _hostDisplayAsleep.asStateFlow()

    private val _captureErrorReason = MutableStateFlow<String?>(null)
    val captureErrorReason: StateFlow<String?> = _captureErrorReason.asStateFlow()

    private val recentOfflineOverrides = mutableMapOf<String, Long>()
    private var pendingLayoutAutoDefault: Boolean = false
    private var nextChoicePersist: Boolean = true

    private val _keepAwakeActive = MutableStateFlow(false)
    val keepAwakeActive: StateFlow<Boolean> = _keepAwakeActive.asStateFlow()

    private val _candidateWindows = MutableStateFlow<List<DingPinCandidateWindow>>(emptyList())
    val candidateWindows: StateFlow<List<DingPinCandidateWindow>> = _candidateWindows.asStateFlow()

    private val _isLoadingCandidates = MutableStateFlow(false)
    val isLoadingCandidates: StateFlow<Boolean> = _isLoadingCandidates.asStateFlow()

    // T4 / T5 Snug Viewport & T8 Link Diagnostics State
    private val _snugSpec = MutableStateFlow(
        SnugViewportSpec(
            enabled = false,
            densityPreset = SnugDensityPreset.fromKey(prefs.getString(KEY_SNUG_DENSITY, "standard")),
            followRotation = prefs.getBoolean(KEY_SNUG_FOLLOW_ROTATION, true)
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
                if (telemetry.generation == decoderGeneration && activeWindowIdAtomic != 0) {
                    _videoTelemetry.value = telemetry
                    if (telemetry.width > 0 && telemetry.height > 0) {
                        val nextDims = telemetry.width to telemetry.height
                        if (_videoDimensions.value != nextDims) {
                            _videoDimensions.value = nextDims
                        }
                    }
                }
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
            var promoteTarget: RemoteWindowTarget? = null
            synchronized(videoRouteLock) {
                var activeId = activeWindowIdAtomic
                if (activeId == 0) {
                    val pending = pendingWindowTarget
                    if (pending != null && pending.windowId != 0 && pending.windowId == windowId) {
                        promoteTarget = pending
                        activeWindowIdAtomic = windowId
                        activeId = windowId
                    } else {
                        return
                    }
                }
                if (windowId == activeId) {
                    if (data.isNotEmpty() && !_videoStage.value.isRemoteStartupError && _videoStage.value != "ws.video_ready" && _videoStage.value != "ws.video_adapting") _videoStage.value = "ws.video_decoding"
                    mainVideoDecoder.submitFrame(codec, flags, timestampUs, width, height, data)
                } else if (windowId in popoverWindowIds && _windowTopology.value.any {
                    it.windowId == windowId && it.parentWindowId == activeId
                }) {
                    getOrCreatePopoverDecoder(windowId).submitFrame(codec, flags, timestampUs, width, height, data)
                }
            }
            promoteTarget?.let { target ->
                viewModelScope.launch(Dispatchers.Main.immediate) {
                    adoptPendingRemoteWindowFromVideo(target, width, height)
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
                    val nowMs = System.currentTimeMillis()
                    val merged = _probeResults.value.toMutableMap()
                    results.forEach { result ->
                        val id = result.id.substringBeforeLast(':')
                        val entry = _deviceBook.value.firstOrNull { it.id == id }
                        if (entry == null || result.id.substringAfterLast(':') != entry.connectionMode.wireName) return@forEach
                        val offlineStamp = recentOfflineOverrides[id]
                        val inOfflineCooldown = offlineStamp != null && (nowMs - offlineStamp) < 30_000L
                        val res = if (result.online && result.via == "wan" && inOfflineCooldown) {
                            // Do not let a stale Coord WAN cache overwrite a just-confirmed host_offline failure.
                            DeviceProbeResult(id = id, online = false, via = "offline", remoteName = result.remoteName)
                        } else {
                            if (result.online && result.via == "lan") {
                                recentOfflineOverrides.remove(id)
                            }
                            result.copy(id = id)
                        }
                        merged[id] = res
                        if (res.remoteName.isNotBlank()) {
                            _deviceBook.value = deviceBookRepo.updateAliasIfPlaceholder(id, res.remoteName)
                        }
                    }
                    _probeResults.value = merged
                    // If the failed target is now genuinely online again, clear stale offline error banner.
                    val phase = _connectionPhase.value
                    val pendingId = pendingConnection?.id
                    if (phase is ConnectionPhase.Error && !pendingId.isNullOrBlank() && merged[pendingId]?.online == true) {
                        if (phase.reason == L10n.t("conn.error_host_offline")) {
                            _connectionPhase.value = ConnectionPhase.Idle
                        }
                    }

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
            .remove("wan_fallback").remove("wan_insecure")
            .remove("wan_direct_only")
            .remove("snug_viewport_density_pct")
            .remove("snug_excluded_bundles")
            .remove("snug_preserve_width")
            .remove("snug_defer_restore")
            .remove("snug_grace_secs")
            .remove("snug_font_steps")
            .apply()
        appContext.getSharedPreferences("dingpin_remote_ui_prefs", Context.MODE_PRIVATE)
            .edit().remove("dingpin_full_bleed_canvas").apply()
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
            foregroundInboxPollJob?.cancel()
            foregroundInboxPollJob = null
            app.dingpin.remote.core.notify.TallyAlertKeepAliveService.stop(appContext)
            if (runtimeHandle != 0L) {
                OpenUUNativeBridge.setRuntimeRelayAuthJsonSafe(runtimeHandle, """{"clear_all":true}""")
            }
        }
        viewModelScope.launch {
            var lastLoggedIn = false
            cloudAccount.state.collect { st ->
                if (st.isLoggedIn != lastLoggedIn) {
                    lastLoggedIn = st.isLoggedIn
                    syncOfflinePushGuardService()
                    updateForegroundInboxPolling()
                }
            }
        }
        viewModelScope.launch {
            var lastConnected = false
            _connectionPhase.collect { phase ->
                if (phase.isConnected != lastConnected) {
                    lastConnected = phase.isConnected
                    updateForegroundInboxPolling()
                }
            }
        }
        cloudAccount.onRelayTokenUpdated = { token ->
            val payload = if (token != null) {
                val urlsArr = org.json.JSONArray()
                token.relayUrls.forEach { if (it.isNotBlank()) urlsArr.put(it) }
                JSONObject()
                    .put("relay_url", token.relayUrl)
                    .put("relay_urls", urlsArr)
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
        nsdPeersMap.clear()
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
        recentOfflineOverrides.clear()
        nsdPeersMap.clear()
        rustPeers = emptyList()
        publishMergedPeers()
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

    private fun applyNetworkPreference() {
        if (runtimeHandle != 0L) {
            OpenUUNativeBridge.nativeSetWanConfigJson(runtimeHandle, """{"direct_only_no_relay":false}""")
        }
    }

    fun onAppResumed() {
        if (!_canUseApp.value) return
        refreshTailscaleState()
        syncOfflineInboxAlertsAsync()
        syncOfflinePushGuardService()
        if (_connectionPhase.value is ConnectionPhase.Idle &&
            _scannedPairing.value == null &&
            _deviceBook.value.isNotEmpty()
        ) {
            // Do NOT reset `didTriggerAutoReconnect` on resume to avoid retry loops after failures.
            refreshDiscoveryAndProbes()
        }
    }

    fun markOnboardingPermissionsDone() {
        prefs.edit().putBoolean(KEY_ONBOARDING_PERMISSIONS_DONE, true).apply()
        _needsOnboardingPermissions.value = false
    }

    fun dismissRemoteBanner() {
        bannerClearJob?.cancel()
        _remoteBanner.value = null
    }

    fun consumePendingOpenAgentSession(): String? {
        val id = _pendingOpenAgentSessionId.value
        _pendingOpenAgentSessionId.value = null
        return id
    }

    fun setOfflinePushGuardEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_OFFLINE_PUSH_GUARD, enabled).apply()
        _offlinePushGuardEnabled.value = enabled
        syncOfflinePushGuardService()
        updateForegroundInboxPolling()
    }

    fun setOfflineWakeBoostEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_OFFLINE_WAKE_BOOST, enabled).apply()
        _offlineWakeBoostEnabled.value = enabled
        syncOfflinePushGuardService()
    }

    fun setAlertHideDetailsEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_ALERT_HIDE_DETAILS, enabled).apply()
        _alertHideDetailsEnabled.value = enabled
    }

    fun sendTestAgentNotification(): Boolean {
        val sent = WatchAlertNotifier.sendTestNotification(
            context = appContext,
            hideDetails = _alertHideDetailsEnabled.value
        )
        if (sent) {
            showToast("测试通知已发送，请查看顶部横幅或通知栏")
        } else {
            showToast("系统通知权限未开启，请先授权后再试")
        }
        return sent
    }

    private fun isKeepAliveServiceExpectedRunning(): Boolean {
        if (!_offlinePushGuardEnabled.value) return false
        if (!cloudAccount.state.value.isLoggedIn) return false
        val cloudUrl = cloudAccount.currentCloudUrl()
        val token = cloudAccount.currentAccessToken()
        if (cloudUrl.isBlank() || token.isBlank()) return false
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
            val granted = androidx.core.content.ContextCompat.checkSelfPermission(
                appContext,
                android.Manifest.permission.POST_NOTIFICATIONS
            ) == android.content.pm.PackageManager.PERMISSION_GRANTED
            if (!granted) return false
        }
        return true
    }

    private fun syncOfflinePushGuardService() {
        val cloudUrl = cloudAccount.currentCloudUrl()
        val token = cloudAccount.currentAccessToken()
        if (isKeepAliveServiceExpectedRunning()) {
            app.dingpin.remote.core.notify.TallyAlertKeepAliveService.start(
                context = appContext,
                cloudUrl = cloudUrl,
                accessToken = token,
                wakeBoost = _offlineWakeBoostEnabled.value
            )
        } else {
            app.dingpin.remote.core.notify.TallyAlertKeepAliveService.stop(appContext)
        }
    }

    private fun updateForegroundInboxPolling() {
        val shouldPoll = appIsVisible &&
            cloudAccount.state.value.isLoggedIn &&
            !_connectionPhase.value.isConnected &&
            !isKeepAliveServiceExpectedRunning()
        if (!shouldPoll) {
            foregroundInboxPollJob?.cancel()
            foregroundInboxPollJob = null
            return
        }
        if (foregroundInboxPollJob?.isActive == true) return
        foregroundInboxPollJob = viewModelScope.launch(Dispatchers.IO) {
            var cursorMs = System.currentTimeMillis() - 60_000L
            while (isActive && appIsVisible && cloudAccount.state.value.isLoggedIn && !_connectionPhase.value.isConnected) {
                val alerts = runCatching {
                    cloudAccount.fetchOfflineInboxAlerts(sinceMs = cursorMs, waitSeconds = 20)
                }.getOrDefault(emptyList())
                if (alerts.isNotEmpty()) {
                    val maxTs = alerts.maxOfOrNull { it.occurredAtMs } ?: cursorMs
                    if (maxTs > cursorMs) cursorMs = maxTs
                    deliverCloudInboxAlerts(alerts)
                } else {
                    delay(400L)
                }
            }
        }
    }

    private suspend fun deliverCloudInboxAlerts(alerts: List<app.dingpin.remote.core.cloud.CloudInboxAlertItem>) {
        if (alerts.isEmpty()) return
        val ackIds = mutableListOf<String>()
        val hideDetails = _alertHideDetailsEnabled.value
        for (item in alerts) {
            ackIds.add(item.id)
            val title = listOf(item.agentName.ifBlank { "Tally Agent" }, item.projectName.ifBlank { item.hostName })
                .filter { it.isNotBlank() }
                .distinct()
                .joinToString(" · ")
            val subtitle = item.title.ifBlank { "有新的编程助手提醒" }
            val body = item.body.ifBlank { subtitle }
            val dedupKey = "inbox:${item.id}"
            if (seenNotificationKeys.add(dedupKey)) {
                if (seenNotificationKeys.size > 256) seenNotificationKeys.remove(seenNotificationKeys.first())
                if (appIsVisible) {
                    val display = app.dingpin.remote.core.notify.PushDeliveryDiagnostics.formatAlertText(
                        title = title,
                        subtitle = subtitle,
                        body = body,
                        hideDetails = hideDetails
                    )
                    withContext(Dispatchers.Main.immediate) {
                        showRemoteBanner(
                            RemoteNotificationBanner(
                                appBundleId = "app.tally.agent",
                                title = display.title,
                                subtitle = display.subtitle,
                                body = display.body
                            )
                        )
                    }
                } else {
                    WatchAlertNotifier.notifyAgentAlert(
                        context = appContext,
                        title = title,
                        subtitle = subtitle,
                        body = body,
                        timestampMs = item.occurredAtMs,
                        sessionId = item.sessionId,
                        hideDetails = hideDetails
                    )
                }
            }
        }
        cloudAccount.ackOfflineInboxAlerts(ackIds)
    }

    private fun sendMobilePresence(background: Boolean) {
        if (_connectionPhase.value.isConnected && runtimeHandle != 0L) {
            sendDingPinExt("mobile_presence", JSONObject().put("background", background).toString())
        }
    }

    fun syncOfflineInboxAlertsAsync() {
        val now = System.currentTimeMillis()
        if (now - lastOfflineInboxSyncMs < 5_000L) return
        lastOfflineInboxSyncMs = now
        if (!cloudAccount.state.value.isLoggedIn) return
        viewModelScope.launch(Dispatchers.IO) {
            val alerts = cloudAccount.fetchOfflineInboxAlerts(sinceMs = 0L)
            deliverCloudInboxAlerts(alerts)
        }
    }

    fun onAppStarted() {
        appIsVisible = true
        backgroundReleaseJob?.cancel()
        backgroundReleaseJob = null
        if (_connectionPhase.value.isConnected) {
            sendMobilePresence(background = false)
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
        syncOfflinePushGuardService()
        updateForegroundInboxPolling()
        startSavedDeviceMonitor()
    }

    fun onAppStopped() {
        appIsVisible = false
        foregroundInboxPollJob?.cancel()
        foregroundInboxPollJob = null
        sendMobilePresence(background = true)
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
        activeProbeGen = probeGeneration.incrementAndGet()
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
            record("开始连接 mode=${entry.connectionMode.wireName} passwordProvided=${entry.savedPin.isNotEmpty()} ${networkSummary()}")
        }
        val options = if (source == "scan" && entry.isLanPairing) entry.connectionOptions().toString() else connectionOptions(entry)
        val shouldUseCloudSession = cloudAccount.state.value.isLoggedIn &&
            (entry.connectionMode == ConnectionMode.DINGPIN || entry.savedPin.isBlank())
        if (shouldUseCloudSession) {
            val allowRelay = entry.connectionMode == ConnectionMode.DINGPIN &&
                !entry.isLanPairing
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
        _hostUnlocking.value = false
        _hostUnlockFeedback.value = null
        _hasSavedUnlockCredential.value = false
        pendingUnlockRequestId = null
        pendingUnlockSavePassword = null
        unlockTimeoutJob?.cancel()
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

    private fun adoptPendingRemoteWindowFromVideo(target: RemoteWindowTarget, width: Int, height: Int) {
        if (!_inRemoteWorkspace.value || pausedRemoteTargetForBackground != null) return
        if (pendingWindowTarget != target) return
        if (_windowTopology.value.none { it.windowId == target.windowId }) {
            _windowTopology.value = listOf(
                WindowTopologyItem(
                    windowId = target.windowId,
                    parentWindowId = 0,
                    kind = 0,
                    relX = 0f,
                    relY = 0f,
                    width = width.coerceAtLeast(1).toFloat(),
                    height = height.coerceAtLeast(1).toFloat(),
                    title = _pendingRemoteTitle.value ?: L10n.t("ws.full_desktop_title"),
                    iconPngB64 = "",
                    bundleId = target.bundleId
                )
            )
        }
        knownNormalWindowIds = knownNormalWindowIds + target.windowId
        clearPendingWindowSelection()
        if (_activeWindowId.value != target.windowId) {
            releaseRemoteDrag()
            _touchFeedback.value = null
            _stickyModifiers.value = 0
            _rightClickArmed.value = false
            _touchMode.value = savedTouchMode(target.windowId)
            _activeWindowId.value = target.windowId
            if (_connectionPhase.value.isConnected && runtimeHandle != 0L) {
                OpenUUNativeBridge.nativeSendDingPinExt(
                    runtimeHandle, "mobile_focus_window",
                    JSONObject().put("windowId", target.windowId.toUInt().toLong()).toString()
                )
                syncMagneticSnapMode(_touchMode.value == TouchMode.DIRECT_TOUCH)
            }
            bindLayout()
        }
        if (width > 0 && height > 0) {
            val nextDims = width to height
            if (_videoDimensions.value != nextDims) _videoDimensions.value = nextDims
        }
        if (_videoStage.value != "ws.video_ready") {
            val generation = decoderGeneration
            val windowId = target.windowId
            startupRetry?.cancel()
            startupRetry = viewModelScope.launch {
                for (wait in listOf(1500L, 3000L)) {
                    delay(wait)
                    if (activeWindowIdAtomic != windowId || _videoStage.value == "ws.video_ready") break
                    if (_videoStage.value != "ws.video_recovering") requestKeyframeForWindow(windowId)
                }
                delay(5_000L)
                if (generation == decoderGeneration && activeWindowIdAtomic == windowId && _inRemoteWorkspace.value &&
                    _videoStage.value != "ws.video_ready") startupFailed("ws.picture_timeout")
            }
        }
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
                    "agent" -> {
                        val sid = data.getQueryParameter("session").orEmpty().ifBlank {
                            intent.getStringExtra("agent_session_id").orEmpty()
                        }
                        if (sid.isNotBlank()) {
                            _pendingOpenAgentSessionId.value = sid
                        }
                        if (_inRemoteWorkspace.value) exitRemoteToMonitor()
                        if (!_connectionPhase.value.isConnected && !_connectionPhase.value.isConnecting) {
                            val lastID = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
                            val candidate = _deviceBook.value.firstOrNull { it.id == lastID }
                                ?: _deviceBook.value.maxByOrNull { it.lastConnectedMs }
                            if (candidate != null) connectToDeviceBookEntry(candidate)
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

    fun currentHostVaultKey(): String =
        _identitySnapshot.value.lastConnectedPeer.ifBlank { _hostName.value.trim() }

    fun isBiometricUnlockAvailable(): Boolean =
        app.dingpin.remote.core.security.BiometricHostVault.isBiometricAvailable(appContext)

    fun refreshSavedUnlockCredential() {
        val key = currentHostVaultKey()
        _hasSavedUnlockCredential.value = key.isNotBlank() &&
            app.dingpin.remote.core.security.BiometricHostVault.hasSavedPassword(appContext, key)
    }

    fun clearHostUnlockFeedback() {
        _hostUnlockFeedback.value = null
    }

    fun clearSavedUnlockCredential() {
        val key = currentHostVaultKey()
        if (key.isNotBlank()) {
            app.dingpin.remote.core.security.BiometricHostVault.clearPassword(appContext, key)
        }
        _hasSavedUnlockCredential.value = false
        showToast("已清除本机保存的指纹解锁密码")
    }

    private fun persistLearnedWolMacAddress(mac: String) {
        val currentId = prefs.getString(KEY_LAST_DEVICE, "").orEmpty()
        val entries = _deviceBook.value
        val match = entries.firstOrNull {
            (currentId.isNotBlank() && (it.id == currentId || it.remoteDeviceId == currentId || it.deviceCode == currentId || it.endpointId == currentId))
        } ?: entries.firstOrNull {
            val target = _savedTargetInput.value.trim()
            target.isNotBlank() && (it.target == target || it.deviceCode == target)
        } ?: return
        if (match.wolMacAddress.equals(mac, ignoreCase = true)) return
        val updated = deviceBookRepo.upsert(match.copy(wolMacAddress = mac))
        _deviceBook.value = updated
    }

    fun wakeSavedDeviceOnLan(entry: DeviceBookEntry) {
        val mac = app.dingpin.remote.core.network.WakeOnLanSender.normalizeMacAddress(entry.wolMacAddress)
        if (mac.isNullOrBlank()) {
            showToast("请先连上该电脑一次以自动记录网卡地址")
            return
        }
        viewModelScope.launch(Dispatchers.IO) {
            val sent = app.dingpin.remote.core.network.WakeOnLanSender.sendWakePacket(
                macAddress = mac,
                lanAddress = entry.lanAddress
            )
            withContext(Dispatchers.Main) {
                if (sent) {
                    showToast("已发送局域网唤醒包（WoL），等待电脑唤醒…")
                } else {
                    showToast("发送局域网唤醒包失败，请确认手机与电脑在同一 Wi-Fi")
                }
            }
            if (sent) {
                delay(3200L)
                withContext(Dispatchers.Main) {
                    probeSavedDevices()
                }
            }
        }
    }

    fun unlockHostWithPassword(password: String, saveForBiometric: Boolean = false) {
        if (password.isEmpty()) {
            _hostUnlockFeedback.value = "请输入电脑锁屏密码"
            return
        }
        if (!_allowControl.value) {
            _hostUnlockFeedback.value = "当前为只读观看模式，无法解锁电脑"
            return
        }
        val reqId = java.util.UUID.randomUUID().toString()
        pendingUnlockRequestId = reqId
        pendingUnlockSavePassword = if (saveForBiometric) password else null
        _hostUnlocking.value = true
        _hostUnlockFeedback.value = null
        val payload = JSONObject().apply {
            put("requestId", reqId)
            put("password", password)
        }.toString()
        sendDingPinExt("unlock_host", payload)
        unlockTimeoutJob?.cancel()
        unlockTimeoutJob = viewModelScope.launch {
            delay(6500L)
            if (pendingUnlockRequestId == reqId && _hostUnlocking.value) {
                _hostUnlocking.value = false
                pendingUnlockSavePassword = null
                _hostUnlockFeedback.value = "等待电脑响应超时：请确认电脑端 Tally 为最新版本且网络正常"
            }
        }
    }

    fun lockHostScreen() {
        if (!_allowControl.value) return
        sendDingPinExt("lock_host", "{}")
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

    private var capabilities: LayoutCapabilities? = null
    private var binding: LayoutReport? = null
    private var revision = 0L
    private var queryId: String? = null
    private var pendingId: String? = null
    private var pendingChoice: LayoutChoice? = null
    private var nextChoice: LayoutChoice? = null
    private var preferenceKey: String? = null
    private var layoutTimeout: Job? = null
    private val _layoutMessage = MutableStateFlow("")
    val layoutMessage = _layoutMessage.asStateFlow()
    private val _layoutReady = MutableStateFlow(false)
    val layoutReady = _layoutReady.asStateFlow()
    private val _canRestore = MutableStateFlow(false)
    val canRestore = _canRestore.asStateFlow()

    private fun bindLayout() {
        layoutTimeout?.cancel()
        binding = null
        preferenceKey = null
        pendingChoice = null
        pendingId = null
        nextChoice = null
        queryId = null
        _canRestore.value = false
        _layoutReady.value = false
        _maximizeWindow.value = false
        _snugSpec.value = _snugSpec.value.copy(enabled = false)
        _layoutMessage.value = ""
        _supportsVirtualDisplay.value = capabilities?.supportsDedicatedDisplay == true
        _supportsWindowMaximize.value = capabilities?.supportsMaximize == true
        val window = _activeWindowId.value
        if (!_connectionPhase.value.isConnected || runtimeHandle == 0L || !_allowControl.value ||
            window == 0 || window == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) return
        if (capabilities?.protocolVersion != 1) {
            _layoutMessage.value = "layout.update"
            return
        }
        queryLayout()
        waitForLayout()
    }

    fun refreshLayoutIfNeeded() {
        if (!_allowControl.value || capabilities?.protocolVersion != 1 || _activeWindowId.value == 0 ||
            _activeWindowId.value == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) return
        if (_layoutMessage.value == "layout.wait" || (binding != null && !_layoutReady.value)) queryLayout()
    }

    private fun queryLayout() {
        if (runtimeHandle == 0L || !_connectionPhase.value.isConnected) return
        queryId = UUID.randomUUID().toString()
        val body = JSONObject().put("action", "query").put("requestId", queryId)
            .put("protocolVersion", 1).put("windowId", _activeWindowId.value.toUInt().toLong())
        OpenUUNativeBridge.nativeSendDingPinExt(runtimeHandle, "window_layout", body.toString())
    }

    private fun waitForLayout() {
        layoutTimeout?.cancel()
        _layoutMessage.value = "layout.pending"
        layoutTimeout = viewModelScope.launch {
            delay(5000)
            _layoutMessage.value = "layout.wait"
            delay(7000)
            queryLayout()
        }
    }

    fun setDisplayMode(mode: String) = chooseLayout(if (mode == "dedicated") LayoutChoice.DEDICATED else LayoutChoice.ORIGINAL, persist = true)
    fun setMaximizeWindow(enabled: Boolean) = chooseLayout(if (enabled) LayoutChoice.MAXIMIZE else LayoutChoice.ORIGINAL, persist = true)
    fun requestRestoreAllHostWindows() = chooseLayout(LayoutChoice.RESTORE, persist = true)

    private fun chooseLayout(choice: LayoutChoice, persist: Boolean = true) {
        if (!_canRestore.value || (!_layoutReady.value && choice != LayoutChoice.RESTORE) ||
            (choice == LayoutChoice.DEDICATED && !_supportsVirtualDisplay.value) ||
            (choice == LayoutChoice.MAXIMIZE && !_supportsWindowMaximize.value)) return
        nextChoice = choice
        nextChoicePersist = persist
        submitLayout()
    }

    private fun submitLayout() {
        val state = binding ?: return
        val choice = nextChoice ?: return
        if (pendingId != null || !_connectionPhase.value.isConnected || runtimeHandle == 0L ||
            state.windowId != _activeWindowId.value.toUInt().toLong() || !_allowControl.value) return
        val id = UUID.randomUUID().toString()
        val body = JSONObject().put("requestId", id).put("protocolVersion", 1).put("windowId", state.windowId)
            .put("layoutSessionId", state.layoutSessionId).put("targetEpoch", state.targetEpoch)
        if (choice == LayoutChoice.RESTORE) {
            body.put("action", "restore").put("scope", "session")
        } else {
            val dedicated = choice == LayoutChoice.DEDICATED
            body.put("action", "set").put("mode", if (dedicated) "dedicated" else "original")
                .put("maximize", choice == LayoutChoice.MAXIMIZE)
            if (dedicated) {
                val current = _snugSpec.value
                if (current.canvasWidthDp < 180 || current.canvasHeightDp < 180) return
                val spec = if (!current.followRotation && !current.isTablet && current.canvasWidthDp > current.canvasHeightDp)
                    current.copy(canvasWidthDp = current.canvasHeightDp, canvasHeightDp = current.canvasWidthDp) else current
                body.put("viewport", JSONObject().put("canvasWidthPt", spec.canvasWidthDp).put("canvasHeightPt", spec.canvasHeightDp)
                    .put("devicePixelRatio", spec.densityScale).put("deviceKind", spec.deviceKind)
                    .put("preferredBaseWidth", spec.preferredBaseWidth).put("fontZoomSteps", spec.fontZoomSteps))
            }
        }
        body.put("clientRevision", ++revision)
        queryId = null
        pendingId = id
        pendingChoice = choice
        pendingLayoutAutoDefault = !nextChoicePersist
        nextChoice = null
        nextChoicePersist = true
        waitForLayout()
        OpenUUNativeBridge.nativeSendDingPinExt(runtimeHandle, "window_layout", body.toString())
    }

    private fun receiveLayout(state: LayoutReport) {
        if (!_allowControl.value || state.windowId != _activeWindowId.value.toUInt().toLong() || state.protocolVersion != 1) return
        val overridden = state.phase == "user_overridden"
        val previous = binding
        if (state.requestId != queryId && state.requestId != pendingId && !(overridden && previous != null && pendingId == null)) return
        if (previous != null && !state.isNewer(previous)) return
        if (state.reason == "stale_target" || state.bundleId.isEmpty()) {
            _layoutMessage.value = "layout.wait"
            return
        }
        if (state.layoutSessionId.isBlank() || state.targetEpoch <= 0) return
        binding = state
        if (state.result == "pending") return
        layoutTimeout?.cancel()
        val choice = pendingChoice
        val wasAutoDefault = pendingLayoutAutoDefault
        pendingChoice = null
        pendingLayoutAutoDefault = false
        pendingId = null
        queryId = null
        if (previous == null && currentHostId.isNotBlank()) preferenceKey = "remote.windowLayout.v1.$currentHostId.${state.bundleId}"
        _snugSpec.value = _snugSpec.value.copy(enabled = state.effectiveMode == "dedicated")
        _maximizeWindow.value = state.maximizeActive
        _canRestore.value = state.allowControl
        _layoutReady.value = state.allowControl && state.adjustable && !state.restorePending
        _layoutMessage.value = state.message
        if (state.message.isNotBlank() && !(wasAutoDefault && state.message == "layout.limited")) {
            showToast(L10n.t(state.message))
        }
        if (!_layoutReady.value || overridden) {
            nextChoice = null
            return
        }
        if (!state.success) return submitLayout()
        preferenceKey?.let { key ->
            if (previous == null) {
                val raw = prefs.getString(key, null)
                val saved = LayoutChoice.entries.firstOrNull { it.name.lowercase() == raw }
                if (saved != null && saved != LayoutChoice.RESTORE) {
                    if (!state.matches(saved)) return chooseLayout(saved, persist = false)
                } else if (_supportsVirtualDisplay.value && !state.matches(LayoutChoice.DEDICATED)) {
                    // Default single-window remote sessions to Mobile Fit (dedicated) unless user explicitly chose original.
                    return chooseLayout(LayoutChoice.DEDICATED, persist = false)
                }
            }
            if (choice != null && !wasAutoDefault && state.matches(choice) && state.clientRevision == revision) {
                if (choice == LayoutChoice.RESTORE) prefs.edit().remove(key).apply()
                else prefs.edit().putString(key, choice.name.lowercase()).apply()
            }
        }
        submitLayout()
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

        val payload = JSONObject().apply {
            put("pinId", pinId)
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

    private fun beginVideoStartup(windowId: Int, stage: String = "ws.video_waiting", errorReason: String? = null) {
        startupRetry?.cancel()
        layoutWait?.cancel()
        _captureErrorReason.value = errorReason
        synchronized(videoRouteLock) {
            decoderGeneration = mainVideoDecoder.resetStream()
            activeWindowIdAtomic = windowId
            _videoStage.value = stage
            _videoTelemetry.value = VideoTelemetry()
            _videoDimensions.value = 0 to 0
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
        bindLayout()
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
        if (runtimeHandle == 0L) {
            showToast(L10n.t("mobile.agent.voice_failed_prefix").format("disconnected"))
            return
        }
        val reqId = java.util.UUID.randomUUID().toString()
        val payload = JSONObject()
            .put("request_id", reqId)
            .put("session_id", sessionId)
            .put("agent", agent)
            .put("text", clean)
            .put("submit", submit)
            .put("source", "voice_draft")
            .toString()
        sendDingPinExt("agent_voice_reply", payload)
    }

    fun markAgentSessionHandled(sessionId: String) {
        if (sessionId.isBlank()) return
        val payload = JSONObject().put("session_id", sessionId).toString()
        sendDingPinExt("agent_mark_handled", payload)
        _agentHookSessions.value = _agentHookSessions.value.map { s ->
            if (s.sessionId == sessionId && s.needsAttention) s.copy(phase = "completed") else s
        }
    }

    fun dismissAgentSession(sessionId: String) {
        if (sessionId.isBlank()) return
        val payload = JSONObject().put("session_id", sessionId).toString()
        sendDingPinExt("agent_dismiss_session", payload)
        _agentHookSessions.value = _agentHookSessions.value.filterNot { it.sessionId == sessionId }
    }

    fun clearAgentSessions(keepWorking: Boolean = false) {
        val payload = JSONObject().put("keep_working", keepWorking).toString()
        sendDingPinExt("agent_clear_sessions", payload)
        _agentHookSessions.value = if (keepWorking) {
            _agentHookSessions.value.filter { it.isWorking }
        } else {
            emptyList()
        }
    }

    val isConnectedToHostForVoice: Boolean
        get() = runtimeHandle != 0L && _connectionPhase.value.isConnected

    fun requestHostVoiceTranscription(
        wavBytes: ByteArray,
        localeTag: String = java.util.Locale.getDefault().toLanguageTag(),
        onResult: (ok: Boolean, text: String, error: String) -> Unit
    ) {
        if (runtimeHandle == 0L || !_connectionPhase.value.isConnected) {
            onResult(false, "", "host_disconnected")
            return
        }
        val reqId = java.util.UUID.randomUUID().toString()
        hostTranscribeCallbacks[reqId] = onResult
        val b64 = android.util.Base64.encodeToString(wavBytes, android.util.Base64.NO_WRAP)
        val payload = JSONObject()
            .put("request_id", reqId)
            .put("locale", localeTag)
            .put("audio_wav_b64", b64)
            .toString()
        sendDingPinExt("agent_voice_transcribe", payload)
        viewModelScope.launch {
            kotlinx.coroutines.delay(14_000L)
            val stale = hostTranscribeCallbacks.remove(reqId)
            if (stale != null) {
                withContext(Dispatchers.Main.immediate) {
                    stale(false, "", "transcribe_timeout")
                }
            }
        }
    }

    fun openAgentSessionRemote(session: MobileAgentHookSession) {
        val apps = _remoteApps.value
        // 1. Exact window ID match from host snapshot
        val wid = session.matchedWindowId?.toInt() ?: 0
        if (wid > 0) {
            val byWin = apps.firstOrNull { app -> app.windows.any { it.windowId == wid } }
            if (byWin != null) {
                openHostApp(byWin, windowId = wid)
                return
            }
        }
        // 2. Exact bundle ID match
        if (session.matchedBundleId.isNotBlank()) {
            val byBundle = apps.firstOrNull { it.bundleId.equals(session.matchedBundleId, ignoreCase = true) }
            if (byBundle != null) {
                openHostApp(byBundle)
                return
            }
        }
        // 3. Project/title match across running app window titles (covers CLI agents inside terminals/IDEs)
        val projectNeedle = session.projectName.trim().lowercase()
        if (projectNeedle.length >= 2) {
            for (app in apps) {
                val winMatch = app.windows.firstOrNull { it.title.lowercase().contains(projectNeedle) }
                if (winMatch != null) {
                    openHostApp(app, windowId = winMatch.windowId)
                    return
                }
            }
        }
        // 4. Fallback app name/bundle substring match
        val needles = listOf(session.agent, session.displayAgentName, session.projectName)
            .map { it.lowercase() }
            .filter { it.isNotBlank() }
        val match = apps.firstOrNull { app ->
            val hay = "${app.name} ${app.bundleId}".lowercase()
            needles.any { hay.contains(it) }
        }
        if (match != null) {
            openHostApp(match)
        } else {
            openFullDesktopFallback()
        }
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

    fun clearTouchFeedback() {
        _touchFeedback.value = null
    }

    fun syncMagneticSnapMode(enabled: Boolean) {
        val isDesktop = _activeWindowId.value == OpenUUConstants.FULL_DESKTOP_WINDOW_ID ||
            _activeAdaptState.value.bundleId == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID
        val macNativeGestures = prefs.getBoolean("mac_native_gestures", false)
        val payload = JSONObject().apply {
            put("magneticSnapEnabled", enabled && !isDesktop)
            put("macNativeGesturesEnabled", macNativeGestures)
        }.toString()
        sendDingPinExt("touch_native_config", payload)
    }

    fun refreshRemotePreferences() {
        syncMagneticSnapMode(_touchMode.value == TouchMode.DIRECT_TOUCH)
        sendCurrentStreamQuality()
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

    val deviceMaxRefreshRate: Int get() = displayFps

    fun isHighFpsAllowed(): Boolean {
        val cloud = cloudAccount.state.value
        if (!cloud.isCloudEnabled || !cloud.isLoggedIn) return true
        return cloud.isPro || cloud.entitlement.features.highFps
    }

    fun isHighFpsLimitedFree(): Boolean {
        val cloud = cloudAccount.state.value
        if (!cloud.isCloudEnabled || !cloud.isLoggedIn || cloud.isPro) return false
        return cloud.entitlement.features.highFps && cloud.entitlement.features.highFpsLimitedFree
    }

    fun setHighRefreshEnabled(enabled: Boolean) {
        if (enabled && !isHighFpsAllowed()) return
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
        val link = _linkQuality.value
        val preset = _streamQualityPreset.value
        val highFpsAllowed = isHighFpsAllowed()
        val resolved = preset.resolveForLink(
            link,
            highRefreshEnabled = _highRefreshEnabled.value && displayFps > 60 && highFpsAllowed,
            highFpsAllowed = highFpsAllowed
        )
        val allowUnlimited = prefs.getBoolean("unlimited_direct_quality", false) && highFpsAllowed
        val useUnlimited = allowUnlimited && !link.isRelay && preset != StreamQualityPreset.SMOOTH && preset != StreamQualityPreset.LOW
        val fps = resolved.maxFps.coerceAtMost(displayFps)
        mainVideoDecoder.setTargetFrameRate(fps)
        OpenUUNativeBridge.nativeSendStreamQuality(
            runtimeHandle,
            if (useUnlimited) 99 else resolved.qualityMode,
            if (useUnlimited) 0 else resolved.maxLongEdge,
            fps,
            if (useUnlimited) 0 else resolved.maxBitrateKbps,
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

    fun setSnugDensity(preset: SnugDensityPreset) {
        val cur = _snugSpec.value
        val next = cur.copy(densityPreset = preset)
        _snugSpec.value = next
        prefs.edit()
            .putString(KEY_SNUG_DENSITY, preset.name.lowercase())
            .apply()
    }

    fun toggleSnugFollowRotation() {
        val next = !_snugSpec.value.followRotation
        _snugSpec.value = _snugSpec.value.copy(followRotation = next)
        prefs.edit().putBoolean(KEY_SNUG_FOLLOW_ROTATION, next).apply()
    }

    fun syncSnugViewport(
        canvasWidthDp: Float = _snugSpec.value.canvasWidthDp,
        canvasHeightDp: Float = _snugSpec.value.canvasHeightDp,
        densityScale: Float = _snugSpec.value.densityScale,
        isTablet: Boolean = _snugSpec.value.isTablet,
    ) {
        val updated = _snugSpec.value.copy(
            canvasWidthDp = canvasWidthDp,
            canvasHeightDp = canvasHeightDp,
            densityScale = densityScale,
            isTablet = isTablet,
            targetWindowId = activeWindowIdAtomic
        )
        _snugSpec.value = updated
        if (nextChoice != null) submitLayout()
        else if (updated.enabled && (pendingChoice == null || pendingChoice == LayoutChoice.DEDICATED)) {
            chooseLayout(LayoutChoice.DEDICATED)
        }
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
            record("开始链路检测 ${networkSummary()}")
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
                capabilities = null
                revision = 0
                bindLayout()
                refreshIdentityAndBook()
                hevcFailedThisSession = false
                // Remote playback is disabled on Android. Local transcription is independent.
                OpenUUNativeBridge.nativeSendAudioControl(runtimeHandle, enabled = false, muteHost = false)
                sendCurrentStreamQuality()
                sendMobilePresence(background = !appIsVisible)
                updateForegroundInboxPolling()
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
        activeProbeGen = probeGeneration.incrementAndGet()
        val entry = pendingConnection ?: return
        val matchedId = entry.id.ifBlank {
            _deviceBook.value.firstOrNull { candidate ->
                (entry.endpointId.isNotBlank() && candidate.endpointId.equals(entry.endpointId, ignoreCase = true)) ||
                    (entry.target.isNotBlank() && candidate.target.equals(entry.target, ignoreCase = true))
            }?.id.orEmpty()
        }
        if (matchedId.isBlank()) return
        recentOfflineOverrides[matchedId] = System.currentTimeMillis()
        val existing = _probeResults.value[matchedId]
        _probeResults.value = _probeResults.value + (
            matchedId to DeviceProbeResult(
                id = matchedId,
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
                            timestampMs = event.timestampMs,
                            hideDetails = _alertHideDetailsEnabled.value
                        )
                    }
                    if (isAgent) {
                        requestAgentHooksFeed()
                    }
                }
            }
            is ControlEvent.DingPinExt -> handleDingPinExtension(event.kind, event.payloadJson)
            is ControlEvent.FsResponse -> handleRemoteFsResponse(event)
            is ControlEvent.TermOpened -> {
                if (event.sessionId == remoteTermSessionId) {
                    _remoteTermConnecting.value = false
                    if (event.ok) {
                        _remoteTermConnected.value = true
                        _remoteTermError.value = null
                        if (event.cwd.isNotBlank()) _remoteTermCwd.value = event.cwd
                    } else {
                        _remoteTermConnected.value = false
                        _remoteTermError.value = localizedRemoteToolsError(event.error)
                    }
                }
            }
            is ControlEvent.TermData -> {
                if (event.sessionId == remoteTermSessionId && event.dataB64.isNotEmpty()) {
                    val raw = runCatching { android.util.Base64.decode(event.dataB64, android.util.Base64.DEFAULT) }.getOrNull()
                    if (raw != null && raw.isNotEmpty()) {
                        appendRemoteTermOutput(raw)
                        sendTermCommand(
                            JSONObject()
                                .put("cmd", "credit")
                                .put("session_id", remoteTermSessionId)
                                .put("add_bytes", raw.size)
                        )
                    }
                }
            }
            is ControlEvent.TermClosed -> {
                if (event.sessionId == remoteTermSessionId) {
                    _remoteTermConnecting.value = false
                    _remoteTermConnected.value = false
                    _remoteTermOutput.value += "\n[${L10n.t("mobile.term.closed")} (code ${event.exitCode})]\n"
                }
            }
            else -> Unit
        }
    }

    private fun localizedRemoteToolsError(raw: String): String = when (raw) {
        "remote_terminal_disabled" -> L10n.t("mobile.term.disabled")
        "remote_files_disabled" -> L10n.t("mobile.files.disabled")
        "protected_path" -> L10n.t("mobile.files.protected")
        else -> raw
    }

    private fun sendTermCommand(json: JSONObject) {
        if (runtimeHandle == 0L) return
        OpenUUNativeBridge.nativeSendTermCommandJson(runtimeHandle, json.toString())
    }

    private fun sendFsRequest(json: JSONObject) {
        if (runtimeHandle == 0L) return
        OpenUUNativeBridge.nativeSendFsRequestJson(runtimeHandle, json.toString())
    }

    fun openRemoteTerminal(cwd: String? = null, cols: Int = 80, rows: Int = 24) {
        if (runtimeHandle == 0L) return
        if (remoteTermSessionId.isNotEmpty()) {
            sendTermCommand(JSONObject().put("cmd", "close").put("session_id", remoteTermSessionId))
        }
        val sid = "and-${UUID.randomUUID().toString().take(8)}"
        remoteTermSessionId = sid
        _remoteTermConnected.value = false
        _remoteTermConnecting.value = true
        _remoteTermError.value = null
        _remoteTermCwd.value = cwd.orEmpty()
        sendTermCommand(
            JSONObject()
                .put("cmd", "open")
                .put("session_id", sid)
                .put("cwd", cwd.orEmpty())
                .put("cols", cols)
                .put("rows", rows)
        )
    }

    fun sendRemoteTerminalInput(text: String) {
        sendRemoteTerminalRawBytes(text.toByteArray(StandardCharsets.UTF_8))
    }

    fun sendRemoteTerminalRawBytes(bytes: ByteArray) {
        if (remoteTermSessionId.isEmpty() || !_remoteTermConnected.value || bytes.isEmpty()) return
        val b64 = android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)
        sendTermCommand(
            JSONObject()
                .put("cmd", "data")
                .put("session_id", remoteTermSessionId)
                .put("data_b64", b64)
        )
    }

    fun resizeRemoteTerminal(cols: Int, rows: Int) {
        if (remoteTermSessionId.isEmpty() || !_remoteTermConnected.value) return
        sendTermCommand(
            JSONObject()
                .put("cmd", "resize")
                .put("session_id", remoteTermSessionId)
                .put("cols", cols.coerceAtLeast(20))
                .put("rows", rows.coerceAtLeast(6))
        )
    }

    fun closeRemoteTerminal() {
        if (remoteTermSessionId.isEmpty()) return
        sendTermCommand(JSONObject().put("cmd", "close").put("session_id", remoteTermSessionId))
        remoteTermSessionId = ""
        _remoteTermConnected.value = false
        _remoteTermConnecting.value = false
    }

    fun clearRemoteTerminalOutput() {
        _remoteTermOutput.value = ""
    }

    private fun appendRemoteTermOutput(bytes: ByteArray) {
        val raw = String(bytes, StandardCharsets.UTF_8)
        val cleaned = raw
            .replace("\r\n", "\n")
            .replace(ANSI_ESCAPE_REGEX, "")
            .replace("\r", "")
        val next = _remoteTermOutput.value + cleaned
        _remoteTermOutput.value = if (next.length > 100_000) next.takeLast(80_000) else next
    }

    private fun handleRemoteFsResponse(resp: ControlEvent.FsResponse) {
        pendingFsResponses.remove(resp.requestId)?.complete(resp)
        if (resp.requestId == latestFsListRequestId) {
            _remoteFsLoading.value = false
            if (resp.ok) {
                _remoteFsError.value = null
                _remoteFsPath.value = resp.resolvedPath.ifEmpty { _remoteFsPath.value }
                _remoteFsParentPath.value = resp.parentPath
                _remoteFsEntries.value = resp.entries
            } else {
                _remoteFsError.value = localizedRemoteToolsError(resp.error)
            }
        }
    }

    private suspend fun awaitFsRequest(payload: JSONObject): ControlEvent.FsResponse? {
        if (runtimeHandle == 0L) return null
        val reqId = UUID.randomUUID().toString()
        payload.put("request_id", reqId)
        val deferred = CompletableDeferred<ControlEvent.FsResponse>()
        pendingFsResponses[reqId] = deferred
        sendFsRequest(payload)
        return withTimeoutOrNull(15_000L) { deferred.await() }.also {
            pendingFsResponses.remove(reqId)
        }
    }

    fun listRemoteDirectory(path: String = _remoteFsPath.value) {
        if (runtimeHandle == 0L) return
        val reqId = UUID.randomUUID().toString()
        latestFsListRequestId = reqId
        _remoteFsLoading.value = true
        _remoteFsError.value = null
        sendFsRequest(
            JSONObject()
                .put("request_id", reqId)
                .put("op", "list_dir")
                .put("path", path)
        )
    }

    fun createRemoteFolder(name: String) {
        val trimmed = name.trim()
        val cur = _remoteFsPath.value
        if (trimmed.isEmpty() || cur.isEmpty()) return
        val sep = if (cur.contains('\\')) "\\" else "/"
        val target = if (cur.endsWith(sep)) "$cur$trimmed" else "$cur$sep$trimmed"
        viewModelScope.launch(Dispatchers.IO) {
            val resp = awaitFsRequest(JSONObject().put("op", "mkdir").put("path", target))
            if (resp?.ok == true) {
                listRemoteDirectory(cur)
            } else {
                _remoteFsError.value = localizedRemoteToolsError(resp?.error ?: "mkdir_failed")
            }
        }
    }

    fun renameRemoteEntry(entry: RemoteFsEntry, newName: String) {
        val trimmed = newName.trim()
        if (trimmed.isEmpty()) return
        val sep = if (entry.path.contains('\\')) "\\" else "/"
        val idx = entry.path.lastIndexOf(sep)
        val parent = if (idx > 0) entry.path.substring(0, idx) else _remoteFsPath.value
        val dest = if (parent.endsWith(sep)) "$parent$trimmed" else "$parent$sep$trimmed"
        viewModelScope.launch(Dispatchers.IO) {
            val resp = awaitFsRequest(
                JSONObject()
                    .put("op", "rename")
                    .put("path", entry.path)
                    .put("dest_path", dest)
            )
            if (resp?.ok == true) {
                listRemoteDirectory(_remoteFsPath.value)
            } else {
                _remoteFsError.value = localizedRemoteToolsError(resp?.error ?: "rename_failed")
            }
        }
    }

    fun deleteRemoteEntry(entry: RemoteFsEntry) {
        viewModelScope.launch(Dispatchers.IO) {
            val resp = awaitFsRequest(JSONObject().put("op", "delete").put("path", entry.path))
            if (resp?.ok == true) {
                listRemoteDirectory(_remoteFsPath.value)
            } else {
                _remoteFsError.value = localizedRemoteToolsError(resp?.error ?: "delete_failed")
            }
        }
    }

    fun uploadUriToRemote(uri: android.net.Uri) {
        val curDir = _remoteFsPath.value
        if (curDir.isEmpty()) return
        viewModelScope.launch(Dispatchers.IO) {
            val resolver = appContext.contentResolver
            var displayName = "upload.bin"
            var totalSize = 0L
            resolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                    val sizeIdx = cursor.getColumnIndex(android.provider.OpenableColumns.SIZE)
                    if (nameIdx >= 0) displayName = cursor.getString(nameIdx)?.ifBlank { displayName } ?: displayName
                    if (sizeIdx >= 0) totalSize = cursor.getLong(sizeIdx)
                }
            }
            val sep = if (curDir.contains('\\')) "\\" else "/"
            val remoteDest = if (curDir.endsWith(sep)) "$curDir$displayName" else "$curDir$sep$displayName"
            _remoteFsError.value = null
            _remoteFsTransferLabel.value = L10n.t("mobile.files.transferring").replace("%@", displayName)
            _remoteFsTransferProgress.value = 0f
            try {
                resolver.openInputStream(uri)?.use { input ->
                    val buf = ByteArray(256 * 1024)
                    var offset = 0L
                    while (true) {
                        val read = input.read(buf)
                        val isFirst = offset == 0L
                        if (read <= 0 && !isFirst) break
                        val slice = if (read > 0) buf.copyOf(read) else ByteArray(0)
                        val b64 = android.util.Base64.encodeToString(slice, android.util.Base64.NO_WRAP)
                        val resp = awaitFsRequest(
                            JSONObject()
                                .put("op", "write_chunk")
                                .put("path", remoteDest)
                                .put("offset", offset)
                                .put("data_b64", b64)
                                .put("truncate", isFirst)
                        )
                        if (resp?.ok != true) {
                            _remoteFsError.value = localizedRemoteToolsError(resp?.error ?: "write_failed")
                            return@launch
                        }
                        offset += slice.size
                        if (totalSize > 0L) {
                            _remoteFsTransferProgress.value = (offset.toFloat() / totalSize.toFloat()).coerceIn(0f, 1f)
                        }
                        if (read < buf.size) break
                    }
                    showToast(L10n.t("mobile.files.upload_done"))
                    listRemoteDirectory(curDir)
                } ?: run {
                    _remoteFsError.value = "Unable to open selected file"
                }
            } finally {
                _remoteFsTransferLabel.value = null
                _remoteFsTransferProgress.value = 0f
            }
        }
    }

    fun downloadRemoteFileToUri(entry: RemoteFsEntry, destUri: android.net.Uri) {
        if (entry.isDir) return
        viewModelScope.launch(Dispatchers.IO) {
            _remoteFsError.value = null
            _remoteFsTransferLabel.value = L10n.t("mobile.files.transferring").replace("%@", entry.name)
            _remoteFsTransferProgress.value = 0f
            try {
                appContext.contentResolver.openOutputStream(destUri)?.use { output ->
                    var offset = 0L
                    val chunkSize = 256 * 1024
                    while (true) {
                        val resp = awaitFsRequest(
                            JSONObject()
                                .put("op", "read_chunk")
                                .put("path", entry.path)
                                .put("offset", offset)
                                .put("length", chunkSize)
                        )
                        if (resp?.ok != true) {
                            _remoteFsError.value = localizedRemoteToolsError(resp?.error ?: "read_failed")
                            return@launch
                        }
                        val data = if (resp.dataB64.isNotEmpty()) {
                            android.util.Base64.decode(resp.dataB64, android.util.Base64.DEFAULT)
                        } else {
                            ByteArray(0)
                        }
                        if (data.isNotEmpty()) {
                            output.write(data)
                            offset += data.size
                        }
                        val total = maxOf(entry.size, resp.totalSize)
                        if (total > 0L) {
                            _remoteFsTransferProgress.value = (offset.toFloat() / total.toFloat()).coerceIn(0f, 1f)
                        }
                        if (resp.eof || data.isEmpty()) break
                    }
                    output.flush()
                    showToast(L10n.t("mobile.files.download_done"))
                } ?: run {
                    _remoteFsError.value = "Unable to open destination file"
                }
            } finally {
                _remoteFsTransferLabel.value = null
                _remoteFsTransferProgress.value = 0f
            }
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
                val changed = capabilities != snap.windowLayout || _allowControl.value != snap.allowControl
                capabilities = snap.windowLayout
                _lastWatchSync.value = System.currentTimeMillis()
                _allowControl.value = snap.allowControl
                if (changed) bindLayout()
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
                refreshSavedUnlockCredential()
                val learnedMac = app.dingpin.remote.core.network.WakeOnLanSender.normalizeMacAddress(snap.wolMacAddress)
                if (!learnedMac.isNullOrBlank()) {
                    persistLearnedWolMacAddress(learnedMac)
                }
                _hostDisplayAsleep.value = snap.hostDisplayAsleep
                pendingVisit = pendingVisit?.takeIf { validVisit(it, it.pin, it.window) }
                _keepAwakeActive.value = snap.keepAwakeActive
                val curSel = _selectedPinId.value
                if (curSel != null && appOnlyPins.none { it.id == curSel }) {
                    _selectedPinId.value = null
                }
                resolveWatchNotification()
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
                val previous = _agentHookSessions.value
                _agentHookSessions.value = feed.sessions
                val maxTs = feed.sessions.maxOfOrNull { it.updatedAtMs } ?: 0L
                if (lastAgentFeedHydratedHostId != currentHostId) {
                    lastAgentFeedHydratedHostId = currentHostId
                    lastAgentFeedNotifiedMs = maxTs
                } else {
                    val prevById = previous.associateBy { it.sessionId }
                    val freshlyAlertable = feed.sessions.firstOrNull { s ->
                        val prev = prevById[s.sessionId]
                        val isAlertPhase = s.needsAttention || s.phase.equals("completed", ignoreCase = true)
                        isAlertPhase && s.updatedAtMs > lastAgentFeedNotifiedMs &&
                            (prev == null || prev.updatedAtMs < s.updatedAtMs)
                    }
                    if (maxTs > lastAgentFeedNotifiedMs) {
                        lastAgentFeedNotifiedMs = maxTs
                    }
                    if (freshlyAlertable != null) {
                        val dedupKey = "$currentHostId:feed:${freshlyAlertable.sessionId}:${freshlyAlertable.updatedAtMs}"
                        if (seenNotificationKeys.add(dedupKey)) {
                            if (seenNotificationKeys.size > 256) seenNotificationKeys.remove(seenNotificationKeys.first())
                            val title = listOf(freshlyAlertable.displayAgentName, freshlyAlertable.projectName)
                                .filter { it.isNotBlank() }
                                .distinct()
                                .joinToString(" · ")
                            val subtitle = freshlyAlertable.headline.ifBlank { "Agent 会话有新进展" }
                            val body = freshlyAlertable.fullReplyMarkdown.ifBlank { subtitle }
                            showRemoteBanner(
                                RemoteNotificationBanner(
                                    appBundleId = "app.tally.agent",
                                    title = title,
                                    subtitle = subtitle,
                                    body = body
                                )
                            )
                            WatchAlertNotifier.notifyAgentAlert(
                                appContext,
                                title = title,
                                subtitle = subtitle,
                                body = body,
                                timestampMs = freshlyAlertable.updatedAtMs,
                                sessionId = freshlyAlertable.sessionId,
                                hideDetails = _alertHideDetailsEnabled.value
                            )
                        }
                    }
                }
            }
            "agent_voice_transcribe_result" -> {
                val obj = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val reqId = obj.optString("request_id", "")
                val ok = obj.optBoolean("ok", false)
                val text = obj.optString("text", "")
                val err = obj.optString("error", "")
                val cb = hostTranscribeCallbacks.remove(reqId)
                if (cb != null) {
                    viewModelScope.launch(Dispatchers.Main.immediate) {
                        cb(ok, text, err)
                    }
                }
            }
            "agent_voice_reply_ack" -> {
                val obj = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val ok = obj.optBoolean("ok", false)
                val reason = obj.optString("reason", "")
                if (ok) {
                    showToast(L10n.t("mobile.agent.voice_delivered"))
                } else {
                    val friendly = when (reason) {
                        "accessibility_denied" -> "macOS 缺少辅助功能权限"
                        "control_disabled" -> "电脑端已关闭远程控制"
                        "window_not_found" -> "未找到对应会话窗口"
                        else -> reason.ifBlank { "unknown" }
                    }
                    showToast(L10n.t("mobile.agent.voice_failed_prefix").format(friendly))
                }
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
            "host_power_state" -> {
                val pwr = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val locked = pwr.optBoolean("hostScreenLocked", _hostScreenLocked.value)
                val asleep = pwr.optBoolean("hostDisplayAsleep", false)
                val keepAwake = pwr.optBoolean("keepAwakeActive", _keepAwakeActive.value)
                val reason = pwr.optString("reason", "")
                val wasBlocked = _captureErrorReason.value in setOf("screen_locked", "display_asleep", "system_sleep")
                _hostScreenLocked.value = locked
                _hostDisplayAsleep.value = asleep
                _keepAwakeActive.value = keepAwake
                if (!locked) {
                    _hostUnlocking.value = false
                    _hostUnlockFeedback.value = null
                }
                if (_inRemoteWorkspace.value) {
                    when (reason) {
                        "screen_locked" -> beginVideoStartup(activeWindowIdAtomic, "ws.video_failed", "screen_locked")
                        "display_asleep" -> beginVideoStartup(activeWindowIdAtomic, "ws.video_failed", "display_asleep")
                        "system_sleep" -> beginVideoStartup(activeWindowIdAtomic, "ws.video_failed", "system_sleep")
                        "screen_unlocked", "awake" -> {
                            if (!locked && !asleep && (wasBlocked || _videoStage.value in setOf("ws.video_failed", "ws.picture_timeout", "ws.window_timeout"))) {
                                _captureErrorReason.value = null
                                retryRemoteWindow()
                            }
                        }
                    }
                }
            }
            "unlock_host_result" -> {
                val res = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val reqId = res.optString("requestId", "")
                if (reqId.isNotBlank() && pendingUnlockRequestId != null && reqId != pendingUnlockRequestId) return
                unlockTimeoutJob?.cancel()
                _hostUnlocking.value = false
                val ok = res.optBoolean("ok", false)
                val message = res.optString("message", "").trim()
                val pwdToSave = pendingUnlockSavePassword
                pendingUnlockSavePassword = null
                pendingUnlockRequestId = null
                if (ok) {
                    if (!pwdToSave.isNullOrEmpty()) {
                        val key = currentHostVaultKey()
                        if (key.isNotBlank()) {
                            app.dingpin.remote.core.security.BiometricHostVault.savePassword(appContext, key, pwdToSave)
                        }
                    }
                    refreshSavedUnlockCredential()
                    _hostScreenLocked.value = false
                    _hostUnlockFeedback.value = null
                    showToast(message.ifBlank { "电脑已解锁，正在恢复画面" })
                    if (_inRemoteWorkspace.value) {
                        _captureErrorReason.value = null
                        retryRemoteWindow()
                    }
                } else {
                    _hostUnlockFeedback.value = message.ifBlank { "未能自动解锁电脑，请核对密码后重试" }
                }
            }
            "capture_state" -> {
                val state = runCatching { JSONObject(payloadJson) }.getOrNull() ?: return
                val id = state.optLong("windowId").toInt()
                val reason = state.optString("reason", "").ifBlank { null }
                val matchesTarget = (id != 0 && id == activeWindowIdAtomic) ||
                    (activeWindowIdAtomic == 0 && _inRemoteWorkspace.value) ||
                    (id == 0 && _inRemoteWorkspace.value)
                if (!matchesTarget) return
                when (state.optString("state")) {
                    "recovering" -> {
                        if (reason == "waking_display") _hostDisplayAsleep.value = true
                        beginVideoStartup(activeWindowIdAtomic, "ws.video_recovering", reason)
                    }
                    "failed" -> {
                        if (reason == "screen_locked") _hostScreenLocked.value = true
                        if (reason == "display_asleep") _hostDisplayAsleep.value = true
                        beginVideoStartup(activeWindowIdAtomic, "ws.video_failed", reason)
                    }
                    "streaming" -> {
                        _captureErrorReason.value = null
                        _hostDisplayAsleep.value = false
                        // Video and control can arrive in either order. Never cover an already rendered frame.
                        val stage = _videoStage.value
                        if (stage in setOf("ws.video_waiting", "ws.video_recovering", "ws.video_failed", "ws.picture_timeout") &&
                            _videoStage.compareAndSet(stage, "ws.video_in_transit") && stage != "ws.video_waiting"
                        ) requestKeyframeForWindow(if (id != 0) id else activeWindowIdAtomic)
                    }
                }
            }
            "window_layout_state" -> {
                val state = runCatching { extJson.decodeFromString(LayoutReport.serializer(), payloadJson) }.getOrNull() ?: return
                receiveLayout(state)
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
        // Keep the old shared choice for desktop only; windows start with direct touch as in 1.5.
        private const val KEY_DESKTOP_TOUCH_MODE = "touch_mode"
        private const val KEY_WINDOW_TOUCH_MODE = "touch_mode.window"
        private const val KEY_VIDEO_FIT = "video_fit"
        private const val KEY_QUALITY_PRESET = "quality_preset"
        private const val KEY_HIGH_REFRESH = "stream_high_refresh_enabled"
        private const val KEY_AUTO_IME_ON_TAP = "auto_ime_on_tap"
        private const val KEY_THEME_MODE = "theme_mode"
        private const val KEY_APP_LANGUAGE = "app_language"
        private const val KEY_UPDATE_CHANNEL = "update_channel"
        private const val KEY_REQUIRED_UPDATE = "required_update"
        private const val KEY_LAST_DEVICE = "last_connected_device_id"
        private const val KEY_AUTO_RECONNECT = "auto_reconnect_last_mac"
        private const val KEY_REMOTE_BEZEL_MODE = "remote_bezel_mode"
        private const val KEY_FULL_DESKTOP_VIEW_MODE = "full_desktop_view_mode"
        private const val KEY_SNUG_DENSITY = "snug_viewport_density"
        private const val KEY_SNUG_FOLLOW_ROTATION = "snug_follow_rotation"
        private const val KEY_OFFLINE_PUSH_GUARD = "offline_push_guard_enabled"
        private const val KEY_OFFLINE_WAKE_BOOST = "offline_wake_boost_enabled"
        private const val KEY_ALERT_HIDE_DETAILS = "alert_hide_details"
        private const val KEY_ONBOARDING_PERMISSIONS_DONE = "onboarding_permissions_done_v1"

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

        private val ANSI_ESCAPE_REGEX = Regex("\\u001B(?:\\[[0-?]*[ -/]*[@-~]|\\][^\\u0007\\u001B]*(?:\\u0007|\\u001B\\\\)|[@-Z\\\\-_])")
    }
}
