import AppKit
import DingPinCore
import SwiftUI

struct StudioMaterialsButton: View {
    let app: AppState
    let session: PinSession
    @Binding var presented: Bool
    @State private var files: [KnowledgeSourceRecord] = []
    @State private var name = ""
    @State private var feedback = ""
    @AppStorage("studio.live.presets") private var presetsData = Data()

    private var runtime: CompanionAgentRuntime { app.companionAgentRuntime }
    private var options: LiveTaskOptions { session.workspace.options }
    private var presets: [String: LiveTaskOptions] {
        (try? JSONDecoder().decode([String: LiveTaskOptions].self, from: presetsData)) ?? [:]
    }

    var body: some View {
        let count = options.sources.count + options.tools.count + options.paths.count - session.workspace.excludedMaterials.count
        Button { presented.toggle() } label: {
            Label(count == 0 ? "资料" : "资料 · \(count)", systemImage: "at")
                .foregroundStyle(.white).font(.system(size: 13)).frame(minHeight: 28)
        }.buttonStyle(.plain).fixedSize()
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本轮资料").font(.headline)
                    Spacer()
                    Button("清空") { change { $0.sources = []; $0.tools = []; $0.paths = [] } }
                    Button("完成") { presented = false }
                }
                Picker("本轮技能", selection: Binding(get: { options.skillID }, set: { id in change { $0.skillID = id } })) {
                    Text("自动").tag("auto")
                    ForEach(runtime.enabledSkills) { Text($0.name).tag($0.id) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(session.workspace.excludedMaterials.sorted(), id: \.self) { key in
                            Button("恢复引用 · " + (session.workspace.materialNames[key] ?? "")) {
                                session.workspace.excludedMaterials.remove(key)
                                app.changeLiveOptions(options, session: session, refresh: true)
                            }
                        }
                        Button(action: attachPaths) { Label("引用文件或项目目录…", systemImage: "folder.badge.plus") }
                        ForEach(options.paths, id: \.self) { url in
                            HStack {
                                Text(url.lastPathComponent).lineLimit(1).help(url.path)
                                Spacer()
                                Button { change { $0.paths.removeAll { $0 == url } } } label: {
                                    Image(systemName: "xmark.circle")
                                }.help("取消引用")
                            }
                        }
                        Divider()
                        HStack {
                            Text("本地知识库").font(.headline)
                            Spacer()
                            Button("导入文档或代码…", action: importFiles)
                        }
                        ForEach(files) { file in
                            Toggle(file.title, isOn: selected(file.id, in: \.sources)).help(file.filePath)
                        }
                        Divider()
                        HStack {
                            Text("飞书、邮箱等只读查询").font(.headline)
                            Spacer()
                            Button { Task { await runtime.mcpClientManager.refreshAll() } } label: {
                                Image(systemName: "arrow.clockwise")
                            }.help("刷新已配置的插件")
                        }
                        let lookups = runtime.mcpClientManager.discoveredTools.filter(\.isWorkspaceLookup)
                        if runtime.mcpClientManager.isRefreshing {
                            ProgressView().controlSize(.small)
                        } else if lookups.isEmpty {
                            Text("暂无已连接的只读工具").foregroundStyle(.secondary)
                        }
                        ForEach(lookups) { tool in
                            Toggle("\(tool.serverName) · \(tool.toolName)", isOn: selected(tool.qualifiedName, in: \.tools))
                                .help(tool.description)
                        }
                        if (!options.tools.isEmpty || !options.paths.isEmpty) && app.persisted.listenConfig.preferredProvider != .openAICompatible {
                            Text("当前模型不支持工具调用，请改用知识库或支持工具的模型").foregroundStyle(.secondary)
                        }
                        Button("管理技能与插件…") { presented = false; app.openSettings(initialSection: .aiModel) }
                        if !feedback.isEmpty { Text(feedback).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 202)
                Divider()
                HStack {
                    TextField("组合名称", text: $name)
                    Button("保存") { savePreset() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Menu("套用") {
                        ForEach(presets.keys.sorted(), id: \.self) { key in
                            Button(key) {
                                guard var saved = presets[key] else { return }
                                saved.sources.formIntersection(files.map(\.id))
                                app.changeLiveOptions(saved, session: session)
                                name = key
                            }
                        }
                    }.fixedSize().disabled(presets.isEmpty)
                    if presets[name] != nil {
                        Button { savePreset(remove: true) } label: { Image(systemName: "trash") }.help("删除组合")
                    }
                }
            }.padding(16).frame(width: 344).onAppear(perform: reload)
                .task { await runtime.mcpClientManager.prepareForAgent() }
        }
    }

    private func savePreset(remove: Bool = false) {
        var saved = presets
        saved[name.trimmingCharacters(in: .whitespaces)] = remove ? nil : options
        if let encoded = try? JSONEncoder().encode(saved) { presetsData = encoded }
        feedback = remove ? "已删除组合" : "已保存本轮任务、技能和资料选择"
    }

    private func change(_ mutate: (inout LiveTaskOptions) -> Void) {
        var next = options
        mutate(&next)
        app.changeLiveOptions(next, session: session)
    }

    private func selected(_ id: String, in path: WritableKeyPath<LiveTaskOptions, Set<String>>) -> Binding<Bool> {
        Binding(get: { options[keyPath: path].contains(id) }, set: { on in
            change { value in
                if on { value[keyPath: path].insert(id) } else { value[keyPath: path].remove(id) }
            }
        })
    }

    private func reload() { files = (try? app.knowledgeStore?.listKnowledgeSources()) ?? [] }

    private func attachPaths() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "引用"
        guard panel.runModal() == .OK else { return }
        change { next in
            for url in panel.urls where !next.paths.contains(url) { next.paths.append(url) }
        }
    }

    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, let store = app.knowledgeStore else { return }
        let urls = panel.urls
        feedback = "正在导入…"
        Task {
            let ids = await Task.detached(priority: .utility) {
                urls.compactMap { try? LocalKnowledgeIndexer.importFile(at: $0, into: store).id }
            }.value
            reload()
            change { $0.sources.formUnion(ids) }
            feedback = "已导入并选中 \(ids.count)/\(urls.count) 份资料"
        }
    }
}
