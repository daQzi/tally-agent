package app.dingpin.remote.core.protocol

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.ByteArrayOutputStream
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.charset.StandardCharsets

enum class RemoteMediaFrameType(val byteValue: Byte) {
    SPS_PPS(0x01),
    IDR_KEYFRAME(0x02),
    P_FRAME(0x03),
    AUDIO_AAC(0x04),
    CURSOR_UPDATE(0x05);

    companion object {
        fun fromByte(value: Byte): RemoteMediaFrameType? = entries.firstOrNull { it.byteValue == value }
    }
}

object RemoteMediaFrameFlags {
    const val KEYFRAME: Int = 1 shl 0
    const val PORTRAIT_STAGE: Int = 1 shl 1
}

data class RemoteMediaFrameHeader(
    val type: RemoteMediaFrameType,
    val flags: Int = 0,
    val seq: Long,
    val ptsUs: Long,
    val payloadLength: Int
) {
    fun encode(): ByteArray {
        val out = ByteArray(BYTE_SIZE)
        out[0] = type.byteValue
        out[1] = (flags and 0xFF).toByte()
        writeUInt32BE(out, 2, seq)
        writeUInt64BE(out, 6, ptsUs)
        writeUInt32BE(out, 14, payloadLength.toLong())
        return out
    }

    companion object {
        const val BYTE_SIZE = 18
        const val MAX_PAYLOAD_BYTES = 8 * 1024 * 1024

        fun decode(bytes: ByteArray, offset: Int = 0): RemoteMediaFrameHeader? {
            if (bytes.size - offset < BYTE_SIZE) return null
            val frameType = RemoteMediaFrameType.fromByte(bytes[offset]) ?: return null
            val flags = bytes[offset + 1].toInt() and 0xFF
            val seq = readUInt32BE(bytes, offset + 2)
            val ptsUs = readUInt64BE(bytes, offset + 6)
            val payloadLengthLong = readUInt32BE(bytes, offset + 14)
            if (payloadLengthLong > MAX_PAYLOAD_BYTES) return null
            return RemoteMediaFrameHeader(
                type = frameType,
                flags = flags,
                seq = seq,
                ptsUs = ptsUs,
                payloadLength = payloadLengthLong.toInt()
            )
        }

        fun pack(
            type: RemoteMediaFrameType,
            flags: Int = 0,
            seq: Long,
            ptsUs: Long,
            payload: ByteArray
        ): ByteArray {
            val header = RemoteMediaFrameHeader(
                type = type,
                flags = flags,
                seq = seq,
                ptsUs = ptsUs,
                payloadLength = payload.size
            )
            val packet = ByteArray(BYTE_SIZE + payload.size)
            System.arraycopy(header.encode(), 0, packet, 0, BYTE_SIZE)
            System.arraycopy(payload, 0, packet, BYTE_SIZE, payload.size)
            return packet
        }

        private fun writeUInt32BE(dst: ByteArray, offset: Int, value: Long) {
            dst[offset] = ((value ushr 24) and 0xFF).toByte()
            dst[offset + 1] = ((value ushr 16) and 0xFF).toByte()
            dst[offset + 2] = ((value ushr 8) and 0xFF).toByte()
            dst[offset + 3] = (value and 0xFF).toByte()
        }

        private fun writeUInt64BE(dst: ByteArray, offset: Int, value: Long) {
            for (i in 0 until 8) {
                val shift = (7 - i) * 8
                dst[offset + i] = ((value ushr shift) and 0xFF).toByte()
            }
        }

        private fun readUInt32BE(src: ByteArray, offset: Int): Long {
            return ((src[offset].toLong() and 0xFF) shl 24) or
                ((src[offset + 1].toLong() and 0xFF) shl 16) or
                ((src[offset + 2].toLong() and 0xFF) shl 8) or
                (src[offset + 3].toLong() and 0xFF)
        }

        private fun readUInt64BE(src: ByteArray, offset: Int): Long {
            var v = 0L
            for (i in 0 until 8) {
                v = (v shl 8) or (src[offset + i].toLong() and 0xFF)
            }
            return v
        }
    }
}

data class DecodedMediaFrame(
    val header: RemoteMediaFrameHeader,
    val payload: ByteArray
)

class RemoteFrameDecodeException(message: String) : IllegalStateException(message)

class RemoteMediaFrameDecoder {
    private val acc = ByteArrayOutputStream()

    fun append(chunk: ByteArray, length: Int = chunk.size): List<DecodedMediaFrame> {
        if (length > 0) {
            acc.write(chunk, 0, length)
        }
        val raw = acc.toByteArray()
        var cursor = 0
        val out = mutableListOf<DecodedMediaFrame>()

        while (raw.size - cursor >= RemoteMediaFrameHeader.BYTE_SIZE) {
            val frameType = RemoteMediaFrameType.fromByte(raw[cursor])
            if (frameType == null) {
                acc.reset()
                throw RemoteFrameDecodeException("Invalid media frame type byte: ${raw[cursor]}")
            }
            val payloadLen = ((raw[cursor + 14].toLong() and 0xFF) shl 24) or
                ((raw[cursor + 15].toLong() and 0xFF) shl 16) or
                ((raw[cursor + 16].toLong() and 0xFF) shl 8) or
                (raw[cursor + 17].toLong() and 0xFF)
            if (payloadLen > RemoteMediaFrameHeader.MAX_PAYLOAD_BYTES) {
                acc.reset()
                throw RemoteFrameDecodeException("Media payload exceeds cap: $payloadLen")
            }
            val totalNeeded = RemoteMediaFrameHeader.BYTE_SIZE + payloadLen.toInt()
            if (raw.size - cursor < totalNeeded) {
                break
            }
            val header = RemoteMediaFrameHeader.decode(raw, cursor)
                ?: throw RemoteFrameDecodeException("Malformed media header")
            val payload = raw.copyOfRange(cursor + RemoteMediaFrameHeader.BYTE_SIZE, cursor + totalNeeded)
            out.add(DecodedMediaFrame(header, payload))
            cursor += totalNeeded
        }

        acc.reset()
        if (cursor < raw.size) {
            acc.write(raw, cursor, raw.size - cursor)
        }
        return out
    }
}

object RemoteControlFrameCodec {
    const val MAX_FRAME_BYTES = 2 * 1024 * 1024

    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = false
        explicitNulls = false
    }

    val helloJson = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    fun encodePayload(payload: ByteArray): ByteArray {
        val len = payload.size
        val out = ByteArray(4 + len)
        out[0] = ((len ushr 24) and 0xFF).toByte()
        out[1] = ((len ushr 16) and 0xFF).toByte()
        out[2] = ((len ushr 8) and 0xFF).toByte()
        out[3] = (len and 0xFF).toByte()
        System.arraycopy(payload, 0, out, 4, len)
        return out
    }

    fun encodeHello(hello: RemoteConnectionHello): ByteArray =
        encodePayload(helloJson.encodeToString(hello).toByteArray(StandardCharsets.UTF_8))

    fun encodeClientMessage(message: RemoteControlClientMessage): ByteArray =
        encodePayload(json.encodeToString(message).toByteArray(StandardCharsets.UTF_8))

    inline fun <reified T> encodeJson(value: T): ByteArray {
        val str = json.encodeToString(value)
        return encodePayload(str.toByteArray(StandardCharsets.UTF_8))
    }
}

class RemoteControlFrameDecoder {
    private val acc = ByteArrayOutputStream()

    fun append(chunk: ByteArray, length: Int = chunk.size): List<ByteArray> {
        if (length > 0) {
            acc.write(chunk, 0, length)
        }
        val raw = acc.toByteArray()
        var cursor = 0
        val out = mutableListOf<ByteArray>()

        while (raw.size - cursor >= 4) {
            val payloadLen = ((raw[cursor].toLong() and 0xFF) shl 24) or
                ((raw[cursor + 1].toLong() and 0xFF) shl 16) or
                ((raw[cursor + 2].toLong() and 0xFF) shl 8) or
                (raw[cursor + 3].toLong() and 0xFF)
            if (payloadLen > RemoteControlFrameCodec.MAX_FRAME_BYTES) {
                acc.reset()
                throw RemoteFrameDecodeException("Control payload exceeds cap: $payloadLen")
            }
            val totalNeeded = 4 + payloadLen.toInt()
            if (raw.size - cursor < totalNeeded) {
                break
            }
            out.add(raw.copyOfRange(cursor + 4, cursor + totalNeeded))
            cursor += totalNeeded
        }

        acc.reset()
        if (cursor < raw.size) {
            acc.write(raw, cursor, raw.size - cursor)
        }
        return out
    }
}

@Serializable
data class RemoteConnectionHello(
    val role: String,
    val token: String,
    val deviceName: String? = null,
    val viewportWidth: Double? = null,
    val viewportHeight: Double? = null,
    val pinId: String? = null,
    val protocolVersion: Int = 1
)

@Serializable
data class CompanionKeyModifiers(
    val cmd: Boolean = false,
    val ctrl: Boolean = false,
    val opt: Boolean = false,
    val shift: Boolean = false
)

@Serializable
data class CompanionQuickPreset(
    val id: String,
    val label: String,
    val kind: String,
    val payload: String,
    val prominent: Boolean = false
)

@Serializable
data class CompanionPinSummary(
    val id: String,
    val appName: String,
    val title: String,
    val bundleID: String,
    val profile: String,
    val profileLabel: String,
    val stateLabel: String,
    val ocrSummary: String = "",
    val alertHeadline: String? = null,
    val isReflowed: Boolean = false,
    val aspectRatio: Double = 1.6,
    val supportsReflow: Boolean = true,
    val sourceKind: String = "window",
    val isFullDesktop: Boolean = false,
    val quickPresets: List<CompanionQuickPreset> = emptyList(),
    val isWatching: Boolean = false,
    val isListening: Boolean = false,
    val unreadAlertCount: Int = 0,
    val alertSeverity: String? = null,
    val alertSummary: String? = null,
    val iconBase64: String? = null,
    val windowId: Long? = null
)

@Serializable
data class RemotePinThumbnail(
    val pinId: String,
    val imageBase64: String,
    val width: Int,
    val height: Int,
    val updatedAtMs: Long = 0L
)

@Serializable
data class RemoteRunningAppItem(
    val windowId: Long,
    val bundleId: String,
    val appName: String,
    val windowTitle: String,
    val windowCount: Int = 1,
    val iconBase64: String? = null
)

@Serializable
data class RemoteWatchAlertPush(
    val alertId: String,
    val pinId: String,
    val appName: String,
    val bundleId: String,
    val headline: String,
    val summary: String,
    val severity: String,
    val timestampMs: Long = 0L,
    val thumbnailBase64: String? = null,
    val deviceCode: String? = null,
    val agentKind: String? = null,
    val deepLink: String? = null
)

@Serializable
data class RemoteListenTranscriptItem(
    val id: String,
    val speaker: String,
    val text: String,
    val isFinal: Boolean,
    val elapsedSeconds: Double
)

@Serializable
data class RemoteListenCardItem(
    val id: String,
    val questionSummary: String,
    val markdownAnswer: String,
    val providerLabel: String,
    val isStreaming: Boolean
)

@Serializable
data class RemoteListenSessionSummary(
    val pinId: String,
    val isStandalone: Boolean = false,
    val appName: String,
    val title: String,
    val isListening: Boolean = false,
    val elapsedClockText: String = "00:00",
    val statusBanner: String = "",
    val entries: List<RemoteListenTranscriptItem> = emptyList(),
    val activeWindowPartial: String? = null,
    val activeMicPartial: String? = null,
    val cards: List<RemoteListenCardItem> = emptyList()
)

@Serializable
data class RemoteControlClientMessage(
    val type: String,
    val pinId: String? = null,
    val nx: Double? = null,
    val ny: Double? = null,
    val dx: Double? = null,
    val dy: Double? = null,
    val relative: Boolean? = null,
    val button: String? = null,
    val clickCount: Int? = null,
    val modifiers: CompanionKeyModifiers? = null,
    val deltaX: Double? = null,
    val deltaY: Double? = null,
    val isPinchZoom: Boolean? = null,
    val keyCode: Int? = null,
    val text: String? = null,
    val submitMode: String? = null,
    val actionKind: String? = null,
    val actionPayload: String? = null,
    val pressReturn: Boolean? = null,
    val challengeId: String? = null,
    val goal: String? = null,
    val bypassSafety: Boolean? = null,
    val stageMode: String? = null,
    val viewportWidth: Double? = null,
    val viewportHeight: Double? = null,
    val orientation: String? = null,
    val enabled: Boolean? = null,
    val lockOnExit: Boolean? = null,
    val clientTimeMs: Long? = null,
    val windowId: Long? = null,
    val bundleId: String? = null
)

@Serializable
data class RemoteControlServerMessage(
    val type: String,
    val ok: Boolean? = null,
    val message: String? = null,
    val code: String? = null,
    val sessionId: String? = null,
    val protocolVersion: Int? = null,
    val allowControl: Boolean? = null,
    val serverCapabilities: List<String>? = null,
    val apkDownloadUrl: String? = null,
    val pins: List<CompanionPinSummary>? = null,
    val pinId: String? = null,
    val activePinId: String? = null,
    val width: Int? = null,
    val height: Int? = null,
    val bundleId: String? = null,
    val appName: String? = null,
    val recommendedGesturePreset: String? = null,
    val splitPaneRatio: Double? = null,
    val shouldAutoStage: Boolean? = null,
    val stageActive: Boolean? = null,
    val stageMode: String? = null,
    val actualWidth: Double? = null,
    val actualHeight: Double? = null,
    val stageSupported: Boolean? = null,
    val privacyEnabled: Boolean? = null,
    val lockOnExit: Boolean? = null,
    val blockedHighRisk: Boolean? = null,
    val challengeId: String? = null,
    val matchedRules: List<String>? = null,
    val driftedAppName: String? = null,
    val driftedBundleId: String? = null,
    val cursorShape: String? = null,
    val nx: Double? = null,
    val ny: Double? = null,
    val text: String? = null,
    val clientTimeMs: Long? = null,
    val serverTimeMs: Long? = null,
    val thumbnails: List<RemotePinThumbnail>? = null,
    val runningApps: List<RemoteRunningAppItem>? = null,
    val watchAlert: RemoteWatchAlertPush? = null,
    val listenSessions: List<RemoteListenSessionSummary>? = null,
    val activeListenPinId: String? = null
)

data class RemotePairUri(
    val lanHost: String?,
    val tailscaleHost: String?,
    val tlsPort: Int,
    val webPort: Int,
    val fingerprintSha256: String,
    val token: String,
    val version: Int = 1
) {
    fun build(): String {
        val params = mutableListOf<String>()
        if (!lanHost.isNullOrBlank()) params += "host=${enc(lanHost)}"
        if (!tailscaleHost.isNullOrBlank()) params += "ts=${enc(tailscaleHost)}"
        params += "port=$tlsPort"
        if (webPort > 0) params += "webPort=$webPort"
        params += "fp=${enc(fingerprintSha256.lowercase())}"
        params += "token=${enc(token)}"
        params += "v=$version"
        return "tally://pair?${params.joinToString("&")}"
    }

    companion object {
        fun parse(raw: String): RemotePairUri? {
            val trimmed = raw.trim()
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            if ((!uri.scheme.equals("tally", ignoreCase = true) && !uri.scheme.equals("dingpin", ignoreCase = true)) ||
                !uri.host.equals("pair", ignoreCase = true)
            ) {
                return null
            }
            val queryMap = parseQueryMap(uri.rawQuery)
            val port = queryMap["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            val fp = queryMap["fp"]?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
            val token = queryMap["token"]?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val webPort = queryMap["webPort"]?.toIntOrNull() ?: 0
            val version = queryMap["v"]?.toIntOrNull() ?: 1
            return RemotePairUri(
                lanHost = queryMap["host"]?.takeIf { it.isNotBlank() },
                tailscaleHost = queryMap["ts"]?.takeIf { it.isNotBlank() },
                tlsPort = port,
                webPort = webPort,
                fingerprintSha256 = fp,
                token = token,
                version = version
            )
        }

        private fun enc(v: String): String = URLEncoder.encode(v, StandardCharsets.UTF_8.name())
    }
}

data class RemoteAlertDeepLink(
    val pinId: String?
) {
    companion object {
        fun parse(raw: String): RemoteAlertDeepLink? {
            val uri = runCatching { URI(raw.trim()) }.getOrNull() ?: return null
            if ((!uri.scheme.equals("tally", ignoreCase = true) && !uri.scheme.equals("dingpin", ignoreCase = true)) ||
                !uri.host.equals("remote", ignoreCase = true)
            ) {
                return null
            }
            val q = parseQueryMap(uri.rawQuery)
            return RemoteAlertDeepLink(pinId = q["pin"]?.takeIf { it.isNotBlank() })
        }
    }
}

internal fun parseQueryMap(rawQuery: String?): Map<String, String> {
    if (rawQuery.isNullOrBlank()) return emptyMap()
    val map = linkedMapOf<String, String>()
    for (pair in rawQuery.split('&')) {
        val eq = pair.indexOf('=')
        if (eq <= 0) continue
        val key = URLDecoder.decode(pair.substring(0, eq), StandardCharsets.UTF_8.name())
        val value = URLDecoder.decode(pair.substring(eq + 1), StandardCharsets.UTF_8.name())
        map.putIfAbsent(key, value)
    }
    return map
}

object MacKeyCodes {
    const val KEY_A = 0
    const val KEY_S = 1
    const val KEY_Z = 6
    const val KEY_C = 8
    const val KEY_V = 9
    const val KEY_W = 13
    const val KEY_R = 15
    const val RETURN = 36
    const val TAB = 48
    const val SPACE = 49
    const val BACKSPACE = 51
    const val ESCAPE = 53
    const val LEFT = 123
    const val RIGHT = 124
    const val DOWN = 125
    const val UP = 126
}
