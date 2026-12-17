import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Companion Mobile Remote Control, Geometry Fence, Network Inspector & Safety Challenge")
struct CompanionDemoTests {
    @Test("Projects Web top-left normalized points into CG screen coordinates with crop and multi-monitor offsets")
    func normalizedTopLeftProjection() {
        let frame = CGRect(x: -1440, y: 120, width: 1000, height: 800)

        let fullCenter = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: 0.5,
            ny: 0.25,
            sourceFrameCG: frame,
            normalizedCrop: .full
        )
        #expect(abs(fullCenter.x - (-940)) < 0.001)
        #expect(abs(fullCenter.y - 320) < 0.001)

        let crop = NormalizedRect(x: 0.2, y: 0.5, width: 0.5, height: 0.4)
        let croppedPt = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: 0.5,
            ny: 0.5,
            sourceFrameCG: frame,
            normalizedCrop: crop
        )
        // x = -1440 + (0.2 + 0.25) * 1000 = -990; y = 120 + (0.5 + 0.2) * 800 = 680
        #expect(abs(croppedPt.x - (-990)) < 0.001)
        #expect(abs(croppedPt.y - 680) < 0.001)

        let clampedPt = PinInteractionGeometry.normalizedTopLeftPointToSourceCGPoint(
            nx: -2.0,
            ny: 5.0,
            sourceFrameCG: frame,
            normalizedCrop: .full
        )
        #expect(abs(clampedPt.x - (-1440)) < 0.001)
        #expect(abs(clampedPt.y - 920) < 0.001)
    }

    @Test("Enforces strict window fence inset boundaries")
    func windowFenceCheck() {
        let frame = CGRect(x: 100, y: 100, width: 430, height: 820)
        #expect(PinInteractionGeometry.isPointWithinWindowFence(CGPoint(x: 300, y: 500), windowFrameCG: frame))
        #expect(!PinInteractionGeometry.isPointWithinWindowFence(CGPoint(x: 100.2, y: 500), windowFrameCG: frame))
        #expect(!PinInteractionGeometry.isPointWithinWindowFence(CGPoint(x: 600, y: 500), windowFrameCG: frame))
    }

    @Test("Prioritizes Tailscale IPs, skips Fake-IP proxy ranges, and sorts LAN en* interfaces")
    func networkAddressDiscoveryAndTailnetGuard() {
        #expect(CompanionNetworkInspector.isTailscaleIPv4("100.64.0.1"))
        #expect(CompanionNetworkInspector.isTailscaleIPv4("100.127.255.254"))
        #expect(!CompanionNetworkInspector.isTailscaleIPv4("192.168.1.20"))

        #expect(CompanionNetworkInspector.isFakeProxyIPv4("198.18.0.1"))
        #expect(CompanionNetworkInspector.isFakeProxyIPv4("198.19.255.254"))
        #expect(!CompanionNetworkInspector.isFakeProxyIPv4("198.20.0.1"))

        let selected = CompanionNetworkInspector.selectBestAddresses(from: [
            ("lo0", "127.0.0.1"),
            ("utun9", "198.18.0.1"),
            ("utun5", "10.8.0.11"),
            ("en4", "10.0.0.88"),
            ("en0", "192.168.1.42"),
            ("utun4", "100.88.14.9"),
            ("bridge0", "169.254.12.3")
        ])

        #expect(selected.count == 3)
        #expect(selected[0].kind == .tailscale)
        #expect(selected[0].ip == "100.88.14.9")
        #expect(selected[1].ip == "192.168.1.42")
        #expect(selected[2].ip == "10.0.0.88")
        #expect(!selected.contains { $0.ip == "10.8.0.11" })

        #expect(CompanionNetworkInspector.isTailnetOrLoopback(remoteHost: "::ffff:100.90.1.2"))
        #expect(CompanionNetworkInspector.isTailnetOrLoopback(remoteHost: "::1"))
        #expect(!CompanionNetworkInspector.isTailnetOrLoopback(remoteHost: "::ffff:192.168.1.15"))
    }

    @Test("Safety challenge tokens expire, enforce pin+command binding, and resist replay")
    func safetyChallengeStoreLifecycle() {
        var store = CompanionSafetyChallengeStore(ttlSeconds: 15.0)
        let pinA = UUID()
        let pinB = UUID()

        let challenge = store.issue(
            pinID: pinA,
            commandText: "rm -rf build/",
            reasonSummary: "destructive delete",
            now: 100.0
        )

        // Wrong pin or command fails without consuming
        let wrongPin = store.consume(challengeID: challenge.challengeID, pinID: pinB, commandText: "rm -rf build/", now: 105.0)
        #expect(!wrongPin)
        let wrongCmd = store.consume(challengeID: challenge.challengeID, pinID: pinA, commandText: "ls", now: 105.0)
        #expect(!wrongCmd)

        // Valid consume succeeds once, then replay fails
        let firstConsume = store.consume(challengeID: challenge.challengeID, pinID: pinA, commandText: "rm -rf build/", now: 110.0)
        #expect(firstConsume)
        let replayConsume = store.consume(challengeID: challenge.challengeID, pinID: pinA, commandText: "rm -rf build/", now: 111.0)
        #expect(!replayConsume)

        // Expired token fails
        let expired = store.issue(pinID: pinA, commandText: "git reset --hard", reasonSummary: "reset", now: 200.0)
        let expiredConsume = store.consume(challengeID: expired.challengeID, pinID: pinA, commandText: "git reset --hard", now: 216.0)
        #expect(!expiredConsume)
    }

    @Test("Rate limiter enforces burst and refills over time")
    func rateLimiterBurstAndRefill() {
        var limiter = CompanionRateLimiter(perSecond: 2.0, burst: 3.0)
        let b1 = limiter.allow(key: "10.0.0.2", now: 10.0)
        let b2 = limiter.allow(key: "10.0.0.2", now: 10.0)
        let b3 = limiter.allow(key: "10.0.0.2", now: 10.0)
        let b4 = limiter.allow(key: "10.0.0.2", now: 10.0)
        let b5 = limiter.allow(key: "10.0.0.2", now: 10.6)
        #expect(b1)
        #expect(b2)
        #expect(b3)
        #expect(!b4)
        #expect(b5)
    }

    @Test("Adapts quick action presets per application profile and compares tokens securely")
    func perAppPresetsAndTokenCheck() {
        let terminalPresets = CompanionQuickPreset.adaptedPresets(for: .terminal)
        #expect(terminalPresets.contains(where: { $0.id == "yes" && $0.payload == "approveYes" }))
        #expect(terminalPresets.contains(where: { $0.id == "ctrlc" }))

        let chatPresets = CompanionQuickPreset.adaptedPresets(for: .chat)
        #expect(chatPresets.contains(where: { $0.kind == .sendText }))

        let browserPresets = CompanionQuickPreset.adaptedPresets(for: .browser)
        #expect(browserPresets.contains(where: { $0.kind == .browserRefresh }))

        let tok = CompanionSecurityToken.generateHexToken(byteCount: 16)
        #expect(tok.count == 32)
        #expect(CompanionSecurityToken.constantTimeEqual(tok, tok))
        #expect(!CompanionSecurityToken.constantTimeEqual(tok, tok + "0"))
    }

    @Test("Encodes and decodes CompanionDragRequest and RemoteSpecialKey.cmdA cleanly")
    func dragRequestAndSpecialKeyRoundTrip() throws {
        let drag = CompanionDragRequest(fromNx: 0.15, fromNy: 0.25, toNx: 0.85, toNy: 0.75)
        let encoded = try JSONEncoder().encode(drag)
        let decoded = try JSONDecoder().decode(CompanionDragRequest.self, from: encoded)
        #expect(decoded == drag)
        #expect(RemoteSpecialKey.allCases.contains(.cmdA))
    }

    @Test("RFC 6455 WebSocket handshake, masked client frames, partial/coalesced slicing & server binary encode")
    func webSocketHandshakeAndFrameCodec() throws {
        // RFC 6455 official test vector
        let accept = WebSocketHandshake.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
        #expect(accept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

        func buildMaskedClientFrame(opcode: UInt8, payload: Data, mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]) -> Data {
            var frame = Data([0x80 | opcode])
            if payload.count < 126 {
                frame.append(0x80 | UInt8(payload.count))
            } else {
                frame.append(0x80 | 126)
                var lenBE = UInt16(payload.count).bigEndian
                withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
            }
            frame.append(contentsOf: mask)
            for (idx, byte) in payload.enumerated() {
                frame.append(byte ^ mask[idx & 3])
            }
            return frame
        }

        // Partial read + coalesced two frames (short text + 126 extended payload)
        let smallText = Data("{\"type\":\"ack\"}".utf8)
        let largeText = Data(repeating: 0x41, count: 310)
        let coalesced = buildMaskedClientFrame(opcode: WebSocketOpcode.text.rawValue, payload: smallText)
            + buildMaskedClientFrame(opcode: WebSocketOpcode.ping.rawValue, payload: largeText)

        var streamBuffer = Data(coalesced.prefix(5))
        let partialFrames = try WebSocketFrameCodec.decodeFrames(from: &streamBuffer, requireMasked: true)
        #expect(partialFrames.isEmpty)
        #expect(streamBuffer.count == 5)

        streamBuffer.append(coalesced.dropFirst(5))
        let decoded = try WebSocketFrameCodec.decodeFrames(from: &streamBuffer, requireMasked: true)
        #expect(streamBuffer.isEmpty)
        #expect(decoded.count == 2)
        #expect(decoded[0] == WebSocketFrame(fin: true, opcode: .text, payload: smallText))
        #expect(decoded[1] == WebSocketFrame(fin: true, opcode: .ping, payload: largeText))

        // Unmasked client frame rejected when requireMasked == true
        var unmasked = WebSocketFrameCodec.encodeServerFrame(opcode: .text, payload: smallText)
        #expect(throws: WebSocketFrameCodecError.unmaskedClientFrame) {
            _ = try WebSocketFrameCodec.decodeFrames(from: &unmasked, requireMasked: true)
        }

        // Server binary packet round-trip + header length prefix
        let header = CompanionWSFrameHeader(pinId: "abc", width: 430, height: 820, hash: "f1", seq: 7)
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let packet = CompanionWSBinaryFrame.encode(header: header, jpegData: jpegBytes)
        #expect(packet != nil)
        if let packet {
            var encodedWS = WebSocketFrameCodec.encodeServerFrame(opcode: .binary, payload: packet)
            let serverFrames = try WebSocketFrameCodec.decodeFrames(from: &encodedWS, requireMasked: false)
            #expect(serverFrames.count == 1)
            #expect(serverFrames[0].payload == packet)
        }
    }

    @Test("One-time deep-link claim store enforces pin binding, single use, and TTL expiration")
    func oneTimeClaimStoreSecurity() {
        var store = CompanionOneTimeClaimStore(ttlSeconds: 300.0)
        let pinA = UUID()
        let pinB = UUID()

        let code = store.issue(pinID: pinA, now: 1000.0)
        #expect(code.count == 24)

        // Wrong pin fails without destroying claim for real pin
        let mismatched = store.consume(code: code, expectedPinID: pinB, now: 1050.0)
        #expect(mismatched == nil)

        // Valid pin consumes once, replay returns nil
        let consumed = store.consume(code: code, expectedPinID: pinA, now: 1100.0)
        #expect(consumed == pinA)
        let replay = store.consume(code: code, expectedPinID: pinA, now: 1101.0)
        #expect(replay == nil)

        // Expired claim fails
        let staleCode = store.issue(pinID: pinA, now: 2000.0)
        let expiredResult = store.consume(code: staleCode, expectedPinID: pinA, now: 2305.0)
        #expect(expiredResult == nil)
    }

    @Test("Single-app shortcut fence blocks switcher chords while full-desktop display mode allows them")
    func remoteFencePolicySingleAppVsFullDesktop() {
        let cmdOnly = CompanionKeyModifiers(cmd: true)
        let ctrlOnly = CompanionKeyModifiers(ctrl: true)

        // Blocked in single-app mode
        #expect(CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 48, modifiers: cmdOnly, isFullDesktop: false)) // Cmd+Tab
        #expect(CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 49, modifiers: cmdOnly, isFullDesktop: false)) // Cmd+Space
        #expect(CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 4, modifiers: cmdOnly, isFullDesktop: false))  // Cmd+H
        #expect(CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 12, modifiers: cmdOnly, isFullDesktop: false)) // Cmd+Q
        #expect(CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 123, modifiers: ctrlOnly, isFullDesktop: false)) // Ctrl+Left

        // Normal editing chords remain allowed in single-app mode
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 8, modifiers: cmdOnly, isFullDesktop: false))  // Cmd+C
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 9, modifiers: cmdOnly, isFullDesktop: false))  // Cmd+V
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 6, modifiers: cmdOnly, isFullDesktop: false))  // Cmd+Z

        // Full-desktop (.display) allows all system switchers
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 48, modifiers: cmdOnly, isFullDesktop: true))
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 49, modifiers: cmdOnly, isFullDesktop: true))
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 12, modifiers: cmdOnly, isFullDesktop: true))
        #expect(!CompanionRemoteFencePolicy.isBlockedSingleAppShortcut(keyCode: 124, modifiers: ctrlOnly, isFullDesktop: true))
    }

    @Test("Webhook deep links populate provider payloads and legacy WebhookConfig decodes cleanly")
    func webhookDeepLinkPayloadAndLegacyDecode() throws {
        // Legacy JSON missing companionDeepLinkMode decodes safely to .pinOnly
        let legacyJSON = #"{"provider":"bark","endpointURL":"https://api.day.app/testkey","telegramChatID":"","shortcutsName":""}"#
        let decodedLegacy = try JSONDecoder().decode(WebhookConfig.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.provider == .bark)
        #expect(decodedLegacy.companionDeepLinkMode == .pinOnly)

        let pinID = UUID()
        let alert = WatchAlertEvent(
            pinID: pinID,
            pinTitle: "Cursor",
            ruleKind: .awaitingConfirmation,
            severity: .warning,
            headline: "需要权限确认",
            ocrExcerpt: "Allow tool execution?",
            triggeredAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let remoteURL = "http://100.88.1.2:47920/?pin=\(pinID.uuidString)&claim=abc123"

        // Bark includes "url"
        let barkCfg = WebhookConfig(provider: .bark, endpointURL: "https://api.day.app/key", companionDeepLinkMode: .oneTimeClaim)
        let barkReq = try #require(WebhookPayloadBuilder.buildRequest(config: barkCfg, alert: alert, remoteURL: remoteURL))
        let barkObj = try #require(JSONSerialization.jsonObject(with: barkReq.body) as? [String: Any])
        #expect(barkObj["url"] as? String == remoteURL)

        // Feishu, WeCom & Telegram embed link in JSON content
        let feishuCfg = WebhookConfig(provider: .feishu, endpointURL: "https://open.feishu.cn/open-apis/bot/v2/hook/abc")
        let feishuReq = try #require(WebhookPayloadBuilder.buildRequest(config: feishuCfg, alert: alert, remoteURL: remoteURL))
        let feishuObj = try #require(JSONSerialization.jsonObject(with: feishuReq.body) as? [String: Any])
        let feishuContent = try #require(feishuObj["content"] as? [String: Any])
        #expect((feishuContent["text"] as? String)?.contains(remoteURL) == true)

        let wecomCfg = WebhookConfig(provider: .wecom, endpointURL: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=abc")
        let wecomReq = try #require(WebhookPayloadBuilder.buildRequest(config: wecomCfg, alert: alert, remoteURL: remoteURL))
        let wecomObj = try #require(JSONSerialization.jsonObject(with: wecomReq.body) as? [String: Any])
        let wecomMarkdown = try #require(wecomObj["markdown"] as? [String: Any])
        #expect((wecomMarkdown["content"] as? String)?.contains(remoteURL) == true)

        let tgCfg = WebhookConfig(provider: .telegram, endpointURL: "https://api.telegram.org/bot123/sendMessage", telegramChatID: "42")
        let tgReq = try #require(WebhookPayloadBuilder.buildRequest(config: tgCfg, alert: alert, remoteURL: remoteURL))
        let tgObj = try #require(JSONSerialization.jsonObject(with: tgReq.body) as? [String: Any])
        #expect((tgObj["text"] as? String)?.contains(remoteURL) == true)

        // Generic JSON attaches remote_url when present and omits when nil
        let genericCfg = WebhookConfig(provider: .genericJSON, endpointURL: "https://example.com/hook")
        let genWithLink = try #require(WebhookPayloadBuilder.buildRequest(config: genericCfg, alert: alert, remoteURL: remoteURL))
        let genWithObj = try #require(JSONSerialization.jsonObject(with: genWithLink.body) as? [String: Any])
        #expect(genWithObj["remote_url"] as? String == remoteURL)

        let genNoLink = try #require(WebhookPayloadBuilder.buildRequest(config: genericCfg, alert: alert, remoteURL: nil))
        let genNoObj = try #require(JSONSerialization.jsonObject(with: genNoLink.body) as? [String: Any])
        #expect(genNoObj["remote_url"] == nil)
    }

    @Test("GridDockManager preserves top-left anchor when source aspect ratio changes dynamically")
    func resizedFramePreservingTopAnchor() {
        let initial = CGRect(x: 100, y: 400, width: 500, height: 300) // topY = 700
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let narrow = GridDockManager.resizedFramePreservingTopAnchor(
            currentFrame: initial,
            targetAspectRatio: 0.6,
            minSize: CGSize(width: 180, height: 120),
            maxSize: CGSize(width: 1600, height: 1400),
            visibleBounds: visible
        )
        #expect(abs(narrow.minX - 100) < 0.01)
        #expect(abs(narrow.maxY - 700) < 0.01)
        #expect(abs(narrow.width - 180) < 0.01)
        #expect(abs(narrow.height - 300) < 0.01)

        // When width hits minSize=180 for a very tall ratio (0.3), height clamps proportionally cleanly
        let extremeTall = GridDockManager.resizedFramePreservingTopAnchor(
            currentFrame: CGRect(x: 100, y: 500, width: 400, height: 220),
            targetAspectRatio: 0.3,
            minSize: CGSize(width: 180, height: 120),
            maxSize: CGSize(width: 1600, height: 1400),
            visibleBounds: visible
        )
        #expect(abs(extremeTall.maxY - 720) < 0.01)
        #expect(extremeTall.height > 220)
    }

    @Test("Source resize fits the inner canvas even when the screen limits the panel width")
    func resizedCanvasFitsInsideScreen() {
        let visible = CGRect(x: -900, y: 24, width: 900, height: 680)
        let fitted = GridDockManager.resizedFramePreservingTopAnchor(
            currentFrame: CGRect(x: -820, y: 124, width: 750, height: 540),
            targetAspectRatio: 2.5,
            minSize: CGSize(width: 180, height: 120),
            maxSize: CGSize(width: 1600, height: 1400),
            visibleBounds: visible,
            chromePadding: 12
        )
        #expect(visible.contains(fitted))
        #expect(fitted.maxY == 664)
        #expect(abs((fitted.width - 12) / (fitted.height - 12) - 2.5) < 0.01)
    }

    @Test("RemoteMediaFrameHeader 18B Big-Endian framing & streaming decoder slice arbitrary chunks")
    func remoteMediaFramingRoundTrip() throws {
        let sps = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0, 0x1F])
        let idr = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21, 0xFF])
        let pkt1 = RemoteMediaFrameHeader.pack(
            type: .spsPps,
            flags: [.portraitStage],
            seq: 42,
            ptsUs: 1_234_567_890,
            payload: sps
        )
        let pkt2 = RemoteMediaFrameHeader.pack(
            type: .idrKeyframe,
            flags: [.keyframe, .portraitStage],
            seq: 43,
            ptsUs: 1_234_584_556,
            payload: idr
        )
        #expect(pkt1.count == 18 + sps.count)

        let combined = pkt1 + pkt2
        var decoder = RemoteMediaFrameDecoder()
        let partial = try decoder.append(Data(combined.prefix(10)))
        #expect(partial.isEmpty)

        let decoded = try decoder.append(Data(combined.dropFirst(10)))
        #expect(decoded.count == 2)
        #expect(decoded[0].header.type == .spsPps)
        #expect(decoded[0].header.flags == [.portraitStage])
        #expect(decoded[0].header.seq == 42)
        #expect(decoded[0].header.ptsUs == 1_234_567_890)
        #expect(decoded[0].payload == sps)

        #expect(decoded[1].header.type == .idrKeyframe)
        #expect(decoded[1].header.flags == [.keyframe, .portraitStage])
        #expect(decoded[1].header.seq == 43)
        #expect(decoded[1].payload == idr)
    }

    @Test("RemoteControlFrameCodec, RemotePairURI & AppAdaptationHint round-trip cleanly")
    func remoteControlURIAndAdaptationRoundTrip() throws {
        let clientMsg = RemoteControlClientMessage(
            type: "aiSilentAction",
            pinId: UUID().uuidString,
            goal: "点击允许按钮"
        )
        let serverMsg = RemoteControlServerMessage(
            type: "activePinChanged",
            ok: true,
            pinId: clientMsg.pinId,
            width: 860,
            height: 1864,
            bundleId: "com.tencent.xinWeChat",
            appName: "微信",
            recommendedGesturePreset: .content,
            splitPaneRatio: 0.36,
            stageActive: true,
            stageMode: "portrait"
        )

        let wire = try RemoteControlFrameCodec.encodeJSON(clientMsg) + RemoteControlFrameCodec.encodeJSON(serverMsg)
        var decoder = RemoteControlFrameDecoder()
        #expect(try decoder.append(Data(wire.prefix(3))).isEmpty)
        let chunks = try decoder.append(Data(wire.dropFirst(3)))
        #expect(chunks.count == 2)

        let decodedClient = try JSONDecoder().decode(RemoteControlClientMessage.self, from: chunks[0])
        let decodedServer = try JSONDecoder().decode(RemoteControlServerMessage.self, from: chunks[1])
        #expect(decodedClient == clientMsg)
        #expect(decodedServer == serverMsg)

        let uri = RemotePairURI(
            lanHost: "192.168.1.42",
            tailscaleHost: "100.88.14.9",
            tlsPort: 47930,
            webPort: 47920,
            fingerprintSHA256: String(repeating: "ab", count: 32),
            token: "deadbeef1234"
        )
        let parsed = try #require(RemotePairURI.parse(uri.build()))
        #expect(parsed == uri)
        #expect(RemotePairURI.apkDownloadURL(host: "192.168.1.42", httpPort: 47920) == "http://192.168.1.42:47920/download/dingpin-android.apk")

        let wechatHint = RemoteAppAdaptationHint.defaultHint(bundleID: "com.tencent.xinWeChat", appName: "微信")
        #expect(wechatHint.recommendedGesturePreset == .content)
        #expect(wechatHint.splitPaneRatio == 0.34)

        let feishuHint = RemoteAppAdaptationHint.defaultHint(bundleID: "com.bytedance.lark", appName: "飞书")
        #expect(feishuHint.recommendedGesturePreset == .content)
        #expect(feishuHint.splitPaneRatio == 0.36)

        let cursorHint = RemoteAppAdaptationHint.defaultHint(bundleID: "com.todesktop.230313mzl4w4u92", appName: "Cursor")
        #expect(cursorHint.recommendedGesturePreset == .trackpad)

        let figmaHint = RemoteAppAdaptationHint.defaultHint(bundleID: "com.figma.Desktop", appName: "Figma")
        #expect(figmaHint.recommendedGesturePreset == .content)
        #expect(figmaHint.preferredOrientation == "landscape")
    }

    @Test("AppMobileAdaptationEngine v2.0 recommends 2-mode presets, split-pane ratios, auto-stage & clamped stage sizes")
    func appMobileAdaptationEngineRecommendations() {
        let wechat = AppMobileAdaptationEngine.recommend(bundleID: "com.tencent.xinWeChat", appName: "微信")
        #expect(wechat.recommendedGesturePreset == .content)
        #expect(wechat.splitPaneRatio == 0.34)
        #expect(wechat.preferredOrientation == "portrait")
        #expect(!wechat.shouldAutoStage)

        let wecom = AppMobileAdaptationEngine.recommend(bundleID: "com.tencent.WeWorkMac", appName: "企业微信")
        #expect(wecom.recommendedGesturePreset == .content)
        #expect(wecom.splitPaneRatio == 0.34)
        #expect(!wecom.shouldAutoStage)

        let feishu = AppMobileAdaptationEngine.recommend(bundleID: "com.bytedance.lark", appName: "飞书")
        #expect(feishu.recommendedGesturePreset == .content)
        #expect(feishu.splitPaneRatio == 0.36)
        #expect(feishu.preferredOrientation == "portrait")
        #expect(!feishu.shouldAutoStage)

        let qq = AppMobileAdaptationEngine.recommend(bundleID: "com.tencent.qq", appName: "QQ")
        #expect(qq.recommendedGesturePreset == .content)
        #expect(qq.splitPaneRatio == 0.35)
        #expect(!qq.shouldAutoStage)

        let figma = AppMobileAdaptationEngine.recommend(bundleID: "com.figma.Desktop", appName: "Figma")
        #expect(figma.recommendedGesturePreset == .content)
        #expect(figma.preferredOrientation == "landscape")
        #expect(!figma.shouldAutoStage)

        let jianying = AppMobileAdaptationEngine.recommend(bundleID: "com.lemon.lvpro", appName: "JianyingPro")
        #expect(jianying.recommendedGesturePreset == .content)
        #expect(jianying.preferredOrientation == "landscape")
        #expect(!jianying.shouldAutoStage)

        let xcode = AppMobileAdaptationEngine.recommend(bundleID: "com.apple.dt.Xcode", appName: "Xcode")
        #expect(xcode.recommendedGesturePreset == .trackpad)
        #expect(xcode.preferredOrientation == "landscape")
        #expect(!xcode.shouldAutoStage)

        let vscode = AppMobileAdaptationEngine.recommend(bundleID: "com.microsoft.VSCode", appName: "Visual Studio Code")
        #expect(vscode.recommendedGesturePreset == .trackpad)
        #expect(vscode.preferredOrientation == "landscape")

        let terminal = AppMobileAdaptationEngine.recommend(bundleID: "com.googlecode.iterm2", appName: "iTerm2")
        #expect(terminal.recommendedGesturePreset == .content)
        #expect(terminal.preferredOrientation == "portrait")
        #expect(terminal.shouldAutoStage)

        let browser = AppMobileAdaptationEngine.recommend(bundleID: "com.google.Chrome", appName: "Google Chrome")
        #expect(browser.recommendedGesturePreset == .content)
        #expect(browser.preferredOrientation == "portrait")
        #expect(browser.shouldAutoStage)

        let fullDesktop = AppMobileAdaptationEngine.recommend(
            bundleID: "com.tencent.xinWeChat",
            appName: "微信",
            sourceKind: .display
        )
        #expect(!fullDesktop.shouldAutoStage)
        #expect(fullDesktop.recommendedGesturePreset == .trackpad)
        #expect(fullDesktop.preferredOrientation == "landscape")

        let portraitClampedSmall = AppMobileAdaptationEngine.recommendedLogicalStageSize(
            orientation: "portrait",
            viewportWidth: 320,
            viewportHeight: 500
        )
        #expect(portraitClampedSmall.width == 390)
        #expect(portraitClampedSmall.height == 680)

        let landscapeClamped = AppMobileAdaptationEngine.recommendedLogicalStageSize(
            orientation: "landscape",
            viewportWidth: 1000,
            viewportHeight: 200
        )
        #expect(landscapeClamped.width == 1180)
        #expect(landscapeClamped.height == 549)
    }

    @Test("RemoteRunningAppFilter excludes system noise apps and keeps real user apps")
    func runningAppSystemNoiseFiltering() {
        #expect(RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.apple.wallpaper.agent", appName: "墙纸"))
        #expect(RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.apple.dock", appName: "程序坞"))
        #expect(RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.apple.WindowManager", appName: "WindowManager"))
        #expect(RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "app.tally.desktop", appName: "Tally"))
        #expect(RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "app.dingpin", appName: "DingPin"))
        #expect(RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.tencent.xinWeChat.WeChatHelper", appName: "微信"))
        #expect(!RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.tencent.WeWorkMac", appName: "企业微信"))
        #expect(!RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.tencent.xinWeChat", appName: "微信"))
        #expect(!RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "dev.zed.Zed", appName: "Zed"))
        #expect(!RemoteRunningAppFilter.isExcludedSystemApp(bundleID: "com.google.Chrome", appName: "Google Chrome"))
    }

    @Test("v2.0 Watch Alert Push, Thumbnails, Running Apps & Listen Session DTOs round-trip cleanly")
    func v2ProtocolModelsRoundTrip() throws {
        let thumb = RemotePinThumbnail(
            pinId: "pin-1",
            imageBase64: "AAAA",
            width: 360,
            height: 240,
            updatedAtMs: 1_733_400_000_000
        )
        let running = RemoteRunningAppItem(
            windowId: 108,
            bundleId: "dev.zed.Zed",
            appName: "Zed",
            windowTitle: "DingPin",
            windowCount: 1,
            iconBase64: "BBBB"
        )
        let alert = RemoteWatchAlertPush(
            alertId: "alert-1",
            pinId: "pin-1",
            appName: "终端",
            bundleId: "com.googlecode.iterm2",
            headline: "构建完成",
            summary: "BUILD SUCCESSFUL in 5s",
            severity: "success",
            timestampMs: 1_733_400_001_000,
            thumbnailBase64: "CCCC"
        )
        let listen = RemoteListenSessionSummary(
            pinId: "pin-1",
            isStandalone: false,
            appName: "Zoom",
            title: "周会",
            isListening: true,
            elapsedClockText: "04:12",
            statusBanner: "实时转写中",
            entries: [
                RemoteListenTranscriptItem(
                    id: "t1",
                    speaker: "对方",
                    text: "确认一下小米 18 的版本发布时间",
                    isFinal: true,
                    elapsedSeconds: 252.0
                )
            ],
            activeWindowPartial: "下周一上午",
            activeMicPartial: nil,
            cards: [
                RemoteListenCardItem(
                    id: "c1",
                    questionSummary: "何时发布版本",
                    markdownAnswer: "建议下周一上午灰度发版",
                    providerLabel: "Qwen",
                    isStreaming: false
                )
            ]
        )

        let msg = RemoteControlServerMessage(
            type: "listenState",
            ok: true,
            thumbnails: [thumb],
            runningApps: [running],
            watchAlert: alert,
            listenSessions: [listen],
            activeListenPinId: "pin-1"
        )

        let data = try JSONEncoder().encode(msg)
        let decoded = try JSONDecoder().decode(RemoteControlServerMessage.self, from: data)
        #expect(decoded == msg)
    }

    @Test("MacPrivacyCurtainPolicy isolates virtual displays, passes synthetic input, and locks only on disconnect timeout")
    func privacyCurtainPolicyGuards() {
        #expect(!MacPrivacyCurtainPolicy.shouldCoverDisplay(
            displayID: 99,
            vendorID: MacPrivacyCurtainPolicy.dingPinVirtualDisplayVendorID,
            excludedVirtualDisplayID: nil
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldCoverDisplay(
            displayID: 100,
            vendorID: MacPrivacyCurtainPolicy.openUUVirtualDisplayVendorID,
            excludedVirtualDisplayID: nil
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldCoverDisplay(
            displayID: 42,
            vendorID: 0x106B,
            excludedVirtualDisplayID: 42
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldCoverDisplay(
            displayID: 0,
            vendorID: 0x106B,
            excludedVirtualDisplayID: nil
        ))
        #expect(MacPrivacyCurtainPolicy.shouldCoverDisplay(
            displayID: 1,
            vendorID: 0x106B,
            excludedVirtualDisplayID: 42
        ))

        #expect(MacPrivacyCurtainPolicy.isEmergencyEscapeChord(
            keyCode: 53,
            hasControl: true,
            hasOption: true,
            hasCommand: true
        ))
        #expect(MacPrivacyCurtainPolicy.isEmergencyEscapeChord(
            keyCode: 53,
            hasControl: true,
            hasOption: true,
            hasCommand: false
        ))
        #expect(!MacPrivacyCurtainPolicy.isEmergencyEscapeChord(
            keyCode: 53,
            hasControl: true,
            hasOption: false,
            hasCommand: true
        ))

        var tripleEsc = PrivacyCurtainTripleEscTracker(windowSeconds: 2.0, requiredPresses: 3)
        let first = tripleEsc.recordEscapePress(at: 10.0)
        #expect(!first.triggered && first.countInWindow == 1)
        let second = tripleEsc.recordEscapePress(at: 10.6)
        #expect(!second.triggered && second.countInWindow == 2)
        let third = tripleEsc.recordEscapePress(at: 11.2)
        #expect(third.triggered && third.countInWindow == 3)

        _ = tripleEsc.recordEscapePress(at: 20.0)
        _ = tripleEsc.recordEscapePress(at: 21.0)
        let expiredWindow = tripleEsc.recordEscapePress(at: 22.5)
        #expect(!expiredWindow.triggered && expiredWindow.countInWindow == 2)
        tripleEsc.reset()
        let afterReset = tripleEsc.recordEscapePress(at: 23.0)
        #expect(!afterReset.triggered && afterReset.countInWindow == 1)

        #expect(MacPrivacyCurtainPolicy.isSyntheticEvent(userData: MacPrivacyCurtainPolicy.syntheticEventTag))
        #expect(!MacPrivacyCurtainPolicy.isSyntheticEvent(userData: 0))

        #expect(MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: true,
            lockOnDisconnect: true,
            reason: .disconnectTimeout
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: true,
            lockOnDisconnect: false,
            reason: .disconnectTimeout
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: true,
            lockOnDisconnect: true,
            reason: .explicitToggleOff
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: true,
            lockOnDisconnect: true,
            reason: .emergencyEscape
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: true,
            lockOnDisconnect: true,
            reason: .companionStopped
        ))
        #expect(!MacPrivacyCurtainPolicy.shouldLockMacOnCurtainDisable(
            wasActive: true,
            lockOnDisconnect: true,
            reason: .appShutdown
        ))
    }

    @Test("FloatingPopoverHeuristic matches native menus and app popovers while ignoring WeChat idle layer-3 placeholders")
    func floatingPopoverHeuristicFiltering() {
        // Native NSMenu at layer >= 100
        #expect(FloatingPopoverHeuristic.isBlockingPopoverWindow(layer: 101, alpha: 1.0, width: 52, height: 26))
        // WeChat permanent idle placeholder at layer 3 (~50x24)
        #expect(!FloatingPopoverHeuristic.isBlockingPopoverWindow(layer: 3, alpha: 1.0, width: 50, height: 24))
        // WeChat emoji picker / sticker hover preview at layer 3
        #expect(FloatingPopoverHeuristic.isBlockingPopoverWindow(layer: 3, alpha: 1.0, width: 280, height: 320))
        // Invisible window or base desktop window
        #expect(!FloatingPopoverHeuristic.isBlockingPopoverWindow(layer: 101, alpha: 0.005, width: 200, height: 200))
        #expect(!FloatingPopoverHeuristic.isBlockingPopoverWindow(layer: 0, alpha: 1.0, width: 400, height: 400))
    }
}
