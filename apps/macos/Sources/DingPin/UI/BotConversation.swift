import DingPinCore
import SwiftUI

struct BotConversationList: View {
    let host: AppState
    let palette: PrismPalette
    @Bindable var uiState: MainHomeUIState
    @State private var adding = false
    @State private var projectName = ""
    @State private var search = ""
    @State private var dropGroup: String?
    @State private var folded: Set<String> = []
    private var center: BotCenter { host.bots }
    private var filtered: [BotArtifact] {
        center.conversations.filter { file in
            search.isEmpty ||
            file.app.localizedCaseInsensitiveContains(search) ||
            file.conversationTitle.localizedCaseInsensitiveContains(search) ||
            (file.focus ?? "").localizedCaseInsensitiveContains(search) ||
            file.notes.localizedCaseInsensitiveContains(search) ||
            file.events.contains { $0.text.localizedCaseInsensitiveContains(search) }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { uiState.selectedSection = .bots; center.newConversation() } label: {
                Label("新对话", systemImage: "square.and.pencil").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
            }.keyboardShortcut("n").controlSize(.large)
            Button {
                center.showReminders()
            } label: {
                HStack {
                    Label("提醒", systemImage: "bell"); Spacer()
                    if center.pendingCount > 0 { Text("\(center.pendingCount)").monospacedDigit() }
                }.padding(7).contentShape(Rectangle())
            }.buttonStyle(.plain)
            TextField("搜索对话", text: $search).textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                Picker("", selection: Binding(
                    get: { host.persisted.botSidebarGroupMode },
                    set: {
                        host.persisted.botSidebarGroupMode = $0
                        host.schedulePersist()
                    }
                )) {
                    ForEach(BotConversationGroupMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)

                Spacer(minLength: 0)

                if host.persisted.botSidebarGroupMode == .byProject {
                    Button { projectName = ""; adding = true } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                        .buttonStyle(.plain).help("新建项目").accessibilityLabel("新建项目")
                }
            }.padding(.top, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    let files = filtered
                    if host.persisted.botSidebarGroupMode == .byApp {
                        let activeRunIDs = Set(center.runs.filter { !$0.paused }.map(\.id))
                        let appGroups = BotConversationGrouping.groupByApp(files, activeRunIDs: activeRunIDs)
                        ForEach(appGroups) { group in
                            let foldKey = "app:" + group.id
                            let isExpanded = !folded.contains(foldKey) || !search.isEmpty
                            VStack(alignment: .leading, spacing: 3) {
                                Button {
                                    if !folded.insert(foldKey).inserted { folded.remove(foldKey) }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(palette.homeMuted)
                                        appGroupIcon(for: group)
                                        Text(group.displayName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                        if group.activeRunCount > 0 {
                                            Circle()
                                                .fill(Color(red: 0.086, green: 0.639, blue: 0.290))
                                                .frame(width: 6, height: 6)
                                        }
                                        Spacer(minLength: 0)
                                        if group.unreadCount > 0 {
                                            Text(group.unreadCount > 99 ? "99+" : "\(group.unreadCount)")
                                                .font(.system(size: 10, weight: .bold))
                                                .monospacedDigit()
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .frame(minWidth: 16, minHeight: 15)
                                                .background(Color(red: 0.937, green: 0.267, blue: 0.267), in: Capsule())
                                        } else {
                                            Text("\(group.items.count)")
                                                .font(.caption2)
                                                .monospacedDigit()
                                                .foregroundStyle(palette.homeMuted)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if isExpanded {
                                    rows(group.items, insideAppGroup: true)
                                }
                            }
                        }
                        if files.isEmpty {
                            Text(search.isEmpty ? "对话会保存在这里" : "没有找到相关对话")
                                .font(.caption)
                                .foregroundStyle(palette.homeMuted)
                                .padding(.top, 4)
                        }
                    } else {
                        let groups = center.projects + Set(files.compactMap(\.project)).subtracting(center.projects).sorted()
                        ForEach(groups, id: \.self) { group in
                            let matches = files.filter { $0.project == group }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 3) {
                                    Button {
                                        if !folded.insert(group).inserted { folded.remove(group) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: folded.contains(group) ? "chevron.right" : "chevron.down").font(.caption2)
                                            Image(systemName: "folder"); Text(group).lineLimit(1); Spacer(minLength: 0)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    Menu {
                                        Button("删除项目…", role: .destructive) { center.removal = .project(group) }
                                    } label: { Image(systemName: "ellipsis").frame(width: 18, height: 18) }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("项目选项")
                                    Button { folded.remove(group); uiState.selectedSection = .bots; center.newConversation(in: group) } label: { Image(systemName: "plus").frame(width: 19, height: 19) }
                                        .buttonStyle(.plain).help("在\(group)中新建对话").accessibilityLabel("在\(group)中新建对话")
                                }.padding(.vertical, 4).contentShape(Rectangle()).contextMenu {
                                    Button("删除项目…", role: .destructive) { center.removal = .project(group) }
                                }
                                if !folded.contains(group) || !search.isEmpty { rows(matches) }
                            }.modifier(ConversationDrop(group: group, targeted: $dropGroup, move: move))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("独立对话").font(.caption).foregroundStyle(palette.homeMuted)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            rows(files.filter { $0.project == nil })
                        }.modifier(ConversationDrop(group: "", targeted: $dropGroup, move: move))
                        if files.isEmpty && groups.isEmpty { Text(search.isEmpty ? "对话会保存在这里" : "没有找到相关对话").font(.caption).foregroundStyle(palette.homeMuted) }
                    }
                }
            }
            Button {
                center.closePanels(); uiState.selectedSection = .bots; center.showLibrary = true
            } label: { Label("我的 Bot", systemImage: "person.2").padding(.vertical, 6) }.buttonStyle(.plain)
        }
        .alert("确认删除", isPresented: Binding(get: { center.removal != nil }, set: { if !$0 { center.removal = nil } }), presenting: center.removal) { item in
            Button("取消", role: .cancel) {}
            switch item {
            case .project(let name):
                Button("删除项目", role: .destructive) { folded.remove(name); center.deleteProject(name) }
            case .conversation(let id):
                Button(center.runs.contains { $0.id == id } ? "结束并删除" : "删除对话", role: .destructive) { center.deleteConversation(id) }
            }
        } message: { item in
            switch item {
            case .project(let name): Text("删除项目「\(name)」？其中的对话会移到独立对话，正在进行的关注会继续。")
            case .conversation(let id): Text("删除「\(center.conversations.first { $0.id == id }?.conversationTitle ?? "此对话")」及其提醒、笔记和附件？正在进行的关注会同时结束，原应用不会关闭。")
            }
        }
        .alert("新建项目", isPresented: $adding) {
            TextField("项目名称", text: $projectName)
            Button("取消", role: .cancel) {}
            Button("创建") { uiState.selectedSection = .bots; center.createProject(projectName) }.disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("项目用于归类，每段对话单独选择窗口和资料。") }
    }
    private func move(_ id: UUID, _ name: String) -> Bool {
        guard center.move(id, to: name) else { return false }
        folded.remove(name); dropGroup = nil
        return true
    }
    @ViewBuilder private func conversationActions(_ file: BotArtifact) -> some View {
        if file.isPersistent && !file.isExplicitlyArchived {
            if center.runs.first(where: { $0.id == file.id }) == nil {
                Button("继续关注") { center.resumeDormant(file, host: host) }
            }
            Button("归档并新建会话") { center.archiveAndStartNew(file, host: host) }
            Divider()
        }
        if file.project != nil { Button("移到独立对话") { _ = move(file.id, "") } }
        ForEach(center.projects.filter { $0 != file.project }, id: \.self) { name in
            Button("移至 \(name)") { _ = move(file.id, name) }
        }
        Divider()
        Button("删除对话…", role: .destructive) { center.removal = .conversation(file.id) }
    }
    @ViewBuilder
    private func appGroupIcon(for group: BotAppConversationGroup) -> some View {
        if !group.isStandalone,
           let bundleID = resolveBundleID(for: group),
           let icon = AppIconCache.shared.icon(pid: nil, bundleID: bundleID) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 15, height: 15)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: group.isStandalone ? "bubble.left.and.bubble.right" : "app.fill")
                .font(.caption)
                .foregroundStyle(palette.homeMuted)
                .frame(width: 15, height: 15)
        }
    }

    private func resolveBundleID(for group: BotAppConversationGroup) -> String? {
        let itemIDs = Set(group.items.map(\.id))
        if let runBundle = center.runs.first(where: { itemIDs.contains($0.id) && !$0.bundle.isEmpty })?.bundle {
            return runBundle
        }
        if let sessionBundle = host.sessions.first(where: {
            $0.record.source.appName.caseInsensitiveCompare(group.displayName) == .orderedSame
                && !$0.record.source.bundleID.isEmpty
        })?.record.source.bundleID {
            return sessionBundle
        }
        return group.items.compactMap { $0.recipe?.apps.first }.first(where: { !$0.isEmpty })
    }

    private func rows(_ files: [BotArtifact], insideAppGroup: Bool = false) -> some View {
        ForEach(files) { file in
            let run = center.runs.first { $0.id == file.id }
            let rowTitle = BotConversationGrouping.rowTitle(for: file, insideAppGroup: insideAppGroup)
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: run == nil
                              ? (file.isConversation ? "bubble.left" : (file.isPersistent && !file.isExplicitlyArchived ? "pause.circle" : "checkmark.circle"))
                              : run?.paused == true ? "pause.circle" : "eye")
                            .font(.caption).foregroundStyle(palette.homeMuted).frame(width: 14)
                        Text(rowTitle).font(.system(size: 12.5)).lineLimit(1)
                        Spacer(minLength: 0)
                        if !file.pending.isEmpty {
                            Text(file.pending.count > 99 ? "99+" : "\(file.pending.count)")
                                .font(.system(size: 9.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .frame(minWidth: 15, minHeight: 15)
                                .background(Color(red: 0.937, green: 0.267, blue: 0.267), in: Capsule())
                        }
                    }
                    if let run {
                        HStack(spacing: 5) {
                            Circle().fill(run.paused ? Color.secondary : run.stateLabel == "关注中" ? Color.green : .orange).frame(width: 7, height: 7)
                            Text(run.stateLabel).fontWeight(.medium).fixedSize()
                            Text(insideAppGroup ? run.status : file.app).lineLimit(1).foregroundStyle(palette.homeMuted)
                        }.font(.caption).padding(.leading, 3)
                    } else if file.isPersistent && !file.isExplicitlyArchived {
                        HStack(spacing: 5) {
                            Circle().fill(Color.secondary.opacity(0.55)).frame(width: 6, height: 6)
                            Text(insideAppGroup ? "已停止" : "\(file.app) · 已停止").lineLimit(1).foregroundStyle(palette.homeMuted)
                        }.font(.caption2).padding(.leading, 3)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .onTapGesture { uiState.selectedSection = .bots; center.select(file) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { uiState.selectedSection = .bots; center.select(file) }
                    .help(file.conversationTitle + " · " + (run?.status ?? file.started.formatted()))
                Menu { conversationActions(file) } label: { Image(systemName: "ellipsis").frame(width: 18, height: 21) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("对话选项").accessibilityLabel("对话选项")
            }.padding(7)
                .background(uiState.selectedSection == .bots && center.selectedID == file.id && !center.showInbox && !center.showLibrary ? palette.homeSoftSelection : .clear, in: .rect(cornerRadius: 7))
                .contentShape(Rectangle())
                .draggable("tally-conversation:" + file.id.uuidString) { Text(file.conversationTitle).padding(8) }
                .contextMenu { conversationActions(file) }
        }
    }
}

private struct ConversationDrop: ViewModifier {
    let group: String
    @Binding var targeted: String?
    let move: (UUID, String) -> Bool
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .background(targeted == group ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 7))
            .dropDestination(for: String.self) { items, _ in
                let prefix = "tally-conversation:"
                guard let value = items.first, value.hasPrefix(prefix), let id = UUID(uuidString: String(value.dropFirst(prefix.count))) else { return false }
                return move(id, group)
            } isTargeted: { active in
                if active { targeted = group } else if targeted == group { targeted = nil }
            }
    }
}

struct BotComposer: View {
    let host: AppState
    var file: BotArtifact?
    @State private var presets = BotTemplate.catalog.map(BotProfile.init)
    @State private var modelEditor = false
    @State private var modelInput = ""
    private var center: BotCenter { host.bots }
    private var dialogue: BotDialogue { center.dialogue }
    private var id: UUID { file?.id ?? dialogue.emptyID }
    private var input: Binding<String> {
        Binding(get: { file == nil ? center.composeText : dialogue.drafts[id] ?? "" }, set: { value in
            if file == nil { center.composeText = value } else { dialogue.drafts[id] = value }
        })
    }
    private var run: BotRun? { center.runs.first { $0.id == file?.id } }
    private var asking: Bool { file != nil || center.askOnly }
    private var text: String { input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var model: String {
        if asking { return dialogue.model(for: file, host: host) }
        guard let profile = center.proposed, !profile.local else { return "本机规则" }
        return profile.model.isEmpty ? host.persisted.listenConfig.botModel : profile.model
    }
    private var scope: String {
        if let file { return file.app }
        guard let first = center.sourceWindows.first else { return "选择窗口" }
        return first.botName + " · \(center.sourceWindows.count) 窗"
    }
    private var hint: String {
        if let file {
            if file.isConversation { return "仅对话和本次引用" }
            if run == nil {
                return (file.isPersistent && !file.isExplicitlyArchived)
                    ? "已停止关注 · 仅引用对话记录与笔记"
                    : (file.isExplicitlyArchived ? "已归档 · 仅引用对话记录与笔记" : "已结束 · 仅引用对话记录与笔记")
            }
            if run?.paused == true { return "已暂停 · 仅引用对话记录与笔记" }
            return dialogue.includesWindows(file, host: host) ? "对话记录、笔记和最近的窗口文字" : "仅引用对话记录与笔记"
        }
        if center.askOnly { return center.sourceWindows.isEmpty ? "仅对话 · 不读取窗口" : "只读一次窗口文字 · 不持续关注" }
        if center.sourceWindows.isEmpty { return "选择窗口后才会读取内容" }
        return "仅查看 · " + (center.proposed?.audio == true ? (center.proposed?.mic == true ? "应用声音和麦克风" : "应用声音") : "无声音")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                if let error = dialogue.errors[id] { Text(error).foregroundStyle(.secondary).font(.caption).textSelection(.enabled) }
                TextField(asking ? (file == nil ? "想问点什么？" : "问问刚才发生了什么…") : "想让我帮你看着什么？", text: input, axis: .vertical)
                    .lineLimit(2...5).font(.system(size: 15)).textFieldStyle(.plain)
                    .onKeyPress(keys: [.return], phases: .down) { key in
                        guard key.modifiers.isEmpty, (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
                        submit(); return .handled
                    }
                mentionSuggestions
                chips
                HStack(spacing: 10) {
                    if file == nil {
                        Menu {
                            Button("持续关注") { center.askOnly = false }
                            Button("问一下") { center.askOnly = true }
                        } label: { Label(center.askOnly ? "问一下" : "持续关注", systemImage: center.askOnly ? "sparkles" : "eye") }.fixedSize()
                    }
                    if file?.isConversation != true {
                        Button { if file == nil { center.pickWindows(send: false) } else { center.showDetails = true } } label: {
                            Label(scope, systemImage: file == nil && center.sourceWindows.isEmpty ? "plus" : "macwindow").lineLimit(1)
                        }.help(center.sourceWindows.map(\.title).joined(separator: "、"))
                    }
                    references
                    modelPicker
                    Spacer(minLength: 0)
                    if dialogue.questions[id] != nil {
                        Button { dialogue.stop(id) } label: { Image(systemName: "stop.circle.fill").font(.title) }.buttonStyle(.plain).accessibilityLabel("停止回答")
                    } else {
                        Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 29)) }.buttonStyle(.plain)
                            .disabled(text.isEmpty).accessibilityLabel(asking ? "发送提问" : "确认关注范围")
                    }
                }.controlSize(.regular)
            }.padding(15).background(.background, in: .rect(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.secondary.opacity(0.32)) }
            HStack {
                Label(hint, systemImage: "eye").foregroundStyle(.secondary).lineLimit(1)
                if let file, let run, run.profile.screen && !run.paused {
                    Toggle("引用窗口文字", isOn: Binding(get: { dialogue.includesWindows(file, host: host) }, set: {
                        dialogue.includeWindows($0, file: file, host: host)
                    })).toggleStyle(.checkbox).help("发送时附上这次关注最近识别的文字。暂停或更换模型、窗口后需重新开启。")
                }
                Spacer()
                if file == nil && !center.sourceWindows.isEmpty {
                    Button("移除窗口") { center.sourceWindows = [] }.buttonStyle(.plain)
                }
            }.font(.callout).padding(.horizontal, 4)
        }
        .alert("选择模型", isPresented: $modelEditor) {
            TextField("模型 ID，留空跟随默认", text: $modelInput)
            Button("取消", role: .cancel) {}
            Button("应用") { chooseModel(modelInput.trimmingCharacters(in: .whitespacesAndNewlines)) }
        } message: { Text(host.persisted.listenConfig.preferredProvider.displayName) }
        .task { host.refreshCachedKnowledgeSources() }
    }
    private var modelPicker: some View {
        Menu {
            if !asking { Button("本机规则 · 不调用模型") { chooseModel(nil) } }
            Button("默认模型 · " + host.persisted.listenConfig.botModel) { chooseModel("") }
            if [.ollama, .openAICompatible].contains(host.persisted.listenConfig.preferredProvider) {
                Button("其他模型…") { modelInput = model == "本机规则" ? "" : model; modelEditor = true }
            }
            Divider()
            Button("模型服务…") { host.openSettings(initialSection: .aiModel) }
        } label: { Text(model).lineLimit(1).truncationMode(.middle) }
        .menuStyle(.borderlessButton).frame(minWidth: 70, maxWidth: 135).help(model)
    }
    private func chooseModel(_ value: String?) {
        if asking {
            if let file { dialogue.includeWindows(false, file: file, host: host) }
            dialogue.models[id] = value; return
        }
        guard var profile = center.proposed else { return }
        profile.model = value ?? ""
        profile.mode = value == nil ? "local" : profile.template?.mode == "realtime" ? "realtime" : "adaptive"
        if value == nil { profile.skills = []; profile.documents = [] }
        center.composition = profile
    }
    private var skills: Set<String> { asking ? dialogue.selectedSkills[id] ?? [] : center.composition?.skills ?? [] }
    private var tools: Set<String> { asking ? dialogue.selectedTools[id] ?? [] : [] }
    private var documents: Set<String> { asking ? [] : center.composition?.documents ?? [] }
    private enum Reference { case skill, tool, document }
    @ViewBuilder private var chips: some View {
        if (asking && dialogue.personas[id] != nil) || !skills.isEmpty || !tools.isEmpty || !documents.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    if asking, let persona = dialogue.personas[id] {
                        chip("@" + persona.name, Binding(get: { true }, set: { _ in
                            if let file { dialogue.includeWindows(false, file: file, host: host) }
                            dialogue.personas[id] = nil
                        }))
                    }
                    ForEach(skills.sorted(), id: \.self) { key in
                        chip(host.companionAgentRuntime.enabledSkills.first { $0.id == key }?.name ?? "技能不可用", reference(key, .skill))
                    }
                    ForEach(tools.sorted(), id: \.self) { key in
                        chip(host.mcpClientManager.listEnabledTools().first { $0.id == key }?.toolName ?? "插件不可用", reference(key, .tool))
                    }
                    ForEach(documents.sorted(), id: \.self) { key in
                        chip(host.cachedKnowledgeSources.first { $0.id == key }?.title ?? "资料不可用", reference(key, .document))
                    }
                }
            }.scrollIndicators(.hidden)
        }
    }
    private func chip(_ name: String, _ included: Binding<Bool>) -> some View {
        Button { included.wrappedValue = false } label: {
            HStack { Text(name).lineLimit(1); Image(systemName: "xmark") }.font(.caption).padding(6).background(.secondary.opacity(0.1), in: Capsule())
        }.buttonStyle(.plain)
    }
    private var bots: [BotProfile] { center.profiles + presets }
    private func mention(_ bot: BotProfile, replacing text: String) {
        input.wrappedValue = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if asking {
            if let file { dialogue.includeWindows(false, file: file, host: host) }
            dialogue.personas[id] = bot
            dialogue.models[id] = nil
            if input.wrappedValue.isEmpty {
                let focus = bot.defaultFocus ?? ""
                input.wrappedValue = focus.isEmpty ? bot.purpose : focus
            }
        } else {
            center.compose(bot)
        }
    }
    @ViewBuilder private var mentionSuggestions: some View {
        if let mention = BotMention(input.wrappedValue) {
            let matches = bots.filter(mention.matches)
            if !matches.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(matches) { bot in
                            Button("@" + bot.name) { self.mention(bot, replacing: mention.prefix) }
                                .help(bot.purpose).controlSize(.small)
                        }
                    }.padding(.vertical, 3)
                }.scrollIndicators(.hidden)
            }
        }
    }
    private var references: some View {
        Menu {
            Menu(asking ? "用 Bot 回答" : "按 Bot 场景关注") {
                if !center.profiles.isEmpty {
                    Section("我的 Bot") {
                        ForEach(center.profiles) { bot in Button(bot.name) { mention(bot, replacing: text) } }
                    }
                }
                Section("预设 Bot") {
                    ForEach(presets) { bot in Button(bot.name) { mention(bot, replacing: text) } }
                }
            }
            Section("本次引用的技能") {
                ForEach(host.companionAgentRuntime.enabledSkills) { skill in
                    Toggle(skill.name, isOn: reference(skill.id, .skill))
                }
            }
            if asking {
                Section("本次允许的只读查询") {
                    ForEach(host.mcpClientManager.listEnabledTools().filter(\.isWorkspaceLookup)) { tool in
                        Toggle(tool.serverName + " · " + tool.toolName, isOn: reference(tool.id, .tool))
                    }
                    Button("连接已启用插件") { Task { await host.mcpClientManager.prepareForAgent() } }
                }
            } else {
                Section("知识库") {
                    ForEach(host.cachedKnowledgeSources, id: \.id) { doc in
                        Toggle(doc.title, isOn: reference(doc.id, .document))
                    }
                    Button("管理资料…") { host.showListenHub(initialSection: .knowledgeBase) }
                }
            }
            Button("管理技能与插件…") { host.openMainHome(section: .extensions) }
        } label: { Label("引用", systemImage: "at") }.menuStyle(.borderlessButton).fixedSize()
    }
    private func reference(_ key: String, _ kind: Reference) -> Binding<Bool> {
        let initial = kind == .tool ? tools : kind == .document ? documents : skills
        return Binding(get: { initial.contains(key) }, set: { on in
            var values = initial
            if on { values.insert(key) } else { values.remove(key) }
            if asking {
                if kind == .tool { dialogue.selectedTools[id] = values } else { dialogue.selectedSkills[id] = values }
            } else if var profile = center.proposed {
                if kind == .document { profile.documents = values } else { profile.skills = values }
                if on && profile.local { profile.mode = "adaptive" }
                center.composition = profile
            }
        })
    }
    private func submit() {
        guard !text.isEmpty, dialogue.questions[id] == nil else { return }
        if let token = BotMention(text) {
            if let resolved = token.resolve(bots) {
                mention(resolved.profile, replacing: resolved.text)
            } else if token.query.isEmpty { return }
        }
        if asking && (file != nil || center.sourceWindows.isEmpty) { dialogue.send(text, in: file, host: host) }
        else { center.review() }
    }
}
