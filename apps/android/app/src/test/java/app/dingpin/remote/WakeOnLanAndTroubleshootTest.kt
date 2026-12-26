package app.dingpin.remote

import app.dingpin.remote.core.diagnostics.AiTroubleshootPromptBuilder
import app.dingpin.remote.core.network.WakeOnLanSender
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import ren.onekb.openuu.DingPinTouchFeedback

class WakeOnLanAndTroubleshootTest {
    @Test
    fun normalizesMacAndBuildsStandard102ByteMagicPacket() {
        assertEquals("AA:BB:CC:DD:EE:FF", WakeOnLanSender.normalizeMacAddress("aa:bb:cc:dd:ee:ff"))
        assertEquals("01:23:45:67:89:AB", WakeOnLanSender.normalizeMacAddress("01-23-45-67-89-ab"))
        assertEquals("01:23:45:67:89:AB", WakeOnLanSender.normalizeMacAddress("0123456789ab"))
        assertNull(WakeOnLanSender.normalizeMacAddress("00:00:00:00:00:00"))
        assertNull(WakeOnLanSender.normalizeMacAddress("FF:FF:FF:FF:FF:FF"))
        assertNull(WakeOnLanSender.normalizeMacAddress("zz:bb:cc:dd:ee:ff"))

        val packet = WakeOnLanSender.buildMagicPacket("12:34:56:78:9A:BC")
        assertNotNull(packet)
        val bytes = packet!!
        assertEquals(102, bytes.size)
        for (i in 0 until 6) {
            assertEquals(0xFF.toByte(), bytes[i])
        }
        val expectedMac = byteArrayOf(0x12, 0x34, 0x56, 0x78, 0x9A.toByte(), 0xBC.toByte())
        for (rep in 0 until 16) {
            val offset = 6 + rep * 6
            for (b in 0 until 6) {
                assertEquals(expectedMac[b], bytes[offset + b])
            }
        }
        assertEquals("192.168.1.255", WakeOnLanSender.directedBroadcastIpv4("192.168.1.44:39481"))
        assertNull(WakeOnLanSender.directedBroadcastIpv4("bad"))
    }

    @Test
    fun redactsAllSecretsInAiTroubleshootPrompt() {
        val prompt = AiTroubleshootPromptBuilder.buildPrompt(
            platform = "Android 15",
            appVersion = "Tally Agent v0.1.1",
            scenario = "远控排查",
            error = "Authorization: Bearer super_secret_jwt_12345 relay_token=relay_xyz password=hunter2 pin=654321",
            statusLines = listOf("access_token=abc_secret_999")
        )
        assertTrue(prompt.contains("Android 15"))
        assertTrue(prompt.contains("<redacted>"))
        for (secret in listOf("super_secret_jwt_12345", "relay_xyz", "hunter2", "654321", "abc_secret_999")) {
            assertFalse(prompt.contains(secret))
        }
    }

    @Test
    fun touchFeedbackIsBackwardCompatibleWithAndWithoutIsSecureField() {
        val json = Json { ignoreUnknownKeys = true }
        val legacy = json.decodeFromString(
            DingPinTouchFeedback.serializer(),
            """{"snapped":false,"controlLabel":"搜索","controlRole":"AXTextField","normX":0.5,"normY":0.2,"imeFocused":true,"timestampMs":100}"""
        )
        assertTrue(legacy.imeFocused)
        assertFalse(legacy.isSecure)

        val secure = json.decodeFromString(
            DingPinTouchFeedback.serializer(),
            """{"snapped":false,"controlLabel":"密码框","controlRole":"AXSecureTextField","normX":0.5,"normY":0.4,"imeFocused":true,"isSecure":true,"timestampMs":200}"""
        )
        assertTrue(secure.imeFocused)
        assertTrue(secure.isSecure)
    }
}
