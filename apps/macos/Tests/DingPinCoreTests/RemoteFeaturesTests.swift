import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("T1/T4/T5/T8 Remote Host & Viewport Features")
struct RemoteFeaturesTests {
    @Test("Host notices retain device labels, drop transport metadata, and never hide desktop sharing")
    func remoteAccessNotice() {
        #expect(RemoteAccess.deviceName("client connected: iPhone (Work) (LAN/IP)") == "iPhone (Work)")
        #expect(RemoteAccess.deviceName("client connected: Pixel\n7\u{202e} (relay, 45ms)") == "Pixel7")
        #expect(RemoteAccess.deviceName("client connected:  (LAN/IP)").isEmpty)
        #expect(RemoteAccess.targets(["mail", "chat"], focused: "mail", desktop: "screen") == ["mail", "chat"])
        #expect(RemoteAccess.targets(["screen", "mail"], focused: "mail", desktop: "screen") == ["screen"])
        #expect(RemoteAccess.targets([], focused: "mail", desktop: "screen").isEmpty)
    }

    @Test("Selectable messages and disabled fields are not editable web composers")
    func remoteEditableControls() {
        func editable(_ role: String, writable: Bool = true, selection: Bool = true,
                      enabled: Bool? = nil, editable: Bool? = nil) -> Bool {
            RemoteTextInput.isEditable(role: role, enabled: enabled, editable: editable,
                                       valueSettable: writable, supportsSelection: selection)
        }
        #expect(editable("AXTextArea"))
        #expect(editable("AXGroup"))
        #expect(editable("AXGenericElement", writable: false, editable: true))
        #expect(!editable("AXGroup", writable: false))
        #expect(!editable("AXGroup", selection: false))
        #expect(!editable("AXStaticText"))
        #expect(!editable("AXTextArea", editable: false))
        #expect(!editable("AXTextField", enabled: false))
    }

    @Test("Opaque chat control fallback excludes sidebars, history, send buttons and helper windows")
    func remoteChatComposer() {
        // 23×22 pt WeChat I-beam at actual 10× raster resolution; reject a crosshair.
        #expect(RemoteTextInput.hasInsertionStem(width: 230, height: 220) { x, _ in (100..<130).contains(x) })
        #expect(!RemoteTextInput.hasInsertionStem(width: 230, height: 220) { x, y in x == 112 || y == 110 })
        let window = CGRect(x: -1450, y: 40, width: 1450, height: 860)
        func candidate(_ x: CGFloat, _ y: CGFloat, _ bundle: String = "com.tencent.xinWeChat") -> Bool {
            RemoteTextInput.isChatComposer(bundleID: bundle, point: CGPoint(x: x, y: y), frame: window)
        }
        #expect(candidate(-750, 820))
        #expect(candidate(-750, 620, "com.tencent.WeWorkMac"))
        #expect(candidate(-750, 770, "com.tencent.qq"))
        #expect(!candidate(-750, 820, "com.tencent.xinWeChat.WeChatAppEx"))
        #expect(!candidate(-750, 820, "com.google.Chrome"))
        #expect(!candidate(-1300, 820))
        #expect(!candidate(-750, 400))
        #expect(!candidate(-55, 875))
    }

    @Test("A phone click can follow a newly opened window but not a restored sibling or an external link")
    func remoteWindowFollow() {
        let click = RemoteWindowFollow(sourceID: 7, bundleID: "chat", knownIDs: [7, 8], clickedAt: 10)
        #expect(click.isCurrent(activeID: 7, now: 10.25))
        #expect(click.isCandidate(windowID: 9, bundleID: "chat", visible: true, closable: true))
        #expect(!click.isCandidate(windowID: 8, bundleID: "chat", visible: true, closable: true))
        #expect(!click.isCandidate(windowID: 9, bundleID: "browser", visible: true, closable: true))
        #expect(!click.isCandidate(windowID: 9, bundleID: "chat", visible: false, closable: true))
        #expect(!click.isCandidate(windowID: 9, bundleID: "chat", visible: true, closable: false))
        #expect(!click.isCurrent(activeID: 8, now: 10.25))
        #expect(!click.isCurrent(activeID: nil, now: 10.25))
        #expect(!click.isCurrent(activeID: 7, now: 12))
    }

    @Test("A sleeping or retired capture can never publish frames into its replacement")
    func remoteCaptureReplacement() {
        var old = RemoteCaptureState()
        #expect(old.activate() == true)
        #expect(old.markSent() == true)
        #expect(old.markSent() == false)
        #expect(old.interrupt() == true)
        #expect(old.interrupt() == false)
        #expect(!old.canPublish)
        old.retire()
        #expect(old.activate() == false)
        var candidate = RemoteCaptureState()
        #expect(!candidate.canPublish)
        candidate.retire() // disconnect while awaiting ScreenCaptureKit
        #expect(candidate.activate() == false)
        #expect(candidate.interrupt() == false)
        var current = RemoteCaptureState()
        #expect(current.activate() == true)
        #expect(current.markSent() == true)
        #expect(old.markSent() == false)
    }

    @Test("LAN responds to a backlog before restoring high refresh after three clean seconds")
    func lanStreamRecovery() {
        var budget = LANStreamBudget()
        func update(rttMs: UInt32, congested: Bool, now: TimeInterval) -> Bool {
            budget.update(rttMs: rttMs, congested: congested, now: now)
        }
        #expect(!update(rttMs: 12, congested: false, now: 0))
        #expect(update(rttMs: 12, congested: false, now: 3))
        #expect(budget.level.fps == 120)
        #expect(budget.level.bitrateCeiling == 32_000_000)
        #expect(update(rttMs: 12, congested: true, now: 4))
        #expect(budget.level.fps == 60)
        #expect(budget.level.bitrateCeiling == 16_000_000)
        #expect(update(rttMs: 320, congested: false, now: 5))
        #expect(budget.level.fps == 30)
        #expect(budget.level.bitrateCeiling == 6_000_000)
        #expect(!update(rttMs: 12, congested: false, now: 6))
        #expect(!update(rttMs: 305, congested: false, now: 7))
        #expect(!update(rttMs: 12, congested: false, now: 9))
        #expect(update(rttMs: 12, congested: false, now: 12))
        #expect(budget.level.fps == 120)
        _ = update(rttMs: 310, congested: false, now: 13)
        _ = update(rttMs: 90, congested: false, now: 14)
        _ = update(rttMs: 12, congested: false, now: 17)
        #expect(budget.level.fps == 60)
        _ = update(rttMs: 12, congested: false, now: 20)
        #expect(budget.level.fps == 120)
    }

    @Test("Relay RTT tiers lock 1080p across normal WAN RTTs and apply 22ms hysteresis")
    func relayRTTProfileStability() {
        let healthy = RelayRTTProfile.resolve(35)
        #expect(healthy.maxLongEdge == 1920 && healthy.maxFPS == 60 && healthy.maxAutoBitrate == 5_500_000)
        let mid = RelayRTTProfile.resolve(65, previous: healthy)
        #expect(mid.maxLongEdge == 1920 && mid.maxFPS == 45 && mid.maxAutoBitrate == 4_000_000)
        // Hysteresis holds the 45fps tier until RTT drops 22ms below the 60ms entry boundary (< 38ms).
        #expect(RelayRTTProfile.resolve(52, previous: mid) == mid)
        #expect(RelayRTTProfile.resolve(37, previous: mid) == healthy)
        let high = RelayRTTProfile.resolve(210, previous: mid)
        #expect(high.maxLongEdge == 1920 && high.maxFPS == 24 && high.maxAutoBitrate == 1_800_000)
        let severe = RelayRTTProfile.resolve(290, previous: high)
        #expect(severe.maxLongEdge == 1600 && severe.maxFPS == 18 && severe.maxAutoBitrate == 1_300_000)
    }

    @Test("Pointer coordinates respect units and the visible target's exclusive edges")
    func remotePointerGeometry() {
        let size = CGSize(width: 1280, height: 800)
        #expect(RemotePointerGeometry.relativePoint(x: 0.5, y: 0.5, normalized: true, size: size) == CGPoint(x: 640, y: 400))
        #expect(RemotePointerGeometry.relativePoint(x: 0.5, y: 0.5, normalized: false, size: size) == CGPoint(x: 0.5, y: 0.5))
        #expect(RemotePointerGeometry.relativePoint(x: 1, y: 1, normalized: true, size: size) == CGPoint(x: 1279, y: 799))
    }

    @Test("LaunchAgentPlistBuilder generates valid KeepAlive=false autostart plist")
    func launchAgentPlistGeneration() throws {
        let data = try #require(
            LaunchAgentPlistBuilder.makePlistData(executablePath: "/Applications/Tally.app/Contents/MacOS/Tally")
        )
        let obj = try #require(
            try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        #expect(obj["Label"] as? String == "app.tally.autostart")
        #expect(obj["RunAtLoad"] as? Bool == true)
        #expect(obj["KeepAlive"] as? Bool == false)
        #expect(obj["ProgramArguments"] as? [String] == ["/Applications/Tally.app/Contents/MacOS/Tally"])
    }

    @Test("Restoration records from older builds still load and partial progress survives a restart")
    func recoveryRecordMigration() throws {
        let legacy = Data("""
        {
          "windowID": 42, "pid": 401, "bundleID": "com.apple.Terminal", "title": "Local",
          "originalX": 80, "originalY": 110, "originalWidth": 900, "originalHeight": 700,
          "wasFullScreen": false, "wasMinimized": true, "appliedZoomSteps": 2,
          "placedWidth": 430, "placedHeight": 850, "hasPlacedGeometry": true,
          "updatedAtEpochSec": 1760000000
        }
        """.utf8)
        var record = try JSONDecoder().decode(PlacedMobileWindowRecord.self, from: legacy)
        #expect(record.geometryRestored != true)
        #expect(record.matchesProcess(pid: 401, bundleID: "com.apple.Terminal", launchDate: nil))
        #expect(!record.matchesProcess(pid: 401, bundleID: "com.apple.TextEdit", launchDate: nil))

        // Geometry and zoom are complete, but the window still needs to be minimized.
        let launch = Date(timeIntervalSince1970: 1_760_000_000)
        record.processLaunchDate = launch
        record.geometryRestored = true
        record.appliedZoomSteps = 0
        let loaded = try JSONDecoder().decode(PlacedMobileWindowRecord.self, from: JSONEncoder().encode(record))
        #expect(loaded.geometryRestored == true && loaded.appliedZoomSteps == 0 && loaded.wasMinimized)
        #expect(loaded.matchesProcess(pid: 401, bundleID: "com.apple.Terminal", launchDate: launch))
        #expect(!loaded.matchesProcess(pid: 401, bundleID: "com.apple.Terminal", launchDate: launch + 1))
    }

    @Test("Recovery verifies the actual frame before settling the record")
    func verifiesWindowRestorationGeometry() {
        let origin = CGPoint(x: 80, y: 110)
        let size = CGSize(width: 900, height: 700)
        let original = CGRect(origin: origin, size: size)
        #expect(PlacedMobileWindowRecord.matchesRestoredFrame(original.insetBy(dx: 1, dy: 1), origin: origin, size: size))
        #expect(!PlacedMobileWindowRecord.matchesRestoredFrame(original.offsetBy(dx: 7, dy: 0), origin: origin, size: size))
        #expect(!PlacedMobileWindowRecord.matchesRestoredFrame(original.insetBy(dx: 3, dy: 0), origin: origin, size: size))
        #expect(!PlacedMobileWindowRecord.matchesRestoredFrame(nil, origin: origin, size: size))
    }

    @Test("MobileZoomBook supports Antigravity, clamps steps, and separates phone/tablet")
    func mobileZoomBookBehavior() {
        #expect(MobileZoomBook.isZoomable("com.google.antigravity"))
        #expect(MobileZoomBook.isZoomable("dev.antigravity"))
        #expect(MobileZoomBook.isZoomable("com.apple.Terminal"))
        #expect(MobileZoomBook.isZoomable("com.microsoft.VSCode"))
        #expect(!MobileZoomBook.isZoomable("com.apple.Preview"))

        var book = MobileZoomBook()
        #expect(book.targetSteps(for: "com.google.antigravity", deviceKind: "phone") == 2)
        #expect(book.targetSteps(for: "com.google.antigravity", deviceKind: "tablet") == 1)

        book.recordSteps(99, for: "com.google.antigravity", deviceKind: "phone")
        #expect(book.targetSteps(for: "com.google.antigravity", deviceKind: "phone") == 8)

        book.recordSteps(-10, for: "com.google.antigravity", deviceKind: "tablet")
        #expect(book.targetSteps(for: "com.google.antigravity", deviceKind: "tablet") == -4)

        // Browser/Electron/Web apps qualify for zoom, but default to 0 initial steps so layouts stay crisp
        #expect(MobileZoomBook.classifyCategory("com.google.Chrome") == .browserOrWebApp)
        #expect(MobileZoomBook.classifyCategory("com.bytedance.feishu") == .browserOrWebApp)
        #expect(MobileZoomBook.isZoomable("com.google.Chrome"))
        #expect(book.defaultSteps(for: "phone", bundleID: "com.google.Chrome") == 0)
        #expect(book.targetSteps(for: "notion.id", deviceKind: "phone") == 0)

        let clamped = ViewportAdaptTelemetry.evaluate(
            isFullScreen: false,
            requestedSize: CGSize(width: 430, height: 840),
            actualSize: CGSize(width: 980, height: 840),
            bundleID: "com.tencent.xinWeChat"
        )
        #expect(clamped.status == .minWidthClamped)
        #expect(clamped.recommendedSplitFocus == "right_chat")
        #expect(clamped.zoomSupported == true)

        let fsLocked = ViewportAdaptTelemetry.evaluate(
            isFullScreen: true,
            requestedSize: CGSize(width: 430, height: 840),
            actualSize: CGSize(width: 1440, height: 900),
            bundleID: "com.google.Chrome"
        )
        #expect(fsLocked.status == .fullscreenLocked)
        #expect(fsLocked.recommendedSplitFocus == "right_chat")
    }

    @Test("SnugViewportGeometry computes portrait/landscape fits, min-width promotion, and manual yield")
    func snugViewportGeometryMath() throws {
        let workArea = CGRect(x: 10, y: 30, width: 1420, height: 840)
        let origFrame = CGRect(x: 200, y: 120, width: 980, height: 700)

        let portraitSpec = MobileViewportRequestSpec(
            enabled: true,
            canvasWidthPt: 390,
            canvasHeightPt: 844,
            devicePixelRatio: 3.0,
            preferredBaseWidth: 430,
            deviceKind: "phone",
            targetWindowID: 42,
            heightOverflowPolicy: 0,
            deferRestoreUntilDisconnect: false,
            disconnectGraceSecs: 0
        )
        let fittedPortrait = SnugViewportGeometry.computePlacedRect(
            workArea: workArea,
            spec: portraitSpec,
            originalFrame: origFrame
        )
        #expect(fittedPortrait.height <= workArea.height + 1)
        #expect(fittedPortrait.width <= 430)
        #expect(fittedPortrait.minX >= workArea.minX)
        #expect(fittedPortrait.maxY <= workArea.maxY + 1)

        let withOpenPanel = SnugViewportGeometry.computePlacedRect(
            workArea: workArea,
            spec: portraitSpec,
            originalFrame: origFrame,
            attachedSheetSize: CGSize(width: 882, height: 560)
        )
        #expect(withOpenPanel.width >= 882)
        #expect(withOpenPanel.height >= 560)
        #expect(workArea.contains(withOpenPanel))

        let promoted = SnugViewportGeometry.promotedRectForMinWidth(
            actualSize: CGSize(width: 520, height: 780),
            plannedWidth: 388,
            workArea: workArea,
            spec: portraitSpec,
            originalFrame: origFrame
        )
        #expect(promoted != nil)
        #expect((promoted?.height ?? 0) > 780)
        #expect((promoted?.height ?? 9999) <= workArea.height + 1)

        #expect(!SnugViewportGeometry.isManualResizeOverride(
            liveSize: CGSize(width: 440, height: 820),
            placedWidth: 430,
            placedHeight: 800
        ))
        #expect(SnugViewportGeometry.isManualResizeOverride(
            liveSize: CGSize(width: 470, height: 800),
            placedWidth: 430,
            placedHeight: 800
        ))

        let rec = PlacedMobileWindowRecord(
            windowID: 42,
            pid: 999,
            bundleID: "com.google.antigravity",
            title: "DingPin",
            originalX: 200,
            originalY: 120,
            originalWidth: 980,
            originalHeight: 700,
            wasFullScreen: false,
            wasMinimized: false,
            appliedZoomSteps: 2,
            placedWidth: 388,
            placedHeight: 840,
            hasPlacedGeometry: true,
            userOverridden: false,
            updatedAtEpochSec: 1_796_000_000
        )
        let encoded = try JSONEncoder().encode(rec)
        let decoded = try JSONDecoder().decode(PlacedMobileWindowRecord.self, from: encoded)
        #expect(decoded == rec)
    }

    @Test("Relay diagnostics distinguish inconclusive NAT, multiple exits and live path changes")
    func linkDiagnosisMultiExit() throws {
        let legacy = #"{"ok":true,"link_mode":"wan_relay","local_has_ipv6":true,"local_nat_type":"cone","remote_nat_type":"unknown"}"#
        var report = try JSONDecoder().decode(LinkDiagReportModel.self, from: Data(legacy.utf8))
        let unknown = LinkDiagnosisEvaluator.diagnoseHolePunchFailure(report: report)
        #expect(unknown.headline == L10n.tr("diag.punch_unconfirmed_title", default: "diag.punch_unconfirmed_title"))
        let standalone = LinkDiagnosisEvaluator.buildCopyableReport(
            targetLabel: "Mac", report: report, evaluated: LinkDiagnosisEvaluator.evaluate(report: report)
        )
        #expect(standalone.contains("Test: standalone"))
        #expect(!standalone.contains("Path:"))
        report.remote_nat_type = "multi_exit"
        let multi = LinkDiagnosisEvaluator.diagnoseHolePunchFailure(report: report)
        #expect(multi.headline == LinkDiagnosisEvaluator.natLabel("multi_exit"))
        #expect(multi.headline != LinkDiagnosisEvaluator.natLabel("unknown"))
        report.is_live_session = true
        report.link_mode = "wan_direct"
        report.path_trace = "open=wan_relay check=wan_direct rtt=wan_direct down=wan_direct end=wan_direct"
        let live = LinkDiagnosisEvaluator.buildCopyableReport(
            targetLabel: "Mac", report: report, evaluated: LinkDiagnosisEvaluator.evaluate(report: report)
        )
        #expect(live.contains("Test: live"))
        #expect(live.contains("Path: \(report.path_trace)"))
    }

    @Test("LinkDiagnosisEvaluator grades scenarios cleanly and emits Tally branding")
    func linkDiagnosisGradingAndBranding() {
        let lanReport = LinkDiagReportModel(
            ok: true,
            link_mode: "lan",
            transport_protocol: "QUIC",
            remote_addr: "192.168.1.50:39481",
            local_has_ipv6: true,
            local_nat_type: "cone",
            remote_nat_type: "cone",
            remote_has_ipv6: true,
            rtt_min_ms: 2,
            rtt_avg_ms: 4,
            rtt_max_ms: 8,
            jitter_ms: 1,
            loss_percent: 0.0,
            downlink_mbps: 120.0,
            probe_supported: true,
            host_target_fps: 60,
            host_screen_perm_ok: true,
            host_input_perm_ok: true
        )
        let lanEval = LinkDiagnosisEvaluator.evaluate(report: lanReport)
        #expect(lanEval.overallLevel == .good)
        #expect(lanEval.items.count == 4)

        let relayReport = LinkDiagReportModel(
            ok: true,
            host_os: "macOS",
            link_mode: "wan_relay",
            transport_protocol: "Iroh Relay",
            remote_addr: "https://203.0.113.8",
            local_has_ipv6: false,
            local_tun_detected: true,
            local_tun_interface: "utun4",
            local_proxy_detected: true,
            local_proxy_detail: "Clash Verge",
            local_nat_type: "symmetric",
            remote_nat_type: "symmetric",
            remote_has_ipv6: false,
            rtt_min_ms: 80,
            rtt_avg_ms: 145,
            rtt_max_ms: 260,
            jitter_ms: 48,
            loss_percent: 2.5,
            downlink_mbps: 1.8,
            probe_supported: true,
            host_screen_perm_ok: false,
            host_input_perm_ok: true
        )
        let relayEval = LinkDiagnosisEvaluator.evaluate(report: relayReport)
        #expect(relayEval.overallLevel == .critical)
        #expect(relayEval.showGuidesExpandedByDefault)
        #expect(relayEval.recommendSmoothPreset)

        let rules = LinkDiagnosisEvaluator.buildProxyDirectRulesSnippet(
            coordURL: "https://203.0.113.8",
            relayURL: "https://203.0.113.8",
            enablePublicFallback: true
        )
        let routerPrompt = LinkDiagnosisEvaluator.buildRouterAIPrompt(report: relayReport, evaluated: relayEval)
        let proxyPrompt = LinkDiagnosisEvaluator.buildProxyAIPrompt(
            report: relayReport,
            evaluated: relayEval,
            coordURL: "https://203.0.113.8",
            relayURL: "https://203.0.113.8",
            enablePublicFallback: true
        )
        let fullReport = LinkDiagnosisEvaluator.buildCopyableReport(
            targetLabel: "Office Mac",
            report: lanReport,
            evaluated: lanEval
        )

        #expect(rules.contains("Tally.exe"))
        #expect(rules.contains("TallyService.exe"))
        #expect(rules.contains("IP-CIDR,203.0.113.8/32,DIRECT"))
        #expect(fullReport.contains("Tally"))
        for text in [rules, routerPrompt, proxyPrompt, fullReport] {
            #expect(!text.lowercased().contains("openuu"))
        }

        let failEval = LinkDiagnosisEvaluator.evaluate(report: LinkDiagReportModel(ok: false, error: "timeout"))
        #expect(failEval.overallLevel == .critical)
        #expect(failEval.items.isEmpty)

        let remoteTunReport = LinkDiagReportModel(
            ok: true,
            host_os: "linux",
            link_mode: "wan_relay",
            transport_protocol: "Iroh Relay",
            remote_addr: "",
            local_has_ipv6: true,
            local_nat_type: "cone",
            remote_nat_type: "cone",
            remote_has_ipv6: false,
            remote_tun_detected: true,
            remote_tun_interface: "utun5 (198.18.0.1)",
            rtt_min_ms: 74,
            rtt_avg_ms: 78,
            rtt_max_ms: 85,
            jitter_ms: 4,
            downlink_mbps: 13.4
        )
        let remoteTunEval = LinkDiagnosisEvaluator.evaluate(report: remoteTunReport)
        #expect(remoteTunEval.showGuidesExpandedByDefault)
        #expect(remoteTunEval.activeProxyBadge.contains("utun5 (198.18.0.1)"))
        let remoteTunCopy = LinkDiagnosisEvaluator.buildCopyableReport(
            targetLabel: "Office Linux",
            report: remoteTunReport,
            evaluated: remoteTunEval
        )
        #expect(!remoteTunCopy.contains("Remote:"))
        #expect(remoteTunCopy.contains("utun5 (198.18.0.1)"))
        let remoteTunPrompt = LinkDiagnosisEvaluator.buildProxyAIPrompt(
            report: remoteTunReport,
            evaluated: remoteTunEval,
            coordURL: "",
            relayURL: "",
            enablePublicFallback: false
        )
        #expect(remoteTunPrompt.contains("linux"))
    }

    @Test("App lists exclude pooled windows and inactive tabs but keep restorable windows")
    func selectableAppWindows() {
        func selectable(_ width: Double, _ height: Double, layer: Int = 0, alpha: Double = 1,
                        onScreen: Bool = false, otherSpace: Bool = false, close: Bool? = true,
                        minimized: Bool = false, hidden: Bool = false) -> Bool {
            RemoteOverlayWindowFilter.isSelectableWindow(
                layer: layer, width: width, height: height, alpha: alpha, isOnScreen: onScreen,
                isOnOtherSpace: otherSpace, canClose: close, isMinimized: minimized, isAppHidden: hidden
            )
        }
        // One WeChat window plus an ordered-out main-layer window and floating panel on the same Space.
        #expect(selectable(1450, 859, onScreen: true))
        #expect(!selectable(280, 380, close: false))
        #expect(!selectable(408, 423, layer: 3, close: false))
        #expect(!selectable(920, 436)) // inactive Finder tab, even if AX still reports it
        #expect(!selectable(920, 436, alpha: 0, onScreen: true))
        #expect(!selectable(920, 436, onScreen: true, close: false))
        #expect(selectable(920, 436, minimized: true))
        #expect(selectable(920, 436, hidden: true))
        #expect(selectable(1470, 923, otherSpace: true))
        #expect(selectable(700, 640, layer: 3, onScreen: true))
        #expect(selectable(920, 436, onScreen: true, close: nil))
        #expect(!selectable(920, 436, close: nil))
        #expect(!selectable(408, 423, layer: 3, onScreen: true, close: nil))
    }

    @Test("A transparent Codex panel is neither a second remote window nor a menu")
    func codexBackdrop() {
        func hidden(bundle: String = "com.openai.codex", title: String = "ChatGPT", layer: Int = 3,
                    dialog: Bool = true, controls: Bool = false, modal: Bool? = false, focused: Bool = false) -> Bool {
            RemoteOverlayWindowFilter.isCodexBackdrop(
                bundleID: bundle, title: title, layer: layer, size: CGSize(width: 1132, height: 1815),
                isDialog: dialog, hasControls: controls, isModal: modal, isMain: false, isFocused: focused
            )
        }
        #expect(hidden())
        #expect(!hidden(layer: 0, dialog: false, controls: true))
        #expect(!hidden(bundle: "com.tencent.xinWeChat"))
        #expect(!hidden(title: "Settings"))
        #expect(!hidden(controls: true))
        #expect(!hidden(modal: true))
        #expect(!hidden(modal: nil))
        #expect(!hidden(focused: true))
    }

    @Test("RemoteOverlayWindowFilter rejects compact WeChat sticker popovers and normalizes client overlays")
    func remoteOverlayWindowFilterBehavior() {
        // WeChat 4.0 Qt 352x136 borderless sticker strip without native window buttons
        #expect(RemoteOverlayWindowFilter.isStandaloneStandardWindow(
            hasDialogOrControls: false,
            isStandardSubrole: true,
            width: 352,
            height: 136
        ) == false)

        // Normal full standard window >= 460x360 stays standalone
        #expect(RemoteOverlayWindowFilter.isStandaloneStandardWindow(
            hasDialogOrControls: false,
            isStandardSubrole: true,
            width: 900,
            height: 700
        ) == true)

        // Dialog or window with native controls stays standalone even if compact
        #expect(RemoteOverlayWindowFilter.isStandaloneStandardWindow(
            hasDialogOrControls: true,
            isStandardSubrole: false,
            width: 320,
            height: 180
        ) == true)

        // Client-side defensive kind=2 normalization for legacy Hosts
        #expect(RemoteOverlayWindowFilter.shouldNormalizeToOverlay(
            kind: 1,
            parentWindowID: 1001,
            hasIcon: false,
            width: 352,
            height: 136
        ) == true)

        #expect(RemoteOverlayWindowFilter.shouldNormalizeToOverlay(
            kind: 1,
            parentWindowID: 1001,
            hasIcon: true,
            width: 900,
            height: 700
        ) == false)
    }

    @Test("SnugViewportGeometry enforces rigid min-width protection, VD manual-resize immunity, and force restore")
    func snugRigidAndRestorePolicyBehavior() {
        #expect(SnugViewportGeometry.isRigidMinWidthBundle("com.tencent.xinWeChat"))
        #expect(SnugViewportGeometry.isRigidMinWidthBundle("com.tencent.WeWorkMac"))
        #expect(SnugViewportGeometry.isRigidMinWidthBundle("com.tencent.qq"))
        #expect(SnugViewportGeometry.isRigidMinWidthBundle("com.tencent.xinWeChat.WeChatAppEx"))
        #expect(!SnugViewportGeometry.isRigidMinWidthBundle("com.google.antigravity"))
        #expect(!SnugViewportGeometry.isRigidMinWidthBundle("com.google.Chrome"))
        #expect(!SnugViewportGeometry.isRigidMinWidthBundle("com.apple.Terminal"))

        // Async min-width clamps on virtual display (e.g. 424 -> 640 or 514 -> 509) must never yield restore control
        #expect(!SnugViewportGeometry.isTrueHostManualResize(
            liveSize: CGSize(width: 640, height: 849),
            placedWidth: 424,
            placedHeight: 849,
            onVirtualDisplay: true
        ))

        // Physical monitor ignores minor layout jitter <= 48pt, but respects genuine user drags > 48pt
        #expect(!SnugViewportGeometry.isTrueHostManualResize(
            liveSize: CGSize(width: 470, height: 840),
            placedWidth: 430,
            placedHeight: 800,
            onVirtualDisplay: false
        ))
        #expect(SnugViewportGeometry.isTrueHostManualResize(
            liveSize: CGSize(width: 482, height: 800),
            placedWidth: 430,
            placedHeight: 800,
            onVirtualDisplay: false
        ))

        // Teardown / switch force-restore always restores desktop geometry unless native fullscreen
        #expect(SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: true,
            userOverridden: true,
            wasFullScreen: false,
            isCurrentlyFullScreen: false
        ))
        #expect(!SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: false,
            userOverridden: true,
            wasFullScreen: false,
            isCurrentlyFullScreen: false
        ))
        #expect(!SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: true,
            userOverridden: false,
            wasFullScreen: true,
            isCurrentlyFullScreen: false
        ))
        #expect(!SnugViewportGeometry.shouldRestoreGeometry(
            forceRestore: true,
            userOverridden: false,
            wasFullScreen: false,
            isCurrentlyFullScreen: true
        ))
    }

    @Test("VirtualDisplayLayoutPolicy resolves dynamic virtual display sizing and bounds")
    func virtualDisplayLayoutPolicySizing() {
        let defNil = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: nil)
        #expect(defNil.width == 1920 && defNil.height == 1280)

        let defZero = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: .zero)
        #expect(defZero.width == 1920 && defZero.height == 1280)

        let defNeg = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: CGSize(width: -400, height: 1000))
        #expect(defNeg.width == 1920 && defNeg.height == 1280)

        // Odd sizes round cleanly up to even integers within bounds
        let oddSize = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: CGSize(width: 1441.2, height: 1333.1))
        #expect(oddSize.width == 1442 && oddSize.height == 1334)

        // Out-of-bounds clamping
        let tiny = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: CGSize(width: 300, height: 400))
        #expect(tiny.width == 1024 && tiny.height == 960)

        let huge = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: CGSize(width: 4000, height: 3000))
        #expect(huge.width == 2560 && huge.height == 1920)

        // Portrait phone (390x844, preferredBaseWidth 520): keeps width >= 1440 & height >= 1280
        let phonePref = VirtualDisplayLayoutPolicy.preferredVirtualDisplaySize(
            canvasWidthPt: 390,
            canvasHeightPt: 844,
            preferredBaseWidth: 520,
            deviceKind: "phone"
        )
        let phoneResolved = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: phonePref)
        #expect(phoneResolved.width >= 1440 && phoneResolved.height >= 1280)

        // Portrait phone with unbumped preferredBaseWidth 430 aligns to the 520/560pt virtual display height tier
        let bumpedPhonePref = VirtualDisplayLayoutPolicy.preferredVirtualDisplaySize(
            canvasWidthPt: 390,
            canvasHeightPt: 844,
            preferredBaseWidth: 430,
            deviceKind: "phone"
        )
        let bumpedPhoneResolved = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: bumpedPhonePref)
        #expect(bumpedPhoneResolved.width >= 1440 && bumpedPhoneResolved.height >= 1280 && bumpedPhoneResolved.height < 1920)

        // Tall portrait iPad (834x1366, preferredBaseWidth 720): height scales >= 1430
        let ipadPref = VirtualDisplayLayoutPolicy.preferredVirtualDisplaySize(
            canvasWidthPt: 834,
            canvasHeightPt: 1366,
            preferredBaseWidth: 720,
            deviceKind: "tablet"
        )
        let ipadResolved = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: ipadPref)
        #expect(ipadResolved.width >= 1440 && ipadResolved.height >= 1430)

        // Landscape wide desktop (2560x1440): yields (2560, 1504)
        let landscapePref = VirtualDisplayLayoutPolicy.preferredVirtualDisplaySize(
            canvasWidthPt: 2560,
            canvasHeightPt: 1440,
            preferredBaseWidth: 0,
            deviceKind: "tablet"
        )
        let landscapeResolved = VirtualDisplayLayoutPolicy.resolveLogicalSize(forPreferredSize: landscapePref)
        #expect(landscapeResolved.width == 2560 && landscapeResolved.height == 1504)
    }

    @Test("Physical display restore geometry preserves edge-snapped/full-width windows and clamps oversized frames")
    func physicalDisplayRestoreGeometry() {
        let laptopVisible = CGRect(x: 0, y: 38, width: 1470, height: 918)

        // Full-width / edge-snapped window (real log case: Antigravity) restores to exact (0, 52)
        let exact = PhysicalDisplayRestoreGeometry.resolveTarget(
            originalFrame: CGRect(x: 0, y: 52, width: 1470, height: 859),
            targetSize: CGSize(width: 1470, height: 859),
            physicalVisibleFrames: [laptopVisible],
            fallbackVisibleFrame: laptopVisible
        )
        #expect(exact.origin == CGPoint(x: 0, y: 52))
        #expect(exact.size == CGSize(width: 1470, height: 859))

        // Window slightly overlapping menu bar (real log case: Codex y=34) clamps cleanly to visible.minY=38
        let topClamped = PhysicalDisplayRestoreGeometry.resolveTarget(
            originalFrame: CGRect(x: 20, y: 34, width: 1450, height: 843),
            targetSize: CGSize(width: 1450, height: 843),
            physicalVisibleFrames: [laptopVisible],
            fallbackVisibleFrame: laptopVisible
        )
        #expect(topClamped.origin == CGPoint(x: 20, y: 38))
        #expect(topClamped.size == CGSize(width: 1450, height: 843))

        // Oversized window from unplugged external monitor clamps cleanly onto laptop visibleFrame
        let fromUnplugged = PhysicalDisplayRestoreGeometry.resolveTarget(
            originalFrame: CGRect(x: 1800, y: 40, width: 2560, height: 1400),
            targetSize: CGSize(width: 2560, height: 1400),
            physicalVisibleFrames: [laptopVisible],
            fallbackVisibleFrame: laptopVisible
        )
        #expect(fromUnplugged.origin == CGPoint(x: 0, y: 38))
        #expect(fromUnplugged.size == CGSize(width: 1470, height: 918))

        // Secondary attached monitor preserves window on its original display
        let secondaryVisible = CGRect(x: 1470, y: 25, width: 1920, height: 1055)
        let onSecondary = PhysicalDisplayRestoreGeometry.resolveTarget(
            originalFrame: CGRect(x: 1600, y: 100, width: 1200, height: 800),
            targetSize: CGSize(width: 1200, height: 800),
            physicalVisibleFrames: [laptopVisible, secondaryVisible],
            fallbackVisibleFrame: laptopVisible
        )
        #expect(onSecondary.origin == CGPoint(x: 1600, y: 100))
        #expect(onSecondary.size == CGSize(width: 1200, height: 800))

        // Oversized virtual-display window (520x993 > laptop visible height 918) triggers pre-move shrink
        #expect(PhysicalDisplayRestoreGeometry.needsPreMoveShrink(
            currentSize: CGSize(width: 520, height: 993),
            targetSize: CGSize(width: 1470, height: 859),
            destinationVisibleFrame: laptopVisible
        ))
        #expect(!PhysicalDisplayRestoreGeometry.needsPreMoveShrink(
            currentSize: CGSize(width: 800, height: 600),
            targetSize: CGSize(width: 800, height: 600),
            destinationVisibleFrame: laptopVisible
        ))

        // Cocoa bottom-left visibleFrame converts to CoreGraphics top-left coordinates
        let cgPrimary = PhysicalDisplayRestoreGeometry.cocoaVisibleFrameToCG(
            CGRect(x: 0, y: 0, width: 1470, height: 918),
            primaryScreenHeight: 956
        )
        #expect(cgPrimary == laptopVisible)
    }
}
