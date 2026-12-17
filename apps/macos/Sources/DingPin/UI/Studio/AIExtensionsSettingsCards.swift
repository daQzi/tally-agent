import AppKit
import DingPinCore
import SwiftUI
import UniformTypeIdentifiers

private enum SkillCategoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case builtIn = "内置"
    case personal = "个人"
    case external = "外部"

    var id: String { rawValue }
}

private enum BuiltInPluginKind: String, Identifiable {
    case obsidian
    case webhook
    case calendar
    case codebase

    var id: String { rawValue }

    var title: String {
        switch self {
        case .obsidian: return "Obsidian 笔记库"
        case .webhook: return "消息推送 Webhook"
        case .calendar: return "Apple 日历"
        case .codebase: return "本地代码库"
        }
    }
}

/// 设置中心「AI 与扩展」中的技能目录（图三双列卡片）、插件与集成（图五双列分类卡片）及响应微调。
struct AIExtensionsSettingsCards: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    enum Page { case skills, plugins, tuning }
    var page: Page = .tuning

    @State private var skillSearchText: String = ""
    @State private var skillFilter: SkillCategoryFilter = .all
    @State private var showAllEnabledSkills: Bool = false
    @State private var skillStatusNote: String?

    @State private var activePluginSheet: BuiltInPluginKind?
    @State private var webhookTestStatus: String?

    @State private var mcpImportText: String = ""
    @State private var mcpStatusNote: String?
    @State private var showImportJSONSheet: Bool = false
    @State private var showAddServerForm: Bool = false
    @State private var newServerName: String = ""
    @State private var newServerTransport: MCPTransportKind = .stdio
    @State private var newServerCommand: String = ""
    @State private var newServerArgs: String = ""
    @State private var newServerURL: String = ""
    @State private var showTuningAdvanced: Bool = false

    private let twoColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        let runtime = appState.companionAgentRuntime
        let mcp = appState.mcpClientManager

        VStack(alignment: .leading, spacing: 20) {
            switch page {
            case .skills: skillsSection(runtime: runtime)
            case .plugins: pluginsSection(mcp: mcp)
            case .tuning: tuningSection
            }
        }
        .sheet(item: $activePluginSheet) { kind in
            pluginConfigSheet(for: kind)
        }
    }

    // MARK: - 1. 技能（图三双列样式）

    @ViewBuilder
    private func skillsSection(runtime: CompanionAgentRuntime) -> some View {
        let query = skillSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let enabledSkills = runtime.availableSkills.filter { runtime.isSkillEnabled($0.id) }
        let visibleEnabled = showAllEnabledSkills ? enabledSkills : Array(enabledSkills.prefix(6))

        let filterTabs: [SkillCategoryFilter] = appState.persisted.listenConfig.scanExternalAgentSkills
            ? SkillCategoryFilter.allCases
            : [.all, .builtIn, .personal]

        let filteredSkills = runtime.availableSkills.filter { skill in
            let matchesOrigin: Bool = {
                switch skillFilter {
                case .all: return true
                case .builtIn: return skill.origin == .builtIn
                case .personal: return skill.origin == .dingpinUser
                case .external: return skill.origin == .agentsShared
                }
            }()
            guard matchesOrigin else { return false }
            guard !query.isEmpty else { return true }
            return skill.name.lowercased().contains(query)
                || skill.id.lowercased().contains(query)
                || skill.description.lowercased().contains(query)
        }

        SettingsCardGroup(
            title: "技能",
            subtitle: "启用后，可在对话的「引用」里选择技能。",
            palette: palette
        ) {
            // 顶部控制栏：搜索 + 刷新 + 设置齿轮 + 添加
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                    TextField("搜索技能", text: $skillSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(palette.homeBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.7))

                Button {
                    runtime.reloadCatalogs()
                    skillStatusNote = "已重新扫描（共 \(runtime.availableSkills.count) 项）"
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                .help("刷新技能目录")

                Menu {
                    Button {
                        let next = !appState.persisted.listenConfig.scanExternalAgentSkills
                        appState.persisted.listenConfig.scanExternalAgentSkills = next
                        appState.schedulePersist()
                        runtime.reloadCatalogs()
                        if !next && skillFilter == .external {
                            skillFilter = .all
                        }
                    } label: {
                        Label(
                            "扫描外部 ~/.agents/skills 目录",
                            systemImage: appState.persisted.listenConfig.scanExternalAgentSkills ? "checkmark" : "folder"
                        )
                    }

                    Button {
                        openUserSkillsDirectory()
                    } label: {
                        Label("打开 ~/.tally/skills 目录", systemImage: "folder.badge.gearshape")
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.homeInk)
                        .frame(width: 28, height: 28)
                        .background(palette.homeBackground, in: Circle())
                        .overlay(Circle().strokeBorder(palette.homeBorder, lineWidth: 0.7))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("技能目录设置")

                Menu {
                    Button {
                        importSkillMarkdown(runtime: runtime)
                    } label: {
                        Label("导入本地 SKILL.md…", systemImage: "doc.badge.plus")
                    }
                    Button {
                        openUserSkillsDirectory()
                    } label: {
                        Label("在访达中新建技能…", systemImage: "folder.badge.plus")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("添加")
                            .font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(palette.homeAccentInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(palette.homeAccent, in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(14)

            if let skillStatusNote {
                SettingsRowDivider(palette: palette)
                HStack {
                    Text(skillStatusNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeAccent)
                    Spacer()
                    Button("关闭") { self.skillStatusNote = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }

            // 已启用网格区
            if query.isEmpty {
                SettingsRowDivider(palette: palette)
                VStack(alignment: .leading, spacing: 10) {
                    Text("已启用 (\(enabledSkills.count))")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.homeMuted)

                    LazyVGrid(columns: twoColumns, spacing: 10) {
                        ForEach(visibleEnabled) { skill in
                            skillTile(skill, isEnabled: true, runtime: runtime)
                        }
                    }

                    if enabledSkills.count > 6 {
                        Button(showAllEnabledSkills ? "收起部分技能" : "查看全部 \(enabledSkills.count) 项") {
                            showAllEnabledSkills.toggle()
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.homeAccent)
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }

            SettingsRowDivider(palette: palette)

            // 分类筛选标签 + 2 列技能网格
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(filterTabs) { tab in
                        let selected = skillFilter == tab
                        Button {
                            skillFilter = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? palette.homeAccentInk : palette.homeInk)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 4.5)
                                .background(
                                    selected ? palette.homeAccent : palette.homeBackground,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(selected ? Color.clear : palette.homeBorder, lineWidth: 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }

                if filteredSkills.isEmpty {
                    Text("暂无匹配的技能")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    LazyVGrid(columns: twoColumns, spacing: 10) {
                        ForEach(filteredSkills) { skill in
                            skillTile(skill, isEnabled: runtime.isSkillEnabled(skill.id), runtime: runtime)
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func skillTile(_ skill: AgentSkillDefinition, isEnabled: Bool, runtime: CompanionAgentRuntime) -> some View {
        let iconInfo = iconMetadata(for: skill)
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(iconInfo.tint.opacity(0.14))
                .frame(width: 30, height: 30)
                .overlay(
                    Image(systemName: iconInfo.symbol)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(iconInfo.tint)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(skill.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                    .lineLimit(1)
                Text(skill.description)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.homeMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                runtime.setSkillEnabled(skill.id, enabled: !isEnabled)
            } label: {
                Image(systemName: isEnabled ? "checkmark" : "plus")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isEnabled ? palette.homeAccent : palette.homeMuted)
                    .frame(width: 24, height: 24)
                    .background(
                        (isEnabled ? palette.homeSoftSelection : palette.homeBackground),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .help(isEnabled ? "停用该技能" : "启用该技能")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 0.7)
        )
        .contextMenu {
            if let filePath = skill.filePath, !filePath.isEmpty {
                Button("在访达中显示 SKILL.md") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath)])
                }
            }
        }
    }

    // MARK: - 2. 插件与集成（图五双列分类样式）

    @ViewBuilder
    private func pluginsSection(mcp: MCPClientManager) -> some View {
        let listenCfg = appState.persisted.listenConfig
        let webhookCfg = appState.persisted.webhookConfig

        SettingsCardGroup(
            title: "插件与集成",
            subtitle: "连接外部笔记、消息推送、日历、代码库或自定义 MCP 服务",
            palette: palette
        ) {
            VStack(alignment: .leading, spacing: 14) {
                pluginCategoryBlock("知识与推送") {
                    LazyVGrid(columns: twoColumns, spacing: 10) {
                        pluginCard(
                            symbol: "book.closed.fill",
                            tint: .purple,
                            title: "Obsidian 笔记库",
                            subtitle: "导出会议纪要到指定 Obsidian 仓库",
                            isConfigured: !listenCfg.obsidianExportDirectory.isEmpty
                        ) {
                            activePluginSheet = .obsidian
                        }

                        pluginCard(
                            symbol: "paperplane.fill",
                            tint: .blue,
                            title: "消息推送 Webhook",
                            subtitle: "异常推送至飞书、企微、Bark 等",
                            isConfigured: webhookCfg.provider != .disabled
                        ) {
                            activePluginSheet = .webhook
                        }
                    }
                }

                pluginCategoryBlock("日程与代码") {
                    LazyVGrid(columns: twoColumns, spacing: 10) {
                        pluginCard(
                            symbol: "calendar",
                            tint: .green,
                            title: "Apple 日历",
                            subtitle: "同步今日会议并支持会前一键开听",
                            isConfigured: appState.persisted.calendarSyncEnabled
                        ) {
                            activePluginSheet = .calendar
                        }

                        pluginCard(
                            symbol: "chevron.left.forwardslash.chevron.right",
                            tint: .orange,
                            title: "本地代码库",
                            subtitle: "只读检索项目代码辅助终端排错",
                            isConfigured: !listenCfg.deepBrainWorkspacePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ) {
                            activePluginSheet = .codebase
                        }
                    }
                }

                pluginCategoryBlock("自定义扩展 (MCP)") {
                    HStack(spacing: 8) {
                        Text("\(mcp.configs.count) 个服务 · \(mcp.discoveredTools.count) 个工具")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.homeMuted)
                        Spacer()

                        Button("刷新") {
                            mcpStatusNote = "正在连接并拉取工具…"
                            Task {
                                await mcp.refreshAll()
                                mcpStatusNote = "刷新完成：\(mcp.discoveredTools.count) 个工具就绪"
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))

                        Button("导入 JSON") {
                            showImportJSONSheet.toggle()
                            showAddServerForm = false
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))

                        Button("+ 添加 MCP") {
                            showAddServerForm.toggle()
                            showImportJSONSheet = false
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }

                    if showAddServerForm {
                        mcpAddForm(mcp: mcp)
                    }

                    if showImportJSONSheet {
                        mcpImportForm(mcp: mcp)
                    }

                    if !mcp.configs.isEmpty {
                        LazyVGrid(columns: twoColumns, spacing: 10) {
                            ForEach(mcp.configs) { srv in
                                let st = mcp.statuses.first(where: { $0.serverName == srv.name })
                                mcpServerTile(server: srv, status: st, mcp: mcp)
                            }
                        }
                    }

                    if let mcpStatusNote {
                        Text(mcpStatusNote)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.homeAccent)
                    }
                }
            }
            .padding(14)
        }
    }

    private func pluginCategoryBlock<Content: View>(_ heading: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.homeMuted)
            content()
        }
    }

    private func pluginCard(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        isConfigured: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: symbol)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(tint)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: isConfigured ? "checkmark.circle.fill" : "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isConfigured ? Color.green : palette.homeMuted)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.homeBorder, lineWidth: 0.7)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.985))
    }

    private func mcpServerTile(
        server: MCPServerConfig,
        status: MCPServerRuntimeStatus?,
        mcp: MCPClientManager
    ) -> some View {
        let stateColor = color(for: status?.state ?? .disabled)
        let subText: String = {
            if let err = status?.lastError, !err.isEmpty { return err }
            if let count = status?.toolCount, status?.state == .connected {
                return "\(count) 个可用工具"
            }
            return server.transport == .stdio
                ? "\(server.command ?? "") \(server.args.joined(separator: " "))"
                : (server.url ?? "")
        }()

        return HStack(spacing: 10) {
            Circle()
                .fill(stateColor)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(server.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                    .lineLimit(1)
                Text(subText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(status?.lastError != nil ? Color.orange : palette.homeMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(
                get: { server.isEnabled },
                set: { mcp.setServerEnabled(name: server.name, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(palette.homeSwitchAccent)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 0.7))
        .contextMenu {
            Button("移除此 MCP 服务", role: .destructive) {
                mcp.removeServer(name: server.name)
            }
        }
    }

    private func mcpAddForm(mcp: MCPClientManager) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("服务名称（如 github / filesystem）", text: $newServerName)
                    .textFieldStyle(.roundedBorder)
                Picker("", selection: $newServerTransport) {
                    Text("Stdio 命令").tag(MCPTransportKind.stdio)
                    Text("HTTP URL").tag(MCPTransportKind.http)
                }
                .labelsHidden()
                .frame(width: 120)
            }
            if newServerTransport == .stdio {
                HStack {
                    TextField("command（如 npx / python3）", text: $newServerCommand)
                        .textFieldStyle(.roundedBorder)
                    TextField("args（空格分隔）", text: $newServerArgs)
                        .textFieldStyle(.roundedBorder)
                }
            } else {
                TextField("https://your-mcp-server.example/mcp", text: $newServerURL)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("取消") { showAddServerForm = false }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                Button("保存并连接") {
                    let trimmedName = newServerName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedName.isEmpty else { return }
                    let args = newServerArgs
                        .components(separatedBy: .whitespaces)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let cfg = MCPServerConfig(
                        name: trimmedName,
                        transport: newServerTransport,
                        command: newServerTransport == .stdio ? newServerCommand : nil,
                        args: newServerTransport == .stdio ? args : [],
                        url: newServerTransport == .http ? newServerURL : nil
                    )
                    mcp.addOrUpdateServer(cfg)
                    newServerName = ""
                    newServerCommand = ""
                    newServerArgs = ""
                    newServerURL = ""
                    showAddServerForm = false
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
            }
        }
        .padding(10)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func mcpImportForm(mcp: MCPClientManager) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("粘贴 `{ \"mcpServers\": { ... } }` JSON 配置：")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.homeMuted)
            TextEditor(text: $mcpImportText)
                .font(.system(size: 11, design: .monospaced))
                .frame(height: 88)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.homeBorder, lineWidth: 0.7))
            HStack {
                Spacer()
                Button("取消") { showImportJSONSheet = false }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                Button("合并导入") {
                    do {
                        let count = try mcp.importFromJSONText(mcpImportText)
                        mcpStatusNote = "已合并导入，当前共 \(count) 个 MCP 服务"
                        mcpImportText = ""
                        showImportJSONSheet = false
                    } catch {
                        mcpStatusNote = "导入失败：\(error.localizedDescription)"
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
            }
        }
        .padding(10)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 3. 响应微调（替代原「极速快脑」冗长配置）

    private var tuningSection: some View {
        SettingsCardGroup(
            title: "高级选项",
            palette: palette
        ) {
            DisclosureGroup(isExpanded: $showTuningAdvanced) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("快速场景轻量模型")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        TextField("留空自动沿用主模型", text: Binding(
                            get: { appState.persisted.listenConfig.fastModelName },
                            set: {
                                appState.persisted.listenConfig.fastModelName = $0
                                appState.schedulePersist()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                    }

                    Toggle("面试快答优先关闭深度思考以压低延迟", isOn: Binding(
                        get: { appState.persisted.listenConfig.fastLaneDisableThinking },
                        set: {
                            appState.persisted.listenConfig.fastLaneDisableThinking = $0
                            appState.schedulePersist()
                        }
                    ))
                    .font(.system(size: 12.5))
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)

                    Toggle("对方说话期间增量预检本地资料", isOn: Binding(
                        get: { appState.persisted.listenConfig.interviewSpeculativePrefetch },
                        set: {
                            appState.persisted.listenConfig.interviewSpeculativePrefetch = $0
                            appState.schedulePersist()
                        }
                    ))
                    .font(.system(size: 12.5))
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }
                .padding(.top, 10)
            } label: {
                HStack {
                    Text("响应速度与快答模型微调")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    let fast = appState.persisted.listenConfig.fastModelName.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(fast.isEmpty ? "自动沿用主模型" : fast)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                }
            }
            .padding(14)
        }
    }

    // MARK: - 插件详情配置弹窗

    @ViewBuilder
    private func pluginConfigSheet(for kind: BuiltInPluginKind) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(kind.title)
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Button("完成") {
                    appState.persistNow()
                    activePluginSheet = nil
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
            }

            Divider()

            switch kind {
            case .obsidian:
                VStack(alignment: .leading, spacing: 10) {
                    Text("导出目录")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(appState.persisted.listenConfig.obsidianExportDirectory.isEmpty
                        ? "~/Documents/Tally Notes（默认）"
                        : appState.persisted.listenConfig.obsidianExportDirectory)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.homeMuted)

                    HStack(spacing: 8) {
                        Button("选择仓库目录…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.allowsMultipleSelection = false
                            panel.prompt = "设为 Obsidian 导出目录"
                            if panel.runModal() == .OK, let url = panel.url {
                                appState.persisted.listenConfig.obsidianExportDirectory = url.path
                                appState.schedulePersist()
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))

                        if !appState.persisted.listenConfig.obsidianExportDirectory.isEmpty {
                            Button("恢复默认") {
                                appState.persisted.listenConfig.obsidianExportDirectory = ""
                                appState.schedulePersist()
                            }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                        }
                    }
                }

            case .webhook:
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("推送渠道")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 90, alignment: .leading)
                        Picker("", selection: $appState.persisted.webhookConfig.provider) {
                            Text("不启用").tag(WebhookProviderKind.disabled)
                            Text("飞书机器人").tag(WebhookProviderKind.feishu)
                            Text("企业微信机器人").tag(WebhookProviderKind.wecom)
                            Text("Bark (iOS)").tag(WebhookProviderKind.bark)
                            Text("Telegram 机器人").tag(WebhookProviderKind.telegram)
                            Text("ntfy 推送").tag(WebhookProviderKind.ntfy)
                            Text("通用 JSON Webhook").tag(WebhookProviderKind.genericJSON)
                        }
                        .labelsHidden()
                        .onChange(of: appState.persisted.webhookConfig.provider) { _, newProvider in
                            if newProvider == .bark && appState.persisted.webhookConfig.companionDeepLinkMode == .pinOnly {
                                appState.persisted.webhookConfig.companionDeepLinkMode = .oneTimeClaim
                            }
                            appState.schedulePersist()
                        }
                    }

                    if appState.persisted.webhookConfig.provider != .disabled {
                        HStack {
                            Text("Webhook URL")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 90, alignment: .leading)
                            TextField("https://...", text: $appState.persisted.webhookConfig.endpointURL)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: appState.persisted.webhookConfig.endpointURL) { _, _ in appState.schedulePersist() }
                        }

                        if appState.persisted.webhookConfig.provider == .telegram {
                            HStack {
                                Text("Chat ID")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 90, alignment: .leading)
                                TextField("Telegram 会话 ID", text: $appState.persisted.webhookConfig.telegramChatID)
                                    .textFieldStyle(.roundedBorder)
                                    .onChange(of: appState.persisted.webhookConfig.telegramChatID) { _, _ in appState.schedulePersist() }
                            }
                        }

                        HStack {
                            Text("快捷指令")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 90, alignment: .leading)
                            TextField("可选：触发 Apple 快捷指令名称", text: $appState.persisted.webhookConfig.shortcutsName)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: appState.persisted.webhookConfig.shortcutsName) { _, _ in appState.schedulePersist() }
                        }

                        HStack {
                            Text("远控链接")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 90, alignment: .leading)
                            Picker("", selection: $appState.persisted.webhookConfig.companionDeepLinkMode) {
                                Text("不附带").tag(CompanionDeepLinkMode.disabled)
                                Text("仅附带窗口链接").tag(CompanionDeepLinkMode.pinOnly)
                                Text("附带单次直连码（推荐 Bark）").tag(CompanionDeepLinkMode.oneTimeClaim)
                            }
                            .labelsHidden()
                            .onChange(of: appState.persisted.webhookConfig.companionDeepLinkMode) { _, _ in appState.schedulePersist() }
                        }

                        HStack {
                            if let webhookTestStatus {
                                Text(webhookTestStatus)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.homeMuted)
                            }
                            Spacer()
                            Button("发送测试") {
                                webhookTestStatus = "正在发送…"
                                Task {
                                    let res = await appState.sendTestWebhook()
                                    await MainActor.run {
                                        switch res {
                                        case .success(let msg): webhookTestStatus = "成功：\(msg)"
                                        case .failure(let err): webhookTestStatus = "失败：\(err.localizedDescription)"
                                        }
                                    }
                                }
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        }
                    }
                }

            case .calendar:
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("启用 Apple 日历同步")
                                .font(.system(size: 13, weight: .medium))
                            Text(appState.hasCalendarPermission()
                                ? "已授权 · 今日 \(appState.calendarService.todayMeetings.count) 场日程"
                                : "仅本机只读日程与参会人，不上传云端")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.homeMuted)
                        }
                        Spacer()
                        if !appState.hasCalendarPermission() {
                            Button("授权日历") {
                                appState.enableCalendarSyncAndAuthorize()
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                        }
                        Toggle("", isOn: Binding(
                            get: { appState.persisted.calendarSyncEnabled },
                            set: { enabled in
                                if enabled && !appState.hasCalendarPermission() {
                                    appState.enableCalendarSyncAndAuthorize()
                                } else {
                                    appState.persisted.calendarSyncEnabled = enabled
                                    appState.refreshCalendarConfig()
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(palette.homeSwitchAccent)
                    }

                    if appState.persisted.calendarSyncEnabled {
                        if !appState.calendarService.availableCalendars.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("关注的日历（未选则读取全部）")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(palette.homeMuted)
                                FlowCalendarWrap(
                                    calendars: appState.calendarService.availableCalendars,
                                    selectedIDs: $appState.persisted.selectedCalendarIdentifiers
                                ) {
                                    appState.refreshCalendarConfig()
                                }
                            }
                        }

                        HStack {
                            Text("会前开听提醒")
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { appState.persisted.calendarPreAlertMinutes },
                                set: {
                                    appState.persisted.calendarPreAlertMinutes = $0
                                    appState.refreshCalendarConfig()
                                }
                            )) {
                                Text("提前 1 分钟").tag(1)
                                Text("提前 2 分钟").tag(2)
                                Text("提前 5 分钟").tag(5)
                                Text("提前 10 分钟").tag(10)
                            }
                            .labelsHidden()
                            .frame(width: 128)
                        }
                    }
                }

            case .codebase:
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("只读 CLI 引擎")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { appState.persisted.listenConfig.deepBrainCLICommand },
                            set: {
                                appState.persisted.listenConfig.deepBrainCLICommand = $0
                                appState.schedulePersist()
                            }
                        )) {
                            Text("Claude Code (plan)").tag("claude")
                            Text("Codex CLI (read-only)").tag("codex")
                            Text("Ollama CLI").tag("ollama")
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("绑定代码目录")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(appState.persisted.listenConfig.deepBrainWorkspacePath.isEmpty
                            ? "未绑定项目目录"
                            : appState.persisted.listenConfig.deepBrainWorkspacePath)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.homeMuted)
                        HStack(spacing: 8) {
                            Button("选择目录…") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = true
                                panel.canChooseFiles = false
                                panel.allowsMultipleSelection = false
                                panel.prompt = "绑定只读代码库"
                                if panel.runModal() == .OK, let url = panel.url {
                                    appState.persisted.listenConfig.deepBrainWorkspacePath = url.path
                                    appState.schedulePersist()
                                }
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))

                            if !appState.persisted.listenConfig.deepBrainWorkspacePath.isEmpty {
                                Button("清空") {
                                    appState.persisted.listenConfig.deepBrainWorkspacePath = ""
                                    appState.schedulePersist()
                                }
                                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 460)
        .background(palette.homeSurface)
        .foregroundStyle(palette.homeInk)
    }

    // MARK: - Helpers

    private func openUserSkillsDirectory() {
        let dir = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".tally/skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    private func importSkillMarkdown(runtime: CompanionAgentRuntime) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.prompt = "导入技能 (.md)"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let installed = try SkillCatalogLoader.installSkillFile(from: url)
                runtime.reloadCatalogs()
                runtime.setSkillEnabled(installed.id, enabled: true)
                skillStatusNote = "已添加技能「\(installed.name)」，可用 /\(installed.id) 调用"
            } catch {
                skillStatusNote = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    private func iconMetadata(for skill: AgentSkillDefinition) -> (symbol: String, tint: Color) {
        switch skill.id {
        case "interview-copilot": return ("bolt.fill", .orange)
        case "meeting-notes": return ("note.text", .blue)
        case "terminal-debugger": return ("terminal.fill", .purple)
        case "code-review": return ("magnifyingglass", .teal)
        case "prd-analyst": return ("rectangle.and.pencil.and.ellipsis", .indigo)
        case "humanize": return ("bubble.left.and.bubble.right.fill", .mint)
        case "arch": return ("square.3.layers.3d", .cyan)
        case "biz": return ("briefcase.fill", .brown)
        default:
            return skill.origin == .dingpinUser
                ? ("doc.text.fill", palette.homeAccent)
                : ("sparkles", .secondary)
        }
    }

    private func color(for state: MCPConnectionState) -> Color {
        switch state {
        case .connected: return .green
        case .idle: return .secondary
        case .connecting: return .yellow
        case .error: return .orange
        case .disabled: return .gray
        }
    }
}
