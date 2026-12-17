package ren.onekb.openuu

import app.dingpin.remote.core.protocol.RemoteControlFrameCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DingPinV5ProtocolTest {
    @kotlinx.serialization.Serializable
    private data class Frame(val host: String, val pin: String, val window: Int, val control: Boolean,
                             val unread: Boolean, val bot: String, val remaining: List<String>)

    @Test
    fun onlySelectedVisibleEventIsRead() {
        val data = java.io.File("../../../shared/protocol/workspace-read.json").readText()
        val visit = WorkspaceRead("mac", "A", 11, null, "A2")
        val frames = RemoteControlFrameCodec.json.decodeFromString(kotlinx.serialization.builtins.ListSerializer(Frame.serializer()), data)
        frames.forEach { frame ->
            val read = visit.matches(frame.host, frame.pin, frame.window, frame.control, frame.unread, frame.bot.ifEmpty { null })
            assertEquals(frame.remaining, listOf("A1", "A2", "B1", "A3").filterNot { read && it == visit.event })
        }
        val frozen = (1..121).map { it.toString() }
        val batches = WorkspaceRead.batches(frozen + listOf("", "1"))
        assertEquals(listOf(120, 1), batches.map { it.size })
        assertEquals(frozen, batches.flatten())
    }

    @Test
    fun studioJoinsApprovalToTwoWindowsAndBindsModelToRecipe() {
        val json = java.io.File("../../../shared/protocol/phone-studio.json").readText()
        val studio = RemoteControlFrameCodec.json.decodeFromString(StudioState.serializer(), json)
        val plan = studio.plans.single()
        assertTrue(plan.approval.isNotEmpty() && plan.approval != plan.id && plan.action == "raise")
        assertEquals(studio.turns.single().run, studio.windows.single { it.id == plan.source }.run)
        assertTrue(studio.windows.single { it.id == plan.target }.run.isEmpty())
        assertTrue(studio.recipes.single().model in studio.models && studio.recipes.single().skill in studio.skills)
    }

    @Test
    fun enrollmentDoesNotNagAfterReconnectOrRevocation() {
        val json = java.io.File("../../../shared/protocol/phone-studio.json").readText()
        val trusted = RemoteControlFrameCodec.json.decodeFromString(StudioState.serializer(), json)
        val first = trusted.copy(status = "untrusted", nonce = "first", windows = emptyList())
        val prefs = mutableMapOf<String, String?>()
        fun newClient() = StudioEnrollment(prefs::get) { key, value -> prefs[key] = value }
        val client = newClient()
        assertFalse(client.shouldRequest(first, "mac", false))
        assertTrue(client.shouldRequest(first, "mac", true))
        assertFalse(client.shouldRequest(first, "mac", true))
        val reconnect = trusted.copy(status = "untrusted")
        val relaunched = newClient()
        assertFalse(relaunched.shouldRequest(reconnect, "mac", true))
        assertFalse(relaunched.shouldRequest(trusted, "pc", true))
        assertFalse(relaunched.shouldRequest(reconnect, "pc", true))
        relaunched.forget("mac")
        assertTrue(relaunched.shouldRequest(reconnect, "mac", true))
    }

    @Test
    fun appChatNeverResolvesToAnotherAppOrDesktop() {
        val app = RemoteAppSummary("com.test.work", "Work", windows = listOf(AppWindowBrief(4, "A", ownerPid = 2), AppWindowBrief(5, "B")))
        val apps = listOf(app, RemoteAppSummary("com.other.work", "Work"))
        val target = StudioTarget("com.test.Work", "Work", 4, 2)
        assertEquals(app, target.resolve(apps))
        assertEquals(target.key, target.copy(window = 5).key)
        assertEquals(null, target.copy(bundle = "com.other.work").resolve(apps))
        assertEquals(null, target.copy(pid = 1).resolve(apps))
        assertEquals(null, target.copy(window = 99).resolve(apps))
        assertFalse(target.copy(window = OpenUUConstants.FULL_DESKTOP_WINDOW_ID).valid)
        assertTrue(StudioMessage("只在任务完成时提醒我").watch)
        assertEquals("构建失败", StudioMessage("关注：构建失败").keyword)
        assertFalse(StudioMessage("能提醒我吗？").watch)
        assertFalse(StudioMessage("不要提醒我").watch)
    }

    @Test
    fun desktopFramesStayCoveredUntilPhoneLayoutSettles() {
        val gate = MobileLayoutGate()
        assertFalse(gate.ready(1440, 900, 400f, 800f, 800))
        assertFalse(gate.ready(800, 1600, 400f, 800f, 950))
        assertFalse(gate.ready(812, 1600, 400f, 800f, 1100))
        assertTrue(gate.ready(812, 1600, 400f, 800f, 1400))
        assertTrue(gate.ready(1440, 900, 400f, 800f, 2400))
    }


    @Test
    fun liveWorkspaceKeepsAgentSeparateFromScreenAndRespectsExcludedSources() {
        val json = java.io.File("../../../shared/protocol/live-workspace.json").readText()
        val snapshot = RemoteControlFrameCodec.json.decodeFromString(DingPinWatchSnapshotPayload.serializer(), json)
        val tasks = requireNotNull(snapshot.follows)
        assertTrue(tasks.first().canRequest && !tasks.last().canRequest)
        assertTrue(snapshot.pins.isEmpty())
        assertEquals(2, tasks.filter { it.matches("微信") }.distinctBy { it.id }.size)
        assertTrue(tasks.single { it.matches("客户") }.paused)
        val rule = snapshot.watchRules.getValue("review")
        val live = requireNotNull(rule.live)
        assertTrue(live.agent && live.shared && !rule.aiVisionEnabled)
        assertTrue(live.trigger == "点名时接话" && live.prompt.contains(live.name))
        assertEquals(mapOf("a" to "发布计划"), live.materials.filterKeys { it !in live.excluded })
        assertTrue(live.suggestion.isNotBlank() && live.notes.isNotBlank())
        assertEquals(listOf("项目评审"), live.skills)
        val bot = requireNotNull(live.bot)
        assertTrue(bot.paused && !bot.canResume && !bot.canAsk && bot.profiles.isEmpty())
        assertNotNull(java.util.UUID.fromString(bot.id))
        assertTrue(bot.result.contains("示例任务"))
        assertEquals(listOf("等待确认", "构建失败"), bot.pending.map { it.summary })
        assertEquals(2, bot.pending.distinctBy { it.id }.size)
        val legacy = json.replace("\"bot\":", "\"unknown\":").replace("\"follows\":", "\"ignored\":")
        val plain = RemoteControlFrameCodec.json.decodeFromString(DingPinWatchSnapshotPayload.serializer(), legacy)
        assertTrue(plain.follows == null)
        assertEquals(live.copy(bot = null), plain.watchRules.getValue("review").live)
    }

    @Test
    fun decodesV5WatchSnapshotWithSkillsTimelineAndHostLockState() {
        val json = """
        {
          "allowControl": true,
          "hostScreenLocked": true,
          "keepAwakeActive": true,
          "pins": [
            {
              "id": "pin-1",
              "appName": "Antigravity",
              "title": "CompanionController.swift",
              "bundleID": "com.google.antigravity",
              "profile": "ide",
              "profileLabel": "开发 IDE",
              "stateLabel": "盯屏中",
              "sourceKind": "window",
              "isFullDesktop": false,
              "isWatching": true,
              "isListening": false
            }
          ],
          "watchRules": {
            "pin-1": {
              "errorAnomalyEnabled": true,
              "awaitingConfirmationEnabled": true,
              "numericOrKeywordEnabled": false,
              "keyword": "",
              "idleCompletionEnabled": false,
              "aiVisionEnabled": true,
              "aiPrompt": "发现报错提醒我",
              "focus": "只在构建失败时提醒",
              "canUndoFocus": true,
              "isReplying": true,
              "canSwitchListen": true,
              "workspaceStatus": "另一个窗口正在听",
              "hasAnyActiveRule": true,
              "strategyPreset": "agentSupervisor",
              "watchSkillName": "AI 编程 Agent 托管",
              "watchSkillAutoMatched": true,
              "categoryBadge": "AI 编程 Agent IDE",
              "availableWatchSkills": [
                {
                  "id": "agentSupervisor",
                  "name": "AI 编程 Agent 托管",
                  "badge": "AI IDE / 终端",
                  "summary": "监控授权等待与报错"
                }
              ],
              "watchQuickChips": [
                { "id": "rule_confirm", "label": "等待确认", "actionKind": "rule_confirm" },
                { "id": "watch_diagnose", "label": "AI 诊断一帧", "actionKind": "watch_diagnose" }
              ],
              "timelineItems": [
                {
                  "id": "wu-1",
                  "kind": "user",
                  "timeText": "11:10:00",
                  "headline": "📷 附带当前画面提问",
                  "summary": "测一下构建通没通",
                  "severity": "info"
                },
                {
                  "id": "wa-1",
                  "kind": "ai",
                  "timeText": "11:10:08",
                  "headline": "构建通过",
                  "summary": "85 项单测全部通过",
                  "severity": "success",
                  "evidence": "画面：Build completed",
                  "imageBase64": "AAAA"
                }
              ]
            }
          }
        }
        """.trimIndent()

        val decoded = RemoteControlFrameCodec.json.decodeFromString(
            DingPinWatchSnapshotPayload.serializer(),
            json
        )
        assertTrue(decoded.hostScreenLocked)
        assertTrue(decoded.keepAwakeActive)
        val rule = decoded.watchRules["pin-1"]
        assertNotNull(rule)
        assertEquals("agentSupervisor", rule!!.strategyPreset)
        assertEquals("AI 编程 Agent 托管", rule.watchSkillName)
        assertTrue(rule.watchSkillAutoMatched)
        assertEquals(2, rule.watchQuickChips.size)
        assertEquals(2, rule.timelineItems.size)
        assertEquals("user", rule.timelineItems[0].kind)
        assertEquals("ai", rule.timelineItems[1].kind)
        assertEquals("AAAA", rule.timelineItems[1].imageBase64)
        assertEquals("画面：Build completed", rule.timelineItems[1].evidence)
        assertEquals("只在构建失败时提醒", rule.focus)
        assertTrue(rule.canUndoFocus && rule.isReplying && rule.canSwitchListen)
        assertEquals("另一个窗口正在听", rule.workspaceStatus)
        assertEquals(null, rule.live)
    }

    @Test
    fun v5PayloadMaintainsBackwardCompatibilityWithV4Json() {
        val v4Json = """
        {
          "allowControl": true,
          "pins": [],
          "watchRules": {
            "p1": {
              "errorAnomalyEnabled": true,
              "awaitingConfirmationEnabled": false,
              "numericOrKeywordEnabled": false,
              "keyword": "",
              "idleCompletionEnabled": false,
              "aiVisionEnabled": false,
              "aiPrompt": "",
              "hasAnyActiveRule": true
            }
          }
        }
        """.trimIndent()

        val decoded = RemoteControlFrameCodec.json.decodeFromString(
            DingPinWatchSnapshotPayload.serializer(),
            v4Json
        )
        assertFalse(decoded.hostScreenLocked)
        assertFalse(decoded.keepAwakeActive)
        val rule = decoded.watchRules["p1"]
        assertNotNull(rule)
        assertEquals("agentSupervisor", rule!!.strategyPreset)
        assertTrue(rule.timelineItems.isEmpty())
        assertTrue(rule.focus.isNullOrEmpty())
        assertFalse(rule.canUndoFocus || rule.isReplying || rule.canSwitchListen || rule.analyzing)
    }

    @Test
    fun decodesV5ListenStateWithModesQuickChipsAndCapturedFrameCount() {
        val listenJson = """
        {
          "activeListenPinId": "pin-1",
          "listenSessions": [],
          "listenMeta": {
            "pin-1": {
              "micEnabled": false,
              "autoAnswerEnabled": true,
              "activeModeId": "coding",
              "activeModeName": "编程排错",
              "capturedFrameCount": 2,
              "availableModes": [
                { "id": "coding", "name": "编程排错", "badge": "IDE / 终端", "summary": "分析报错" }
              ],
              "quickChips": [
                { "id": "listen_explain", "label": "看图解报错", "actionKind": "listen_explain" }
              ]
            }
          }
        }
        """.trimIndent()

        val decoded = RemoteControlFrameCodec.json.decodeFromString(
            DingPinListenStatePayload.serializer(),
            listenJson
        )
        val meta = decoded.listenMeta["pin-1"]
        assertNotNull(meta)
        assertFalse(meta!!.micEnabled)
        assertTrue(meta.autoAnswerEnabled)
        assertEquals("coding", meta.activeModeId)
        assertEquals("编程排错", meta.activeModeName)
        assertEquals(2, meta.capturedFrameCount)
        assertEquals(1, meta.availableModes.size)
        assertEquals("listen_explain", meta.quickChips.first().actionKind)
    }

    @Test
    fun decodesPhase2TouchNativeFeedbackPayload() {
        val fullJson = """
        {
          "snapped": true,
          "controlLabel": "发送",
          "controlRole": "AXButton",
          "normX": 0.82,
          "normY": 0.91,
          "imeFocused": true,
          "timestampMs": 1796531000000
        }
        """.trimIndent()

        val decoded = RemoteControlFrameCodec.json.decodeFromString(
            DingPinTouchFeedback.serializer(),
            fullJson
        )
        assertTrue(decoded.snapped)
        assertEquals("发送", decoded.controlLabel)
        assertEquals("AXButton", decoded.controlRole)
        assertEquals(0.82f, decoded.normX, 0.001f)
        assertEquals(0.91f, decoded.normY, 0.001f)
        assertTrue(decoded.imeFocused)
        assertEquals(1796531000000L, decoded.timestampMs)

        val emptyDecoded = RemoteControlFrameCodec.json.decodeFromString(
            DingPinTouchFeedback.serializer(),
            "{}"
        )
        assertFalse(emptyDecoded.snapped)
        assertEquals("", emptyDecoded.controlLabel)
        assertEquals("", emptyDecoded.controlRole)
        assertEquals(0.5f, emptyDecoded.normX, 0.001f)
        assertEquals(0.5f, emptyDecoded.normY, 0.001f)
        assertFalse(emptyDecoded.imeFocused)
        assertEquals(0L, emptyDecoded.timestampMs)
    }

    @Test
    fun decodesPhase2AdaptStateWithMobileStageFitAndV4Fallback() {
        val phase2Json = """
        {
          "pinId": "pin-wecom",
          "bundleId": "com.tencent.weworkmac",
          "profile": "chat",
          "useVirtualDisplay": true,
          "splitPaneRatio": 0.33,
          "recommendedGesturePreset": "content",
          "mobileStageFitActive": true,
          "supportsMobileStageFit": true
        }
        """.trimIndent()

        val decodedPhase2 = RemoteControlFrameCodec.json.decodeFromString(
            DingPinAdaptState.serializer(),
            phase2Json
        )
        assertEquals("pin-wecom", decodedPhase2.pinId)
        assertEquals("com.tencent.weworkmac", decodedPhase2.bundleId)
        assertEquals("chat", decodedPhase2.profile)
        assertTrue(decodedPhase2.useVirtualDisplay)
        assertEquals(0.33, decodedPhase2.splitPaneRatio ?: 0.0, 0.001)
        assertEquals("content", decodedPhase2.recommendedGesturePreset)
        assertTrue(decodedPhase2.mobileStageFitActive)
        assertTrue(decodedPhase2.supportsMobileStageFit)

        val v4Json = """
        {
          "pinId": "pin-legacy",
          "bundleId": "com.apple.Safari",
          "profile": "browser",
          "useVirtualDisplay": false,
          "recommendedGesturePreset": "trackpad"
        }
        """.trimIndent()

        val decodedV4 = RemoteControlFrameCodec.json.decodeFromString(
            DingPinAdaptState.serializer(),
            v4Json
        )
        assertEquals("pin-legacy", decodedV4.pinId)
        assertFalse(decodedV4.mobileStageFitActive)
        assertFalse(decodedV4.supportsMobileStageFit)
    }
}
