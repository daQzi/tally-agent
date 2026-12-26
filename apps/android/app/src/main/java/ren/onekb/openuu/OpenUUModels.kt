package ren.onekb.openuu

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.json.JSONArray
import org.json.JSONObject

object OpenUUConstants {
    const val DEFAULT_PORT = 39481
    const val FULL_DESKTOP_BUNDLE_ID = "__openuu_full_desktop__"
    const val FULL_DESKTOP_WINDOW_ID: Int = 0x7FFF_FF00
}

object MacModifiers {
    const val SHIFT = 1
    const val CONTROL = 2
    const val OPTION = 4
    const val COMMAND = 8
}

object MacKeyCodes {
    const val A = 0
    const val S = 1
    const val D = 2
    const val F = 3
    const val H = 4
    const val G = 5
    const val Z = 6
    const val X = 7
    const val C = 8
    const val V = 9
    const val B = 11
    const val Q = 12
    const val W = 13
    const val E = 14
    const val R = 15
    const val Y = 16
    const val T = 17
    const val NUM_1 = 18
    const val NUM_2 = 19
    const val NUM_3 = 20
    const val NUM_4 = 21
    const val NUM_6 = 22
    const val NUM_5 = 23
    const val EQUAL = 24
    const val NUM_9 = 25
    const val NUM_7 = 26
    const val MINUS = 27
    const val NUM_8 = 28
    const val NUM_0 = 29
    const val RIGHT_BRACKET = 30
    const val O = 31
    const val U = 32
    const val LEFT_BRACKET = 33
    const val I = 34
    const val P = 35
    const val RETURN = 36
    const val KEYPAD_DECIMAL = 65
    const val KEYPAD_MULTIPLY = 67
    const val KEYPAD_PLUS = 69
    const val KEYPAD_CLEAR = 71
    const val KEYPAD_DIVIDE = 75
    const val KEYPAD_ENTER = 76
    const val KEYPAD_MINUS = 78
    const val KEYPAD_EQUALS = 81
    const val KEYPAD_0 = 82
    const val KEYPAD_1 = 83
    const val KEYPAD_2 = 84
    const val KEYPAD_3 = 85
    const val KEYPAD_4 = 86
    const val KEYPAD_5 = 87
    const val KEYPAD_6 = 88
    const val KEYPAD_7 = 89
    const val KEYPAD_8 = 91
    const val KEYPAD_9 = 92
    const val L = 37
    const val J = 38
    const val QUOTE = 39
    const val K = 40
    const val SEMICOLON = 41
    const val BACKSLASH = 42
    const val COMMA = 43
    const val SLASH = 44
    const val N = 45
    const val M = 46
    const val PERIOD = 47
    const val TAB = 48
    const val SPACE = 49
    const val GRAVE = 50
    const val DELETE = 51
    const val ESCAPE = 53
    const val F5 = 96
    const val F6 = 97
    const val F7 = 98
    const val F3 = 99
    const val F8 = 100
    const val F9 = 101
    const val F11 = 103
    const val F10 = 109
    const val F12 = 111
    const val HOME = 115
    const val PAGE_UP = 116
    const val FORWARD_DELETE = 117
    const val F4 = 118
    const val END = 119
    const val F2 = 120
    const val PAGE_DOWN = 121
    const val F1 = 122
    const val LEFT = 123
    const val RIGHT = 124
    const val DOWN = 125
    const val UP = 126

    /** Maps a single ASCII character to `(keyCode, extraShiftModifier)` when sticky modifiers are active. */
    fun asciiToKeyAndShift(ch: Char): Pair<Int, Int>? {
        return when (ch) {
            'a' -> A to 0; 'A' -> A to MacModifiers.SHIFT
            'b' -> B to 0; 'B' -> B to MacModifiers.SHIFT
            'c' -> C to 0; 'C' -> C to MacModifiers.SHIFT
            'd' -> D to 0; 'D' -> D to MacModifiers.SHIFT
            'e' -> E to 0; 'E' -> E to MacModifiers.SHIFT
            'f' -> F to 0; 'F' -> F to MacModifiers.SHIFT
            'g' -> G to 0; 'G' -> G to MacModifiers.SHIFT
            'h' -> H to 0; 'H' -> H to MacModifiers.SHIFT
            'i' -> I to 0; 'I' -> I to MacModifiers.SHIFT
            'j' -> J to 0; 'J' -> J to MacModifiers.SHIFT
            'k' -> K to 0; 'K' -> K to MacModifiers.SHIFT
            'l' -> L to 0; 'L' -> L to MacModifiers.SHIFT
            'm' -> M to 0; 'M' -> M to MacModifiers.SHIFT
            'n' -> N to 0; 'N' -> N to MacModifiers.SHIFT
            'o' -> O to 0; 'O' -> O to MacModifiers.SHIFT
            'p' -> P to 0; 'P' -> P to MacModifiers.SHIFT
            'q' -> Q to 0; 'Q' -> Q to MacModifiers.SHIFT
            'r' -> R to 0; 'R' -> R to MacModifiers.SHIFT
            's' -> S to 0; 'S' -> S to MacModifiers.SHIFT
            't' -> T to 0; 'T' -> T to MacModifiers.SHIFT
            'u' -> U to 0; 'U' -> U to MacModifiers.SHIFT
            'v' -> V to 0; 'V' -> V to MacModifiers.SHIFT
            'w' -> W to 0; 'W' -> W to MacModifiers.SHIFT
            'x' -> X to 0; 'X' -> X to MacModifiers.SHIFT
            'y' -> Y to 0; 'Y' -> Y to MacModifiers.SHIFT
            'z' -> Z to 0; 'Z' -> Z to MacModifiers.SHIFT
            '0' -> NUM_0 to 0; ')' -> NUM_0 to MacModifiers.SHIFT
            '1' -> NUM_1 to 0; '!' -> NUM_1 to MacModifiers.SHIFT
            '2' -> NUM_2 to 0; '@' -> NUM_2 to MacModifiers.SHIFT
            '3' -> NUM_3 to 0; '#' -> NUM_3 to MacModifiers.SHIFT
            '4' -> NUM_4 to 0; '$' -> NUM_4 to MacModifiers.SHIFT
            '5' -> NUM_5 to 0; '%' -> NUM_5 to MacModifiers.SHIFT
            '6' -> NUM_6 to 0; '^' -> NUM_6 to MacModifiers.SHIFT
            '7' -> NUM_7 to 0; '&' -> NUM_7 to MacModifiers.SHIFT
            '8' -> NUM_8 to 0; '*' -> NUM_8 to MacModifiers.SHIFT
            '9' -> NUM_9 to 0; '(' -> NUM_9 to MacModifiers.SHIFT
            '-' -> MINUS to 0; '_' -> MINUS to MacModifiers.SHIFT
            '=' -> EQUAL to 0; '+' -> EQUAL to MacModifiers.SHIFT
            '[' -> LEFT_BRACKET to 0; '{' -> LEFT_BRACKET to MacModifiers.SHIFT
            ']' -> RIGHT_BRACKET to 0; '}' -> RIGHT_BRACKET to MacModifiers.SHIFT
            '\\' -> BACKSLASH to 0; '|' -> BACKSLASH to MacModifiers.SHIFT
            ';' -> SEMICOLON to 0; ':' -> SEMICOLON to MacModifiers.SHIFT
            '\'' -> QUOTE to 0; '"' -> QUOTE to MacModifiers.SHIFT
            ',' -> COMMA to 0; '<' -> COMMA to MacModifiers.SHIFT
            '.' -> PERIOD to 0; '>' -> PERIOD to MacModifiers.SHIFT
            '/' -> SLASH to 0; '?' -> SLASH to MacModifiers.SHIFT
            '`' -> GRAVE to 0; '~' -> GRAVE to MacModifiers.SHIFT
            ' ' -> SPACE to 0
            else -> null
        }
    }
}

enum class TouchMode(private val labelKey: String) {
    DIRECT_TOUCH("mode.direct_touch"),
    TRACKPAD("mode.trackpad");

    val label: String get() = L10n.t(labelKey)
}

enum class RemoteBezelMode(val prefKey: String, private val labelKey: String) {
    HANDHELD_BEZEL("handheld_bezel", "ws.bezel_mode_handheld"),
    FRAMELESS("frameless", "ws.bezel_mode_frameless");

    val label: String get() = L10n.t(labelKey)

    companion object {
        fun fromPref(raw: String?): RemoteBezelMode =
            if (raw == HANDHELD_BEZEL.prefKey) HANDHELD_BEZEL else FRAMELESS
    }
}

enum class VideoFitMode(private val labelKey: String) {
    FIT("fit.short"),
    FILL("fill.short");

    val label: String get() = L10n.t(labelKey)
}

data class ResolvedStreamQuality(
    val qualityMode: Int,
    val maxLongEdge: Int,
    val maxFps: Int,
    val maxBitrateKbps: Int,
    val preferHevc: Boolean
)

enum class StreamQualityPreset(
    val prefValue: String,
    val modeCode: Int,
    private val shortLabelKey: String,
    private val detailLabelKey: String,
    val maxLongEdge: Int,
    val maxFps: Int,
    val maxBitrateKbps: Int,
    val preferHevc: Boolean
) {
    AUTO("auto", 0, "quality.auto", "quality.auto.detail", 0, 0, 0, true),
    STABLE("stable", 6, "quality.stable", "quality.stable.detail", 1920, 30, 4500, true),
    HIGH("high", 1, "quality.high", "quality.high.detail", 2560, 60, 8500, false),
    LOCKED("locked", 5, "quality.locked", "quality.locked.detail", 2560, 60, 8500, true),
    BALANCED("balanced", 2, "quality.balanced", "quality.balanced.detail", 1920, 45, 3400, true),
    SMOOTH("smooth", 3, "quality.smooth", "quality.smooth.detail", 1280, 30, 1500, true),
    LOW("low", 4, "quality.low", "quality.low.detail", 960, 24, 780, true);

    val shortLabel: String get() = L10n.t(shortLabelKey)
    val detailLabel: String get() = L10n.t(detailLabelKey)

    val compactTier: StreamQualityPreset
        get() = when (this) {
            SMOOTH -> SMOOTH
            LOW -> LOW
            else -> STABLE
        }

    val compactLabel: String
        get() = when (compactTier) {
            SMOOTH -> L10n.t("quality.compact.smooth")
            LOW -> L10n.t("quality.compact.low")
            else -> L10n.t("quality.compact.clear")
        }

    fun resolveForLink(
        link: ControlEvent.LinkQuality,
        highRefreshEnabled: Boolean = false,
        highFpsAllowed: Boolean = true
    ): ResolvedStreamQuality {
        val isAutoOrStable = this == STABLE || this == AUTO
        val isLan = link.linkMode == "lan"
        val preferenceOrderedLan = isLan && this in setOf(STABLE, HIGH, LOCKED)
        val preferH264LowLatency = (isLan || (link.fastDirect && link.rttMs in 1..39)) &&
            this != SMOOTH && this != LOW
        val resolvedPreferHevc = when {
            link.isRelay -> true
            preferH264LowLatency -> false
            else -> preferHevc
        }
        val effectiveHighRefresh = highRefreshEnabled && highFpsAllowed
        val rawFps = when {
            effectiveHighRefresh && isLan && (isAutoOrStable || this == HIGH) -> 120
            effectiveHighRefresh && link.fastDirect && link.rttMs in 1..19 && (isAutoOrStable || this == HIGH) -> 90
            (isLan || link.fastDirect) && isAutoOrStable -> 60
            this == STABLE && link.linkMode in setOf("wan_direct", "tailscale") && link.rttMs in 53..109 -> 45
            // Keep a fixed ceiling on Relay; the host's hysteresis-guarded RelayRTTProfile
            // and Rust VideoPacer own real-time RTT/congestion adaptation without client flapping.
            link.isRelay && this == STABLE -> 60
            else -> maxFps
        }
        val resolvedFps = if (highFpsAllowed) rawFps else rawFps.coerceAtMost(30)
        val resolvedBitrate = when {
            effectiveHighRefresh && isLan && (this == AUTO || this == STABLE || this == HIGH) -> 22000
            preferenceOrderedLan -> 16000
            link.fastDirect && this == STABLE -> 7500
            link.isRelay && this == STABLE -> 5500
            else -> maxBitrateKbps
        }
        val resolvedLongEdge = if (isLan && this == STABLE) 2560 else maxLongEdge
        return ResolvedStreamQuality(
            qualityMode = modeCode,
            maxLongEdge = resolvedLongEdge,
            maxFps = resolvedFps,
            maxBitrateKbps = resolvedBitrate,
            preferHevc = resolvedPreferHevc
        )
    }

    companion object {
        val compactCases: List<StreamQualityPreset> = listOf(STABLE, SMOOTH, LOW)

        fun fromPref(raw: String?): StreamQualityPreset {
            if (raw.isNullOrBlank()) return STABLE
            return entries.firstOrNull { it.prefValue == raw } ?: STABLE
        }

        fun fromModeCode(code: Int): StreamQualityPreset {
            return entries.firstOrNull { it.modeCode == code } ?: AUTO
        }
    }
}

enum class FullDesktopViewMode(val prefValue: String, private val labelKey: String) {
    AUTO_LANDSCAPE("auto_landscape", "ws.desktop_view_auto_landscape"),
    PORTRAIT_FOCUS("portrait_focus", "ws.desktop_view_portrait_focus"),
    FIT_OVERVIEW("fit", "ws.desktop_view_fit");

    val label: String get() = L10n.t(labelKey)

    companion object {
        fun fromPref(raw: String?): FullDesktopViewMode =
            entries.firstOrNull { it.prefValue == raw } ?: AUTO_LANDSCAPE
    }
}

sealed class ConnectionPhase {
    data object Idle : ConnectionPhase()
    data object Connecting : ConnectionPhase()
    data class Connected(val hostName: String) : ConnectionPhase()
    data class Error(val reason: String) : ConnectionPhase()

    val isConnected: Boolean get() = this is Connected
    val isConnecting: Boolean get() = this is Connecting
}

data class ManagedNetworkEndpoints(
    val coordUrl: String,
    val relayUrl: String,
    val cloudUrl: String = "",
    val relayConfigured: Boolean = false,
    val directDomains: List<String> = emptyList(),
    val stunHosts: List<String> = emptyList(),
    val releasesPageUrl: String = "https://github.com/daQzi/tally-agent/releases/",
    val isCloudManaged: Boolean = false
) {
    companion object {
        val current by lazy {
            runCatching {
                val obj = JSONObject(OpenUUNativeBridge.nativeGetManagedWanConfigJson())
                val domains = obj.optJSONArray("direct_domains")?.let { arr ->
                    (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotBlank) }
                }.orEmpty()
                val stuns = obj.optJSONArray("stun_hosts")?.let { arr ->
                    (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotBlank) }
                }.orEmpty()
                ManagedNetworkEndpoints(
                    coordUrl = obj.optString("coord_url"),
                    relayUrl = obj.optString("relay_url"),
                    cloudUrl = obj.optString("cloud_url"),
                    relayConfigured = obj.optBoolean("relay_configured", obj.optString("relay_url").isNotBlank()),
                    directDomains = domains,
                    stunHosts = stuns,
                    releasesPageUrl = obj.optString("releases_page_url").ifBlank { "https://github.com/daQzi/tally-agent/releases/" },
                    isCloudManaged = obj.optBoolean("is_cloud_managed", obj.optString("cloud_url").isNotBlank())
                )
            }.getOrElse {
                ManagedNetworkEndpoints(coordUrl = "", relayUrl = "")
            }
        }
    }
}

internal data class NetworkOperationsSettings(val coordUrl: String, val relayUrl: String, val relayToken: String = "") {
    fun toJson(): String = JSONObject()
        .put("coord_url", coordUrl)
        .put("relay_url", relayUrl)
        .put("relay_auth_token", relayToken)
        .toString()

    companion object {
        fun defaults(): NetworkOperationsSettings = ManagedNetworkEndpoints.current.let {
            NetworkOperationsSettings(it.coordUrl, it.relayUrl)
        }

        fun fromJson(json: String): NetworkOperationsSettings {
            val defaults = defaults()
            val value = runCatching { JSONObject(json) }.getOrElse { return defaults }
            return NetworkOperationsSettings(
                value.optString("coord_url", defaults.coordUrl),
                value.optString("relay_url", defaults.relayUrl),
                value.optString("relay_auth_token")
            )
        }
    }
}

data class TrustedPeer(
    val deviceId: String,
    val deviceName: String,
    val certFingerprint: String,
    val endpointId: String,
    val deviceCode: String,
    val lastRelayUrl: String,
    val lastTicket: String,
    val lastConnectedMs: Long,
    val lastTailscaleIp: String = ""
) {
    val connectTarget: String
        get() = when {
            deviceCode.length == 9 -> deviceCode
            lastTicket.isNotBlank() -> lastTicket
            deviceId.isNotBlank() -> deviceId
            else -> endpointId
        }

    companion object {
        fun fromJson(obj: JSONObject): TrustedPeer = TrustedPeer(
            deviceId = obj.optString("device_id", ""),
            deviceName = obj.optString("device_name", "").ifBlank { L10n.t("device.default_host") },
            certFingerprint = obj.optString("cert_fingerprint", ""),
            endpointId = obj.optString("endpoint_id", ""),
            deviceCode = obj.optString("device_code", ""),
            lastRelayUrl = obj.optString("last_relay_url", ""),
            lastTicket = obj.optString("last_ticket", ""),
            lastConnectedMs = obj.optLong("last_connected_ms", 0L),
            lastTailscaleIp = obj.optString("last_tailscale_ip", "")
        )
    }
}

data class IdentitySnapshot(
    val deviceId: String = "",
    val deviceName: String = "",
    val deviceCode: String = "",
    val formattedCode: String = "",
    val endpointId: String = "",
    val hostTicket: String = "",
    val coordStatus: String = "",
    val lastConnectedPeer: String = "",
    val trustedPeers: List<TrustedPeer> = emptyList()
) {
    companion object {
        fun parse(json: String): IdentitySnapshot {
            return try {
                val obj = JSONObject(json)
                val peersArr = obj.optJSONArray("trusted_peers") ?: JSONArray()
                val peers = buildList {
                    for (i in 0 until peersArr.length()) {
                        peersArr.optJSONObject(i)?.let { add(TrustedPeer.fromJson(it)) }
                    }
                }
                IdentitySnapshot(
                    deviceId = obj.optString("device_id", ""),
                    deviceName = obj.optString("device_name", ""),
                    deviceCode = obj.optString("device_code", ""),
                    formattedCode = obj.optString("formatted_code", ""),
                    endpointId = obj.optString("endpoint_id", ""),
                    hostTicket = obj.optString("host_ticket", ""),
                    coordStatus = obj.optString("coord_status", ""),
                    lastConnectedPeer = obj.optString("last_connected_peer", ""),
                    trustedPeers = peers
                )
            } catch (_: Throwable) {
                IdentitySnapshot()
            }
        }
    }
}

data class DiscoveredPeer(
    val deviceId: String,
    val deviceName: String,
    val os: String,
    val addresses: List<String>,
    val port: Int,
    val protocolVersion: Int,
    val deviceCode: String,
    val endpointId: String
) {
    val primaryAddress: String
        get() = addresses.firstOrNull { !it.contains(":") } ?: addresses.firstOrNull().orEmpty()

    companion object {
        fun parseList(json: String): List<DiscoveredPeer> {
            return try {
                val arr = JSONArray(json)
                buildList {
                    for (i in 0 until arr.length()) {
                        val obj = arr.optJSONObject(i) ?: continue
                        val addrArr = obj.optJSONArray("addresses") ?: JSONArray()
                        val addrs = buildList {
                            for (j in 0 until addrArr.length()) {
                                val a = addrArr.optString(j)
                                if (a.isNotBlank()) add(a)
                            }
                        }
                        add(
                            DiscoveredPeer(
                                deviceId = obj.optString("device_id", ""),
                                deviceName = obj.optString("device_name", "").ifBlank { L10n.t("device.default_host") },
                                os = obj.optString("os", "macos"),
                                addresses = addrs,
                                port = obj.optInt("port", OpenUUConstants.DEFAULT_PORT),
                                protocolVersion = obj.optInt("protocol_version", 1),
                                deviceCode = obj.optString("device_code", ""),
                                endpointId = obj.optString("endpoint_id", "")
                            )
                        )
                    }
                }
            } catch (_: Throwable) {
                emptyList()
            }
        }
    }
}

@Serializable
data class AppWindowBrief(
    @SerialName("window_id") val windowId: Int,
    val title: String = "",
    @SerialName("is_minimized") val isMinimized: Boolean = false,
    @SerialName("is_fullscreen") val isFullscreen: Boolean = false,
    @SerialName("location_hint") val locationHint: String = "",
    val ownerPid: Long = 0
) {
    companion object {
        fun fromJson(obj: JSONObject): AppWindowBrief = AppWindowBrief(
            windowId = obj.optLong("window_id", 0L).toInt(),
            title = obj.optString("title", ""),
            isMinimized = obj.optBoolean("is_minimized", false),
            isFullscreen = obj.optBoolean("is_fullscreen", false),
            locationHint = obj.optString("location_hint", "")
        )
    }
}

@Serializable
data class RemoteAppSummary(
    @SerialName("bundle_id") val bundleId: String,
    val name: String = "",
    val pid: Long = 0L,
    @SerialName("window_count") val windowCount: Int = 0,
    @SerialName("icon_png_b64") val iconPngB64: String = "",
    @SerialName("is_installed_only") val isInstalledOnly: Boolean = false,
    @SerialName("mru_rank") val mruRank: Int = 0,
    val windows: List<AppWindowBrief> = emptyList(),
    @SerialName("english_name") val englishName: String = "",
    @SerialName("cannot_quit") val cannotQuit: Boolean = false,
    @SerialName("zoom_steps") val zoomSteps: Int = 0,
    @SerialName("is_zoomable") val isZoomable: Boolean = false
) {
    companion object {
        fun grouped(entries: List<RemoteAppSummary>): List<RemoteAppSummary> = entries
            .filter { it.bundleId.isNotBlank() && it.bundleId != OpenUUConstants.FULL_DESKTOP_BUNDLE_ID &&
                !it.bundleId.equals("com.tencent.xinWeChat.WeChatHelper", ignoreCase = true) }
            .groupBy { it.bundleId.lowercase() }.values.map { peers ->
                val app = peers.firstOrNull { !it.isInstalledOnly } ?: peers.first()
                val windows = peers.flatMap { peer ->
                    peer.windows.map { it.copy(ownerPid = peer.pid) }
                }.filter {
                    it.windowId != 0 && it.windowId != OpenUUConstants.FULL_DESKTOP_WINDOW_ID
                }.distinctBy { it.windowId }
                app.copy(windows = windows, windowCount = windows.size)
            }

        fun fromJson(obj: JSONObject): RemoteAppSummary {
            val winArr = obj.optJSONArray("windows")
            val wins = buildList {
                if (winArr != null) {
                    for (i in 0 until winArr.length()) {
                        winArr.optJSONObject(i)?.let { add(AppWindowBrief.fromJson(it)) }
                    }
                }
            }
            return RemoteAppSummary(
                bundleId = obj.optString("bundle_id", ""),
                name = obj.optString("name", ""),
                pid = obj.optLong("pid", 0L),
                windowCount = obj.optInt("window_count", 0),
                iconPngB64 = obj.optString("icon_png_b64", ""),
                isInstalledOnly = obj.optBoolean("is_installed_only", false),
                mruRank = obj.optInt("mru_rank", 0),
                windows = wins,
                englishName = obj.optString("english_name", ""),
                cannotQuit = obj.optBoolean("cannot_quit", false),
                zoomSteps = obj.optInt("zoom_steps", 0),
                isZoomable = obj.optBoolean("is_zoomable", false)
            )
        }
    }
}

internal fun RemoteAppSummary.preferredWindow(last: Int, pinned: List<Int>): Int {
    val valid = windows.map { it.windowId }.toSet()
    return (listOf(last) + pinned).firstOrNull { it in valid }
        ?: windows.firstOrNull { !it.isMinimized }?.windowId ?: windows.firstOrNull()?.windowId ?: 0
}

data class WindowTopologyItem(
    val windowId: Int,
    val parentWindowId: Int,
    val kind: Int,
    val relX: Float,
    val relY: Float,
    val width: Float,
    val height: Float,
    val title: String,
    val iconPngB64: String,
    val bundleId: String = ""
) {
    val unsignedWindowId: UInt get() = windowId.toUInt()
    private val rootWindowId: Int get() = parentWindowId.takeIf { it != 0 } ?: windowId

    fun isInSameAppAs(other: WindowTopologyItem): Boolean =
        if (bundleId.isNotBlank() && other.bundleId.isNotBlank()) {
            bundleId.equals(other.bundleId, ignoreCase = true)
        } else {
            rootWindowId == other.rootWindowId
        }

    val displayTitle: String
        get() = when {
            title.isNotBlank() -> title
            windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID -> L10n.t("device.full_desktop")
            else -> L10n.t("device.window_num", unsignedWindowId.toString())
        }

    companion object {
        fun fromJson(obj: JSONObject): WindowTopologyItem = WindowTopologyItem(
            windowId = obj.optLong("window_id", 0L).toInt(),
            parentWindowId = obj.optLong("parent_window_id", 0L).toInt(),
            kind = obj.optInt("kind", 0),
            relX = obj.optDouble("rel_x", 0.0).toFloat(),
            relY = obj.optDouble("rel_y", 0.0).toFloat(),
            width = obj.optDouble("width", 0.0).toFloat(),
            height = obj.optDouble("height", 0.0).toFloat(),
            title = obj.optString("title", ""),
            iconPngB64 = obj.optString("icon_png_b64", ""),
            bundleId = obj.optString("bundle_id", "")
        )
    }
}

internal val String.isRemoteStartupError: Boolean
    get() = this == "ws.video_failed" || this == "ws.window_timeout" ||
        this == "ws.picture_timeout" || this == "ws.remote_busy"

internal data class RemoteWindowTarget(val bundleId: String, val windowId: Int = 0) {
    val isDesktop get() = windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID &&
        bundleId == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID

    fun canResume(): Boolean = isDesktop || (windowId != 0 && bundleId.isNotBlank() &&
        windowId != OpenUUConstants.FULL_DESKTOP_WINDOW_ID && bundleId != OpenUUConstants.FULL_DESKTOP_BUNDLE_ID)

    fun stillListed(apps: List<RemoteAppSummary>): Boolean = isDesktop || apps.any { app ->
        app.bundleId.equals(bundleId, true) && app.windows.any { it.windowId == windowId || windowId == 0 }
    }

    fun findIn(windows: List<WindowTopologyItem>, apps: List<RemoteAppSummary>): WindowTopologyItem? {
        val candidates = windows.filter { window ->
            window.kind != 2 && (window.bundleId.isBlank() || bundleId.isBlank() ||
                window.bundleId.equals(bundleId, ignoreCase = true))
        }
        if (windowId != 0) return candidates.firstOrNull { it.windowId == windowId }
        if (bundleId.isBlank()) return null

        // Older hosts send the app's window IDs in the app library only.
        val legacyWindowIds = apps.filter { it.bundleId.equals(bundleId, ignoreCase = true) }
            .flatMap { app -> app.windows.map { it.windowId } }.toSet()
        val appWindows = candidates.filter {
            it.bundleId.isNotBlank() || it.windowId in legacyWindowIds || it.parentWindowId in legacyWindowIds
        }
        return appWindows.firstOrNull { it.kind == 0 && it.parentWindowId == 0 }
            ?: appWindows.firstOrNull { it.kind == 0 } ?: appWindows.firstOrNull()
    }
}

data class NewWindowFollowBanner(
    val windowId: Int,
    val title: String,
    val previousWindowId: Int
)

data class WindowTopologyTransition(
    val nextActiveWindowId: Int,
    val nextPreviousWindowId: Int,
    val followBanner: NewWindowFollowBanner?,
    val knownNormalWindowIds: Set<Int>
)

object MultiWindowNavigator {
    fun evaluateTopologyUpdate(
        activeWindows: List<WindowTopologyItem>,
        currentActiveWindowId: Int,
        knownNormalWindowIds: Set<Int>,
        currentPreviousWindowId: Int,
        currentBanner: NewWindowFollowBanner?,
        previousTopologyWindow: WindowTopologyItem? = null
    ): WindowTopologyTransition {
        val activeIds = activeWindows.map { it.windowId }.toSet()
        var nextActive = currentActiveWindowId
        var nextPrevious = if (currentPreviousWindowId in activeIds) currentPreviousWindowId else 0
        var nextBanner = if (currentBanner != null && currentBanner.windowId in activeIds) currentBanner else null

        if (currentActiveWindowId != 0 && currentActiveWindowId != OpenUUConstants.FULL_DESKTOP_WINDOW_ID) {
            val current = activeWindows.firstOrNull { it.windowId == currentActiveWindowId }
            val appWindow = current ?: previousTopologyWindow
            val sameAppWindows = if (appWindow == null) emptyList() else activeWindows.filter { it.isInSameAppAs(appWindow) }
            if (current != null && knownNormalWindowIds.isNotEmpty()) {
                val newlyOpened = sameAppWindows.firstOrNull {
                    it.windowId != currentActiveWindowId && it.windowId !in knownNormalWindowIds && it.kind == 1
                }
                if (newlyOpened != null) {
                    nextPrevious = currentActiveWindowId
                    nextActive = newlyOpened.windowId
                    nextBanner = NewWindowFollowBanner(
                        windowId = newlyOpened.windowId,
                        title = newlyOpened.displayTitle,
                        previousWindowId = currentActiveWindowId
                    )
                }
            }
            if (nextActive !in activeIds) {
                nextActive = sameAppWindows.firstOrNull { it.windowId == nextPrevious }?.windowId
                    ?: sameAppWindows.firstOrNull()?.windowId
                    ?: 0
                nextBanner = null
            }
        }

        return WindowTopologyTransition(
            nextActiveWindowId = nextActive,
            nextPreviousWindowId = nextPrevious,
            followBanner = nextBanner,
            knownNormalWindowIds = activeIds
        )
    }

    fun nextCycledWindow(
        topWindows: List<WindowTopologyItem>,
        activeWindowId: Int,
        step: Int
    ): Triple<WindowTopologyItem, Int, Int>? {
        if (topWindows.size <= 1) return null
        val curIdx = topWindows.indexOfFirst { it.windowId == activeWindowId }
        val delta = if (step >= 0) 1 else -1
        val nextIdx = if (curIdx < 0) 0 else ((curIdx + delta) % topWindows.size + topWindows.size) % topWindows.size
        return Triple(topWindows[nextIdx], nextIdx + 1, topWindows.size)
    }
}

enum class ConnectionMode(val wireName: String, private val labelKey: String) {
    DINGPIN("dingpin", "connection.dingpin"),
    TAILSCALE("tailscale", "connection.tailscale");

    val label: String get() = L10n.t(labelKey)

    companion object {
        fun fromWire(value: String): ConnectionMode? = entries.firstOrNull { it.wireName == value }
    }
}

internal fun looksLikeTailscaleAddress(raw: String): Boolean {
    val host = if (raw.startsWith('[')) raw.substringAfter('[').substringBefore(']')
        else if (raw.count { it == ':' } == 1) raw.substringBefore(':') else raw
    if (host.contains(':') && !host.startsWith("::ffff:", ignoreCase = true)) {
        val segments = host.split(':').take(3).mapNotNull { it.toIntOrNull(16) }
        return segments == listOf(0xfd7a, 0x115c, 0xa1e0)
    }
    val octets = host.substringAfterLast(':').split('.').mapNotNull { it.toIntOrNull() }
    return octets.size == 4 && octets[0] == 100 && octets[1] in 64..127 && octets.all { it in 0..255 }
}

data class DeviceBookEntry(
    val id: String,
    val alias: String,
    val target: String,
    val port: Int = OpenUUConstants.DEFAULT_PORT,
    val savedPin: String = "",
    val favorite: Boolean = false,
    val notes: String = "",
    val remoteDeviceId: String = "",
    val deviceCode: String = "",
    val lastConnectedMs: Long = 0L,
    val connectionMode: ConnectionMode = ConnectionMode.DINGPIN,
    val dingPinAvailable: Boolean = true,
    val tailscaleAddress: String = "",
    val lanAddress: String = "",
    val certFingerprint: String = "",
    val endpointId: String = "",
    val cloudHostId: String = "",
    val wolMacAddress: String = ""
) {
    val connectionTarget: String get() = if (connectionMode == ConnectionMode.TAILSCALE) tailscaleAddress else target
    val peerHint: String get() = remoteDeviceId.ifBlank { endpointId }.ifBlank { deviceCode }
    internal val isLanPairing: Boolean get() = connectionMode == ConnectionMode.DINGPIN &&
        dingPinAvailable && lanAddress.isNotBlank() && target == lanAddress

    internal fun onLocalSubnet(local: ByteArray, prefix: Int): Boolean {
        if (!isLanPairing || local.size != 4 || prefix !in 1..32) return false
        val parts = lanAddress.split('.')
        if (parts.size != 4) return false
        return parts.indices.all { i ->
            val octet = parts[i].toUByteOrNull()?.toInt() ?: return false
            val bits = (prefix - 8 * i).coerceIn(0, 8)
            ((octet xor (local[i].toInt() and 255)) ushr (8 - bits)) == 0
        }
    }

    internal fun connectionOptions(): JSONObject = JSONObject().apply {
        put("mode", connectionMode.wireName)
        put("peer_hint", peerHint)
        put("device_code", deviceCode)
        put("lan_address", lanAddress)
        put("cert_fingerprint", certFingerprint)
    }

    val displayAlias: String
        get() = if (alias.isBlank() || alias.contains("://")) L10n.t("pair.computer")
            else alias.replace("openuu", "Tally", ignoreCase = true)

    val displayTarget: String
        get() {
            val clean = connectionTarget.trim()
            val digits = clean.filter { it.isDigit() }
            if (digits.length == 9 && clean.all { it.isDigit() || it == ' ' || it == '-' }) {
                return "${digits.substring(0, 3)} ${digits.substring(3, 6)} ${digits.substring(6, 9)}"
            }
            if (clean.startsWith("tally://") || clean.startsWith("openuu://") || clean.startsWith("dingpin://")) {
                return if (deviceCode.length == 9) {
                    val formatted = "${deviceCode.substring(0, 3)} ${deviceCode.substring(3, 6)} ${deviceCode.substring(6, 9)}"
                    L10n.t("device.ticket_with_code", formatted)
                } else {
                    L10n.t("device.ticket_only")
                }
            }
            return if (port == OpenUUConstants.DEFAULT_PORT || clean.contains(":")) clean else "$clean:$port"
        }

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("alias", alias)
        put("target", target)
        put("port", port)
        put("savedPin", savedPin)
        put("favorite", favorite)
        put("notes", notes)
        put("remoteDeviceId", remoteDeviceId)
        put("deviceCode", deviceCode)
        put("lastConnectedMs", lastConnectedMs)
        put("connectionMode", connectionMode.wireName)
        put("dingPinAvailable", dingPinAvailable)
        put("tailscaleAddress", tailscaleAddress)
        put("lanAddress", lanAddress)
        put("certFingerprint", certFingerprint)
        put("endpointId", endpointId)
        put("cloudHostId", cloudHostId)
        put("wolMacAddress", wolMacAddress)
    }

    companion object {
        fun fromJson(obj: JSONObject): DeviceBookEntry = DeviceBookEntry(
            id = obj.optString("id", java.util.UUID.randomUUID().toString()),
            alias = obj.optString("alias", L10n.t("device.default_mac")),
            target = obj.optString("target", ""),
            port = obj.optInt("port", OpenUUConstants.DEFAULT_PORT),
            savedPin = obj.optString("savedPin", ""),
            favorite = obj.optBoolean("favorite", false),
            notes = obj.optString("notes", ""),
            remoteDeviceId = obj.optString("remoteDeviceId", ""),
            deviceCode = obj.optString("deviceCode", ""),
            lastConnectedMs = obj.optLong("lastConnectedMs", 0L),
            connectionMode = ConnectionMode.fromWire(obj.optString("connectionMode"))
                ?: if (looksLikeTailscaleAddress(obj.optString("target"))) ConnectionMode.TAILSCALE else ConnectionMode.DINGPIN,
            dingPinAvailable = obj.optBoolean("dingPinAvailable", !looksLikeTailscaleAddress(obj.optString("target"))),
            tailscaleAddress = obj.optString("tailscaleAddress", obj.optString("target").takeIf(::looksLikeTailscaleAddress).orEmpty()),
            lanAddress = obj.optString("lanAddress"),
            certFingerprint = obj.optString("certFingerprint"),
            endpointId = obj.optString("endpointId", ""),
            cloudHostId = obj.optString("cloudHostId", ""),
            wolMacAddress = obj.optString("wolMacAddress", "")
        )
    }
}

data class PendingScanBindConflict(
    val bindingCode: String,
    val scannedEntry: DeviceBookEntry,
    val conflict: app.dingpin.remote.core.cloud.BindHostQuotaConflict
)

data class DeviceProbeResult(
    val id: String,
    val online: Boolean,
    val via: String,
    val remoteName: String
) {
    val label: String
        get() = when (via) {
            "lan" -> L10n.t("online.lan")
            "wan" -> L10n.t("online.wan")
            "tailscale" -> L10n.t("online.tailscale")
            else -> L10n.t("online.offline")
        }

    companion object {
        fun parseList(json: String): List<DeviceProbeResult> {
            return try {
                val arr = JSONArray(json)
                buildList {
                    for (i in 0 until arr.length()) {
                        val obj = arr.optJSONObject(i) ?: continue
                        add(
                            DeviceProbeResult(
                                id = obj.optString("id", ""),
                                online = obj.optBoolean("online", false),
                                via = obj.optString("via", "offline"),
                                remoteName = obj.optString("remote_name", "")
                            )
                        )
                    }
                }
            } catch (_: Throwable) {
                emptyList()
            }
        }
    }
}

data class HostVideoStats(
    val captureFps: Int,
    val encodeFps: Int,
    val encodeMs: Int,
    val writeFps: Int,
    val queueMs: Int
)

data class VideoTelemetry(
    val codec: String = "-",
    val fps: Int = 0,
    val bitrateMbps: Double = 0.0,
    val width: Int = 0,
    val height: Int = 0,
    val actualWidth: Int = 0,
    val actualHeight: Int = 0,
    val decodedFrames: Long = 0L,
    val decodeFps: Int = 0,
    val decodeMs: Int = 0,
    val worstGapMs: Int = 0,
    val skippedFrames: Long = 0L,
    val pendingFrames: Int = 0,
    val generation: Long = 0L
)

data class RemoteNotificationBanner(
    val id: Long = System.currentTimeMillis(),
    val appBundleId: String,
    val title: String,
    val subtitle: String,
    val body: String
)

sealed class ControlEvent {
    data object ListAppsReq : ControlEvent()
    data class ListAppsResp(val apps: List<RemoteAppSummary>) : ControlEvent()
    data class StartSession(val bundleId: String, val windowId: Int) : ControlEvent()
    data class StopSession(val windowId: Int) : ControlEvent()
    data class RequestKeyframe(val windowId: Int) : ControlEvent()
    data class AudioControl(val audioEnabled: Boolean, val muteHost: Boolean) : ControlEvent()
    data class StreamQuality(
        val qualityMode: Int,
        val maxLongEdge: Int,
        val maxFps: Int,
        val maxBitrateKbps: Int,
        val preferHevc: Boolean,
        val hevcUnsupported: Boolean = false
    ) : ControlEvent()
    data class CongestionHint(val windowId: Int) : ControlEvent()
    data class Mouse(
        val windowId: Int,
        val x: Float,
        val y: Float,
        val eventType: Int,
        val button: Int,
        val clickCount: Int,
        val modifiers: Int
    ) : ControlEvent()
    data class Scroll(
        val windowId: Int,
        val x: Float,
        val y: Float,
        val deltaX: Float,
        val deltaY: Float,
        val isContinuous: Boolean,
        val modifiers: Int
    ) : ControlEvent()
    data class Key(
        val windowId: Int,
        val keyCode: Int,
        val isDown: Boolean,
        val isRepeat: Boolean,
        val modifiers: Int
    ) : ControlEvent()
    data class TextCommit(val windowId: Int, val text: String) : ControlEvent()
    data class WindowTopology(val windows: List<WindowTopologyItem>) : ControlEvent()
    data class LinkQuality(
        val linkMode: String,
        val rttMs: Int,
        val remoteAddr: String,
        val fastLan: Boolean = linkMode == "lan" && rttMs in 0..<53,
        val fastDirect: Boolean = (linkMode == "lan" || linkMode == "wan_direct" || linkMode == "tailscale") && rttMs in 0..<53
    ) : ControlEvent() {
        val isRelay: Boolean get() = linkMode == "wan_relay" || linkMode == "relay"

        // Match the host's 65 ms threshold and 12 ms recovery margin. Sub-ms LAN RTT rounds to 0.
        fun following(previous: LinkQuality): LinkQuality {
            val keepFastLan = previous.fastLan && linkMode == "lan" && rttMs in 53..<65
            val keepFastDirect = previous.fastDirect &&
                (linkMode == "lan" || linkMode == "wan_direct" || linkMode == "tailscale") &&
                rttMs in 53..<65
            return copy(
                fastLan = fastLan || keepFastLan,
                fastDirect = fastDirect || keepFastDirect
            )
        }
    }
    data class Cursor(val kind: String, val hotspotX: Float, val hotspotY: Float) : ControlEvent()
    data class ClipboardSync(
        val contentHash: String,
        val clipKind: Int,
        val text: String,
        val mimeType: String,
        val imageB64: String
    ) : ControlEvent()
    data class Notification(
        val appBundleId: String,
        val title: String,
        val subtitle: String,
        val body: String,
        val timestampMs: Long
    ) : ControlEvent()
    data class BadgeUpdate(val appBundleId: String, val badgeText: String) : ControlEvent()
    data class FileDrop(
        val windowId: Int,
        val x: Float,
        val y: Float,
        val blobId: String,
        val localPath: String,
        val totalBytes: Long = 0L
    ) : ControlEvent()
    data class DingPinExt(val kind: String, val payloadJson: String) : ControlEvent()
    data class FsResponse(
        val requestId: String,
        val ok: Boolean,
        val error: String,
        val resolvedPath: String,
        val parentPath: String,
        val entries: List<RemoteFsEntry>,
        val offset: Long,
        val totalSize: Long,
        val eof: Boolean,
        val dataB64: String
    ) : ControlEvent()
    data class TermOpened(
        val sessionId: String,
        val ok: Boolean,
        val error: String,
        val cwd: String,
        val shell: String
    ) : ControlEvent()
    data class TermData(
        val sessionId: String,
        val dataB64: String
    ) : ControlEvent()
    data class TermClosed(
        val sessionId: String,
        val exitCode: Int,
        val reason: String
    ) : ControlEvent()
    data class Unknown(val rawType: String) : ControlEvent()

    companion object {
        fun parse(json: String): ControlEvent {
            return try {
                val obj = JSONObject(json)
                when (val type = obj.optString("type", "")) {
                    "list_apps_req" -> ListAppsReq
                    "list_apps_resp" -> {
                        val arr = obj.optJSONArray("apps") ?: JSONArray()
                        val list = buildList {
                            for (i in 0 until arr.length()) {
                                arr.optJSONObject(i)?.let { add(RemoteAppSummary.fromJson(it)) }
                            }
                        }
                        ListAppsResp(list)
                    }
                    "start_session" -> StartSession(
                        bundleId = obj.optString("bundle_id", ""),
                        windowId = obj.optLong("window_id", 0L).toInt()
                    )
                    "stop_session" -> StopSession(
                        windowId = obj.optLong("window_id", 0L).toInt()
                    )
                    "request_keyframe" -> RequestKeyframe(
                        windowId = obj.optLong("window_id", 0L).toInt()
                    )
                    "audio_control" -> AudioControl(
                        audioEnabled = obj.optBoolean("audio_enabled", true),
                        muteHost = obj.optBoolean("mute_host", false)
                    )
                    "stream_quality" -> StreamQuality(
                        qualityMode = obj.optInt("quality_mode", 0),
                        maxLongEdge = obj.optInt("max_long_edge", 0),
                        maxFps = obj.optInt("max_fps", 0),
                        maxBitrateKbps = obj.optInt("max_bitrate_kbps", 0),
                        preferHevc = obj.optBoolean("prefer_hevc", false),
                        hevcUnsupported = obj.optBoolean("hevc_unsupported", false)
                    )
                    "congestion_hint" -> CongestionHint(
                        windowId = obj.optLong("window_id", 0L).toInt()
                    )
                    "mouse" -> Mouse(
                        windowId = obj.optLong("window_id", 0L).toInt(),
                        x = obj.optDouble("x", 0.0).toFloat(),
                        y = obj.optDouble("y", 0.0).toFloat(),
                        eventType = obj.optInt("event_type", 0),
                        button = obj.optInt("button", 0),
                        clickCount = obj.optInt("click_count", 1),
                        modifiers = obj.optInt("modifiers", 0)
                    )
                    "scroll" -> Scroll(
                        windowId = obj.optLong("window_id", 0L).toInt(),
                        x = obj.optDouble("x", 0.0).toFloat(),
                        y = obj.optDouble("y", 0.0).toFloat(),
                        deltaX = obj.optDouble("delta_x", 0.0).toFloat(),
                        deltaY = obj.optDouble("delta_y", 0.0).toFloat(),
                        isContinuous = obj.optBoolean("is_continuous", true),
                        modifiers = obj.optInt("modifiers", 0)
                    )
                    "key" -> Key(
                        windowId = obj.optLong("window_id", 0L).toInt(),
                        keyCode = obj.optInt("key_code", 0),
                        isDown = obj.optBoolean("is_down", true),
                        isRepeat = obj.optBoolean("is_repeat", false),
                        modifiers = obj.optInt("modifiers", 0)
                    )
                    "text_commit" -> TextCommit(
                        windowId = obj.optLong("window_id", 0L).toInt(),
                        text = obj.optString("text", "")
                    )
                    "window_topology" -> {
                        val arr = obj.optJSONArray("windows") ?: JSONArray()
                        val list = buildList {
                            for (i in 0 until arr.length()) {
                                arr.optJSONObject(i)?.let { add(WindowTopologyItem.fromJson(it)) }
                            }
                        }
                        WindowTopology(list)
                    }
                    "link_quality" -> LinkQuality(
                        linkMode = obj.optString("link_mode", ""),
                        rttMs = obj.optInt("rtt_ms", 0),
                        remoteAddr = obj.optString("remote_addr", "")
                    )
                    "cursor" -> Cursor(
                        kind = obj.optString("kind", "arrow"),
                        hotspotX = obj.optDouble("hotspot_x", 0.0).toFloat(),
                        hotspotY = obj.optDouble("hotspot_y", 0.0).toFloat()
                    )
                    "clipboard_sync" -> ClipboardSync(
                        contentHash = obj.optString("content_hash", ""),
                        clipKind = obj.optInt("clip_kind", 0),
                        text = obj.optString("text", ""),
                        mimeType = obj.optString("mime_type", ""),
                        imageB64 = obj.optString("image_b64", "")
                    )
                    "notification" -> Notification(
                        appBundleId = obj.optString("app_bundle_id", ""),
                        title = obj.optString("title", ""),
                        subtitle = obj.optString("subtitle", ""),
                        body = obj.optString("body", ""),
                        timestampMs = obj.optLong("timestamp_ms", 0L)
                    )
                    "badge_update" -> BadgeUpdate(
                        appBundleId = obj.optString("app_bundle_id", ""),
                        badgeText = obj.optString("badge_text", "")
                    )
                    "file_drop" -> FileDrop(
                        windowId = obj.optLong("window_id", 0L).toInt(),
                        x = obj.optDouble("x", 0.0).toFloat(),
                        y = obj.optDouble("y", 0.0).toFloat(),
                        blobId = obj.optString("blob_id", ""),
                        localPath = obj.optString("local_path", ""),
                        totalBytes = obj.optLong("total_bytes", 0L)
                    )
                    "dingpin_ext" -> DingPinExt(
                        kind = obj.optString("kind", ""),
                        payloadJson = obj.optString("payload_json", "{}")
                    )
                    "fs_response" -> {
                        val arr = obj.optJSONArray("entries") ?: JSONArray()
                        val entries = buildList {
                            for (i in 0 until arr.length()) {
                                arr.optJSONObject(i)?.let { add(RemoteFsEntry.fromJson(it)) }
                            }
                        }
                        FsResponse(
                            requestId = obj.optString("request_id", ""),
                            ok = obj.optBoolean("ok", false),
                            error = obj.optString("error", ""),
                            resolvedPath = obj.optString("resolved_path", ""),
                            parentPath = obj.optString("parent_path", ""),
                            entries = entries,
                            offset = obj.optLong("offset", 0L),
                            totalSize = obj.optLong("total_size", 0L),
                            eof = obj.optBoolean("eof", false),
                            dataB64 = obj.optString("data_b64", "")
                        )
                    }
                    "term_opened" -> TermOpened(
                        sessionId = obj.optString("session_id", ""),
                        ok = obj.optBoolean("ok", false),
                        error = obj.optString("error", ""),
                        cwd = obj.optString("cwd", ""),
                        shell = obj.optString("shell", "")
                    )
                    "term_data" -> TermData(
                        sessionId = obj.optString("session_id", ""),
                        dataB64 = obj.optString("data_b64", "")
                    )
                    "term_closed" -> TermClosed(
                        sessionId = obj.optString("session_id", ""),
                        exitCode = obj.optInt("exit_code", 0),
                        reason = obj.optString("reason", "")
                    )
                    else -> Unknown(type)
                }
            } catch (_: Throwable) {
                parseJvmFallback(json)
            }
        }

        private fun parseJvmFallback(json: String): ControlEvent {
            return try {
                val root = kotlinx.serialization.json.Json.parseToJsonElement(json)
                    as? kotlinx.serialization.json.JsonObject ?: return Unknown("parse_error")
                val type = (root["type"] as? kotlinx.serialization.json.JsonPrimitive)?.content ?: ""
                when (type) {
                    "dingpin_ext" -> DingPinExt(
                        kind = (root["kind"] as? kotlinx.serialization.json.JsonPrimitive)?.content ?: "",
                        payloadJson = (root["payload_json"] as? kotlinx.serialization.json.JsonPrimitive)?.content ?: "{}"
                    )
                    else -> Unknown(type)
                }
            } catch (_: Throwable) {
                Unknown("parse_error")
            }
        }
    }
}

data class RemoteFsEntry(
    val name: String,
    val path: String,
    val isDir: Boolean,
    val size: Long,
    val modifiedMs: Long,
    val isSymlink: Boolean = false,
    val readOnly: Boolean = false
) {
    companion object {
        fun fromJson(obj: JSONObject): RemoteFsEntry = RemoteFsEntry(
            name = obj.optString("name", ""),
            path = obj.optString("path", ""),
            isDir = obj.optBoolean("is_dir", false),
            size = obj.optLong("size", 0L),
            modifiedMs = obj.optLong("modified_ms", 0L),
            isSymlink = obj.optBoolean("is_symlink", false),
            readOnly = obj.optBoolean("read_only", false)
        )
    }
}

enum class ConnectionStageState {
    PENDING,
    ACTIVE,
    SUCCESS,
    SKIPPED,
    FAILED,
    REQUIRES_PRO;

    companion object {
        fun fromWire(raw: String): ConnectionStageState = when (raw.trim().lowercase()) {
            "active" -> ACTIVE
            "ok", "success" -> SUCCESS
            "skipped" -> SKIPPED
            "failed" -> FAILED
            "requires_pro" -> REQUIRES_PRO
            else -> PENDING
        }
    }
}

enum class CloudConnectFailure {
    NONE,
    HOST_OFFLINE,
    HOST_FROZEN,
    RELAY_LEASE_FAILED,
    SESSION_FAILED
}

sealed interface RelayRequiresProResolution {
    data class ShowProUpgrade(val prompt: RelayProPromptState) : RelayRequiresProResolution
    data class ShowError(val reasonKey: String, val markHostOffline: Boolean) : RelayRequiresProResolution
}

object ConnectionFailurePolicy {
    private val jsonParser = Json { ignoreUnknownKeys = true }

    fun classifyCloudError(
        httpCode: Int,
        responseBody: String,
        matchedHostOnline: Boolean,
        isRelayLease: Boolean
    ): CloudConnectFailure {
        val signal = extractErrorSignal(responseBody)
        if ("host_offline" in signal ||
            "device_offline" in signal ||
            "not_online" in signal ||
            "relay_host_unavailable" in signal ||
            "offline" in signal ||
            (!matchedHostOnline && httpCode in setOf(403, 404, 409, 410, 422, 503))
        ) {
            return CloudConnectFailure.HOST_OFFLINE
        }
        if ("frozen" in signal || "suspended" in signal || "quota" in signal) {
            return CloudConnectFailure.HOST_FROZEN
        }
        return if (isRelayLease) CloudConnectFailure.RELAY_LEASE_FAILED else CloudConnectFailure.SESSION_FAILED
    }

    private fun extractErrorSignal(responseBody: String): String {
        val trimmed = responseBody.trim()
        if (trimmed.isEmpty()) return ""
        val parts = mutableListOf<String>()
        runCatching {
            val root = jsonParser.parseToJsonElement(trimmed) as? kotlinx.serialization.json.JsonObject
            if (root != null) {
                for (key in listOf("code", "error", "message")) {
                    val prim = root[key] as? kotlinx.serialization.json.JsonPrimitive
                    if (prim != null && prim.isString) parts.add(prim.content)
                }
                val detail = root["detail"]
                when (detail) {
                    is kotlinx.serialization.json.JsonPrimitive -> if (detail.isString) parts.add(detail.content)
                    is kotlinx.serialization.json.JsonObject -> {
                        for (key in listOf("code", "error", "message")) {
                            val prim = detail[key] as? kotlinx.serialization.json.JsonPrimitive
                            if (prim != null && prim.isString) parts.add(prim.content)
                        }
                    }
                    else -> Unit
                }
            }
        }
        return if (parts.isNotEmpty()) parts.joinToString(" ").lowercase() else trimmed.lowercase()
    }

    fun resolveRelayRequiresPro(
        rawReason: String,
        isAlreadyPro: Boolean,
        cloudFailure: CloudConnectFailure,
        probeOnline: Boolean?,
        deviceId: String,
        targetLabel: String
    ): RelayRequiresProResolution? {
        val prompt = RelayProPromptState.parseFromFailureReason(
            rawReason = rawReason,
            deviceId = deviceId,
            targetLabel = targetLabel
        ) ?: return null
        if (!isAlreadyPro && cloudFailure != CloudConnectFailure.HOST_OFFLINE) {
            return RelayRequiresProResolution.ShowProUpgrade(prompt)
        }
        if (cloudFailure == CloudConnectFailure.HOST_OFFLINE || probeOnline == false) {
            return RelayRequiresProResolution.ShowError("conn.error_host_offline", markHostOffline = true)
        }
        return RelayRequiresProResolution.ShowError("conn.error_pro_relay_unavailable", markHostOffline = false)
    }

    fun classifyConnectionFailureKey(
        reason: String,
        cloudFailure: CloudConnectFailure = CloudConnectFailure.NONE,
        hasSavedPin: Boolean = false,
        isLanPairing: Boolean = false
    ): String {
        val text = reason.lowercase()
        val isAuthOrCodeError = "设备代码不存在或访问密码错误" in reason ||
            "invalid pin" in text ||
            "wrong pin" in text
        return when {
            "host_offline" in text -> "conn.error_host_offline"
            "tailscale unavailable" in text -> "connection.tailscale_enable_phone"
            "invalid tailscale address" in text -> "connection.tailscale_invalid"
            "select tailscale" in text -> "connection.select_tailscale"
            "尝试次数过多" in reason || "too many attempts" in text || "rate limit" in text ->
                "home.error_rate_limited"
            isAuthOrCodeError && cloudFailure == CloudConnectFailure.HOST_OFFLINE && !hasSavedPin ->
                "conn.error_host_offline"
            isAuthOrCodeError -> "home.error_bad_code_or_pin"
            isLanPairing -> "pair.lan_failed"
            else -> "pair.connection_failed"
        }
    }
}

data class ConnectionProgressState(
    val targetLabel: String = "",
    val resolve: ConnectionStageState = ConnectionStageState.PENDING,
    val lan: ConnectionStageState = ConnectionStageState.PENDING,
    val p2p: ConnectionStageState = ConnectionStageState.PENDING,
    val relay: ConnectionStageState = ConnectionStageState.PENDING,
    val localNat: String = "",
    val remoteNat: String = "",
    val detail: String = ""
) {
    fun applyProgressLine(raw: String, isAlreadyPro: Boolean = false): ConnectionProgressState {
        val fields = parsePipeFields(raw.removePrefix("progress|"))
        val stage = fields["stage"]?.lowercase().orEmpty()
        val parsedState = ConnectionStageState.fromWire(fields["state"].orEmpty())
        val state = if (stage == "relay" && parsedState == ConnectionStageState.REQUIRES_PRO && isAlreadyPro) {
            ConnectionStageState.FAILED
        } else {
            parsedState
        }
        val nextLocalNat = fields["local_nat"]?.takeIf { it.isNotBlank() } ?: localNat
        val nextRemoteNat = fields["remote_nat"]?.takeIf { it.isNotBlank() } ?: remoteNat
        val nextDetail = fields["detail"]?.takeIf { it.isNotBlank() } ?: detail
        return when (stage) {
            "resolve" -> copy(resolve = state, localNat = nextLocalNat, remoteNat = nextRemoteNat, detail = nextDetail)
            "lan" -> copy(lan = state, localNat = nextLocalNat, remoteNat = nextRemoteNat, detail = nextDetail)
            "p2p" -> copy(p2p = state, localNat = nextLocalNat, remoteNat = nextRemoteNat, detail = nextDetail)
            "relay" -> copy(relay = state, localNat = nextLocalNat, remoteNat = nextRemoteNat, detail = nextDetail)
            else -> copy(localNat = nextLocalNat, remoteNat = nextRemoteNat, detail = nextDetail)
        }
    }

    companion object {
        internal fun parsePipeFields(body: String): Map<String, String> =
            body.split("|")
                .mapNotNull { seg ->
                    val idx = seg.indexOf('=')
                    if (idx <= 0) null else seg.substring(0, idx).trim() to seg.substring(idx + 1).trim()
                }
                .toMap()
    }
}

data class RelayProPromptState(
    val deviceId: String = "",
    val targetLabel: String = "",
    val localNat: String = "",
    val remoteNat: String = ""
) {
    companion object {
        fun parseFromFailureReason(rawReason: String, deviceId: String, targetLabel: String): RelayProPromptState? {
            if (!rawReason.startsWith("relay_requires_pro")) return null
            val rest = rawReason.removePrefix("relay_requires_pro").removePrefix("|")
            val fields = ConnectionProgressState.parsePipeFields(rest)
            return RelayProPromptState(
                deviceId = deviceId,
                targetLabel = targetLabel,
                localNat = fields["local_nat"].orEmpty(),
                remoteNat = fields["remote_nat"].orEmpty()
            )
        }
    }
}
