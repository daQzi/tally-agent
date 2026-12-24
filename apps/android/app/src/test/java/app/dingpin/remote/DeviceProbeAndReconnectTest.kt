package app.dingpin.remote

import app.dingpin.remote.core.cloud.CloudDeviceItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import ren.onekb.openuu.ConnectionMode
import ren.onekb.openuu.DeviceBookEntry
import ren.onekb.openuu.DiscoveredPeer
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.TrustedPeer

class DeviceProbeAndReconnectTest {

    @Test
    fun autoReconnectDefaultsToDisabled() {
        assertFalse(OpenUUViewModel.DEFAULT_AUTO_RECONNECT)
    }

    @Test
    fun buildDeviceProbeQueriesIncludesEndpointIdFingerprintAndLanCandidate() {
        val ep = "a".repeat(64)
        val fp = "b".repeat(64)
        val entry = DeviceBookEntry(
            id = "dev-1",
            alias = "MacBook Air",
            target = "477236284",
            port = 39481,
            savedPin = "123456",
            remoteDeviceId = "mac-1",
            deviceCode = "477236284",
            connectionMode = ConnectionMode.DINGPIN,
            lanAddress = "192.168.1.20"
        )
        val trusted = listOf(
            TrustedPeer(
                deviceId = "mac-1",
                deviceName = "MacBook Air",
                certFingerprint = fp,
                endpointId = ep,
                deviceCode = "477236284",
                lastRelayUrl = "",
                lastTicket = "",
                lastConnectedMs = 0L
            )
        )
        val discovered = listOf(
            DiscoveredPeer(
                deviceId = "mac-1",
                deviceName = "MacBook Air",
                os = "macos",
                addresses = listOf("192.168.1.88"),
                port = 40001,
                protocolVersion = 1,
                deviceCode = "477236284",
                endpointId = ep
            )
        )
        val cloud = listOf(
            CloudDeviceItem(
                deviceId = "mac-1",
                hostId = "hst_1",
                endpointId = ep,
                deviceCode = "477236284",
                deviceName = "MacBook Air",
                deviceRole = "host",
                online = true
            )
        )

        val queries = OpenUUViewModel.buildDeviceProbeQueries(
            entries = listOf(entry),
            discoveredPeers = discovered,
            trustedPeers = trusted,
            cloudDevices = cloud,
            wifiOrEthernetActive = true
        )
        assertEquals(1, queries.size)
        val item = queries[0]
        assertEquals("dev-1:dingpin", item.id)
        assertEquals(ep, item.endpointId)
        assertEquals(fp, item.certFingerprint)
        assertEquals("192.168.1.88", item.lanAddress)
        assertEquals(40001, item.lanPort)
    }

    @Test
    fun buildDeviceProbeQueriesFallsBackToSavedLanIpOnlyWhenPinnedAndOnWifi() {
        val fp = "c".repeat(64)
        val entry = DeviceBookEntry(
            id = "dev-2",
            alias = "Studio Mac",
            target = "192.168.2.15",
            port = 39481,
            connectionMode = ConnectionMode.DINGPIN,
            lanAddress = "192.168.2.15",
            certFingerprint = fp
        )

        val wifiQueries = OpenUUViewModel.buildDeviceProbeQueries(
            entries = listOf(entry),
            discoveredPeers = emptyList(),
            trustedPeers = emptyList(),
            cloudDevices = emptyList(),
            wifiOrEthernetActive = true
        )
        assertEquals("192.168.2.15", wifiQueries[0].lanAddress)

        val cellQueries = OpenUUViewModel.buildDeviceProbeQueries(
            entries = listOf(entry),
            discoveredPeers = emptyList(),
            trustedPeers = emptyList(),
            cloudDevices = emptyList(),
            wifiOrEthernetActive = false
        )
        assertEquals("", cellQueries[0].lanAddress)

        val unpinnedQueries = OpenUUViewModel.buildDeviceProbeQueries(
            entries = listOf(entry.copy(certFingerprint = "")),
            discoveredPeers = emptyList(),
            trustedPeers = emptyList(),
            cloudDevices = emptyList(),
            wifiOrEthernetActive = true
        )
        assertEquals("", unpinnedQueries[0].lanAddress)
    }
}
