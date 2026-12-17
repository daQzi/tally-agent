package app.dingpin.remote

import app.dingpin.remote.core.protocol.CompanionPinSummary
import app.dingpin.remote.core.protocol.RemoteControlFrameCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import ren.onekb.openuu.ControlEvent
import ren.onekb.openuu.DingPinAdaptState
import ren.onekb.openuu.DingPinCandidatesPayload
import ren.onekb.openuu.DingPinListenStatePayload
import ren.onekb.openuu.DingPinPairUri
import ren.onekb.openuu.DingPinPinCreatedPayload
import ren.onekb.openuu.DingPinPrivacyStatePayload
import ren.onekb.openuu.DingPinWatchSnapshotPayload
import ren.onekb.openuu.OpenUUViewModel

class OpenUUDingPinExtTest {

    @Test
    fun dingPinPairUriParsesFullAndLanOnlyUris() {
        val full = DingPinPairUri.parse(
            "dingpin-uu://connect?code=482%20910%20356&pin=A1B2C3&ticket=iroh-ticket-xyz&lan=192.168.1.25&port=39481&apk=http://192.168.1.25:9900/app.apk"
        )
        assertNotNull(full)
        assertEquals("482910356", full!!.code)
        assertEquals("A1B2C3", full.pin)
        assertEquals("iroh-ticket-xyz", full.ticket)
        assertEquals("192.168.1.25", full.lan)
        assertEquals(39481, full.port)
        assertEquals("482910356", full.preferredTarget)

        val lanOnly = DingPinPairUri.parse("dingpin-uu://connect?lan=10.0.0.12&port=40001&pin=123456")
        assertNotNull(lanOnly)
        assertEquals("10.0.0.12:40001", lanOnly!!.preferredTarget)
        assertEquals("123456", lanOnly.pin)

        assertNull(DingPinPairUri.parse("https://example.com/connect?code=123456789"))
        assertNull(DingPinPairUri.parse("dingpin-uu://connect"))
    }

    @Test
    fun controlEventParsesDingPinExtEnvelopeWithWatchRules() {
        val inner = """{"allowControl":true,"pins":[{"id":"p1","appName":"WeChat","title":"VIP Group","bundleID":"com.tencent.xinWeChat","profile":"chat","profileLabel":"聊天分栏","stateLabel":"盯屏中","sourceKind":"window","isFullDesktop":false}],"watchRules":{"p1":{"errorAnomalyEnabled":true,"awaitingConfirmationEnabled":true,"numericOrKeywordEnabled":false,"keyword":"","idleCompletionEnabled":false,"aiVisionEnabled":true,"aiPrompt":"@我时提醒","hasAnyActiveRule":true}}}"""
        val escapedInner = inner.replace("\"", "\\\"")
        val envelope = """{"type":"dingpin_ext","kind":"watch_pins_snapshot","payload_json":"$escapedInner"}"""

        val event = ControlEvent.parse(envelope)
        assertTrue(event is ControlEvent.DingPinExt)
        val ext = event as ControlEvent.DingPinExt
        assertEquals("watch_pins_snapshot", ext.kind)

        val decoded = RemoteControlFrameCodec.json.decodeFromString(
            DingPinWatchSnapshotPayload.serializer(),
            ext.payloadJson
        )
        assertTrue(decoded.allowControl)
        assertEquals(1, decoded.pins.size)
        assertEquals("WeChat", decoded.pins.first().appName)
        assertEquals("com.tencent.xinWeChat", decoded.pins.first().bundleID)
        val rule = decoded.watchRules["p1"]
        assertNotNull(rule)
        assertTrue(rule!!.errorAnomalyEnabled)
        assertTrue(rule.aiVisionEnabled)
        assertEquals("@我时提醒", rule.aiPrompt)
    }

    @Test
    fun filtersAppWindowPinsOnlyAndDecodesCandidatesAndListenMeta() {
        val mixed = listOf(
            CompanionPinSummary("1", "WeChat", "Chat", "com.tencent.xinWeChat", "chat", "聊天", "60 fps", sourceKind = "window", isFullDesktop = false),
            CompanionPinSummary("2", "选区", "Region", "", "generic", "常规", "60 fps", sourceKind = "windowRegion", isFullDesktop = false),
            CompanionPinSummary("3", "选区", "Space", "", "generic", "常规", "60 fps", sourceKind = "spaceRegion", isFullDesktop = false),
            CompanionPinSummary("4", "主显示器", "Display 1", "com.apple.windowserver.display", "generic", "常规", "60 fps", sourceKind = "display", isFullDesktop = true),
            CompanionPinSummary("5", "桌面", "Desktop", "", "generic", "常规", "60 fps", sourceKind = "pinnedDesktop", isFullDesktop = true)
        )
        val appOnly = OpenUUViewModel.filterAppWindowPins(mixed)
        assertEquals(1, appOnly.size)
        assertEquals("1", appOnly.first().id)

        val candidatesJson = """{"windows":[{"windowId":4210,"bundleId":"com.google.Chrome","appName":"Chrome","title":"Grafana Dashboard","alreadyPinned":false}]}"""
        val candidates = RemoteControlFrameCodec.json.decodeFromString(DingPinCandidatesPayload.serializer(), candidatesJson)
        assertEquals(1, candidates.windows.size)
        assertEquals(4210L, candidates.windows.first().windowId)
        assertFalse(candidates.windows.first().alreadyPinned)

        val created = RemoteControlFrameCodec.json.decodeFromString(DingPinPinCreatedPayload.serializer(), """{"pinId":"new-uuid-1"}""")
        assertEquals("new-uuid-1", created.pinId)

        val listenJson = """{"activeListenPinId":"p2","listenSessions":[],"listenMeta":{"p2":{"micEnabled":true,"autoAnswerEnabled":true}}}"""
        val listenState = RemoteControlFrameCodec.json.decodeFromString(DingPinListenStatePayload.serializer(), listenJson)
        assertEquals("p2", listenState.activeListenPinId)
        assertTrue(listenState.listenMeta["p2"]?.micEnabled == true)
        assertTrue(listenState.listenMeta["p2"]?.autoAnswerEnabled == true)
    }

    @Test
    fun decodesAdaptAndPrivacyExtensionPayloads() {
        val adaptJson = """{"pinId":"pin-123","bundleId":"com.tencent.xinWeChat","profile":"chat","useVirtualDisplay":true,"splitPaneRatio":0.34,"recommendedGesturePreset":"trackpad"}"""
        val adapt = RemoteControlFrameCodec.json.decodeFromString(DingPinAdaptState.serializer(), adaptJson)
        assertEquals("pin-123", adapt.pinId)
        assertTrue(adapt.useVirtualDisplay)
        assertEquals(0.34, adapt.splitPaneRatio ?: 0.0, 0.001)

        val privacyJson = """{"privacyEnabled":true,"lockOnExit":false,"message":"Mac 已进入纯黑熄屏防窥"}"""
        val privacy = RemoteControlFrameCodec.json.decodeFromString(DingPinPrivacyStatePayload.serializer(), privacyJson)
        assertTrue(privacy.privacyEnabled)
        assertFalse(privacy.lockOnExit)
        assertEquals("Mac 已进入纯黑熄屏防窥", privacy.message)
    }
}
