import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Quick Act Classification, Tier 3 Safety Guard, Shell Path Escaper & Pin Geometry")
struct QuickActAndInteractTests {
    @Test("Classifies terminals, media, browsers, and generic windows accurately")
    func appClassificationAndButtons() {
        let iterm = AppContextClassifier.classify(
            bundleID: "com.googlecode.iterm2",
            appName: "iTerm2",
            windowTitle: "claude code build"
        )
        #expect(iterm.profile == .terminal)
        #expect(iterm.terminalFlavor == .iterm2)

        let ghostty = AppContextClassifier.classify(
            bundleID: "com.mitchellh.ghostty",
            appName: "Ghostty",
            windowTitle: "zsh"
        )
        #expect(ghostty.profile == .terminal)
        #expect(ghostty.terminalFlavor == .ghostty)

        let youtubeTab = AppContextClassifier.classify(
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "CS193p Lecture - YouTube"
        )
        #expect(youtubeTab.profile == .media)

        let docsTab = AppContextClassifier.classify(
            bundleID: "company.thebrowser.Browser",
            appName: "Arc",
            windowTitle: "Swift ScreenCaptureKit Documentation"
        )
        #expect(docsTab.profile == .browser)

        let figma = AppContextClassifier.classify(
            bundleID: "com.figma.Desktop",
            appName: "Figma",
            windowTitle: "DingPin Design System"
        )
        #expect(figma.profile == .generic)

        let termButtons = AppContextClassifier.contextualButtons(for: .terminal, scrollPassthroughEnabled: false)
        #expect(termButtons.contains(where: { $0.command == .approveYes }))
        #expect(termButtons.contains(where: { $0.command == .interruptCtrlC }))

        let mediaButtons = AppContextClassifier.contextualButtons(for: .media, scrollPassthroughEnabled: false)
        #expect(mediaButtons.contains(where: { $0.command == .mediaPlayPause }))

        let webButtons = AppContextClassifier.contextualButtons(for: .browser, scrollPassthroughEnabled: true)
        #expect(!webButtons.contains(where: { $0.command == .toggleScrollPassthrough }))
        #expect(webButtons.contains(where: { $0.command == .locateSource }))
    }

    @Test("CanvasZoomState supports optical pinch magnification, anchor clamping, and zoom-pan bounds")
    func canvasZoomStatePinchAndPan() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        #expect(!CanvasZoomState.identity.isZoomed)
        #expect(CanvasZoomState.identity.panned(dx: 40, dy: -20, bounds: bounds) == .identity)

        // Pinch zoom at top-right anchor within bounds
        let anchor = CGPoint(x: 320, y: 240)
        let zoomed = CanvasZoomState.identity.zoomed(
            byMagnification: 1.0,
            anchorInBounds: anchor,
            bounds: bounds
        )
        #expect(zoomed.scale == 2.0)
        #expect(zoomed.isZoomed)
        #expect(abs(zoomed.offsetX) <= (zoomed.scale - 1.0) * bounds.width * 0.5 + 0.001)
        #expect(abs(zoomed.offsetY) <= (zoomed.scale - 1.0) * bounds.height * 0.5 + 0.001)

        // Hard cap at 5.0x
        let maxed = zoomed.zoomed(toScale: 12.0, anchorInBounds: anchor, bounds: bounds)
        #expect(maxed.scale == 5.0)

        // Pan clamping inside scaled bounds
        let pannedFar = zoomed.panned(dx: 5_000, dy: -5_000, bounds: bounds)
        #expect(pannedFar.offsetX == 200.0)
        #expect(pannedFar.offsetY == -150.0)

        // Pinching back below 1.0x snaps cleanly to identity
        let reset = zoomed.zoomed(toScale: 0.7, anchorInBounds: anchor, bounds: bounds)
        #expect(reset == .identity)
    }

    @Test("CanvasZoomState supports two-finger vertical scroll / wheel magnification respecting natural scroll direction")
    func canvasZoomStateScrollWheelZoom() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let anchor = CGPoint(x: 200, y: 150)

        // Natural scrolling ON: sliding two fingers UP yields negative scrollingDeltaY -> zoom IN
        let naturalZoomIn = CanvasZoomState.identity.zoomed(
            byScrollDeltaY: -24,
            isPrecise: true,
            isDirectionInvertedFromDevice: true,
            anchorInBounds: anchor,
            bounds: bounds
        )
        #expect(naturalZoomIn.scale > 1.15)
        #expect(naturalZoomIn.isZoomed)

        // Natural scrolling ON: positive deltaY zooms OUT back to identity
        let naturalZoomOut = naturalZoomIn.zoomed(
            byScrollDeltaY: 40,
            isPrecise: true,
            isDirectionInvertedFromDevice: true,
            anchorInBounds: anchor,
            bounds: bounds
        )
        #expect(naturalZoomOut == .identity)

        // Natural scrolling OFF: positive deltaY zooms IN, negative deltaY zooms OUT
        let classicZoomIn = CanvasZoomState.identity.zoomed(
            byScrollDeltaY: 24,
            isPrecise: true,
            isDirectionInvertedFromDevice: false,
            anchorInBounds: anchor,
            bounds: bounds
        )
        #expect(classicZoomIn.scale > 1.15)
        let classicZoomOut = classicZoomIn.zoomed(
            byScrollDeltaY: -40,
            isPrecise: true,
            isDirectionInvertedFromDevice: false,
            anchorInBounds: anchor,
            bounds: bounds
        )
        #expect(classicZoomOut == .identity)

        // Stepped hardware mouse wheel caps at 5.0 and floors at identity
        var wheelState = CanvasZoomState.identity
        for _ in 0..<40 {
            wheelState = wheelState.zoomed(
                byScrollDeltaY: 3,
                isPrecise: false,
                isDirectionInvertedFromDevice: false,
                anchorInBounds: anchor,
                bounds: bounds
            )
        }
        #expect(wheelState.scale == 5.0)
        for _ in 0..<80 {
            wheelState = wheelState.zoomed(
                byScrollDeltaY: -3,
                isPrecise: false,
                isDirectionInvertedFromDevice: false,
                anchorInBounds: anchor,
                bounds: bounds
            )
        }
        #expect(wheelState == .identity)

        // Shrinking near 1.0x snaps cleanly back to .identity with zero residual pan offset
        let offCenter = CGPoint(x: 320, y: 240)
        let zoomedOffCenter = CanvasZoomState.identity.zoomed(
            toScale: 1.5,
            anchorInBounds: offCenter,
            bounds: bounds
        )
        #expect(zoomedOffCenter.isZoomed)
        #expect(abs(zoomedOffCenter.offsetX) > 1.0)
        let snapped = zoomedOffCenter.zoomed(toScale: 1.05, anchorInBounds: offCenter, bounds: bounds)
        #expect(snapped == .identity)
        #expect(snapped.offsetX == 0)
        #expect(snapped.offsetY == 0)
    }

    @Test("Tier 3 CommandSafetyGuard intercepts destructive direct commands and dangerous OCR approvals")
    func tier3HighRiskSafetyGuard() {
        let rmrf = CommandSafetyGuard.evaluate(
            command: .sendText("rm -rf ./important_data", pressReturn: true),
            visibleOCRContext: ""
        )
        #expect(rmrf.level == .highRisk)

        let dropTable = CommandSafetyGuard.evaluate(
            command: .sendText("psql -c 'DROP TABLE users;'", pressReturn: true),
            visibleOCRContext: ""
        )
        #expect(dropTable.level == .highRisk)

        let forcePush = CommandSafetyGuard.evaluate(
            command: .sendText("git push --force origin main", pressReturn: true),
            visibleOCRContext: ""
        )
        #expect(forcePush.level == .highRisk)

        // Dangerous OCR prompt intercepts Approve y
        let approveDanger = CommandSafetyGuard.evaluate(
            command: .approveYes,
            visibleOCRContext: "Claude wants to run: sudo rm -rf /var/log/* [y/n]"
        )
        #expect(approveDanger.level == .highRisk)

        // Benign command & safe Approve pass cleanly
        let safeTest = CommandSafetyGuard.evaluate(
            command: .approveYes,
            visibleOCRContext: "Allow running swift test? [y/n]"
        )
        #expect(safeTest.level == .safe)

        let benignSend = CommandSafetyGuard.evaluate(
            command: .sendText("git status && swift test", pressReturn: true),
            visibleOCRContext: ""
        )
        #expect(benignSend.level == .safe)

        // Reject & Ctrl+C must NEVER be blocked even on destructive prompts
        let rejectDanger = CommandSafetyGuard.evaluate(
            command: .rejectNo,
            visibleOCRContext: "DROP DATABASE production; Allow? [y/n]"
        )
        #expect(rejectDanger.level == .safe)
    }

    @Test("ShellPathEscaper quotes unsafe paths safely with trailing space and no newline")
    func shellPathEscaperFormatting() {
        let simple = ShellPathEscaper.escapeSinglePath("/tmp/screenshot.png")
        #expect(simple == "/tmp/screenshot.png")

        let spaced = ShellPathEscaper.escapeSinglePath("/Users/alex/My Notes/it's broken (1).png")
        #expect(spaced.hasPrefix("'"))
        #expect(spaced.hasSuffix("'"))
        #expect(spaced.contains("'\\''"))

        let injectionAttempt = ShellPathEscaper.escapeSinglePath("/tmp/$(touch pwned);rm.png")
        #expect(injectionAttempt.hasPrefix("'"))

        let multi = ShellPathEscaper.formatPathsForTerminal(["/tmp/a.log", "/tmp/b c.png"])
        #expect(multi == "/tmp/a.log '/tmp/b c.png' ")
        #expect(!multi.contains("\n"))
        #expect(!multi.contains("\r"))
    }

    @Test("PinInteractionGeometry converts AppKit rects to Vision ROI and projects cropped scroll coordinates")
    func eyedropperAndScrollProjection() {
        let viewBounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let roi = PinInteractionGeometry.appKitViewRectToVisionROI(
            CGRect(x: 100, y: 50, width: 200, height: 100),
            viewBounds: viewBounds
        )
        #expect(roi != nil)
        if let roi {
            #expect(abs(roi.origin.x - 0.25) < 0.001)
            #expect(abs(roi.origin.y - 0.25) < 0.001)
            #expect(abs(roi.width - 0.5) < 0.001)
            #expect(abs(roi.height - 0.5) < 0.001)
        }

        #expect(PinInteractionGeometry.appKitViewRectToVisionROI(CGRect(x: 10, y: 10, width: 4, height: 4), viewBounds: viewBounds) == nil)

        // Matching aspect ratio (800x400 == 2.0 == 400x200) -> cropped quadrant maps linearly
        // Cropped region covers bottom-right quadrant of a 1600x800 source window at CG (100, 50)
        let sourceCG = CGRect(x: 100, y: 50, width: 1600, height: 800)
        let crop = NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        // Center of canvas (200, 100) maps to center of bottom-right quadrant:
        // srcFracX = 0.75 -> 100 + 1200 = 1300; srcFracY = 0.75 -> 50 + 600 = 650
        let projected = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: CGPoint(x: 200, y: 100),
            canvasBounds: viewBounds,
            sourceFrameCG: sourceCG,
            normalizedCrop: crop
        )
        #expect(abs(projected.x - 1300) < 0.5)
        #expect(abs(projected.y - 650) < 0.5)

        // Letterboxed 4:1 source inside 2:1 (400x200) canvas -> fitted rect (0, 50, 400, 100)
        let letterboxSource = CGRect(x: 0, y: 0, width: 800, height: 200)
        let fittedLetterbox = PinInteractionGeometry.aspectFitRect(contentAspectRatio: 4.0, inside: viewBounds)
        #expect(abs(fittedLetterbox.origin.y - 50) < 0.5)
        #expect(abs(fittedLetterbox.height - 100) < 0.5)
        let mappedLetterbox = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: CGPoint(x: 100, y: 125),
            canvasBounds: viewBounds,
            sourceFrameCG: letterboxSource,
            normalizedCrop: .full
        )
        #expect(abs(mappedLetterbox.x - 200) < 0.5)
        #expect(abs(mappedLetterbox.y - 50) < 0.5)

        // Pillarboxed 1:1 source inside 2:1 (400x200) canvas -> fitted rect (100, 0, 200, 200)
        let pillarboxSource = CGRect(x: 100, y: 50, width: 400, height: 400)
        let fittedPillarbox = PinInteractionGeometry.aspectFitRect(contentAspectRatio: 1.0, inside: viewBounds)
        #expect(abs(fittedPillarbox.origin.x - 100) < 0.5)
        #expect(abs(fittedPillarbox.width - 200) < 0.5)
        let mappedPillarbox = PinInteractionGeometry.pinCanvasPointToSourceCGPoint(
            pointInCanvasAppKit: CGPoint(x: 150, y: 150),
            canvasBounds: viewBounds,
            sourceFrameCG: pillarboxSource,
            normalizedCrop: .full
        )
        #expect(abs(mappedPillarbox.x - 200) < 0.5)
        #expect(abs(mappedPillarbox.y - 150) < 0.5)
    }

    @Test("SilentPassthroughRouter classifies native/terminal vs Chromium/Electron and routes scroll, click & keyboard cleanly")
    func silentPassthroughCapabilityAndRouting() {
        let ghosttyCap = SilentPassthroughRouter.classifyCapability(
            bundleID: "com.mitchellh.ghostty",
            appName: "Ghostty"
        )
        #expect(!ghosttyCap.isChromiumOrElectron)
        #expect(!ghosttyCap.prefersAXPressForClick)
        #expect(ghosttyCap.supportsSilentPIDKeyboard)
        #expect(!ghosttyCap.needsAXEnhancedUIBootstrap)

        let chromeCap = SilentPassthroughRouter.classifyCapability(
            bundleID: "com.google.Chrome",
            appName: "Google Chrome"
        )
        #expect(chromeCap.isChromiumOrElectron)
        #expect(chromeCap.prefersAXPressForClick)
        #expect(!chromeCap.supportsSilentPIDKeyboard)
        #expect(chromeCap.needsAXEnhancedUIBootstrap)

        let previewCap = SilentPassthroughRouter.classifyCapability(
            bundleID: "com.apple.Preview",
            appName: "Preview"
        )
        #expect(!previewCap.isChromiumOrElectron)
        #expect(previewCap.prefersAXPressForClick)
        #expect(previewCap.supportsSilentPIDKeyboard)

        let antigravityCap = SilentPassthroughRouter.classifyCapability(
            bundleID: "com.google.antigravity",
            appName: "Antigravity"
        )
        #expect(antigravityCap.isChromiumOrElectron)
        #expect(!antigravityCap.supportsSilentPIDKeyboard)
        #expect(antigravityCap.needsAXEnhancedUIBootstrap)

        let jiraCap = SilentPassthroughRouter.classifyCapability(
            bundleID: "local.jira-workbench",
            appName: "Jira工作台"
        )
        #expect(jiraCap.isChromiumOrElectron)

        // Scroll routing: uncovered uses direct zero-focus HID across all modes; covered branches by mode
        #expect(SilentPassthroughRouter.decideScrollStrategy(mode: .silentFirst, capability: chromeCap, isCovered: false) == .directHIDWithoutRaise)
        #expect(SilentPassthroughRouter.decideScrollStrategy(mode: .silentStrict, capability: ghosttyCap, isCovered: false) == .directHIDWithoutRaise)
        #expect(SilentPassthroughRouter.decideScrollStrategy(mode: .legacyPeekAndReturn, capability: chromeCap, isCovered: false) == .directHIDWithoutRaise)
        #expect(SilentPassthroughRouter.decideScrollStrategy(mode: .silentFirst, capability: chromeCap, isCovered: true) == .axThenPeekAndReturnHID)
        #expect(SilentPassthroughRouter.decideScrollStrategy(mode: .silentStrict, capability: ghosttyCap, isCovered: true) == .silentAXOnly)
        #expect(SilentPassthroughRouter.decideScrollStrategy(mode: .legacyPeekAndReturn, capability: chromeCap, isCovered: true) == .foregroundRaiseThenHID)

        // Click routing: silentFirst delivers real HID + focus; legacy peeks and returns; silentStrict sticks to AX
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentFirst, capability: previewCap, forceForegroundFocus: false, clickCount: 1, isRightClick: false) == .foregroundFocusAndClick)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentFirst, capability: antigravityCap, forceForegroundFocus: false, clickCount: 1, isRightClick: false) == .foregroundFocusAndClick)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .legacyPeekAndReturn, capability: chromeCap, forceForegroundFocus: false, clickCount: 1, isRightClick: false) == .peekAndReturnHIDClick)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .legacyPeekAndReturn, capability: chromeCap, forceForegroundFocus: true, clickCount: 1, isRightClick: false) == .foregroundFocusAndClick)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentStrict, capability: previewCap, forceForegroundFocus: true, clickCount: 1, isRightClick: false) == .foregroundFocusAndClick)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentStrict, capability: previewCap, forceForegroundFocus: false, clickCount: 1, isRightClick: false) == .axPressOnly)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentStrict, capability: previewCap, forceForegroundFocus: false, clickCount: 1, isRightClick: true) == .axShowMenuOnly)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentStrict, capability: previewCap, forceForegroundFocus: false, clickCount: 2, isRightClick: false) == .axUnsupported)
        #expect(SilentPassthroughRouter.decideClickStrategy(mode: .silentStrict, capability: ghosttyCap, forceForegroundFocus: false, clickCount: 1, isRightClick: false) == .axUnsupported)

        // Keyboard command routing
        #expect(SilentPassthroughRouter.decideKeyboardCommandStrategy(mode: .silentFirst, capability: ghosttyCap, command: .approveYes) == .axTextOrPIDThenFallback)
        #expect(SilentPassthroughRouter.decideKeyboardCommandStrategy(mode: .silentFirst, capability: chromeCap, command: .browserRefresh) == .peekAndReturn)
        #expect(SilentPassthroughRouter.decideKeyboardCommandStrategy(mode: .silentStrict, capability: chromeCap, command: .browserRefresh) == .axTextOrPIDOnly)
        #expect(SilentPassthroughRouter.decideKeyboardCommandStrategy(mode: .legacyPeekAndReturn, capability: ghosttyCap, command: .approveYes) == .peekAndReturn)
    }

    @Test("UTF-16 chunking preserves surrogate pairs and AX role filters reject containers & text inputs for AXPress")
    func utf16ChunkingPreservesSurrogatePairsAndAXRoleFilter() {
        // 15 ASCII chars + 1 surrogate-pair emoji (2 UTF-16 units) -> boundary at 16 must NOT split the emoji
        let sample = String(repeating: "a", count: 15) + "🚀中文测试"
        let chunks = SilentPassthroughRouter.chunkUTF16Units(for: sample, maxUnitsPerChunk: 16)
        #expect(chunks.count >= 2)
        for chunk in chunks {
            #expect(chunk.count <= 16)
            // No orphaned leading/trailing surrogate in any chunk
            if let last = chunk.last {
                #expect(!(last >= 0xD800 && last <= 0xDBFF))
            }
            if let first = chunk.first {
                #expect(!(first >= 0xDC00 && first <= 0xDFFF))
            }
        }
        let reconstructed = chunks.flatMap { $0 }
        #expect(reconstructed == Array(sample.utf16))

        #expect(SilentPassthroughRouter.isActionableAXRole("AXButton", actions: ["AXPress"]))
        #expect(SilentPassthroughRouter.isActionableAXRole("AXLink", actions: ["AXPress"]))
        #expect(!SilentPassthroughRouter.isActionableAXRole("AXWindow", actions: ["AXPress"]))
        #expect(!SilentPassthroughRouter.isActionableAXRole("AXWebArea", actions: ["AXPress"]))
        #expect(!SilentPassthroughRouter.isActionableAXRole("AXTextField", actions: ["AXPress"]))
        #expect(!SilentPassthroughRouter.isActionableAXRole("AXButton", actions: []))

        #expect(SilentPassthroughRouter.isEditableTextAXRole("AXTextField"))
        #expect(SilentPassthroughRouter.isEditableTextAXRole("AXTextArea"))
        #expect(!SilentPassthroughRouter.isEditableTextAXRole("AXButton"))
    }

    @Test("PersistedAppState defaults to silentFirst for legacy JSON and round-trips silentPassthroughMode")
    func persistedAppStateSilentPassthroughLegacyDecode() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(decodedLegacy.silentPassthroughMode == .silentFirst)

        var state = PersistedAppState()
        state.silentPassthroughMode = .silentStrict
        let encoded = try JSONEncoder().encode(state)
        let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
        #expect(roundTripped.silentPassthroughMode == .silentStrict)
    }

    @Test("PassthroughPermissionStatus distinguishes live AX trust, stale PostEvent cache, and full readiness")
    func passthroughPermissionStatusMatrix() {
        let none = PassthroughPermissionStatus(accessibilityTrusted: false, postEventPreflight: false)
        #expect(!none.canAttemptPassthrough)
        #expect(!none.isFullyVerified)
        #expect(!none.needsRelaunchForPostEventCache)

        let liveAXStaleCache = PassthroughPermissionStatus(accessibilityTrusted: true, postEventPreflight: false)
        #expect(liveAXStaleCache.canAttemptPassthrough)
        #expect(!liveAXStaleCache.isFullyVerified)
        #expect(liveAXStaleCache.needsRelaunchForPostEventCache)

        let postEventOnly = PassthroughPermissionStatus(accessibilityTrusted: false, postEventPreflight: true)
        #expect(postEventOnly.canAttemptPassthrough)
        #expect(!postEventOnly.isFullyVerified)
        #expect(!postEventOnly.needsRelaunchForPostEventCache)

        let full = PassthroughPermissionStatus(accessibilityTrusted: true, postEventPreflight: true)
        #expect(full.canAttemptPassthrough)
        #expect(full.isFullyVerified)
        #expect(!full.needsRelaunchForPostEventCache)
    }

    @Test("AppContextClassifier classifies chat & IDE apps, recommends AI presets, and PersistedAppState round-trips per-App profiles")
    func perAppProfilesButtonsAndDefaultWatchStrategy() throws {
        let wecom = AppContextClassifier.classify(
            bundleID: "com.tencent.WeWorkMac",
            appName: "企业微信",
            windowTitle: "技术沟通群"
        )
        #expect(wecom.profile == .chat)
        #expect(AppContextClassifier.recommendedAIWatchPreset(for: wecom.profile) == .messageTriage)

        let feishuWeb = AppContextClassifier.classify(
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "飞书消息 - 工作台"
        )
        #expect(feishuWeb.profile == .chat)

        let antigravity = AppContextClassifier.classify(
            bundleID: "com.google.antigravity",
            appName: "Antigravity",
            windowTitle: "DingPin Workspace"
        )
        #expect(antigravity.profile == .ide)
        #expect(AppContextClassifier.recommendedAIWatchPreset(for: antigravity.profile) == .buildMonitor)
        #expect(AppContextClassifier.recommendedAIWatchPreset(for: .terminal) == .agentSupervisor)

        let spec = PinSourceSpec(
            kind: .window,
            windowID: 123,
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            windowTitle: "内部工单系统"
        )
        let customBtns = [
            AppCustomActionSpec(label: "收到✓", kind: .sendText, payload: "收到，我马上处理", pressReturn: true, isProminent: true),
            AppCustomActionSpec(label: "点同意", kind: .axClickButton, payload: "同意")
        ]
        var defaultWatch = WatchRuleConfig(awaitingConfirmationEnabled: true, errorAnomalyEnabled: true)
        defaultWatch.aiVision.isEnabled = true
        defaultWatch.aiVision.strategyPreset = .messageTriage

        let profileCfg = PerAppProfileConfig(
            bundleID: "com.google.chrome",
            appName: "Google Chrome",
            overrideProfile: .chat,
            useCustomButtons: true,
            customButtons: customBtns,
            defaultWatchConfig: defaultWatch
        )

        let resolved = AppContextClassifier.resolve(spec: spec, perAppProfile: profileCfg)
        #expect(resolved.profile == .chat)

        let renderedButtons = AppContextClassifier.contextualButtons(for: resolved.profile, customProfile: profileCfg)
        #expect(renderedButtons.count == 2)
        #expect(renderedButtons[0].command == .sendText("收到，我马上处理", pressReturn: true))
        #expect(renderedButtons[0].isProminent)
        #expect(renderedButtons[1].command == .axClickButton("同意"))
        #expect(CommandSafetyGuard.evaluate(command: renderedButtons[1].command, visibleOCRContext: "").level == .safe)

        let legacyData = #"{}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(decodedLegacy.perAppProfiles.isEmpty)

        var state = PersistedAppState()
        state.perAppProfiles[AppContextClassifier.normalizedAppKey(for: spec)] = profileCfg
        let encoded = try JSONEncoder().encode(state)
        let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
        let restored = roundTripped.perAppProfiles["com.google.chrome"]
        #expect(restored?.overrideProfile == .chat)
        #expect(restored?.useCustomButtons == true)
        #expect(restored?.customButtons.count == 2)
        #expect(restored?.defaultWatchConfig?.aiVision.isEnabled == true)
        #expect(restored?.defaultWatchConfig?.aiVision.strategyPreset == .messageTriage)
    }

    @Test("ActionPlacementSlot partitioning caps bottomDock at 3 + shrink, routes overflow to moreMenu, and preserves topBar")
    func slottedButtonPartitioningAndQuickPhrases() {
        let specs: [QuickActButtonSpec] = [
            QuickActButtonSpec(id: "top1", label: "大窗", symbol: "arrow.up.left.and.arrow.down.right", command: .toggleWindowZoom, placement: .topBar),
            QuickActButtonSpec(id: "b1", label: "短语1", symbol: "paperplane.fill", command: .sendText("p1", pressReturn: true), placement: .bottomDock),
            QuickActButtonSpec(id: "b2", label: "短语2", symbol: "paperplane.fill", command: .sendText("p2", pressReturn: true), placement: .bottomDock),
            QuickActButtonSpec(id: "b3", label: "短语3", symbol: "paperplane.fill", command: .sendText("p3", pressReturn: true), placement: .bottomDock),
            QuickActButtonSpec(id: "b4", label: "溢出4", symbol: "paperplane.fill", command: .sendText("p4", pressReturn: true), placement: .bottomDock),
            QuickActButtonSpec(id: "dock", label: "缩边", symbol: "sidebar.right", command: .dockToEdge, placement: .bottomDock),
            QuickActButtonSpec(id: "more1", label: "识别", symbol: "doc.text.viewfinder", command: .ocrFullFrame, placement: .moreMenu),
            QuickActButtonSpec(id: "hid1", label: "隐藏项", symbol: "xmark", command: .rejectNo, placement: .hidden)
        ]

        let part = AppContextClassifier.partitionSlottedButtons(specs, maxBottomMainActions: 3)
        #expect(part.topBar.map(\.id) == ["top1"])
        #expect(part.bottomMain.map(\.id) == ["b1", "b2", "b3", "dock"])
        #expect(part.bottomOverflow.map(\.id) == ["b4"])
        #expect(part.moreMenu.map(\.id) == ["more1"])

        var profile = PerAppProfileConfig(
            bundleID: "com.tencent.weworkmac",
            appName: "企业微信",
            customButtons: [
                AppCustomActionSpec(label: "已处理", kind: .sendText, payload: "已处理，请确认", pressReturn: true)
            ]
        )
        profile.recordComposePhrase("收到马上看")
        profile.recordComposePhrase("收到马上看")
        profile.recordComposePhrase("稍等一下")
        #expect(profile.recentComposeHistory == ["稍等一下", "收到马上看"])

        let phrases = AppContextClassifier.defaultQuickPhrases(for: .chat, customProfile: profile)
        #expect(phrases.contains("已处理，请确认"))
        #expect(phrases.contains("稍等一下"))
    }

    @Test("BrowserScriptFamily, PerAppExecutionPolicy, AlertQuickActions & legacy JSON decoding defaults")
    func perAppAdapterRoutingAndLegacyJSON() throws {
        #expect(SilentPassthroughRouter.browserScriptFamily(bundleID: "com.apple.Safari", appName: "Safari") == .safari)
        #expect(SilentPassthroughRouter.browserScriptFamily(bundleID: "com.google.Chrome", appName: "Google Chrome") == .chromium(appName: "Google Chrome"))
        #expect(SilentPassthroughRouter.browserScriptFamily(bundleID: "company.thebrowser.Browser", appName: "Arc") == .chromium(appName: "Arc"))
        #expect(SilentPassthroughRouter.browserScriptFamily(bundleID: "com.microsoft.edgemac", appName: "Microsoft Edge") == .chromium(appName: "Microsoft Edge"))
        #expect(SilentPassthroughRouter.browserScriptFamily(bundleID: "org.mozilla.firefox", appName: "Firefox") == .firefox)

        let wecomCap = SilentPassthroughRouter.classifyCapability(bundleID: "com.tencent.WeWorkMac", appName: "企业微信")
        #expect(wecomCap.isChromiumOrElectron)
        #expect(SilentPassthroughRouter.decidePerAppSendRoute(globalMode: .silentFirst, perAppPolicy: .strictSilentOnly, capability: wecomCap) == .strictSilentOnly)
        #expect(SilentPassthroughRouter.decidePerAppSendRoute(globalMode: .silentStrict, perAppPolicy: .calibratedPeek, capability: wecomCap) == .axOrPIDThenCalibratedPeek)
        #expect(SilentPassthroughRouter.decidePerAppSendRoute(globalMode: .silentFirst, perAppPolicy: .followGlobal, capability: wecomCap) == .axOrPIDThenCalibratedPeek)

        let browserAlertActions = AppContextClassifier.defaultAlertQuickActions(for: .browser, ruleKind: .errorAnomaly, customProfile: nil)
        #expect(browserAlertActions.contains(where: { $0.kind == .browserRefresh }))
        let termConfirmActions = AppContextClassifier.defaultAlertQuickActions(for: .terminal, ruleKind: .awaitingConfirmation, customProfile: nil)
        #expect(termConfirmActions.contains(where: { $0.kind == .sendText && $0.payload == "y" }))

        let legacyJSON = #"{}"#.data(using: .utf8)!
        let state = try JSONDecoder().decode(PersistedAppState.self, from: legacyJSON)
        #expect(state.watchAlertPresentation == .screenToastCard)

        let legacyProfile = try JSONDecoder().decode(PerAppProfileConfig.self, from: legacyJSON)
        #expect(legacyProfile.silentPolicy == .followGlobal)
        #expect(legacyProfile.defaultSubmitHotkey == .returnKey)
        #expect(legacyProfile.browserSilentRefreshEnabled == true)
        #expect(legacyProfile.normalizedInputAnchor == nil)

        var customProfile = PerAppProfileConfig(
            bundleID: "com.tencent.weworkmac",
            appName: "企业微信",
            silentPolicy: .strictSilentOnly,
            defaultSubmitHotkey: .cmdReturn,
            browserSilentRefreshEnabled: false,
            normalizedInputAnchor: NormalizedPoint(x: 0.42, y: 0.88),
            sideRailDockMode: .fixedLeft,
            sideRailStyle: .inside,
            sideRailPinned: true,
            sideRailTwoColumn: true
        )
        customProfile.quickPhrases = ["收到✓"]
        let roundTripped = try JSONDecoder().decode(PerAppProfileConfig.self, from: JSONEncoder().encode(customProfile))
        #expect(roundTripped.silentPolicy == .strictSilentOnly)
        #expect(roundTripped.defaultSubmitHotkey == .cmdReturn)
        #expect(roundTripped.normalizedInputAnchor == NormalizedPoint(x: 0.42, y: 0.88))
        #expect(roundTripped.sideRailDockMode == .fixedLeft)
        #expect(roundTripped.sideRailStyle == .inside)
        #expect(roundTripped.sideRailPinned == true)
        #expect(roundTripped.sideRailTwoColumn == true)
    }

    @Test("SideRailGeometryResolver half-screen opposite docking, hysteresis, overflow fallback & Sequoia snap presets")
    func sideRailOppositeDockingAndSnapPresets() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)

        // Pin on right half of screen -> autoOpposite docks rail on LEFT outside edge (expanding toward center)
        let rightHalfPin = CGRect(x: 920, y: 300, width: 320, height: 220)
        let rightRes = SideRailGeometryResolver.resolveSide(
            pinFrame: rightHalfPin,
            visibleScreenFrame: visible,
            mode: .autoOpposite,
            preferredStyle: .outside,
            previousSide: nil
        )
        #expect(rightRes.side == .left)
        #expect(rightRes.style == .outside)

        // Pin on left half of screen -> autoOpposite docks rail on RIGHT outside edge (expanding toward center)
        let leftHalfPin = CGRect(x: 120, y: 300, width: 320, height: 220)
        let leftRes = SideRailGeometryResolver.resolveSide(
            pinFrame: leftHalfPin,
            visibleScreenFrame: visible,
            mode: .autoOpposite,
            preferredStyle: .outside,
            previousSide: .left
        )
        #expect(leftRes.side == .right)
        #expect(leftRes.style == .outside)

        // Midline hysteresis preserves previous side within +/-24pt band around screen.midX (720)
        let midlinePin = CGRect(x: 570, y: 300, width: 320, height: 220) // midX = 730 (+10pt)
        let stayedRight = SideRailGeometryResolver.resolveSide(
            pinFrame: midlinePin,
            visibleScreenFrame: visible,
            mode: .autoOpposite,
            preferredStyle: .outside,
            previousSide: .right,
            hysteresis: 24
        )
        #expect(stayedRight.side == .right)

        // Wide pin touching both edges folds gracefully to .inside so it never clips offscreen
        let ultrawidePin = CGRect(x: 10, y: 200, width: 1420, height: 300)
        let insideFallback = SideRailGeometryResolver.resolveSide(
            pinFrame: ultrawidePin,
            visibleScreenFrame: visible,
            mode: .autoOpposite,
            preferredStyle: .outside,
            previousSide: nil
        )
        #expect(insideFallback.style == .inside)

        // Side wing Settings panel also flips to left when pin sits on right half of screen
        let wingOnRightHalf = SideRailGeometryResolver.resolveSideWingOriginX(
            pinFrame: rightHalfPin,
            wingWidth: 360,
            visibleScreenFrame: visible,
            previousSide: nil
        )
        #expect(wingOnRightHalf.side == .left)
        #expect(wingOnRightHalf.originX == rightHalfPin.minX - 10 - 360)

        // Snap presets preserve aspect ratio (16:9) & clamp safely inside visible screen
        let resting = CGRect(x: 200, y: 200, width: 320, height: 180)
        for preset in WindowSnapPreset.allCases {
            let snapped = SideRailGeometryResolver.resolveSnapFrame(
                preset: preset,
                currentFrame: resting,
                restingFrame: resting,
                aspectRatio: 16.0 / 9.0,
                visibleScreenFrame: visible
            )
            #expect(visible.insetBy(dx: -1, dy: -1).contains(snapped))
            #expect(snapped.width >= 180)
            #expect(snapped.height >= 120)
        }
    }

    @Test("AISilentActionPlanParser parses fenced JSON, enforces 3-step cap, runs heuristic fallback, and CommandSafetyGuard blocks risky AI goals")
    func aiSilentPlannerAndSafetyGuard() {
        let fencedJSON = """
        ```json
        {
          "reasoning": "发现输入框与确认按钮",
          "summary": "填入回复并点确认",
          "steps": [
            {"action": "setText", "index": 3, "text": "收到，我马上处理", "submit": false},
            {"action": "click", "index": 4},
            {"action": "click", "index": 5},
            {"action": "click", "index": 6}
          ]
        }
        ```
        """
        let parsed = AISilentActionPlanParser.parse(rawResponse: fencedJSON)
        #expect(parsed != nil)
        #expect(parsed?.steps.count == 3)
        #expect(parsed?.steps.first == .setText(index: 3, text: "收到，我马上处理", submit: false))

        let nodes: [AXCompactNode] = [
            AXCompactNode(index: 1, role: "AXTextArea", title: "回复", actions: [], isEditable: true, isEnabled: true),
            AXCompactNode(index: 2, role: "AXButton", title: "Cancel", actions: ["AXPress"], isEditable: false, isEnabled: true),
            AXCompactNode(index: 3, role: "AXButton", title: "Continue", actions: ["AXPress"], isEditable: false, isEnabled: true)
        ]

        let clickPlan = AISilentActionPlanParser.localHeuristicPlan(goal: "帮我点继续按钮", nodes: nodes)
        #expect(clickPlan?.steps == [.click(index: 3)])

        let refreshPlan = AISilentActionPlanParser.localHeuristicPlan(goal: "静默刷新当前网页", nodes: nodes)
        #expect(refreshPlan?.steps == [.browserRefresh])

        let replyPlan = AISilentActionPlanParser.localHeuristicPlan(goal: "回复：收到马上看", nodes: nodes)
        #expect(replyPlan?.steps == [.setText(index: 1, text: "收到马上看", submit: true)])

        let riskyGoal = CommandSafetyGuard.evaluate(
            command: .aiSilentAction("帮我点击删除全部数据并确认付款"),
            visibleOCRContext: ""
        )
        #expect(riskyGoal.level == .highRisk)

        let safeGoal = CommandSafetyGuard.evaluate(
            command: .aiSilentAction("找到 Continue 按钮并点击"),
            visibleOCRContext: ""
        )
        #expect(safeGoal.level == .safe)

        let sideButtons = AppContextClassifier.sideRailButtons(for: .browser, customProfile: nil)
        #expect(sideButtons.contains(where: { $0.command == .browserRefresh }))
        #expect(sideButtons.contains(where: {
            if case .aiSilentAction = $0.command { return true }
            return false
        }))
    }
}
