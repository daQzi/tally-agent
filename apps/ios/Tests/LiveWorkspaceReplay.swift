import Foundation

@main
enum LiveWorkspaceReplay {
    static func main() throws {
        let studioURL = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("phone-studio.json")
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
        let studio = try JSONDecoder().decode(StudioState.self, from: Data(contentsOf: studioURL))
        let suite = "Tally.Replay." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let enrollment = StudioEnrollment(defaults: preferences)
        var first = StudioState(nonce: "first")
        first.fingerprint = studio.fingerprint
        first.status = "untrusted"
        precondition(!enrollment.shouldRequest(first, computer: "mac", canControl: false))
        precondition(enrollment.shouldRequest(first, computer: "mac", canControl: true))
        precondition(!enrollment.shouldRequest(first, computer: "mac", canControl: true))
        var reconnect = studio
        reconnect.status = "untrusted"
        let relaunched = StudioEnrollment(defaults: preferences)
        precondition(!relaunched.shouldRequest(reconnect, computer: "mac", canControl: true))
        precondition(!relaunched.shouldRequest(studio, computer: "pc", canControl: true))
        precondition(!relaunched.shouldRequest(reconnect, computer: "pc", canControl: true)) // revoked
        relaunched.forget("mac")
        precondition(relaunched.shouldRequest(reconnect, computer: "mac", canControl: true))
        let plan = studio.plans[0]
        precondition(!plan.approval.isEmpty && plan.id != plan.approval && plan.action == "raise")
        precondition(studio.windows.first { $0.id == plan.source }?.run == studio.turns.first?.run)
        precondition(studio.windows.first { $0.id == plan.target }?.run == "")
        precondition(studio.skills[studio.recipes[0].skill] != nil && studio.models.contains(studio.recipes[0].model))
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
        let baseline = ResolvedStreamQuality(maxFPS: 30, maxBitrateKbps: 4500)
        let boosted = ResolvedStreamQuality(maxFPS: 60, maxBitrateKbps: 7500)
        precondition(stable.resolve(for: link) == baseline)
        for (rtt, expected) in [(8, boosted), (58, boosted), (65, baseline), (58, baseline)] {
            link = LinkQualityState(linkMode: "lan", rttMs: UInt32(rtt), previous: link)
            precondition(stable.resolve(for: link) == expected)
        }
        for mode in ["wan_relay", "wan_direct", "tailscale", ""] {
            link = LinkQualityState(linkMode: "lan", rttMs: 0, previous: link)
            precondition(stable.resolve(for: link) == boosted)
            precondition(StreamQualityPreset.auto.resolve(for: link) == ResolvedStreamQuality(maxFPS: 60, maxBitrateKbps: 0))
            link = LinkQualityState(linkMode: mode, rttMs: 8, previous: link)
            precondition(stable.resolve(for: link) == baseline)
            precondition(StreamQualityPreset.auto.resolve(for: link).maxFPS == 0)
        }
        let fast = LinkQualityState(linkMode: "lan", rttMs: 8)
        for preset in StreamQualityPreset.allCases where preset != .auto && preset != .stable {
            precondition(preset.resolve(for: link) == preset.resolve(for: fast))
        }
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
