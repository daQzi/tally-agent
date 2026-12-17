import DingPinCore
import SwiftUI

struct WorkbenchSurface: View {
    let palette: PrismPalette
    var sidebar = false
    var body: some View {
        sidebar ? palette.homeSidebar : palette.homeBackground
    }
}

struct BotWorkbenchBar: View {
    let palette: PrismPalette
    let host: AppState
    @Bindable var ui: MainHomeUIState
    var help: () -> Void
    private var center: BotCenter { host.bots }
    private var current: BotArtifact? { center.conversations.first { $0.id == center.selectedID } }
    private var label: String {
        if ui.selectedSection != .bots { return ui.selectedSection.title }
        if center.showInbox { return "提醒" }
        if center.showLibrary { return "我的 Bot" }
        if center.choosingWindows { return "选择窗口" }
        if center.draft != nil { return center.editingRecipe ? "编辑 Bot" : "确认关注" }
        if center.showDetails { return "详情" }
        return current == nil ? "新对话" : "对话"
    }
    var body: some View {
        let back = ui.selectedSection != .bots || center.showInbox || center.choosingWindows || center.showLibrary || center.showDetails || center.draft != nil
        let group = current?.project ?? (current == nil ? center.project : "")
        HStack(spacing: 4) {
            Button {
                if back { center.closePanels(); ui.selectedSection = .bots }
                else if current != nil { center.newConversation(in: group) }
                else { center.project = "" }
            } label: {
                HStack(spacing: 8) {
                    if back { Image(systemName: "chevron.left") }
                    Text(back || group.isEmpty ? "工作台" : group).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2).opacity(0.6)
                    Text(label).fontWeight(.medium).fixedSize()
                }.padding(.horizontal, 10).frame(minHeight: 38).contentShape(Rectangle())
            }.help(back ? "返回对话" : "新建对话")
            Spacer(minLength: 6)
            Button { center.showReminders() } label: {
                HStack(spacing: 7) {
                    Circle().fill(center.pendingCount + center.activeCount > 0 ? BrushedReelTokens.light.signal : palette.homeMuted).frame(width: 8, height: 8)
                    Text(center.readout == "Tally" ? "暂无提醒" : center.readout).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption)
                }.padding(.horizontal, 11).padding(.vertical, 6).background(palette.homeSoftSelection, in: Capsule()).frame(minHeight: 38).contentShape(Rectangle())
            }.help("查看提醒").fixedSize()
            if !back && current != nil {
                Button { center.showDetails = true } label: { Label("详情", systemImage: "sidebar.right").padding(.horizontal, 8).frame(minHeight: 38).contentShape(Rectangle()) }
            }
            Button(action: help) { Image(systemName: "questionmark.circle").frame(width: 36, height: 38).contentShape(Rectangle()) }.accessibilityLabel("使用帮助")
        }.buttonStyle(.plain).padding(.horizontal, 10).frame(height: 48)
            .foregroundStyle(palette.homeInk).background(palette.homeTopbar)
            .overlay(alignment: .bottom) { Rectangle().fill(palette.homeBorder).frame(height: 1) }
    }
}

struct BotExtensionsView: View {
    let host: AppState
    let palette: PrismPalette
    @Bindable var ui: MainHomeUIState
    @State private var tab = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("技能与插件", selection: $tab) {
                Text("技能").tag(0); Text("插件").tag(1); Text("知识库").tag(2)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
            if tab == 2 {
                if let coordinator = host.resolveListenHubCoordinator() {
                    ListenHubEmbeddedContentView(coordinator: coordinator, section: .knowledgeBase) {
                        host.openSettings(initialSection: .aiModel)
                    }
                } else { Text("知识库暂不可用") }
            } else {
                ScrollView {
                    AIExtensionsSettingsCards(appState: host, palette: palette, page: tab == 0 ? .skills : .plugins)
                        .frame(maxWidth: 760)
                }
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { if ui.requestedListenHubSection == .knowledgeBase { tab = 2 } }
            .onDisappear { host.persistNow() }
    }
}
