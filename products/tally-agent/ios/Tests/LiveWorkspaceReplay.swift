import Foundation

@main
enum LiveWorkspaceReplay {
    static func main() throws {
        let studioURL = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("phone-studio.json")
        struct LayoutCases: Decodable {
            struct Case: Decodable { let report: LayoutReport; let newer, matchesMax: Bool }
            let snapshot: DingPinPinsSnapshotExt
            let previous: LayoutReport
            let reports: [Case]
        }
        let cases = try JSONDecoder().decode(LayoutCases.self, from: Data(contentsOf:
            studioURL.deletingLastPathComponent().appendingPathComponent("window-layout-cases.json")))
        precondition(cases.snapshot.windowLayout?.supportsMaximize == true)
        for item in cases.reports {
            precondition(item.report.isNewer(than: cases.previous) == item.newer)
            precondition(item.report.matches(.maximize) == item.matchesMax)
        }
        struct Frame: Decodable {
            let host, pin, bot: String
            let window: UInt32
            let control, unread: Bool
            let remaining: [String]
        }
        let path = studioURL.deletingLastPathComponent().appendingPathComponent("workspace-read.json")
        let visit = WorkspaceRead(host: "mac", pin: "A", window: 11, bot: nil, event: "A2")
        for frame in try JSONDecoder().decode([Frame].self, from: Data(contentsOf: path)) {
            let read = visit.matches(host: frame.host, pin: frame.pin, window: frame.window, control: frame.control,
                                     unread: frame.unread, bot: frame.bot.isEmpty ? nil : frame.bot)
            let events = ["A1", "A2", "B1", "A3"]
            precondition(events.filter { !read || $0 != visit.event } == frame.remaining)
        }
        let frozen = (1...121).map(String.init)
        let batches = WorkspaceRead.batches(frozen + ["", "1"])
        precondition(batches.map(\.count) == [120, 1] && batches.flatMap { $0 } == frozen)
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let snapshot = try JSONDecoder().decode(DingPinPinsSnapshotExt.self, from: data)
        let tasks = snapshot.follows ?? []
        precondition(tasks.first?.canRequest == true && tasks.last?.canRequest == nil)
        precondition(snapshot.pins.isEmpty && tasks.filter { $0.matches("微信") }.count == 2)
        precondition(Set(tasks.map(\.id)).count == 2 && tasks.filter { $0.matches("客户") }.first?.paused == true)
        var legacySnapshot = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        legacySnapshot.removeValue(forKey: "follows")
        let oldSnapshot = try JSONDecoder().decode(DingPinPinsSnapshotExt.self, from: JSONSerialization.data(withJSONObject: legacySnapshot))
        precondition(oldSnapshot.follows == nil)
        guard let state = snapshot.watchRules["review"], let live = state.live else { fatalError("No live workspace") }
        precondition(!state.aiVisionEnabled && live.agent && live.shared)
        precondition(live.trigger == "点名时接话" && live.prompt.contains(live.name))
        precondition(live.materials.filter { !live.excluded.contains($0.key) } == ["a": "发布计划"])
        precondition(!live.suggestion.isEmpty && !live.notes.isEmpty && live.skills == ["项目评审"])
        guard let bot = live.bot else { fatalError("Missing shared assistant") }
        precondition(bot.paused && bot.canResume == false && !bot.canAsk && bot.profiles.isEmpty && UUID(uuidString: bot.id) != nil)
        precondition(bot.result.contains("示例任务"))
        var oldLive = try JSONSerialization.jsonObject(with: JSONEncoder().encode(live)) as! [String: Any]
        precondition(bot.pending.map(\.summary) == ["等待确认", "构建失败"])
        oldLive.removeValue(forKey: "bot")
        let plain = try JSONDecoder().decode(LiveWorkspaceState.self, from: JSONSerialization.data(withJSONObject: oldLive))
        precondition(plain.bot == nil && plain.notes == live.notes)
        let sample = #"{"id":"review","appName":"Editor","bundleID":"app.test","profile":"","profileLabel":"","stateLabel":"","title":"C","unreadAlertCount":2}"#
        let pin = try JSONDecoder().decode(CompanionPinSummary.self, from: Data(sample.utf8))
        var test = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        test["timelineItems"] = [["id": bot.pending[0].id, "unread": false, "kind": "rule", "timeText": "", "headline": "", "summary": "", "severity": "info"] as [String: Any]]
        let read = try JSONDecoder().decode(DingPinWatchRuleState.self, from: JSONSerialization.data(withJSONObject: test))
        let waiting = InboxRow.unread([pin], rules: [pin.id: read])
        precondition(waiting.compactMap { $0.entry?.id } == bot.pending.reversed().map(\.id))
        test.removeValue(forKey: "live")
        test["timelineItems"] = [1, 2, 3].map { i -> [String: Any] in
            ["id": "r\(i)", "unread": i != 2, "timestampMs": i, "kind": "rule", "timeText": "", "headline": "", "summary": "", "severity": "info"]
        }
        let rules = try JSONDecoder().decode(DingPinWatchRuleState.self, from: JSONSerialization.data(withJSONObject: test))
        precondition(InboxRow.unread([pin], rules: [pin.id: rules]).compactMap { $0.entry?.id } == ["r3", "r1"])
        precondition(InboxRow.unread([pin], rules: [:]).map { $0.id } == ["review:legacy"])
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        old.removeValue(forKey: "live")
        let legacy = try JSONDecoder().decode(DingPinWatchRuleState.self, from: JSONSerialization.data(withJSONObject: old))
        precondition(legacy.live == nil && legacy.keyword == state.keyword)

        precondition(StreamQualityPreset.stable.modeCode == 6)
        precondition(StreamQualityPreset.stable.maxFPS == 30)
        precondition(StreamQualityPreset.stable.maxLongEdge == 1920)
        precondition(StreamQualityPreset.stable.preferHEVC)
        let stable = StreamQualityPreset.stable
        var link = LinkQualityState()
        let baseline = ResolvedStreamQuality(maxLongEdge: 1920, maxFPS: 30, maxBitrateKbps: 4500, preferHEVC: true)
        let clarityLan = ResolvedStreamQuality(maxLongEdge: 2560, maxFPS: 60, maxBitrateKbps: 16000, preferHEVC: false)
        let directBoosted = ResolvedStreamQuality(maxLongEdge: 1920, maxFPS: 60, maxBitrateKbps: 7500, preferHEVC: false)
        let boostedHighRefreshLan = ResolvedStreamQuality(maxLongEdge: 2560, maxFPS: 120, maxBitrateKbps: 22000, preferHEVC: false)
        let boostedHighRefreshP2P = ResolvedStreamQuality(maxLongEdge: 1920, maxFPS: 90, maxBitrateKbps: 7500, preferHEVC: false)
        let relayStable = ResolvedStreamQuality(maxLongEdge: 1920, maxFPS: 60, maxBitrateKbps: 5500, preferHEVC: true)
        precondition(stable.resolve(for: link) == baseline)
        for rtt in [8, 58, 65, 320] {
            link = LinkQualityState(linkMode: "lan", rttMs: UInt32(rtt), previous: link)
            precondition(stable.resolve(for: link) == clarityLan)
        }
        precondition(StreamQualityPreset.high.resolve(for: link).maxBitrateKbps == 16000)
        precondition(StreamQualityPreset.locked.resolve(for: link) == ResolvedStreamQuality(maxLongEdge: 2560, maxFPS: 60, maxBitrateKbps: 16000, preferHEVC: false))
        link = LinkQualityState(linkMode: "lan", rttMs: 4)
        precondition(stable.resolve(for: link, highRefreshEnabled: true) == boostedHighRefreshLan)
        precondition(StreamQualityPreset.auto.resolve(for: link) == ResolvedStreamQuality(maxLongEdge: 0, maxFPS: 60, maxBitrateKbps: 0, preferHEVC: false))
        for mode in ["wan_direct", "tailscale"] {
            link = LinkQualityState(linkMode: mode, rttMs: 12)
            precondition(stable.resolve(for: link) == directBoosted)
            precondition(stable.resolve(for: link, highRefreshEnabled: true) == boostedHighRefreshP2P)
        }
        for rtt in [30, 75, 160] {
            link = LinkQualityState(linkMode: "wan_relay", rttMs: UInt32(rtt))
            precondition(stable.resolve(for: link) == relayStable)
        }
        link = LinkQualityState()
        precondition(stable.resolve(for: link) == baseline)

        // Verify 4-step connection progress & relay_requires_pro wire parser
        var progress = ConnectionProgressState(targetLabel: "Studio Mac")
        progress = progress.applyingProgressLine("progress|stage=resolve|state=ok")
        progress = progress.applyingProgressLine("progress|stage=lan|state=skipped")
        progress = progress.applyingProgressLine("progress|stage=p2p|state=failed|local_nat=symmetric|remote_nat=cone")
        progress = progress.applyingProgressLine("progress|stage=relay|state=requires_pro|local_nat=symmetric|remote_nat=cone")
        precondition(progress.resolve == .success && progress.lan == .skipped && progress.p2p == .failed && progress.relay == .requiresPro)
        let proPrompt = RelayProPromptState.parse(fromFailureReason: "relay_requires_pro|local_nat=symmetric|remote_nat=cone", deviceID: "d1", targetLabel: "Studio Mac")
        precondition(proPrompt?.localNat == "symmetric" && proPrompt?.remoteNat == "cone")
        // Verify Pro guard and host_offline classification
        precondition(ConnectionFailurePolicy.classifyCloudError(httpCode: 409, responseBody: "{\"code\":\"host_offline\"}", matchedHostOnline: true, isRelayLease: false) == .hostOffline)
        precondition(ConnectionFailurePolicy.classifyCloudError(httpCode: 404, responseBody: "{\"detail\":{\"error\":\"missing\"}}", matchedHostOnline: false, isRelayLease: false) == .hostOffline)
        precondition(ConnectionFailurePolicy.classifyCloudError(httpCode: 403, responseBody: "{\"code\":\"host_quota_exceeded\"}", matchedHostOnline: true, isRelayLease: false) == .hostFrozen)
        precondition(ConnectionFailurePolicy.classifyCloudError(httpCode: 503, responseBody: "{\"code\":\"relay_busy\"}", matchedHostOnline: true, isRelayLease: true) == .relayLeaseFailed)
        precondition(ConnectionFailurePolicy.classifyCloudError(httpCode: 500, responseBody: "{\"code\":\"internal\"}", matchedHostOnline: true, isRelayLease: false) == .sessionFailed)
        let proReason = "relay_requires_pro|local_nat=cone|remote_nat=cone"
        if case .showProUpgrade? = ConnectionFailurePolicy.resolveRelayRequiresPro(rawReason: proReason, isAlreadyPro: false, cloudFailure: .none, probeOnline: true, deviceID: "d1", targetLabel: "Studio Mac") {
        } else {
            preconditionFailure("Expected Free online user to see Pro upgrade")
        }
        precondition(ConnectionFailurePolicy.resolveRelayRequiresPro(rawReason: proReason, isAlreadyPro: false, cloudFailure: .hostOffline, probeOnline: false, deviceID: "d1", targetLabel: "Studio Mac") == .showError(reasonKey: "conn.error_host_offline", markHostOffline: true))
        precondition(ConnectionFailurePolicy.resolveRelayRequiresPro(rawReason: proReason, isAlreadyPro: true, cloudFailure: .hostOffline, probeOnline: true, deviceID: "d1", targetLabel: "Studio Mac") == .showError(reasonKey: "conn.error_host_offline", markHostOffline: true))
        precondition(ConnectionFailurePolicy.resolveRelayRequiresPro(rawReason: proReason, isAlreadyPro: true, cloudFailure: .none, probeOnline: false, deviceID: "d1", targetLabel: "Studio Mac") == .showError(reasonKey: "conn.error_host_offline", markHostOffline: true))
        precondition(ConnectionFailurePolicy.resolveRelayRequiresPro(rawReason: proReason, isAlreadyPro: true, cloudFailure: .relayLeaseFailed, probeOnline: true, deviceID: "d1", targetLabel: "Studio Mac") == .showError(reasonKey: "conn.error_pro_relay_unavailable", markHostOffline: false))
        let proProgress = ConnectionProgressState(targetLabel: "Studio Mac").applyingProgressLine("progress|stage=relay|state=requires_pro|local_nat=cone|remote_nat=cone", isAlreadyPro: true)
        precondition(proProgress.relay == .failed)
        precondition(ConnectionFailurePolicy.classifyConnectionFailureKey(rawReason: "host_offline") == "conn.error_host_offline")
        precondition(ConnectionFailurePolicy.classifyConnectionFailureKey(rawReason: "设备代码不存在或访问密码错误", cloudFailure: .hostOffline, hasSavedPin: false) == "conn.error_host_offline")
        precondition(ConnectionFailurePolicy.classifyConnectionFailureKey(rawReason: "invalid pin", cloudFailure: .hostOffline, hasSavedPin: true) == "home.error_bad_code_or_pin")
        precondition(FullDesktopViewMode(rawValue: "auto_landscape") == .autoLandscape)
        precondition(FullDesktopViewMode(rawValue: "portrait_focus") == .portraitFocus)

        let legacyBot = BotLive(
            id: "bot-replay",
            name: "Antigravity",
            status: "running",
            focus: "",
            result: [
                "11:18:17 · Tally License Service Dep...",
                "[Antigravity (反重力)] config 已完成本轮任务 · 部署检查通过",
                "11:44:51 · Tally License Service Dep...",
                "[Antigravity (反重力)] config 已完成本轮任务 · 主流 Agent 覆盖面拉满",
                "11:46:49 · Tally License Service Dep...",
                "[Antigravity (反重力)] config 已完成本轮任务 · 主流 Agent 覆盖面拉满"
            ].joined(separator: "\n"),
            paused: false,
            canAsk: true,
            notes: "等待发布"
        )
        let formattedDetail = PinDetailTimelineFormatter.build(
            pinAppName: "Antigravity",
            pinTitle: "Tally License Service Deployment",
            timelineItems: [],
            bot: legacyBot
        )
        precondition(formattedDetail.summaryNote == "等待发布")
        precondition(formattedDetail.entries.count == 2)
        precondition(formattedDetail.entries[0].repeatCount == 2)
        precondition(formattedDetail.entries[0].statusTag == "已完成")
        precondition(formattedDetail.entries[0].statusTone == .success)
        precondition(!formattedDetail.entries[0].cleanedMarkdown.contains("[Antigravity (反重力)]"))
        print("iOS: live and legacy workspace snapshots passed")
    }
}
