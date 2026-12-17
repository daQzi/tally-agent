import DingPinCore
import Foundation
import Testing

@Suite("v5.0 SceneSkillRegistry, Stealth Defaults & AI Watch Presets")
struct SceneSkillAndV5Tests {
    @Test("SceneSkillRegistry routes AI Agent IDEs, Traditional IDEs, IM, Meetings, and Study apps accurately")
    func appAwareSceneSkillRouting() {
        let antigravity = SceneSkillRegistry.route(
            bundleID: "com.google.antigravity",
            appName: "Antigravity",
            windowTitle: "DingPin · CompanionController.swift"
        )
        #expect(antigravity.watchPreset == .agentSupervisor)
        #expect(antigravity.listenSkillId == "coding")
        #expect(antigravity.isAutoMatched)

        let cursor = SceneSkillRegistry.route(
            bundleID: "com.todesktop.230313mzl4w4u92",
            appName: "Cursor",
            windowTitle: "workspace"
        )
        #expect(cursor.watchPreset == .agentSupervisor)
        #expect(cursor.listenSkillId == "coding")

        let xcode = SceneSkillRegistry.route(
            bundleID: "com.apple.dt.xcode",
            appName: "Xcode",
            windowTitle: "DingPin.xcodeproj"
        )
        #expect(xcode.watchPreset == .buildMonitor)
        #expect(xcode.listenSkillId == "coding")

        let wecom = SceneSkillRegistry.route(
            bundleID: "com.tencent.weworkmac",
            appName: "企业微信",
            windowTitle: "产品研发群"
        )
        #expect(wecom.watchPreset == .messageTriage)
        #expect(wecom.listenSkillId == "meeting")

        let meeting = SceneSkillRegistry.route(
            bundleID: "com.tencent.meeting",
            appName: "腾讯会议",
            windowTitle: "v5.0 架构评审"
        )
        #expect(meeting.watchPreset == .meetingScreen)
        #expect(meeting.listenSkillId == "meeting")

        let studyBrowser = SceneSkillRegistry.route(
            bundleID: "com.google.chrome",
            appName: "Google Chrome",
            windowTitle: "Coursera Distributed Systems Lecture"
        )
        #expect(studyBrowser.listenSkillId == "study")

        let generic = SceneSkillRegistry.route(
            bundleID: "com.example.notes",
            appName: "Notes",
            windowTitle: "Draft"
        )
        #expect(generic.watchPreset == .custom)
        #expect(generic.listenSkillId == "meeting")
    }

    @Test("ListenSettingsConfig defaults stealthShareHidden to false for screenshot friendliness")
    func listenStealthDefaultFalse() throws {
        let fresh = ListenSettingsConfig()
        #expect(fresh.stealthShareHidden == false)

        let legacyJSON = #"{"defaultModeId":"meeting","autoAnswerEnabled":true}"#
        let decoded = try JSONDecoder().decode(ListenSettingsConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.stealthShareHidden == false)
    }

    @Test("AIVisionStrategyPreset supports meetingScreen, resilient unknown fallback, and clean prompts")
    func watchPresetsAndPromptCleanup() throws {
        let encoded = try JSONEncoder().encode(AIVisionStrategyPreset.meetingScreen)
        let decoded = try JSONDecoder().decode(AIVisionStrategyPreset.self, from: encoded)
        #expect(decoded == .meetingScreen)

        let unknownDecoded = try JSONDecoder().decode(
            AIVisionStrategyPreset.self,
            from: Data(#""futureUnknownPreset""#.utf8)
        )
        #expect(unknownDecoded == .agentSupervisor)

        for preset in AIVisionStrategyPreset.allCases {
            #expect(!preset.defaultPrompt.contains("直接后台发送"))
        }
    }

    @Test("AppMobileAdaptationEngine recommends logical stage sizes and per-app remote modes for Phase 2")
    func mobileAdaptationPhase2Recommendations() {
        let portraitStage = AppMobileAdaptationEngine.recommendedLogicalStageSize(
            orientation: "portrait",
            viewportWidth: 430,
            viewportHeight: 840
        )
        #expect(portraitStage.width >= 390 && portraitStage.width <= 460)
        #expect(portraitStage.height >= 680 && portraitStage.height <= 980)

        let landscapeStage = AppMobileAdaptationEngine.recommendedLogicalStageSize(
            orientation: "landscape",
            viewportWidth: 844,
            viewportHeight: 390
        )
        #expect(landscapeStage.width == 1180)
        #expect(landscapeStage.height >= 540 && landscapeStage.height <= 900)

        let wecom = AppMobileAdaptationEngine.recommend(
            bundleID: "com.tencent.weworkmac",
            appName: "企业微信",
            windowTitle: "研发群"
        )
        #expect(wecom.recommendedGesturePreset == .content)
        #expect(wecom.splitPaneRatio != nil)

        let antigravity = AppMobileAdaptationEngine.recommend(
            bundleID: "com.google.antigravity",
            appName: "Antigravity",
            windowTitle: "DingPin"
        )
        #expect(antigravity.recommendedGesturePreset == .trackpad)
        #expect(antigravity.preferredOrientation == "landscape")

        let chrome = AppMobileAdaptationEngine.recommend(
            bundleID: "com.google.chrome",
            appName: "Google Chrome",
            windowTitle: "Docs"
        )
        #expect(chrome.recommendedGesturePreset == .content)
        #expect(chrome.shouldAutoStage == true)
    }

    @Test("PersistedAppState decodes manualKeepAwakeEnabled safely from legacy JSON and round-trips")
    func persistedKeepAwakeFlag() throws {
        let legacyDecoded = try JSONDecoder().decode(PersistedAppState.self, from: Data(#"{}"#.utf8))
        #expect(legacyDecoded.manualKeepAwakeEnabled == false)

        var state = PersistedAppState()
        state.manualKeepAwakeEnabled = true
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
        #expect(decoded.manualKeepAwakeEnabled == true)
    }
}
