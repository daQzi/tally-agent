import DingPinCore
import Foundation
import Testing

@Suite("Left Sidebar App Grouping")
struct BotConversationGroupingTests {
    @Test("PersistedAppState defaults botSidebarGroupMode to .byApp and decodes legacy JSON safely")
    func defaultsAndBackwardCompatibility() throws {
        #expect(PersistedAppState().botSidebarGroupMode == .byApp)
        let legacy = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(legacy.botSidebarGroupMode == .byApp)
    }

    @Test("Groups artifacts by App, isolates standalone Tally chats, sorts unread/active first, and trims redundant prefix")
    func appGroupingAndSorting() {
        let now = Date()
        var wechat1 = BotArtifact(title: "消息提醒", app: "微信")
        wechat1.events = [ObservationEvent(source: "微信", text: "新消息", at: now.addingTimeInterval(-10), handled: false)]

        let wechat2 = BotArtifact(title: "客户群", app: "微信")
        let codex = BotArtifact(title: "编译", app: "Codex")
        let tallyChat = BotArtifact(title: "随便聊聊", app: "Tally")

        let groups = BotConversationGrouping.groupByApp(
            [tallyChat, codex, wechat2, wechat1],
            activeRunIDs: [codex.id]
        )

        #expect(groups.count == 3)
        // 1. WeChat has 1 unread -> first
        #expect(groups[0].displayName == "微信")
        #expect(groups[0].unreadCount == 1)
        #expect(groups[0].items.map(\.id) == [wechat1.id, wechat2.id])
        // 2. Codex has active run -> second
        #expect(groups[1].displayName == "Codex")
        #expect(groups[1].activeRunCount == 1)
        // 3. Standalone Tally chat -> last
        #expect(groups[2].isStandalone)
        #expect(groups[2].displayName == "独立对话")

        // Prefix stripping inside App group
        #expect(BotConversationGrouping.rowTitle(for: wechat1, insideAppGroup: true) == "消息提醒")
        #expect(BotConversationGrouping.rowTitle(for: wechat1, insideAppGroup: false) == "微信 · 消息提醒")
        #expect(BotConversationGrouping.rowTitle(for: tallyChat, insideAppGroup: true) == "随便聊聊")
    }
}
