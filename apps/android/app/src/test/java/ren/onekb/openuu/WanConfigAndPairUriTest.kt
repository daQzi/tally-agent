package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WanConfigAndPairUriTest {

    @Test
    fun rescanningOnlyReconnectsThePreviouslyPairedComputer() {
        val fp = "ab".repeat(32)
        val scanned = DingPinPairUri.parse("tally://connect?id=mac1&fp=$fp&lan=172.20.0.24&port=39500")!!
        assertTrue(scanned.canReconnectFromScanner("mac1", fp.uppercase()))
        assertFalse(scanned.canReconnectFromScanner("another", fp))
        assertFalse(scanned.canReconnectFromScanner("mac1", "cd".repeat(32)))
        assertFalse(scanned.canReconnectFromScanner(null, null))
        assertFalse(scanned.copy(certFingerprint = "").canReconnectFromScanner("mac1", ""))
    }

    @Test
    fun localReconnectUsesTheActualWifiPrefixAndOnlyForLanTargets() {
        val entry = DeviceBookEntry(id = "last", alias = "Mac", target = "172.20.0.24", lanAddress = "172.20.0.24")
        val phone = byteArrayOf(172.toByte(), 20, 3, 12)
        assertTrue(entry.onLocalSubnet(phone, 22))
        assertFalse(entry.onLocalSubnet(phone, 24))
        assertFalse(entry.onLocalSubnet(phone, 0))
        assertFalse(entry.onLocalSubnet(ByteArray(16), 22))
        assertFalse(entry.copy(target = "123456789").onLocalSubnet(phone, 22))
        assertFalse(entry.copy(connectionMode = ConnectionMode.TAILSCALE).onLocalSubnet(phone, 22))
    }

    @Test
    fun privatePairingCodeKeepsDeviceIdentityWithoutEnablingDingPinNetwork() {
        val qr = DingPinPairUri.parse("tally://connect?network=0&id=mac1&code=123456789&ts=fd7a%3A115c%3Aa1e0%3A%3A4&port=39482")!!
        assertFalse(qr.network)
        assertEquals("", qr.dingPinTarget)
        assertEquals("mac1", qr.deviceId)
        assertEquals("123456789", qr.code)
        assertEquals("fd7a:115c:a1e0::4", qr.ts)
        assertEquals("[fd7a:115c:a1e0::4]:39482", qr.preferredTarget)
        assertEquals(39482, qr.port)
    }

    @Test
    fun savedDeviceMigrationMergesRescanByIdentityAndKeepsUserDetails() {
        val old = DeviceBookEntry(
            id = "saved", alias = "Work computer", target = "123456789", deviceCode = "123456789",
            remoteDeviceId = "host1", savedPin = "654321", favorite = true, notes = "keep"
        )
        assertEquals(ConnectionMode.DINGPIN, old.connectionMode)
        val dir = kotlin.io.path.createTempDirectory().toFile()
        try {
            val repo = DeviceBookRepository(dir)
            val updated = repo.mergeEntry(listOf(old), DeviceBookEntry(
                id = "", alias = "New host name", target = "123456789", remoteDeviceId = "host1",
                connectionMode = ConnectionMode.TAILSCALE, tailscaleAddress = "100.88.1.2"
            )).single()
            assertEquals("saved", updated.id)
            assertEquals("Work computer", updated.alias)
            assertEquals("654321", updated.savedPin)
            assertEquals("keep", updated.notes)
            assertTrue(updated.favorite)
            assertEquals(ConnectionMode.TAILSCALE, updated.connectionMode)
            assertEquals("100.88.1.2", updated.connectionTarget)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun pairUriParsesTailscaleParamAndFallsBackWhenNeeded() {
        val uriWithCodeAndTs = DingPinPairUri.parse(
            "tally://connect?code=123456789&pin=654321&lan=192.168.1.10&ts=100.88.1.2&port=39481&name=MyMac"
        )
        assertNotNull(uriWithCodeAndTs)
        assertEquals("123456789", uriWithCodeAndTs!!.code)
        assertEquals("654321", uriWithCodeAndTs.pin)
        assertEquals("192.168.1.10", uriWithCodeAndTs.lan)
        assertEquals("100.88.1.2", uriWithCodeAndTs.ts)
        assertEquals(39481, uriWithCodeAndTs.port)
        assertEquals("MyMac", uriWithCodeAndTs.name)
        assertEquals("123456789", uriWithCodeAndTs.preferredTarget)

        val tsOnlyUri = DingPinPairUri.parse("tally://connect?pin=654321&ts=100.88.1.2&port=39481")
        assertNotNull(tsOnlyUri)
        assertEquals("100.88.1.2:39481", tsOnlyUri!!.preferredTarget)
        assertEquals("100.88.1.2:39481", DingPinPairUri.parse("dingpin://connect?pin=654321&ts=100.88.1.2&port=39481")?.preferredTarget)
    }
}
