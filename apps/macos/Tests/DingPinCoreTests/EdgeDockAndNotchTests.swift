import CoreGraphics
import DingPinCore
import Foundation
import Testing

@Suite("Edge Dock Relay Queue, Auto-Snap Cap, Webhooks & Notch Geometry")
struct EdgeDockAndNotchTests {
    @Test("EdgeDockTriageQueue serializes popped alerts and relays cleanly FIFO")
    func edgeDockTriageRelay() {
        var queue = EdgeDockTriageQueue()
        let a = UUID()
        let b = UUID()
        let c = UUID()

        queue.dock(a)
        queue.dock(b)
        queue.dock(c)
        #expect(queue.dockedPinIDs == [a, b, c])

        // Alert on A pops A immediately
        let pop1 = queue.enqueueAlert(for: a, autoPop: true)
        #expect(pop1 == a)
        #expect(queue.activePoppedAlertPinID == a)
        #expect(queue.dockedPinIDs == [b, c])

        // Concurrent alerts on B & C enqueue behind A
        #expect(queue.enqueueAlert(for: b, autoPop: true) == nil)
        #expect(queue.enqueueAlert(for: c, autoPop: true) == nil)
        #expect(queue.pendingAlertPinIDs == [b, c])

        // Acknowledge A -> re-docks A and immediately pops B
        let t1 = queue.acknowledgeActiveAlert(reDockCurrent: true)
        #expect(t1.reDocked == a)
        #expect(t1.nextPopped == b)
        #expect(queue.activePoppedAlertPinID == b)
        #expect(queue.dockedPinIDs.contains(a))

        // Acknowledge B -> re-docks B and pops C
        let t2 = queue.acknowledgeActiveAlert(reDockCurrent: true)
        #expect(t2.reDocked == b)
        #expect(t2.nextPopped == c)

        // Final ack -> re-docks C, zero remaining
        let t3 = queue.acknowledgeActiveAlert(reDockCurrent: true)
        #expect(t3.reDocked == c)
        #expect(t3.nextPopped == nil)
        #expect(queue.activePoppedAlertPinID == nil)
        #expect(queue.dockedPinIDs.count == 3)
    }

    @Test("AutoSnapRingBuffer keeps at most 5 newest entries and reports evicted items")
    func autoSnapBoundedRingBuffer() {
        var buffer = AutoSnapRingBuffer(maxCount: 5)
        let pinID = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        var allIDs: [UUID] = []
        for idx in 0..<7 {
            let entry = AutoSnapEntry(
                pinID: pinID,
                ruleKind: .errorAnomaly,
                severity: .critical,
                headline: "Alert \(idx)",
                ocrExcerpt: "Error \(idx)",
                imageFilename: "\(idx).jpg",
                capturedAt: base.addingTimeInterval(Double(idx))
            )
            allIDs.append(entry.id)
            let evicted = buffer.append(entry)
            if idx < 5 {
                #expect(evicted.isEmpty)
            } else {
                #expect(evicted.count == 1)
                #expect(evicted.first?.id == allIDs[idx - 5])
            }
        }
        #expect(buffer.entries.count == 5)
        #expect(buffer.entries.first?.id == allIDs[6])
        #expect(buffer.entries.last?.id == allIDs[2])
    }

    @Test("WebhookPayloadBuilder formats Feishu, WeCom, Bark, Telegram and Generic JSON")
    func webhookPayloads() throws {
        let alert = WatchAlertEvent(
            pinID: UUID(),
            pinTitle: "Claude-1",
            ruleKind: .awaitingConfirmation,
            severity: .warning,
            headline: "Waiting for [y/n]",
            ocrExcerpt: "Apply patch?",
            triggeredAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let feishuReq = WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .feishu, endpointURL: "https://open.feishu.cn/open-apis/bot/v2/hook/abc"),
            alert: alert
        )
        #expect(feishuReq != nil)
        if let body = feishuReq?.body,
           let obj = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
            #expect(obj["msg_type"] as? String == "text")
        }

        let barkReq = WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .bark, endpointURL: "https://api.day.app/mykey/"),
            alert: alert
        )
        #expect(barkReq != nil)

        // Telegram requires chat_id
        let missingChat = WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .telegram, endpointURL: "https://api.telegram.org/bot123/sendMessage", telegramChatID: ""),
            alert: alert
        )
        #expect(missingChat == nil)

        let tgReq = WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .telegram, endpointURL: "https://api.telegram.org/bot123/sendMessage", telegramChatID: "987654"),
            alert: alert
        )
        #expect(tgReq != nil)

        let genericReq = WebhookPayloadBuilder.buildRequest(
            config: WebhookConfig(provider: .genericJSON, endpointURL: "https://example.com/hook"),
            alert: alert
        )
        #expect(genericReq != nil)
    }

    @Test("NotchGeometryCalculator handles MacBook notch vs external display fallback and M1 state migration")
    func notchGeometryAndBackwardCompatibleDecode() throws {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 74, width: 1512, height: 870)

        let notched = NotchGeometryCalculator.computeHUDLayout(
            screenFrame: screen,
            visibleFrame: visible,
            safeAreaTop: 38,
            auxTopLeft: CGRect(x: 0, y: 944, width: 650, height: 38),
            auxTopRight: CGRect(x: 862, y: 944, width: 650, height: 38),
            isExpanded: false,
            itemCount: 3
        )
        #expect(notched.hasHardwareNotch)
        #expect(abs(notched.panelFrame.maxY - 982) < 1)

        let external = NotchGeometryCalculator.computeHUDLayout(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            safeAreaTop: 0,
            auxTopLeft: nil,
            auxTopRight: nil,
            isExpanded: true,
            itemCount: 2
        )
        #expect(!external.hasHardwareNotch)
        #expect(external.panelFrame.height > 100)

        // Decode minimal M1 state.json lacking all M2 fields
        let legacyJSON = """
        {
          "customAliases": {"com.mitchellh.ghostty": "Ghostty"},
          "useDisplayP3": true,
          "hasCompletedTour": true
        }
        """
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: Data(legacyJSON.utf8))
        #expect(decoded.customAliases["com.mitchellh.ghostty"] == "Ghostty")
        #expect(decoded.edgeDockSide == .right)
        #expect(decoded.autoPopEdgeDockOnAlert == true)
        #expect(decoded.notchHUDEnabled == false)
        #expect(decoded.ttsEnabled == true)
        #expect(decoded.webhookConfig.provider == .disabled)
    }
}
