package app.dingpin.remote

import app.dingpin.remote.core.diagnostics.DiagHealthLevel
import app.dingpin.remote.core.diagnostics.LinkDiagReport
import app.dingpin.remote.core.diagnostics.LinkDiagnosisEvaluator
import app.dingpin.remote.core.gesture.InertialScrollEngine
import app.dingpin.remote.core.protocol.RemoteControlFrameCodec
import app.dingpin.remote.core.search.PinyinMatcher
import app.dingpin.remote.core.viewport.SnugDensityPreset
import app.dingpin.remote.core.viewport.SnugDisconnectGrace
import app.dingpin.remote.core.viewport.SnugViewportSpec
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import ren.onekb.openuu.AppWindowBrief
import ren.onekb.openuu.ChatPanes
import ren.onekb.openuu.ControlEvent
import ren.onekb.openuu.DingPinAdaptState
import ren.onekb.openuu.DingPinPairUri
import ren.onekb.openuu.DingPinSplitFocus
import ren.onekb.openuu.DingPinTouchFeedback
import ren.onekb.openuu.DiscoveredPeer
import ren.onekb.openuu.MultiWindowNavigator
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.RemoteAppSummary
import ren.onekb.openuu.preferredWindow
import ren.onekb.openuu.RemoteWindowTarget
import ren.onekb.openuu.StreamQualityPreset
import ren.onekb.openuu.RemoteBezelMode
import ren.onekb.openuu.WindowTopologyItem

class RemoteFeaturesUnitTest {
    @Test
    fun portraitChatKeepsSearchAndPreviewsSeparateFromConversationRows() {
        val adapt = DingPinAdaptState(bundleId = "com.tencent.xinWeChat", splitPaneRatio = 0.34,
            recommendedSplitFocus = "right_chat")
        val main = remoteWindow(1, adapt.bundleId.lowercase()).copy(width = 1450f, height = 859f)
        val panes = requireNotNull(ChatPanes.resolve(main, adapt))
        assertEquals(285f, panes.width * panes.ratio, 1f)
        assertTrue(panes.isConversationRow(0.13f, 0.4f))
        assertFalse(panes.isConversationRow(0.13f, 0.03f))
        assertFalse(panes.isConversationRow(0.02f, 0.4f))
        assertFalse(panes.isConversationRow(0.65f, 0.8f))
        assertNull(ChatPanes.resolve(main.copy(width = 480f), adapt))
        assertNull(ChatPanes.resolve(remoteWindow(2, adapt.bundleId, 1), adapt))
        assertNull(ChatPanes.resolve(main.copy(parentWindowId = 2), adapt))
        assertNull(ChatPanes.resolve(main, adapt.copy(recommendedSplitFocus = null)))
        assertNull(ChatPanes.resolve(remoteWindow(3, "browser"), adapt.copy(bundleId = "browser")))
    }

    @Test
    fun keyboardFeedbackStaysWithTheTappedWindowAndSupportsOlderHosts() {
        val codec = RemoteControlFrameCodec.json
        val tap = codec.decodeFromString(DingPinTouchFeedback.serializer(), """{"windowId":4294967290,"imeFocused":true}""")
        assertTrue(tap.appliesTo(-6))
        assertFalse(tap.appliesTo(4))
        val legacy = codec.decodeFromString(DingPinTouchFeedback.serializer(), """{"imeFocused":true}""")
        assertTrue(legacy.appliesTo(4))
        assertFalse(legacy.appliesTo(0))
    }

    @Test
    fun wechatHelperDoesNotCreateAnUnopenableSecondApp() {
        val apps = RemoteAppSummary.grouped(listOf(
            RemoteAppSummary("com.tencent.xinWeChat.WeChatHelper", name = "微信"),
            RemoteAppSummary("com.tencent.xinWeChat", name = "微信", windows = listOf(AppWindowBrief(3), AppWindowBrief(8))),
            RemoteAppSummary("com.tencent.WeWorkMac", name = "企业微信")
        ))
        assertEquals(listOf("微信", "企业微信"), apps.map { it.name })
        assertEquals(2, apps.first().windowCount)
    }

    @Test
    fun appResumePrefersThePhoneWindowAndFallsBackOnlyInsideTheSelectedApp() {
        val apps = RemoteAppSummary.grouped(listOf(
            RemoteAppSummary("example.exe", name = "Work", pid = 1, windows = listOf(AppWindowBrief(3, isMinimized = true))),
            RemoteAppSummary("EXAMPLE.EXE", pid = 2, windows = listOf(AppWindowBrief(3), AppWindowBrief(4), AppWindowBrief(5))),
            RemoteAppSummary("unrelated.exe", name = "Work", windows = listOf(AppWindowBrief(9)))
        ))
        assertEquals(2, apps.size)
        val app = apps.first()
        assertEquals(3, app.windowCount)
        assertEquals(listOf(1L, 2L, 2L), app.windows.map { it.ownerPid })
        assertEquals(5, app.preferredWindow(5, listOf(3)))
        assertEquals(3, app.preferredWindow(9, listOf(3)))
        assertEquals(4, app.preferredWindow(7, emptyList()))
    }

    @Test
    fun onlyAnUninterruptedFlickNeedsBrakingBeforeTheNextTap() = runTest {
        val phases = mutableListOf<Pair<Int, Int>>()
        val engine = InertialScrollEngine(this) { _, _, _, _, phase, momentum -> phases += phase to momentum }
        fun flick(endMs: Long, cancelled: Boolean = false) {
            phases.clear()
            engine.onScrollBegan(0.25f, 0.75f, 0L)
            engine.onScrollDelta(0.25f, 0.75f, 0f, -16f, 20_000_000L)
            engine.onScrollEnded(endMs * 1_000_000L, cancelled)
            assertEquals(listOf(1 to 0, 2 to 0, 4 to 0), phases)
        }
        flick(250)
        assertFalse(engine.cancelMomentumAndBrake())
        flick(25, cancelled = true)
        assertFalse(engine.cancelMomentumAndBrake())
        flick(25)
        assertTrue(engine.cancelMomentumAndBrake())
        assertEquals(0 to 3, phases.last())
        assertFalse(engine.cancelMomentumAndBrake())
    }

    @Test
    fun inertialScrollDecaysMonotonically() {
        val (vx1, vy1) = InertialScrollEngine.decayStep(0f, 1000f, 1f / 60f)
        assertEquals(0f, vx1, 0.001f)
        assertTrue(vy1 < 1000f && vy1 > 850f)

        val (_, vy2) = InertialScrollEngine.decayStep(vx1, vy1, 0.05f)
        assertTrue(vy2 < vy1)
    }

    @Test
    fun snugViewportSpecComputesDeviceAndFontZoom() {
        val phoneSpec = SnugViewportSpec(
            enabled = true,
            canvasWidthDp = 390f,
            canvasHeightDp = 844f,
            isTablet = false,
            densityPreset = SnugDensityPreset.COMPACT,
            disconnectGrace = SnugDisconnectGrace.SEC_15,
            fontZoomSteps = 3
        )
        assertEquals("phone", phoneSpec.deviceKind)
        assertEquals(375, phoneSpec.preferredBaseWidth)
        assertEquals(130, phoneSpec.fontZoomPercent)

        val tabletSpec = SnugViewportSpec(
            enabled = true,
            canvasWidthDp = 800f,
            canvasHeightDp = 1280f,
            isTablet = true,
            fontZoomSteps = -1
        )
        assertEquals("tablet", tabletSpec.deviceKind)
        assertEquals(90, tabletSpec.fontZoomPercent)
        assertTrue(tabletSpec.preferredBaseWidth in 520..1440)
    }

    @Test
    fun linkDiagnosticsEvaluatesAndEmitsDingPinBrandingOnly() {
        val lan = LinkDiagReport(
            ok = true,
            linkMode = "lan",
            transportProtocol = "QUIC",
            remoteAddr = "192.168.1.10:39481",
            localHasIpv6 = true,
            remoteHasIpv6 = true,
            localNatType = "cone",
            remoteNatType = "cone",
            rttMinMs = 2,
            rttAvgMs = 4,
            rttMaxMs = 8,
            jitterMs = 1,
            downlinkMbps = 95.0,
            hostScreenPermOk = true,
            hostInputPermOk = true
        )
        val lanEval = LinkDiagnosisEvaluator.evaluate(lan)
        assertEquals(DiagHealthLevel.GOOD, lanEval.overallLevel)
        assertEquals(4, lanEval.items.size)

        val relay = LinkDiagReport(
            ok = true,
            linkMode = "wan_relay",
            localTunDetected = true,
            localTunInterface = "tun0",
            localNatType = "symmetric",
            remoteNatType = "symmetric",
            rttAvgMs = 150,
            rttMaxMs = 280,
            jitterMs = 55,
            lossPercent = 3.0,
            downlinkMbps = 1.5,
            hostScreenPermOk = false
        )
        val relayEval = LinkDiagnosisEvaluator.evaluate(relay)
        assertEquals(DiagHealthLevel.CRITICAL, relayEval.overallLevel)
        assertTrue(relayEval.showGuidesExpanded)

        val rules = LinkDiagnosisEvaluator.buildDirectRulesSnippet(
            "https://203.0.113.8",
            "https://203.0.113.8",
            true
        )
        val proxyPrompt = LinkDiagnosisEvaluator.buildProxyAiPrompt(relayEval)
        val routerPrompt = LinkDiagnosisEvaluator.buildRouterAiPrompt(relay, relayEval)
        val copyReport = LinkDiagnosisEvaluator.buildCopyableReport("Studio Mac", lan, lanEval)
        assertTrue(copyReport.contains("Test: standalone"))
        assertFalse(copyReport.contains("Path:"))
        val live = relay.copy(isLiveSession = true, remoteNatType = "multi_exit", pathTrace = "open=wan_relay end=wan_relay")
        val liveCopy = LinkDiagnosisEvaluator.buildCopyableReport("Studio Mac", live, LinkDiagnosisEvaluator.evaluate(live))
        assertTrue(liveCopy.contains("Test: live"))
        assertTrue(liveCopy.contains("Path: ${live.pathTrace}"))

        assertTrue(rules.contains("DingPin"))
        assertTrue(rules.contains("IP-CIDR,203.0.113.8/32,DIRECT"))
        for (txt in listOf(rules, proxyPrompt, routerPrompt, copyReport)) {
            assertFalse(txt.contains("openuu", ignoreCase = true))
        }

        val remoteTunRelay = LinkDiagReport(
            ok = true,
            hostOs = "macos",
            linkMode = "wan_relay",
            transportProtocol = "Iroh Relay",
            remoteAddr = "",
            localHasIpv6 = true,
            localNatType = "cone",
            remoteHasIpv6 = false,
            remoteNatType = "cone",
            remoteTunDetected = true,
            remoteTunInterface = "utun5 (198.18.0.1)",
            rttMinMs = 74,
            rttAvgMs = 78,
            rttMaxMs = 85,
            jitterMs = 4,
            downlinkMbps = 13.4
        )
        val remoteTunEval = LinkDiagnosisEvaluator.evaluate(remoteTunRelay)
        assertTrue(remoteTunEval.showGuidesExpanded)
        assertTrue(remoteTunEval.activeProxyBadge.contains("utun5 (198.18.0.1)"))
        val remoteTunCopy = LinkDiagnosisEvaluator.buildCopyableReport("DingPin-Mac", remoteTunRelay, remoteTunEval)
        assertFalse(remoteTunCopy.contains("Remote:"))
        assertTrue(remoteTunCopy.contains("utun5 (198.18.0.1)"))
        val remoteTunPrompt = LinkDiagnosisEvaluator.buildProxyAiPrompt(remoteTunEval, remoteTunRelay)
        assertTrue(remoteTunPrompt.contains("macos"))

        // Degraded LAN (42ms RTT, 36ms jitter, 15.4 Mbps) must NOT receive a false GOOD rating
        val degradedLan = LinkDiagReport(
            ok = true,
            linkMode = "lan",
            transportProtocol = "QUIC LAN (IPv4 UDP)",
            remoteAddr = "192.168.110.208:39481",
            rttMinMs = 16,
            rttAvgMs = 42,
            rttMaxMs = 88,
            jitterMs = 36,
            lossPercent = 0.0,
            downlinkMbps = 15.4,
            hostScreenPermOk = true,
            hostInputPermOk = true
        )
        val degradedLanEval = LinkDiagnosisEvaluator.evaluate(degradedLan)
        assertEquals(DiagHealthLevel.CRITICAL, degradedLanEval.overallLevel)

        // Moderate LAN (22ms RTT, 8ms jitter, 20 Mbps) -> WARNING
        val moderateLan = degradedLan.copy(rttMinMs = 15, rttAvgMs = 22, rttMaxMs = 32, jitterMs = 8, downlinkMbps = 20.0)
        assertEquals(DiagHealthLevel.WARNING, LinkDiagnosisEvaluator.evaluate(moderateLan).overallLevel)

        // Strict direct P2P warning when RTT > 50ms or bw < 12 Mbps
        val slowP2p = LinkDiagReport(
            ok = true,
            linkMode = "wan_direct",
            rttMinMs = 55,
            rttAvgMs = 68,
            rttMaxMs = 82,
            jitterMs = 12,
            lossPercent = 0.0,
            downlinkMbps = 8.5,
            hostScreenPermOk = true,
            hostInputPermOk = true
        )
        assertEquals(DiagHealthLevel.WARNING, LinkDiagnosisEvaluator.evaluate(slowP2p).overallLevel)
    }

    @Test
    fun adaptStateTelemetryDecodesLayer3Fields() {
        val rawJson = """
            {
              "pinId": "pin-wechat",
              "bundleId": "com.tencent.xinWeChat",
              "profile": "chat_split",
              "useVirtualDisplay": false,
              "splitPaneRatio": 0.30,
              "recommendedGesturePreset": "direct_touch",
              "mobileStageFitActive": true,
              "supportsMobileStageFit": true,
              "adaptStatus": "min_width_clamped",
              "zoomSupported": true,
              "recommendedSplitFocus": "right_chat",
              "actualWindowWidth": 960.0,
              "actualWindowHeight": 820.0,
              "adaptReason": "clamped"
            }
        """.trimIndent()
        val parsed = RemoteControlFrameCodec.json.decodeFromString(DingPinAdaptState.serializer(), rawJson)
        assertEquals("min_width_clamped", parsed.adaptStatus)
        assertEquals(true, parsed.zoomSupported)
        assertEquals("right_chat", parsed.recommendedSplitFocus)
        assertEquals(960.0, parsed.actualWindowWidth ?: 0.0, 0.01)
        assertEquals(DingPinSplitFocus.RIGHT_CHAT.labelKey, "ws.split_right")
    }

    @Test
    fun defaultPhoneFollowsRotationWithoutAStoredDensityOverride() {
        val phone = SnugViewportSpec(enabled = true, canvasWidthDp = 394f, canvasHeightDp = 752f)
        assertEquals(430, phone.preferredBaseWidth)
        val rotated = phone.copy(canvasWidthDp = 852f, canvasHeightDp = 292f)
        assertEquals(1194, rotated.preferredBaseWidth)
        assertEquals(rotated.copy(densityPercent = 100).preferredBaseWidth, rotated.preferredBaseWidth)
    }

    @Test
    fun snugFineDensityRotationAndBundleExclusionsWork() {
        val compact = SnugViewportSpec(
            enabled = true,
            canvasWidthDp = 412f,
            canvasHeightDp = 915f,
            isTablet = false,
            densityPercent = 75,
            followRotation = false,
            excludedBundleIds = setOf("com.tencent.xinWeChat")
        )
        assertEquals(75, compact.effectiveDensityPercent)
        assertEquals(573, compact.preferredBaseWidth)
        assertFalse(compact.followRotation)
        assertTrue("com.tencent.xinWeChat" in compact.excludedBundleIds)

        val standard = compact.copy(densityPercent = 100)
        assertEquals(100, standard.effectiveDensityPercent)
        assertEquals(430, standard.preferredBaseWidth)

        val large = compact.copy(densityPercent = 150)
        assertEquals(150, large.effectiveDensityPercent)
        assertEquals(300, large.preferredBaseWidth)
    }

    @Test
    fun pinyinMatcherMatchesChineseInitialsFullAndEnglish() {
        assertTrue(PinyinMatcher.matches("微信", name = "微信", englishName = "WeChat", bundleId = "com.tencent.xinWeChat"))
        assertTrue(PinyinMatcher.matches("wx", name = "微信", englishName = "WeChat", bundleId = "com.tencent.xinWeChat"))
        assertTrue(PinyinMatcher.matches("weixin", name = "微信", englishName = "WeChat", bundleId = "com.tencent.xinWeChat"))
        assertTrue(PinyinMatcher.matches("wechat", name = "微信", englishName = "WeChat", bundleId = "com.tencent.xinWeChat"))
        assertTrue(PinyinMatcher.matches("xinwechat", name = "微信", englishName = "WeChat", bundleId = "com.tencent.xinWeChat"))
        assertTrue(PinyinMatcher.matches("feishu", name = "飞书", englishName = "Lark", bundleId = "com.electron.lark"))
        assertTrue(PinyinMatcher.matches("fs", name = "飞书", englishName = "Lark", bundleId = "com.electron.lark"))
        assertFalse(PinyinMatcher.matches("dingtalk", name = "微信", englishName = "WeChat", bundleId = "com.tencent.xinWeChat"))
    }

    @Test
    fun remoteAppSummaryParsesV090Fields() {
        val rawJson = """
            {
              "bundle_id": "com.apple.Finder",
              "name": "访达",
              "pid": 123,
              "window_count": 2,
              "icon_png_b64": "",
              "is_installed_only": false,
              "mru_rank": 1,
              "english_name": "Finder",
              "cannot_quit": true,
              "zoom_steps": 2,
              "is_zoomable": true,
              "windows": [
                {
                  "window_id": 9001,
                  "title": "Downloads",
                  "is_minimized": true,
                  "is_fullscreen": false,
                  "location_hint": "other_space"
                },
                {
                  "window_id": 9002,
                  "title": "Documents",
                  "is_minimized": false,
                  "is_fullscreen": true,
                  "location_hint": ""
                }
              ]
            }
        """.trimIndent()
        val parsed = RemoteControlFrameCodec.json.decodeFromString(RemoteAppSummary.serializer(), rawJson)
        assertEquals("com.apple.Finder", parsed.bundleId)
        assertFalse(parsed.isInstalledOnly)
        assertEquals(1, parsed.mruRank)
        assertEquals("Finder", parsed.englishName)
        assertTrue(parsed.cannotQuit)
        assertTrue(parsed.isZoomable)
        assertEquals(2, parsed.windows.size)
        val first: AppWindowBrief = parsed.windows[0]
        assertEquals(9001, first.windowId)
        assertTrue(first.isMinimized)
        assertFalse(first.isFullscreen)
        assertEquals("other_space", first.locationHint)
        assertTrue(parsed.windows[1].isFullscreen)
    }

    @Test
    fun pairUriParsesHostNameAndAutoQualityDelegatesToHost() {
        val uri = DingPinPairUri.parse(
            "tally://connect?code=866323259&pin=123456&lan=192.168.110.201&port=39481&name=MacBook%20Air"
        )
        assertEquals("866323259", uri?.code)
        assertEquals("123456", uri?.pin)
        assertEquals("192.168.110.201", uri?.lan)
        assertEquals("MacBook Air", uri?.name)

        val autoLan = StreamQualityPreset.AUTO.resolveForLink(ControlEvent.LinkQuality("lan", 5, ""))
        assertEquals(60, autoLan.maxFps)
        assertEquals(0, autoLan.maxLongEdge)
        assertEquals(0, autoLan.maxBitrateKbps)
        assertFalse(autoLan.preferHevc)

        val autoLanHighRefresh = StreamQualityPreset.AUTO.resolveForLink(
            ControlEvent.LinkQuality("lan", 5, ""),
            highRefreshEnabled = true
        )
        assertEquals(120, autoLanHighRefresh.maxFps)
        assertEquals(22000, autoLanHighRefresh.maxBitrateKbps)

        val autoRelay = StreamQualityPreset.AUTO.resolveForLink(ControlEvent.LinkQuality("wan_relay", 120, ""))
        assertEquals(0, autoRelay.maxFps)
        assertEquals(0, autoRelay.maxLongEdge)
        assertEquals(0, autoRelay.maxBitrateKbps)
        assertTrue(autoRelay.preferHevc)
    }

    @Test
    fun stableStreamFollowsLanDirectAndProRelayTiersWithoutOscillating() {
        var link = ControlEvent.LinkQuality("", 0, "")
        val stable = StreamQualityPreset.STABLE
        val baseline = stable.resolveForLink(link)
        assertEquals(30, baseline.maxFps)
        assertEquals(4500, baseline.maxBitrateKbps)
        val lanBoosted = baseline.copy(
            maxLongEdge = 2560, maxFps = 60, maxBitrateKbps = 16000, preferHevc = false
        )
        val directBoosted = baseline.copy(maxFps = 60, maxBitrateKbps = 7500, preferHevc = false)
        fun update(mode: String, rtt: Int) {
            link = ControlEvent.LinkQuality(mode, rtt, "").following(link)
        }
        // LAN keeps its clarity request; the host owns RTT/congestion adaptation.
        for (rtt in listOf(8, 58, 65, 320)) {
            update("lan", rtt)
            assertEquals(lanBoosted, stable.resolveForLink(link))
        }
        assertEquals(120, stable.resolveForLink(link, highRefreshEnabled = true).maxFps)
        assertEquals(22000, stable.resolveForLink(link, highRefreshEnabled = true).maxBitrateKbps)
        assertEquals(16000, StreamQualityPreset.HIGH.resolveForLink(link).maxBitrateKbps)
        assertEquals(16000, StreamQualityPreset.LOCKED.resolveForLink(link).maxBitrateKbps)
        assertEquals(2560, StreamQualityPreset.LOCKED.resolveForLink(link).maxLongEdge)
        // Fast P2P / Tailscale (< 40ms) also boosts to 60fps H.264 low-latency
        for (mode in listOf("wan_direct", "tailscale")) {
            update(mode, 18)
            assertEquals(directBoosted, stable.resolveForLink(link))
            val highRefreshP2p = stable.resolveForLink(link, highRefreshEnabled = true)
            assertEquals(90, highRefreshP2p.maxFps)
        }
        // Relay keeps a stable ceiling (60fps / 5500kbps HEVC) across RTT changes; host ABR owns adaptation.
        for (rtt in listOf(32, 75, 130)) {
            update("wan_relay", rtt)
            val relayResolved = stable.resolveForLink(link)
            assertEquals(60, relayResolved.maxFps)
            assertEquals(5500, relayResolved.maxBitrateKbps)
            assertTrue(relayResolved.preferHevc)
        }
    }

    @Test
    fun mergeDiscoveredPeersDeduplicatesAndFindsLiveLanPeerByCodeOrId() {
        val rustPeer = DiscoveredPeer(
            deviceId = "mac-1",
            deviceName = "MacBook Air",
            os = "macos",
            addresses = listOf("192.168.110.201"),
            port = 39481,
            protocolVersion = 1,
            deviceCode = "",
            endpointId = ""
        )
        val nsdPeer = DiscoveredPeer(
            deviceId = "mac-1",
            deviceName = "MacBook Air",
            os = "macos",
            addresses = listOf("192.168.110.201", "192.168.110.202"),
            port = 39481,
            protocolVersion = 1,
            deviceCode = "866323259",
            endpointId = "ep-1"
        )
        val merged = OpenUUViewModel.mergeDiscoveredPeers(listOf(rustPeer), listOf(nsdPeer))
        assertEquals(1, merged.size)
        assertEquals("866323259", merged[0].deviceCode)
        assertEquals("ep-1", merged[0].endpointId)
        assertEquals(listOf("192.168.110.201", "192.168.110.202"), merged[0].addresses)

        val matchedByCode = OpenUUViewModel.findMatchingLanPeer(merged, "866 323 259")
        assertEquals("mac-1", matchedByCode?.deviceId)
        assertEquals("192.168.110.201", matchedByCode?.primaryAddress)

        val matchedById = OpenUUViewModel.findMatchingLanPeer(merged, "999999999", remoteDeviceId = "mac-1")
        assertEquals("mac-1", matchedById?.deviceId)
    }

    @Test
    fun multiWindowNavigatorAutoFollowsChildAndCyclesWithWrapAround() {
        val mainWin = WindowTopologyItem(
            windowId = 398,
            parentWindowId = 0,
            kind = 0,
            relX = 0f,
            relY = 0f,
            width = 960f,
            height = 760f,
            title = "微信",
            iconPngB64 = ""
        )
        val extraChatWin = WindowTopologyItem(
            windowId = 401,
            parentWindowId = 398,
            kind = 0,
            relX = 40f,
            relY = 40f,
            width = 720f,
            height = 680f,
            title = "独立聊天",
            iconPngB64 = ""
        )
        val previewChild = WindowTopologyItem(
            windowId = 405,
            parentWindowId = 398,
            kind = 1,
            relX = 80f,
            relY = 60f,
            width = 800f,
            height = 640f,
            title = "图片预览",
            iconPngB64 = ""
        )

        // The selected window establishes the baseline for subsequent topology updates.
        val initial = MultiWindowNavigator.evaluateTopologyUpdate(
            activeWindows = listOf(mainWin, extraChatWin),
            currentActiveWindowId = mainWin.windowId,
            knownNormalWindowIds = emptySet(),
            currentPreviousWindowId = 0,
            currentBanner = null
        )
        assertEquals(398, initial.nextActiveWindowId)
        assertNull(initial.followBanner)
        assertEquals(setOf(398, 401), initial.knownNormalWindowIds)

        val sibling = MultiWindowNavigator.evaluateTopologyUpdate(
            activeWindows = listOf(extraChatWin, mainWin), currentActiveWindowId = mainWin.windowId,
            knownNormalWindowIds = setOf(mainWin.windowId), currentPreviousWindowId = 0, currentBanner = null
        )
        assertEquals(mainWin.windowId, sibling.nextActiveWindowId)
        assertNull(sibling.followBanner)

        // Opening a brand-new kind=1 child window should auto-follow and record previousWindowId
        val opened = MultiWindowNavigator.evaluateTopologyUpdate(
            activeWindows = listOf(mainWin, extraChatWin, previewChild),
            currentActiveWindowId = initial.nextActiveWindowId,
            knownNormalWindowIds = initial.knownNormalWindowIds,
            currentPreviousWindowId = initial.nextPreviousWindowId,
            currentBanner = initial.followBanner
        )
        assertEquals(405, opened.nextActiveWindowId)
        assertEquals(398, opened.nextPreviousWindowId)
        assertEquals("图片预览", opened.followBanner?.title)
        assertEquals(398, opened.followBanner?.previousWindowId)

        // Closing the child window should fall back cleanly to previousWindowId and clear banner
        val closed = MultiWindowNavigator.evaluateTopologyUpdate(
            activeWindows = listOf(mainWin, extraChatWin),
            currentActiveWindowId = opened.nextActiveWindowId,
            knownNormalWindowIds = opened.knownNormalWindowIds,
            currentPreviousWindowId = opened.nextPreviousWindowId,
            currentBanner = opened.followBanner,
            previousTopologyWindow = previewChild
        )
        assertEquals(398, closed.nextActiveWindowId)
        assertNull(closed.followBanner)

        // Wrap-around window cycling works in both directions and returns null for <= 1 window
        assertNull(MultiWindowNavigator.nextCycledWindow(listOf(mainWin), 398, 1))
        val windows = listOf(mainWin, extraChatWin, previewChild)
        val forward = MultiWindowNavigator.nextCycledWindow(windows, 405, 1)
        assertEquals(398, forward?.first?.windowId)
        assertEquals(1, forward?.second)
        assertEquals(3, forward?.third)

        val backward = MultiWindowNavigator.nextCycledWindow(windows, 398, -1)
        assertEquals(405, backward?.first?.windowId)
        assertEquals(3, backward?.second)
        assertEquals(3, backward?.third)
    }

    @Test
    fun pendingSwitchWaitsForSelectedAppAndExactWindow() {
        val old = remoteWindow(10338, "com.google.antigravity")
        val weCom = remoteWindow(197, "com.tencent.WeWorkMac")
        val weComSecond = remoteWindow(413, weCom.bundleId, weCom.windowId)
        val app = RemoteWindowTarget(weCom.bundleId.lowercase())
        val exactWindow = RemoteWindowTarget(weCom.bundleId, weComSecond.windowId)

        assertNull(app.findIn(listOf(old), emptyList()))
        assertNull(exactWindow.findIn(listOf(old, weCom), emptyList()))
        assertEquals(weCom, app.findIn(listOf(old, weComSecond, weCom), emptyList()))
        assertEquals(weComSecond, exactWindow.findIn(listOf(old, weCom, weComSecond), emptyList()))
        assertNull(exactWindow.findIn(listOf(weComSecond.copy(bundleId = old.bundleId)), emptyList()))
    }

    @Test
    fun legacyTopologyUsesAppLibraryWindowIds() {
        val old = remoteWindow(10338, "")
        val weCom = remoteWindow(197, "")
        val app = RemoteAppSummary("com.tencent.WeWorkMac", windows = listOf(AppWindowBrief(weCom.windowId)))
        val target = RemoteWindowTarget(app.bundleId)

        assertNull(target.findIn(listOf(old, weCom), emptyList()))
        assertEquals(weCom, target.findIn(listOf(old, weCom), listOf(app)))
    }

    @Test
    fun unrelatedWindowCannotStealFocusOrBecomeFallback() {
        val weCom = remoteWindow(197, "com.tencent.WeWorkMac")
        val old = remoteWindow(10338, "com.google.antigravity")
        val oldSecond = remoteWindow(10561, old.bundleId, old.windowId)
        val known = setOf(weCom.windowId, old.windowId)

        for (legacy in listOf(false, true)) {
            val windows = listOf(weCom, old, oldSecond).map { if (legacy) it.copy(bundleId = "") else it }
            val updated = MultiWindowNavigator.evaluateTopologyUpdate(windows, weCom.windowId, known, 0, null)
            assertEquals(weCom.windowId, updated.nextActiveWindowId)
            assertNull(updated.followBanner)

            val disappeared = MultiWindowNavigator.evaluateTopologyUpdate(
                windows.drop(1), weCom.windowId, known, old.windowId, null, previousTopologyWindow = windows.first()
            )
            assertEquals(0, disappeared.nextActiveWindowId)
            assertNull(disappeared.followBanner)
        }
    }

    @Test
    fun connectionProgressAndRelayProPromptParseRustWireEvents() {
        var progress = ren.onekb.openuu.ConnectionProgressState(targetLabel = "Studio Mac")
        progress = progress.applyProgressLine("progress|stage=resolve|state=active")
        assertEquals(ren.onekb.openuu.ConnectionStageState.ACTIVE, progress.resolve)
        progress = progress.applyProgressLine("progress|stage=resolve|state=ok")
        progress = progress.applyProgressLine("progress|stage=lan|state=skipped")
        progress = progress.applyProgressLine("progress|stage=p2p|state=failed|local_nat=symmetric|remote_nat=cone")
        progress = progress.applyProgressLine("progress|stage=relay|state=requires_pro|local_nat=symmetric|remote_nat=cone")

        assertEquals(ren.onekb.openuu.ConnectionStageState.SUCCESS, progress.resolve)
        assertEquals(ren.onekb.openuu.ConnectionStageState.SKIPPED, progress.lan)
        assertEquals(ren.onekb.openuu.ConnectionStageState.FAILED, progress.p2p)
        assertEquals(ren.onekb.openuu.ConnectionStageState.REQUIRES_PRO, progress.relay)
        assertEquals("symmetric", progress.localNat)
        assertEquals("cone", progress.remoteNat)

        val prompt = ren.onekb.openuu.RelayProPromptState.parseFromFailureReason(
            rawReason = "relay_requires_pro|local_nat=symmetric|remote_nat=cone",
            deviceId = "dev-1",
            targetLabel = "Studio Mac"
        )
        assertEquals("dev-1", prompt?.deviceId)
        assertEquals("symmetric", prompt?.localNat)
        assertEquals("cone", prompt?.remoteNat)
        assertNull(ren.onekb.openuu.RelayProPromptState.parseFromFailureReason("timeout", "dev-1", "Studio Mac"))
    }

    @Test
    fun streamQualityPresetUnlocksHighFpsAcrossLanP2pAndProRelay() {
        val lan = ControlEvent.LinkQuality("lan", 3, "192.168.1.10")
        val fastP2p = ControlEvent.LinkQuality("wan_direct", 16, "1.2.3.4")
        val fastRelay = ControlEvent.LinkQuality("wan_relay", 28, "relay")
        val midRelay = ControlEvent.LinkQuality("wan_relay", 75, "relay")

        val lanDefault = StreamQualityPreset.STABLE.resolveForLink(lan, highRefreshEnabled = false)
        assertEquals(60, lanDefault.maxFps)
        assertFalse(lanDefault.preferHevc)

        val lanHigh = StreamQualityPreset.STABLE.resolveForLink(lan, highRefreshEnabled = true)
        assertEquals(120, lanHigh.maxFps)

        val p2pHigh = StreamQualityPreset.STABLE.resolveForLink(fastP2p, highRefreshEnabled = true)
        assertEquals(90, p2pHigh.maxFps)
        assertFalse(p2pHigh.preferHevc)

        val relayFast = StreamQualityPreset.STABLE.resolveForLink(fastRelay, highRefreshEnabled = false)
        assertEquals(60, relayFast.maxFps)
        assertEquals(5500, relayFast.maxBitrateKbps)
        assertTrue(relayFast.preferHevc)

        val relayMid = StreamQualityPreset.STABLE.resolveForLink(midRelay, highRefreshEnabled = false)
        assertEquals(60, relayMid.maxFps)
        assertEquals(5500, relayMid.maxBitrateKbps)
    }

    @Test
    fun compactQualityTiersKeepAdvancedPresetsAndDefaultToFrameless() {
        assertEquals(
            listOf(StreamQualityPreset.STABLE, StreamQualityPreset.SMOOTH, StreamQualityPreset.LOW),
            StreamQualityPreset.compactCases
        )
        assertEquals(StreamQualityPreset.STABLE, StreamQualityPreset.AUTO.compactTier)
        assertEquals(StreamQualityPreset.STABLE, StreamQualityPreset.HIGH.compactTier)
        assertEquals(StreamQualityPreset.STABLE, StreamQualityPreset.LOCKED.compactTier)
        assertEquals(StreamQualityPreset.STABLE, StreamQualityPreset.BALANCED.compactTier)
        assertEquals(StreamQualityPreset.SMOOTH, StreamQualityPreset.SMOOTH.compactTier)
        assertEquals(StreamQualityPreset.LOW, StreamQualityPreset.LOW.compactTier)

        assertEquals(RemoteBezelMode.FRAMELESS, RemoteBezelMode.fromPref(null))
        assertEquals(RemoteBezelMode.FRAMELESS, RemoteBezelMode.fromPref("frameless"))
        assertEquals(RemoteBezelMode.HANDHELD_BEZEL, RemoteBezelMode.fromPref("handheld_bezel"))
    }

    private fun remoteWindow(id: Int, bundleId: String, parentId: Int = 0) = WindowTopologyItem(
        windowId = id,
        parentWindowId = parentId,
        kind = if (parentId == 0) 0 else 1,
        relX = 0f,
        relY = 0f,
        width = 900f,
        height = 600f,
        title = bundleId,
        iconPngB64 = "",
        bundleId = bundleId
    )
}
