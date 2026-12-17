package app.dingpin.remote

import app.dingpin.remote.core.protocol.CompanionKeyModifiers
import app.dingpin.remote.core.protocol.RemoteAlertDeepLink
import app.dingpin.remote.core.protocol.RemoteConnectionHello
import app.dingpin.remote.core.protocol.RemoteControlClientMessage
import app.dingpin.remote.core.protocol.RemoteControlFrameCodec
import app.dingpin.remote.core.protocol.RemoteControlFrameDecoder
import app.dingpin.remote.core.protocol.RemoteControlServerMessage
import app.dingpin.remote.core.protocol.RemoteMediaFrameDecoder
import app.dingpin.remote.core.protocol.RemoteMediaFrameFlags
import app.dingpin.remote.core.protocol.RemoteMediaFrameHeader
import app.dingpin.remote.core.protocol.RemoteMediaFrameType
import app.dingpin.remote.core.protocol.RemotePairUri
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.StandardCharsets

class RemoteProtocolTest {
    @Test
    fun mediaFrameHeader18ByteAndChunkedDecoderMatchSwiftWireFormat() {
        val sps = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0.toByte(), 0x1F)
        val idr = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x65, 0x88.toByte(), 0x84.toByte(), 0x21, 0xFF.toByte())

        val pkt1 = RemoteMediaFrameHeader.pack(
            type = RemoteMediaFrameType.SPS_PPS,
            flags = RemoteMediaFrameFlags.PORTRAIT_STAGE,
            seq = 42L,
            ptsUs = 1_234_567_890L,
            payload = sps
        )
        val pkt2 = RemoteMediaFrameHeader.pack(
            type = RemoteMediaFrameType.IDR_KEYFRAME,
            flags = RemoteMediaFrameFlags.KEYFRAME or RemoteMediaFrameFlags.PORTRAIT_STAGE,
            seq = 43L,
            ptsUs = 1_234_584_556L,
            payload = idr
        )
        assertEquals(18 + sps.size, pkt1.size)

        val combined = pkt1 + pkt2
        val decoder = RemoteMediaFrameDecoder()
        val partial = decoder.append(combined.copyOfRange(0, 10))
        assertTrue(partial.isEmpty())

        val decoded = decoder.append(combined.copyOfRange(10, combined.size))
        assertEquals(2, decoded.size)
        assertEquals(RemoteMediaFrameType.SPS_PPS, decoded[0].header.type)
        assertEquals(RemoteMediaFrameFlags.PORTRAIT_STAGE, decoded[0].header.flags)
        assertEquals(42L, decoded[0].header.seq)
        assertEquals(1_234_567_890L, decoded[0].header.ptsUs)
        assertArrayEquals(sps, decoded[0].payload)

        assertEquals(RemoteMediaFrameType.IDR_KEYFRAME, decoded[1].header.type)
        assertEquals(
            RemoteMediaFrameFlags.KEYFRAME or RemoteMediaFrameFlags.PORTRAIT_STAGE,
            decoded[1].header.flags
        )
        assertEquals(43L, decoded[1].header.seq)
        assertArrayEquals(idr, decoded[1].payload)
    }

    @Test
    fun controlFrameCodecDecodesSwiftSampleMessages() {
        val swiftHelloAckJson = """
            {
              "type": "helloAck",
              "ok": true,
              "message": "已连接 DingPin Host",
              "sessionId": "sess-1",
              "protocolVersion": 1,
              "allowControl": true,
              "apkDownloadUrl": "http://192.168.1.42:47920/download/dingpin-android.apk",
              "pins": [
                {
                  "id": "pin-123",
                  "appName": "微信",
                  "title": "微信",
                  "bundleID": "com.tencent.xinWeChat",
                  "profile": "chat",
                  "profileLabel": "聊天沟通",
                  "stateLabel": "30 fps",
                  "ocrSummary": "新消息",
                  "isReflowed": false,
                  "aspectRatio": 1.45,
                  "supportsReflow": true,
                  "sourceKind": "window",
                  "isFullDesktop": false,
                  "quickPresets": [
                    { "id": "reply_ok", "label": "收到马上看", "kind": "sendText", "payload": "收到", "prominent": true }
                  ]
                }
              ],
              "activePinId": "pin-123"
            }
        """.trimIndent()

        val wire = RemoteControlFrameCodec.encodePayload(swiftHelloAckJson.toByteArray(StandardCharsets.UTF_8)) +
            RemoteControlFrameCodec.encodeClientMessage(
                RemoteControlClientMessage(
                    type = "aiSilentAction",
                    pinId = "pin-123",
                    goal = "点击允许按钮",
                    modifiers = CompanionKeyModifiers(cmd = true)
                )
            )

        val decoder = RemoteControlFrameDecoder()
        assertTrue(decoder.append(wire.copyOfRange(0, 6)).isEmpty())
        val frames = decoder.append(wire.copyOfRange(6, wire.size))
        assertEquals(2, frames.size)

        val serverMsg = RemoteControlFrameCodec.json.decodeFromString<RemoteControlServerMessage>(
            String(frames[0], StandardCharsets.UTF_8)
        )
        assertEquals("helloAck", serverMsg.type)
        assertEquals(1, serverMsg.pins?.size)
        assertEquals("微信", serverMsg.pins?.first()?.appName)

        val clientMsg = RemoteControlFrameCodec.json.decodeFromString<RemoteControlClientMessage>(
            String(frames[1], StandardCharsets.UTF_8)
        )
        assertEquals("aiSilentAction", clientMsg.type)
        assertEquals("点击允许按钮", clientMsg.goal)
        assertEquals(true, clientMsg.modifiers?.cmd)

        val helloBytes = RemoteControlFrameCodec.encodeHello(
            RemoteConnectionHello(role = "control", token = "tok1", protocolVersion = 1)
        )
        assertTrue(String(helloBytes, 4, helloBytes.size - 4, StandardCharsets.UTF_8).contains("\"protocolVersion\":1"))
    }

    @Test
    fun pairUriAndAlertDeepLinkRoundTrip() {
        val fp = "ab".repeat(32)
        val raw = "tally://pair?host=192.168.1.42&ts=100.88.14.9&port=47930&webPort=47920&fp=$fp&token=deadbeef1234&v=1"
        val parsed = RemotePairUri.parse(raw)
        assertNotNull(parsed)
        assertEquals("192.168.1.42", parsed?.lanHost)
        assertEquals("100.88.14.9", parsed?.tailscaleHost)
        assertEquals(47930, parsed?.tlsPort)
        assertEquals(47920, parsed?.webPort)
        assertEquals(fp, parsed?.fingerprintSha256)
        assertEquals("deadbeef1234", parsed?.token)

        val rebuilt = RemotePairUri.parse(parsed!!.build())
        assertEquals(parsed, rebuilt)

        val alertLink = RemoteAlertDeepLink.parse("tally://remote?pin=uuid-999")
        assertNotNull(alertLink)
        assertEquals("uuid-999", alertLink?.pinId)
        assertEquals("uuid-999", RemoteAlertDeepLink.parse("dingpin://remote?pin=uuid-999")?.pinId)
    }

    @Test
    fun decodesV2WatchAlertThumbnailsRunningAppsAndListenStatePayloads() {
        val v2Payloads = listOf(
            """
            {
              "type": "watchAlert",
              "ok": true,
              "watchAlert": {
                "alertId": "a1",
                "pinId": "pin-1",
                "appName": "终端",
                "bundleId": "com.googlecode.iterm2",
                "headline": "测试通过",
                "summary": "85/85 tests passed",
                "severity": "success",
                "timestampMs": 1733400001000,
                "thumbnailBase64": "AQID"
              }
            }
            """.trimIndent(),
            """
            {
              "type": "pinThumbnails",
              "ok": true,
              "thumbnails": [
                {
                  "pinId": "pin-1",
                  "imageBase64": "AAAA",
                  "width": 360,
                  "height": 240,
                  "updatedAtMs": 1733400002000
                }
              ]
            }
            """.trimIndent(),
            """
            {
              "type": "runningAppsUpdate",
              "ok": true,
              "runningApps": [
                {
                  "windowId": 108,
                  "bundleId": "dev.zed.Zed",
                  "appName": "Zed",
                  "windowTitle": "DingPin",
                  "windowCount": 2,
                  "iconBase64": "BBBB"
                }
              ]
            }
            """.trimIndent(),
            """
            {
              "type": "listenState",
              "ok": true,
              "activeListenPinId": "pin-1",
              "listenSessions": [
                {
                  "pinId": "pin-1",
                  "isStandalone": false,
                  "appName": "Zoom",
                  "title": "周会",
                  "isListening": true,
                  "elapsedClockText": "04:12",
                  "statusBanner": "正在实时收音",
                  "entries": [
                    {
                      "id": "e1",
                      "speaker": "对方",
                      "text": "请确认客户端版本号",
                      "isFinal": true,
                      "elapsedSeconds": 252.0
                    }
                  ],
                  "activeWindowPartial": "好的",
                  "cards": [
                    {
                      "id": "c1",
                      "questionSummary": "版本号",
                      "markdownAnswer": "建议发布 v2.0",
                      "providerLabel": "Qwen",
                      "isStreaming": false
                    }
                  ]
                }
              ]
            }
            """.trimIndent()
        )

        val decoder = RemoteControlFrameDecoder()
        val combined = v2Payloads.fold(ByteArray(0)) { acc, item ->
            acc + RemoteControlFrameCodec.encodePayload(item.toByteArray(StandardCharsets.UTF_8))
        }
        val frames = decoder.append(combined)
        assertEquals(4, frames.size)

        val alertMsg = RemoteControlFrameCodec.json.decodeFromString<RemoteControlServerMessage>(
            String(frames[0], StandardCharsets.UTF_8)
        )
        assertEquals("watchAlert", alertMsg.type)
        assertEquals("终端", alertMsg.watchAlert?.appName)
        assertEquals("85/85 tests passed", alertMsg.watchAlert?.summary)

        val thumbMsg = RemoteControlFrameCodec.json.decodeFromString<RemoteControlServerMessage>(
            String(frames[1], StandardCharsets.UTF_8)
        )
        assertEquals(360, thumbMsg.thumbnails?.firstOrNull()?.width)

        val appsMsg = RemoteControlFrameCodec.json.decodeFromString<RemoteControlServerMessage>(
            String(frames[2], StandardCharsets.UTF_8)
        )
        assertEquals("Zed", appsMsg.runningApps?.firstOrNull()?.appName)
        assertEquals(2, appsMsg.runningApps?.firstOrNull()?.windowCount)

        val listenMsg = RemoteControlFrameCodec.json.decodeFromString<RemoteControlServerMessage>(
            String(frames[3], StandardCharsets.UTF_8)
        )
        assertEquals("pin-1", listenMsg.activeListenPinId)
        assertTrue(listenMsg.listenSessions?.firstOrNull()?.isListening == true)
        assertEquals("请确认客户端版本号", listenMsg.listenSessions?.firstOrNull()?.entries?.firstOrNull()?.text)
        assertEquals("建议发布 v2.0", listenMsg.listenSessions?.firstOrNull()?.cards?.firstOrNull()?.markdownAnswer)
    }
}
