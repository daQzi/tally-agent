import AppKit
import TallyMeetingCore
import TallySharedUI
import SwiftUI
import UniformTypeIdentifiers

public enum ListenHubSection: String, CaseIterable, Identifiable {
    case notesAndExport
    case briefAndDictionary
    case knowledgeBase
    case pastMeetings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .notesAndExport: return "速记与导出"
        case .briefAndDictionary: return "背景卡与配置"
        case .knowledgeBase: return "本地知识库"
        case .pastMeetings: return "历史会议记忆"
        }
    }

    public var symbol: String {
        switch self {
        case .notesAndExport: return "note.text"
        case .briefAndDictionary: return "person.text.rectangle"
        case .knowledgeBase: return "books.vertical"
        case .pastMeetings: return "clock.arrow.circlepath"
        }
    }
}

/// 嵌入式听窗资料与历史面板：直接渲染在主工作台「听窗与纪要」子页签中，避免重复弹窗。
struct ListenHubEmbeddedContentView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable var coordinator: ListenSessionCoordinator
    let section: ListenHubSection
    var onOpenSettings: () -> Void

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: systemColorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let feedback = coordinator.exportFeedback {
                bannerRow(feedback, tint: .green) {
                    coordinator.exportFeedback = nil
                }
            } else if let err = coordinator.errorBanner {
                bannerRow(err, tint: .orange) {
                    coordinator.errorBanner = nil
                }
            }

            switch section {
            case .notesAndExport:
                HubNotesAndExportView(coordinator: coordinator, palette: palette)
            case .briefAndDictionary:
                HubBriefAndConfigView(coordinator: coordinator, palette: palette, onOpenSettings: onOpenSettings)
            case .knowledgeBase:
                HubKnowledgeBaseView(coordinator: coordinator, palette: palette)
            case .pastMeetings:
                HubPastMeetingsView(coordinator: coordinator, palette: palette)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bannerRow(_ text: String, tint: Color, onDismiss: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: tint == .green ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
            Spacer()
            Button("关闭", action: onDismiss)
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(tint.opacity(0.12))
    }
}

private struct HubNotesAndExportView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    @State private var quickTagDraft: String = ""

    var body: some View {
        Form {
            Section("本场随手速记 (Notepad)") {
                TextEditor(text: $coordinator.userNotepadText)
                    .font(.system(size: 13))
                    .frame(minHeight: 150)
                    .help("随时写下会议关键决策与思路，AI 生成回答、跟进邮件及导出 Obsidian 笔记时自动合并")

                HStack {
                    TextField("在时间轴插入一条【标记】备注并回车...", text: $quickTagDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            coordinator.addManualNote(quickTagDraft)
                            quickTagDraft = ""
                        }
                    Button("记录到时间轴") {
                        coordinator.addManualNote(quickTagDraft)
                        quickTagDraft = ""
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(quickTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("在实时对话历史中插入一条带当前时间戳的重点标记")
                }
            }

            Section("会议成果归档与分享") {
                HStack(spacing: 10) {
                    Button {
                        coordinator.saveObsidianMarkdownToDisk()
                    } label: {
                        Label("存为 Obsidian Markdown", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    .help("导出包含 YAML Frontmatter、速记、待办清单、AI 结论与完整时间戳对话的 Markdown 文档")

                    Button {
                        coordinator.copyMarkdownNoteToPasteboard()
                    } label: {
                        Label("复制全文 Markdown", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .help("复制整场纪要与转写内容到剪贴板")

                    Button {
                        coordinator.triggerQuickAction(.draftFollowUpEmail)
                    } label: {
                        Label("生成跟进邮件", systemImage: "envelope.badge")
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .help("根据讨论结论与待办一键起草发给对方或团队的跟进邮件（结果展示在听窗浮层中）")

                    Button {
                        coordinator.pushSummaryToWebhook()
                    } label: {
                        if coordinator.isPushingWebhook {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("推送 Webhook", systemImage: "paperplane")
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(coordinator.isPushingWebhook)
                    .help("直连推送纪要到你配置的飞书 / 企微 / Bark / Notion / Slack Webhook")
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct HubBriefAndConfigView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    var onOpenSettings: () -> Void

    @State private var briefDraft: String = ""
    @State private var dictInput: String = ""

    var body: some View {
        Form {
            Section("全局听窗与模型偏好") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("当前引擎：\(coordinator.activeEngineBadge)")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("回答篇幅、严格资料模式、语音引擎与热词统一在「偏好设置 → 听窗」调整")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("前往听窗设置…", action: onOpenSettings)
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
            }

            Section("会前背景卡（最多 8,000 字）") {
                TextEditor(text: $briefDraft)
                    .font(.system(size: 12.5))
                    .frame(minHeight: 110)
                    .onChange(of: briefDraft) { _, newValue in
                        if newValue.count > 8000 {
                            briefDraft = String(newValue.prefix(8000))
                        }
                    }
                    .help("粘贴面试简历要点、项目架构背景、客户名单或报价红线，AI 每次回答都会自动带着看")

                HStack {
                    Text("\(briefDraft.count) / 8000 字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空") {
                        briefDraft = ""
                        coordinator.savePreBriefNotes("")
                    }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    Button("保存背景卡") {
                        coordinator.savePreBriefNotes(briefDraft)
                    }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                }
            }

            Section("个人专有名词词典（提高识别准确度）") {
                HStack {
                    TextField("输入项目代号、类名或术语（逗号/空格分隔）...", text: $dictInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            coordinator.addDictionaryTerms(rawInput: dictInput)
                            dictInput = ""
                        }
                    Button("添加词条") {
                        coordinator.addDictionaryTerms(rawInput: dictInput)
                        dictInput = ""
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(dictInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("添加到苹果 SpeechRecognizer / SpeechAnalyzer 及 Whisper 热词提示中")
                }

                if !coordinator.customDictionaryTerms.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(coordinator.customDictionaryTerms, id: \.self) { term in
                            HStack(spacing: 4) {
                                Text(term).font(.caption).lineLimit(1)
                                Button {
                                    coordinator.removeDictionaryTerm(term)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            briefDraft = coordinator.preBriefNotes
        }
    }
}

private struct HubKnowledgeBaseView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    @State private var pasteTitle: String = ""
    @State private var pasteContent: String = ""

    var body: some View {
        Form {
            Section("导入本地资料到 SQLite FTS5") {
                HStack {
                    Button {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = false
                        panel.allowsMultipleSelection = true
                        var types: [UTType] = [.pdf, .plainText, .sourceCode]
                        if let md = UTType(filenameExtension: "md") {
                            types.append(md)
                        }
                        panel.allowedContentTypes = types
                        panel.prompt = "导入并建立索引"
                        if panel.runModal() == .OK {
                            coordinator.importKnowledgeFiles(urls: panel.urls)
                        }
                    } label: {
                        Label("导入 PDF / Markdown / TXT / 代码文件…", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                    .help("自动分块并写入本地 SQLite FTS5 全文检索引擎（支持中英文混合召回）")

                    Spacer()
                }

                TextField("直接粘贴文本标题（如：个人简历 / 产品白皮书）", text: $pasteTitle)
                TextEditor(text: $pasteContent)
                    .font(.system(size: 12))
                    .frame(height: 95)
                HStack {
                    Spacer()
                    Button("建立文本索引") {
                        coordinator.importPastedKnowledge(title: pasteTitle, content: pasteContent)
                        pasteTitle = ""
                        pasteContent = ""
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(pasteContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("已建立索引的本地资料（\(coordinator.knowledgeSources.count)）") {
                if coordinator.knowledgeSources.isEmpty {
                    Text("暂无本地资料。导入后在开会/面试提问时会自动匹配引用出处。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(coordinator.knowledgeSources) { src in
                        HStack {
                            Image(systemName: src.kind == "pdf" ? "doc.richtext" : "doc.text")
                                .foregroundStyle(.purple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(src.title).fontWeight(.medium)
                                Text("\(src.chunkCount) 个段落分块 · \(src.filePath)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                coordinator.deleteKnowledgeSource(id: src.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("从知识库中删除此文件索引")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct HubPastMeetingsView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索所有历史会议的原话（例如：网关延迟 / 报价 / Redis）...", text: Binding(
                    get: { coordinator.pastSearchQuery },
                    set: { coordinator.searchPastMeetings($0) }
                ))
                .textFieldStyle(.roundedBorder)
                .help("跨历史会议全文检索过往对话")
                Button("刷新") {
                    coordinator.retryHistory()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
            .padding(12)

            Divider()

            if let error = coordinator.saveError { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            if let error = coordinator.historyError {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Button("重试") { coordinator.retryHistory() }
                }
            }
            if coordinator.loadingLines || coordinator.loadingSessions { ProgressView().controlSize(.small) }
            if !coordinator.pastSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                List(coordinator.pastSearchHits) { hit in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(hit.windowTitle).fontWeight(.semibold)
                            Text(hit.speaker)
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(hit.speaker == "我" ? Color.mint.opacity(0.2) : Color.purple.opacity(0.2), in: Capsule())
                            Spacer()
                            Button("查看原文") { coordinator.openHit(hit) }.buttonStyle(.borderless)
                            Text(formatDate(hit.startedAt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(hit.content)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            } else {
                HSplitView {
                    List(selection: Binding(
                        get: { coordinator.selectedPastSessionID },
                        set: { newID in
                            if let newID, let found = coordinator.pastSessions.first(where: { $0.id == newID }) {
                                coordinator.selectPastSession(found)
                            }
                        }
                    )) {
                        ForEach(coordinator.pastSessions) { sess in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sess.windowTitle)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Text(formatDate(sess.startedAt))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    coordinator.deletePastSession(id: sess.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("删除该场历史会议与转写数据")
                            }
                            .tag(sess.id)
                        }
                        if coordinator.moreSessions {
                            Button("加载更多会议") { coordinator.reloadPastSessions(more: true) }
                                .disabled(coordinator.loadingSessions)
                        }
                    }
                    .frame(minWidth: 210, maxWidth: 250)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if let session = coordinator.selectedRecord {
                                Text("会议完整记录 · \(session.windowTitle)")
                                    .font(.headline)

                                if !session.notepadText.isEmpty {
                                    GroupBox("随手速记") {
                                        Text(session.notepadText)
                                            .font(.caption)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }

                                if !session.summaryMarkdown.isEmpty {
                                    GroupBox("最后一次 AI 结论") {
                                        Text(session.summaryMarkdown)
                                            .font(.caption)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }

                                Divider()

                                if coordinator.lineOffset > 0 {
                                    Button("上一页") { coordinator.pageLines(back: true) }
                                }
                                if coordinator.selectedPastSessionTranscripts.isEmpty && coordinator.historyError == nil && !coordinator.loadingLines {
                                    Text("该场会议暂无入库语音转写条目。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(coordinator.selectedPastSessionTranscripts) { row in
                                        HStack(alignment: .top, spacing: 8) {
                                            Text(row.formattedElapsedTime)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                            Text(row.resolvedSpeakerLabel)
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(row.speaker == .mic ? Color.mint.opacity(0.2) : Color.purple.opacity(0.2), in: Capsule())
                                            Text(row.text)
                                                .font(.caption)
                                                .textSelection(.enabled)
                                        }
                                        .background(row.id == coordinator.highlightedLine ? Color.yellow.opacity(0.22) : .clear)
                                    }
                                    if coordinator.moreLines {
                                        Button("下一页") { coordinator.pageLines(back: false) }
                                    }
                                }
                            } else if !coordinator.loadingLines && coordinator.historyError == nil {
                                Text("点击左侧任意一场历史会议即可查阅完整对方/我对话记录与速记。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 24)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(coordinator.selectedPastSessionTranscripts.first?.id)
                }
            }
        }
        .onAppear {
            coordinator.reloadPastSessions()
        }
    }

    private func formatDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: date)
    }
}
