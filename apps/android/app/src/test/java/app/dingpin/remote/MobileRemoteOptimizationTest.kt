package app.dingpin.remote

import app.dingpin.remote.core.protocol.PinDetailTimelineFormatter
import app.dingpin.remote.core.protocol.TimelineStatusTone
import app.dingpin.remote.core.viewport.MobileViewportSyncGate
import app.dingpin.remote.core.viewport.ViewportMapper
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import ren.onekb.openuu.BotLive
import ren.onekb.openuu.DingPinWatchTimelineItem
import ren.onekb.openuu.FullDesktopViewMode
import ren.onekb.openuu.StreamQualityPreset

class MobileRemoteOptimizationTest {
    @Test
    fun pinDetailFormatterParsesLegacyStripsPrefixesAndCollapsesRepeats() {
        val legacyResult = listOf(
            "11:18:17 · Tally License Service Dep...",
            "[Antigravity (反重力)] config 已完成本轮任务 · https://tally.example.com/status/",
            "11:44:51 · Tally License Service Dep...",
            "[Antigravity (反重力)] config 已完成本轮任务 · 主流 Agent 覆盖面拉满",
            "11:46:49 · Tally License Service Dep...",
            "[Antigravity (反重力)] config 已完成本轮任务 · 主流 Agent 覆盖面拉满"
        ).joinToString("\n")

        val bot = BotLive(
            id = "bot-1",
            name = "Antigravity",
            status = "running",
            focus = "",
            result = legacyResult,
            paused = false,
            canAsk = true,
            profiles = emptyMap(),
            canResume = false,
            pending = emptyList(),
            notes = "整体构建健康，等待发布"
        )

        val formatted = PinDetailTimelineFormatter.build(
            pinAppName = "Antigravity",
            pinTitle = "Tally License Service Deployment",
            timelineItems = emptyList(),
            bot = bot
        )

        assertEquals("整体构建健康，等待发布", formatted.summaryNote)
        assertEquals(2, formatted.entries.size)
        // Newest-first after reversing chronological legacy log, collapsed consecutive duplicates
        val newest = formatted.entries[0]
        assertEquals(2, newest.repeatCount)
        assertEquals("已完成", newest.statusTag)
        assertEquals(TimelineStatusTone.SUCCESS, newest.statusTone)
        assertFalse(newest.cleanedMarkdown.contains("[Antigravity (反重力)]"))
        assertTrue(newest.cleanedMarkdown.contains("主流 Agent 覆盖面拉满"))
    }

    @Test
    fun pinDetailFormatterInterpolatesMissingQuestionTimestampOrder() {
        val timeline = listOf(
            DingPinWatchTimelineItem(id = "e1", kind = "rule", timestampMs = 1000L, headline = "Step 1", summary = "First"),
            DingPinWatchTimelineItem(id = "q1", kind = "userQuestion", timestampMs = null, headline = "Question", summary = "Deploy now?"),
            DingPinWatchTimelineItem(id = "e2", kind = "rule", timestampMs = 2000L, headline = "Step 2", summary = "Done")
        )
        val formatted = PinDetailTimelineFormatter.build("Terminal", "Build", timeline, bot = null)
        assertEquals(listOf("e2", "q1", "e1"), formatted.entries.map { it.item.id })
    }

    @Test
    fun viewportSyncGateBlocksKeyboardZoomFullDesktopAndJitter() {
        val gate = MobileViewportSyncGate(minDimensionDeltaDp = 24f)
        // A Windows UInt32 window ID can have its sign bit set in the Kotlin Int.
        assertTrue(gate.shouldSync(0x80000001u.toInt(), 700f, 390f, false, false, false, "s1"))
        assertFalse(gate.shouldSync(0, 700f, 390f, false, false, false, "s1"))
        assertFalse(gate.shouldSync(10, 390f, 700f, isFullDesktop = true, isKeyboardVisible = false, isZoomed = false, specSignature = "s1"))
        assertFalse(gate.shouldSync(10, 390f, 700f, isFullDesktop = false, isKeyboardVisible = true, isZoomed = false, specSignature = "s1"))
        assertFalse(gate.shouldSync(10, 390f, 700f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = true, specSignature = "s1"))
        assertTrue(gate.shouldSync(10, 390f, 700f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = false, specSignature = "s1"))

        gate.markSynced(10, 390f, 700f, "s1")
        // Small inset jitter (< 24dp) is suppressed.
        assertFalse(gate.shouldSync(10, 394f, 688f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = false, specSignature = "s1"))
        // Meaningful container resize (>= 24dp), orientation flip, window switch, or spec change is allowed.
        assertTrue(gate.shouldSync(10, 390f, 640f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = false, specSignature = "s1"))
        assertTrue(gate.shouldSync(10, 700f, 390f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = false, specSignature = "s1"))
        assertTrue(gate.shouldSync(11, 390f, 700f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = false, specSignature = "s1"))
        assertTrue(gate.shouldSync(10, 390f, 700f, isFullDesktop = false, isKeyboardVisible = false, isZoomed = false, specSignature = "s2"))
    }

    @Test
    fun fullDesktopSmartZoomScalesPortraitDesktopOnly() {
        val portraitZoom = ViewportMapper.computeFullDesktopInitialZoom(390f, 844f, 1920f, 1080f)
        assertTrue("Expected portrait smart zoom in 1.6..2.4, got $portraitZoom", portraitZoom in 1.6f..2.4f)
        assertEquals(1f, ViewportMapper.computeFullDesktopInitialZoom(844f, 390f, 1920f, 1080f), 0.001f)
        assertEquals(1f, ViewportMapper.computeFullDesktopInitialZoom(390f, 844f, 900f, 1600f), 0.001f)
    }

    @Test
    fun streamQualityAndDesktopViewModeDefaultsAndMappings() {
        assertEquals(6, StreamQualityPreset.STABLE.modeCode)
        assertEquals(30, StreamQualityPreset.STABLE.maxFps)
        assertEquals(1920, StreamQualityPreset.STABLE.maxLongEdge)
        assertTrue(StreamQualityPreset.STABLE.preferHevc)
        assertEquals(StreamQualityPreset.STABLE, StreamQualityPreset.fromPref(null))
        assertEquals(StreamQualityPreset.STABLE, StreamQualityPreset.fromModeCode(6))
        assertNotNull(FullDesktopViewMode.fromPref(null))
        assertEquals(FullDesktopViewMode.AUTO_LANDSCAPE, FullDesktopViewMode.fromPref(null))
        assertEquals(FullDesktopViewMode.PORTRAIT_FOCUS, FullDesktopViewMode.fromPref("portrait_focus"))
    }
}
