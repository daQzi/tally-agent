package app.dingpin.remote

import app.dingpin.remote.core.cloud.CloudConfig
import app.dingpin.remote.core.cloud.CloudDeviceItem
import app.dingpin.remote.core.cloud.CloudUiState
import app.dingpin.remote.core.cloud.CloudUserProfile
import app.dingpin.remote.core.cloud.EntitlementPayload
import app.dingpin.remote.core.cloud.MobileAgentHookSession
import app.dingpin.remote.core.cloud.MobileLiveQATeleprompterEvent
import app.dingpin.remote.core.cloud.RedeemCodeNormalizer
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import ren.onekb.openuu.DeviceBookEntry
import ren.onekb.openuu.DeviceBookRepository

class CloudAccountUnitTest {

    @Test
    fun loginGateRequiresLoginOnlyWhenCloudConfigured() {
        val disabled = CloudUiState(config = CloudConfig(cloudUrl = ""))
        assertFalse(disabled.isCloudEnabled)
        assertFalse(disabled.requiresLoginGate)

        val enabledLoggedOut = CloudUiState(config = CloudConfig(cloudUrl = "https://cloud.tally.app"))
        assertTrue(enabledLoggedOut.isCloudEnabled)
        assertTrue(enabledLoggedOut.requiresLoginGate)

        val enabledLoggedIn = enabledLoggedOut.copy(user = CloudUserProfile(id = "u1", identifier = "dev@tally.app"))
        assertFalse(enabledLoggedIn.requiresLoginGate)
    }

    @Test
    fun redeemCodeNormalizerStripsSpacesAndUppercases() {
        assertEquals("TALLY-PRO3-0DAY-DEMO", RedeemCodeNormalizer.normalize("  tally-pro3-0day-demo  "))
        assertEquals("TALLY-CRED-1000", RedeemCodeNormalizer.normalize("tally - cred - 1000"))
    }

    @Test
    fun syncFromCloudDevicesPreservesLocalAliasFavoriteAndSavedPin() {
        val tmpDir: File = Files.createTempDirectory("tally-devicebook-test").toFile()
        try {
            val repo = DeviceBookRepository(tmpDir)
            val initial = listOf(
                DeviceBookEntry(
                    id = "local-1",
                    alias = "My Studio Mac",
                    target = "123456789",
                    savedPin = "998877",
                    favorite = true,
                    remoteDeviceId = "dev-mac-1",
                    deviceCode = "123456789"
                )
            )
            val synced = repo.mergeCloudDevices(
                initial,
                listOf(
                    CloudDeviceItem(
                        deviceId = "dev-mac-1",
                        deviceCode = "123456789",
                        deviceName = "MacBook Pro",
                        platform = "macos",
                        deviceRole = "host",
                        lanHint = "192.168.1.50",
                        tailscaleIp = "100.64.0.10"
                    ),
                    CloudDeviceItem(
                        deviceId = "dev-ios-1",
                        deviceName = "iPhone",
                        platform = "ios",
                        deviceRole = "mobile"
                    )
                )
            )
            assertEquals(1, synced.size)
            val mac = synced.first()
            assertEquals("My Studio Mac", mac.alias)
            assertEquals("998877", mac.savedPin)
            assertTrue(mac.favorite)
            assertEquals("100.64.0.10", mac.tailscaleAddress)
            assertEquals("192.168.1.50", mac.lanAddress)
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun agentSessionAttentionAndTeleprompterDefaults() {
        val waiting = MobileAgentHookSession(sessionId = "s1", agent = "claude", phase = "waiting_approval")
        val needsAttn = MobileAgentHookSession(sessionId = "s1b", agent = "antigravity", phase = "needs_attention")
        val failed = MobileAgentHookSession(sessionId = "s1c", agent = "codex", phase = "failed")
        val waitingInput = MobileAgentHookSession(sessionId = "s1d", agent = "claude", phase = "waiting_input")
        val error = MobileAgentHookSession(sessionId = "s1e", agent = "claude", phase = "error")
        val blocked = MobileAgentHookSession(sessionId = "s1f", agent = "claude", phase = "blocked")
        val running = MobileAgentHookSession(sessionId = "s2", agent = "codex", phase = "running")
        val working = MobileAgentHookSession(sessionId = "s2b", agent = "antigravity", phase = "working")
        val completed = MobileAgentHookSession(sessionId = "s3", agent = "antigravity", phase = "completed")
        val idle = MobileAgentHookSession(sessionId = "s4", agent = "antigravity", phase = "idle")

        assertTrue(waiting.needsAttention)
        assertTrue(needsAttn.needsAttention)
        assertTrue(failed.needsAttention)
        assertTrue(waitingInput.needsAttention)
        assertTrue(error.needsAttention)
        assertTrue(blocked.needsAttention)
        assertFalse(running.needsAttention)
        assertFalse(working.needsAttention)
        assertFalse(completed.needsAttention)
        assertFalse(idle.needsAttention)
        assertTrue(working.isWorking)
        assertTrue(running.isWorking)
        assertFalse(completed.isWorking)

        val decoded = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }.decodeFromString(
            MobileAgentHookSession.serializer(),
            """{"session_id":"c1","agent":"antigravity","agent_name":"Antigravity","project_name":"tally","session_title":"修复卡片","phase":"completed","headline":"修复卡片 · 已完成回复","detail":"短摘要","markdown_body":"## 完整回复\n全部内容","updated_at_ms":12345}"""
        )
        assertEquals("修复卡片", decoded.sessionTitle)
        assertEquals("## 完整回复\n全部内容", decoded.markdownBody)
        assertEquals("## 完整回复\n全部内容", decoded.fullReplyMarkdown)
        assertEquals("短摘要", MobileAgentHookSession(sessionId = "c2", detail = "短摘要", markdownBody = "  ").fullReplyMarkdown)

        val proEnt = EntitlementPayload(plan = "pro", planStatus = "active")
        assertTrue(proEnt.isPro)
        assertEquals("PRO", proEnt.badgeLabel)

        val tp = MobileLiveQATeleprompterEvent(active = true, question = "Q", answerMarkdown = "A")
        assertTrue(tp.active)
    }

    @Test
    fun hostQuotaStateAndEffectiveMaxBoundHostsReflectFreeAndProLimits() {
        val activeHost = CloudDeviceItem(
            deviceId = "dev-1",
            hostId = "hst_1",
            deviceName = "Mac Studio",
            platform = "macos",
            deviceRole = "host",
            quotaState = "active"
        )
        val frozenHost = CloudDeviceItem(
            deviceId = "dev-2",
            hostId = "hst_2",
            deviceName = "MacBook Air",
            platform = "macos",
            deviceRole = "host",
            quotaState = "frozen_over_quota"
        )
        assertFalse(activeHost.isFrozenOverQuota)
        assertTrue(frozenHost.isFrozenOverQuota)

        val freeUi = CloudUiState(maxBoundHosts = 1, activeHostCount = 1)
        assertEquals(1, freeUi.effectiveMaxBoundHosts)

        val proUi = CloudUiState(maxBoundHosts = 4, activeHostCount = 2)
        assertEquals(4, proUi.effectiveMaxBoundHosts)
    }

    @Test
    fun deviceBookDeduplicatesLegacyRustAndCloudDuplicateCardsAndReconcilesUnbind() {
        val tmpDir: File = Files.createTempDirectory("tally-dedup-test").toFile()
        try {
            val repo = DeviceBookRepository(tmpDir)
            val ep = "a".repeat(64)
            // Exact reproduction of user bug: one local Rust card ("DingPin-Mac") + one cloud card ("wangzhiwei 的 MacBook Air")
            // sharing 9-digit code 477236284 with conflicting remoteDeviceId ("rust-uuid" vs "dev_cloud_1").
            val duplicated = listOf(
                DeviceBookEntry(
                    id = "rust-card",
                    alias = "DingPin-Mac",
                    target = "477236284",
                    remoteDeviceId = "550e8400-e29b-41d4-a716-446655440000",
                    deviceCode = "477236284"
                ),
                DeviceBookEntry(
                    id = "cloud-card",
                    alias = "wangzhiwei 的 MacBook Air",
                    target = "477236284",
                    remoteDeviceId = "dev_cloud_abc123",
                    deviceCode = "477236284",
                    endpointId = ep,
                    cloudHostId = "hst_cloud_1"
                )
            )
            val saved = repo.deduplicateEntries(duplicated)
            assertEquals(1, saved.size)
            val single = saved.first()
            assertEquals("wangzhiwei 的 MacBook Air", single.alias)
            assertEquals("477236284", single.deviceCode)
            assertEquals("550e8400-e29b-41d4-a716-446655440000", single.remoteDeviceId)
            assertEquals(ep, single.endpointId)
            assertEquals("hst_cloud_1", single.cloudHostId)

            // Same host changes 9-digit device code -> updates in-place instead of duplicating
            val (rotated, removedNone) = repo.mergeCloudDevicesReconciled(
                saved,
                listOf(
                    CloudDeviceItem(
                        deviceId = "dev_cloud_abc123",
                        hostId = "hst_cloud_1",
                        endpointId = ep,
                        deviceCode = "999888777",
                        deviceName = "wangzhiwei 的 MacBook Air",
                        platform = "macos",
                        deviceRole = "host"
                    )
                ),
                reconcileRemovals = true
            )
            assertEquals(1, rotated.size)
            assertTrue(removedNone.isEmpty())
            assertEquals("999888777", rotated.first().deviceCode)
            assertEquals("999888777", rotated.first().target)
            assertEquals("550e8400-e29b-41d4-a716-446655440000", rotated.first().remoteDeviceId)

            // Cloud unbinds the old host -> local entry removed and Rust peer ID returned for cleanup
            val (afterUnbind, removedIds) = repo.mergeCloudDevicesReconciled(rotated, emptyList(), reconcileRemovals = true)
            assertTrue(afterUnbind.isEmpty())
            assertEquals(listOf("550e8400-e29b-41d4-a716-446655440000"), removedIds)

            // Trusted peer sync in cloud-logged-in mode (allowCreateNew=false) must NOT resurrect unbound host
            val afterTrusted = repo.mergeTrustedPeers(
                afterUnbind,
                listOf(
                    ren.onekb.openuu.TrustedPeer(
                        deviceId = "550e8400-e29b-41d4-a716-446655440000",
                        deviceName = "DingPin-Mac",
                        certFingerprint = "fp",
                        endpointId = ep,
                        deviceCode = "477236284",
                        lastRelayUrl = "",
                        lastTicket = "",
                        lastConnectedMs = 1000L
                    )
                ),
                allowCreateNew = false
            )
            assertTrue(afterTrusted.isEmpty())
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun zone2LanDiscoveryStrictlyExcludesBoundHostsByEndpointCodeOrDeviceId() {
        val epBound = "b".repeat(64)
        val epOther = "c".repeat(64)
        val book = listOf(
            DeviceBookEntry(
                id = "bound-1",
                alias = "Studio Mac",
                target = "477236284",
                remoteDeviceId = "rust-uuid-1",
                deviceCode = "477236284",
                endpointId = epBound,
                cloudHostId = "hst_1"
            )
        )
        val sameByEndpoint = ren.onekb.openuu.DiscoveredPeer(
            deviceId = "different-id",
            deviceName = "Studio Mac",
            os = "macos",
            addresses = listOf("192.168.1.10"),
            port = 39481,
            protocolVersion = 1,
            deviceCode = "",
            endpointId = epBound
        )
        val sameByCode = sameByEndpoint.copy(endpointId = "", deviceCode = "477236284")
        val sameByDeviceId = sameByEndpoint.copy(deviceId = "rust-uuid-1", endpointId = "", deviceCode = "")
        val unboundPeer = ren.onekb.openuu.DiscoveredPeer(
            deviceId = "other-uuid",
            deviceName = "Guest Mac",
            os = "macos",
            addresses = listOf("192.168.1.11"),
            port = 39481,
            protocolVersion = 1,
            deviceCode = "123123123",
            endpointId = epOther
        )
        assertTrue(app.dingpin.remote.ui.screens.isPeerInDeviceBook(sameByEndpoint, book))
        assertTrue(app.dingpin.remote.ui.screens.isPeerInDeviceBook(sameByCode, book))
        assertTrue(app.dingpin.remote.ui.screens.isPeerInDeviceBook(sameByDeviceId, book))
        assertFalse(app.dingpin.remote.ui.screens.isPeerInDeviceBook(unboundPeer, book))
    }

    @Test
    fun cloudErrorClassificationAndProRelayRequiresProGuard() {
        assertEquals(
            ren.onekb.openuu.CloudConnectFailure.HOST_OFFLINE,
            ren.onekb.openuu.ConnectionFailurePolicy.classifyCloudError(
                httpCode = 409,
                responseBody = """{"code":"host_offline","message":"host is offline"}""",
                matchedHostOnline = true,
                isRelayLease = false
            )
        )
        assertEquals(
            ren.onekb.openuu.CloudConnectFailure.HOST_OFFLINE,
            ren.onekb.openuu.ConnectionFailurePolicy.classifyCloudError(
                httpCode = 404,
                responseBody = """{"detail":{"error":"not_found"}}""",
                matchedHostOnline = false,
                isRelayLease = false
            )
        )
        assertEquals(
            ren.onekb.openuu.CloudConnectFailure.HOST_FROZEN,
            ren.onekb.openuu.ConnectionFailurePolicy.classifyCloudError(
                httpCode = 403,
                responseBody = """{"code":"host_quota_exceeded"}""",
                matchedHostOnline = true,
                isRelayLease = false
            )
        )
        assertEquals(
            ren.onekb.openuu.CloudConnectFailure.RELAY_LEASE_FAILED,
            ren.onekb.openuu.ConnectionFailurePolicy.classifyCloudError(
                httpCode = 503,
                responseBody = """{"code":"relay_pool_busy"}""",
                matchedHostOnline = true,
                isRelayLease = true
            )
        )
        assertEquals(
            ren.onekb.openuu.CloudConnectFailure.SESSION_FAILED,
            ren.onekb.openuu.ConnectionFailurePolicy.classifyCloudError(
                httpCode = 500,
                responseBody = """{"code":"internal_error"}""",
                matchedHostOnline = true,
                isRelayLease = false
            )
        )

        val reason = "relay_requires_pro|local_nat=cone|remote_nat=cone"
        val freeOnline = ren.onekb.openuu.ConnectionFailurePolicy.resolveRelayRequiresPro(
            rawReason = reason,
            isAlreadyPro = false,
            cloudFailure = ren.onekb.openuu.CloudConnectFailure.NONE,
            probeOnline = true,
            deviceId = "d1",
            targetLabel = "Mac"
        )
        assertTrue(freeOnline is ren.onekb.openuu.RelayRequiresProResolution.ShowProUpgrade)

        val freeOffline = ren.onekb.openuu.ConnectionFailurePolicy.resolveRelayRequiresPro(
            rawReason = reason,
            isAlreadyPro = false,
            cloudFailure = ren.onekb.openuu.CloudConnectFailure.HOST_OFFLINE,
            probeOnline = false,
            deviceId = "d1",
            targetLabel = "Mac"
        )
        assertEquals(
            ren.onekb.openuu.RelayRequiresProResolution.ShowError("conn.error_host_offline", markHostOffline = true),
            freeOffline
        )

        val proOfflineCloud = ren.onekb.openuu.ConnectionFailurePolicy.resolveRelayRequiresPro(
            rawReason = reason,
            isAlreadyPro = true,
            cloudFailure = ren.onekb.openuu.CloudConnectFailure.HOST_OFFLINE,
            probeOnline = true,
            deviceId = "d1",
            targetLabel = "Mac"
        )
        assertEquals(
            ren.onekb.openuu.RelayRequiresProResolution.ShowError("conn.error_host_offline", markHostOffline = true),
            proOfflineCloud
        )

        val proOfflineProbe = ren.onekb.openuu.ConnectionFailurePolicy.resolveRelayRequiresPro(
            rawReason = reason,
            isAlreadyPro = true,
            cloudFailure = ren.onekb.openuu.CloudConnectFailure.NONE,
            probeOnline = false,
            deviceId = "d1",
            targetLabel = "Mac"
        )
        assertEquals(
            ren.onekb.openuu.RelayRequiresProResolution.ShowError("conn.error_host_offline", markHostOffline = true),
            proOfflineProbe
        )

        val proLeaseFailed = ren.onekb.openuu.ConnectionFailurePolicy.resolveRelayRequiresPro(
            rawReason = reason,
            isAlreadyPro = true,
            cloudFailure = ren.onekb.openuu.CloudConnectFailure.RELAY_LEASE_FAILED,
            probeOnline = true,
            deviceId = "d1",
            targetLabel = "Mac"
        )
        assertEquals(
            ren.onekb.openuu.RelayRequiresProResolution.ShowError("conn.error_pro_relay_unavailable", markHostOffline = false),
            proLeaseFailed
        )

        val proProgress = ren.onekb.openuu.ConnectionProgressState(targetLabel = "Mac")
            .applyProgressLine("progress|stage=relay|state=requires_pro|local_nat=cone|remote_nat=cone", isAlreadyPro = true)
        assertEquals(ren.onekb.openuu.ConnectionStageState.FAILED, proProgress.relay)

        val freeProgress = ren.onekb.openuu.ConnectionProgressState(targetLabel = "Mac")
            .applyProgressLine("progress|stage=relay|state=requires_pro|local_nat=cone|remote_nat=cone", isAlreadyPro = false)
        assertEquals(ren.onekb.openuu.ConnectionStageState.REQUIRES_PRO, freeProgress.relay)

        assertEquals(
            "conn.error_host_offline",
            ren.onekb.openuu.ConnectionFailurePolicy.classifyConnectionFailureKey(
                reason = "host_offline",
                cloudFailure = ren.onekb.openuu.CloudConnectFailure.NONE,
                hasSavedPin = false,
                isLanPairing = false
            )
        )
        assertEquals(
            "conn.error_host_offline",
            ren.onekb.openuu.ConnectionFailurePolicy.classifyConnectionFailureKey(
                reason = "设备代码不存在或访问密码错误",
                cloudFailure = ren.onekb.openuu.CloudConnectFailure.HOST_OFFLINE,
                hasSavedPin = false,
                isLanPairing = false
            )
        )
        assertEquals(
            "home.error_bad_code_or_pin",
            ren.onekb.openuu.ConnectionFailurePolicy.classifyConnectionFailureKey(
                reason = "invalid pin",
                cloudFailure = ren.onekb.openuu.CloudConnectFailure.HOST_OFFLINE,
                hasSavedPin = true,
                isLanPairing = false
            )
        )
    }
}
