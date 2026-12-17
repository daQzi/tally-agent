import AppKit
import DingPinCore
import SwiftUI

struct BotHomeView: View {
    let host: AppState
    let palette: PrismPalette
    private var center: BotCenter { host.bots }
    private var current: BotArtifact? {
        if center.composing { return nil }
        return center.conversations.first { $0.id == center.selectedID }
    }
    var body: some View {
        @Bindable var store = center
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if !store.message.isEmpty {
                    HStack {
                        Label(store.message, systemImage: "exclamationmark.triangle").font(.callout)
                        Spacer(); Button("关闭") { store.message = "" }.controlSize(.small)
                    }
                } else if !store.quick.alert.isEmpty {
                    Text(store.quick.alert).font(.callout).foregroundStyle(palette.homeMuted)
                }
                if let draft = store.draft {
                    BotEditor(host: host, profile: draft, initial: store.initialPin, focus: store.draftFocus).id(draft.id)
                } else if store.choosingWindows, let profile = store.proposed {
                    BotScopeView(host: host, profile: profile)
                } else if store.showLibrary {
                    BotLibrary(center: store)
                } else if store.showInbox {
                    BotInbox(host: host, palette: palette)
                } else if let file = current {
                    BotDetail(host: host, file: file, run: center.runs.first { $0.id == file.id }).id(file.id)
                } else {
                    welcome
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(18)
            Divider()
            BotQuickStrip(host: host)
        }.foregroundStyle(palette.homeInk)
        .alert("只读取一次窗口文字？", isPresented: $store.confirmSnapshot) {
            Button("取消", role: .cancel) {}
            Button("只问这一次") {
                store.dialogue.send(store.composeText.trimmingCharacters(in: .whitespacesAndNewlines), in: nil, host: host, once: store.sourceWindows)
            }
        } message: {
            Text("\(store.dialogue.model(for: nil, host: host)) 将收到以下窗口的当前文字，不采集声音：\n" + store.sourceWindows.map(\.title).joined(separator: "、"))
        }
        .onAppear {
            if !store.composing && store.selectedID == nil && !store.showInbox {
                store.selectedID = store.runs.first?.id
            }
        }
    }
    private var welcome: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            VStack(spacing: 9) {
                Text(L10n.tr("app.promise", default: "帮我看着，有事叫我，重要的帮我记下来。"))
                    .font(.system(size: 25, weight: .medium)).multilineTextAlignment(.center).minimumScaleFactor(0.76).lineLimit(1)
                Text(L10n.tr("app.tagline", default: "给重要窗口，装一盏哨灯。"))
                    .font(.system(size: 14)).foregroundStyle(palette.homeMuted)
            }
            BotComposer(host: host)
            if center.conversations.isEmpty {
                Text("点右侧应用关注最前面的窗口，在详情里改规则。拖动左侧对话即可归类。")
                    .font(.callout).foregroundStyle(palette.homeMuted)
            }
            if !center.askOnly {
                VStack(spacing: 12) {
                    HStack {
                        if let selected = center.composition {
                            Button {
                                if center.composeText == selected.defaultFocus || center.composeText == selected.purpose { center.composeText = "" }
                                center.composition = nil
                            } label: {
                                Label("已选 · " + selected.name, systemImage: "xmark.circle")
                            }.help("清除 Bot")
                        } else { Text("从一个 Bot 开始") }
                        Spacer()
                        Button { center.showLibrary = true } label: { HStack { Text("全部 Bot"); Image(systemName: "chevron.right") } }
                    }.foregroundStyle(palette.homeMuted).buttonStyle(.plain)
                    HStack(spacing: 8) {
                        ForEach(["coding", "meeting", "interview", "messages"], id: \.self) { id in
                            if let item = BotTemplate.catalog.first(where: { $0.id == id }) {
                                let active = center.composition?.templateID == id
                                Button { center.compose(BotProfile(item)) } label: {
                                    Label(["coding":"编程进度", "meeting":"会议纪要", "interview":"面试辅助", "messages":"重要消息"][id] ?? item.name, systemImage: item.symbol)
                                        .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 36)
                                        .background(active ? palette.homeAccent : palette.homeSurface, in: .rect(cornerRadius: 9))
                                        .foregroundStyle(active ? palette.homeAccentInk : palette.homeInk)
                                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(palette.homeBorder) }
                                }.buttonStyle(.plain).help(item.purpose)
                            }
                        }
                    }
                }
            }
            Menu {
                Button("不放入项目") { center.project = "" }
                ForEach(center.projects, id: \.self) { name in Button(name) { center.project = name } }
            } label: { Label(center.project.isEmpty ? "不放入项目" : center.project, systemImage: "folder") }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(palette.homeMuted)
            Spacer(minLength: 16)
        }.frame(maxWidth: 624).frame(maxWidth: .infinity)
    }
}

private extension String { var nilIfEmptyBot: String? { isEmpty ? nil : self } }

struct BotInbox: View {
    let host: AppState
    let palette: PrismPalette
    @State private var history = false
    private var center: BotCenter { host.bots }
    var body: some View {
        let events = history ? center.conversations.flatMap(\.events).filter { $0.handled == true }.sorted { $0.at > $1.at } : center.unread
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("提醒", selection: $history) {
                    Text("新提醒 \(center.pendingCount)").tag(false); Text("已读").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
                Spacer()
                Button(history ? "清空已读" : "全部已读") {
                    center.updateInbox(Set(events.map(\.id)), clearViewed: history)
                }.disabled(events.isEmpty)
                    .help(history ? "仅清空已读提醒，保留对话、时间线和笔记" : "将当前所有新提醒移到已读")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(events) { event in
                        HStack {
                            Button { center.open(event: event.id) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(event.source + " · " + event.at.formatted()).font(.caption).foregroundStyle(palette.homeMuted)
                                    Text(event.previewText).multilineTextAlignment(.leading).lineLimit(3)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help("查看对话")
                            if center.canVisit(event) {
                                Button { center.visit(event) } label: { Image(systemName: "arrow.up.forward.square") }
                                    .help("返回原窗").accessibilityLabel("返回原窗")
                            }
                        }.padding(12).background(palette.homeSurface, in: .rect(cornerRadius: 10))
                    }
                    if events.isEmpty { Text(history ? "还没有查看过的提醒" : "没有新提醒").foregroundStyle(palette.homeMuted) }
                    if !history {
                        ForEach(center.runs) { run in
                            Button { center.open(run.id) } label: {
                                Label(run.artifact.app + " · " + run.profile.name + " · " + run.status, systemImage: run.paused ? "pause.circle" : "eye")
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

struct BotCompactList: View {
    let host: AppState
    let collapse: () -> Void
    var body: some View {
        let center = host.bots
        let alerts = center.unread
        VStack(spacing: 12) {
            HStack {
                Text(center.readout).font(.headline); Spacer()
                if !alerts.isEmpty {
                    Button("全部已读") { center.updateInbox(Set(alerts.map(\.id))) }.controlSize(.small)
                }
                Button { collapse() } label: { Image(systemName: "chevron.up") }.accessibilityLabel("收起")
            }.padding(14).foregroundStyle(BrushedReelTokens.light.readout).background(BrushedReelTokens.light.strip)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(alerts) { event in
                        let available = center.canVisit(event)
                        Button { collapse(); center.visit(event) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Label(event.source, systemImage: "bell").font(.headline).lineLimit(1)
                                    Spacer(); Text(event.at, style: .time).font(.caption)
                                    Image(systemName: available ? "arrow.up.forward.square" : "clock.arrow.circlepath")
                                }
                                Text(event.previewText).lineLimit(2).multilineTextAlignment(.leading)
                            }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(available ? "返回原窗" : "查看当时的记录")
                    }
                    if alerts.isEmpty { Text("暂无新提醒").foregroundStyle(.secondary) }
                }.padding(.horizontal, 16)
            }
            Button("在工作台查看全部提醒") { collapse(); center.showReminders() }
                .buttonStyle(.link).padding(.bottom, 14)
        }
    }
}

private struct BotDetail: View {
    let host: AppState
    let file: BotArtifact
    let run: BotRun?
    @State private var tab = 0
    @State private var change = false
    @State private var newFocus = ""
    @State private var expandedEventIDs: Set<UUID> = []
    @State private var showAllHistory = false
    @State private var inspectedEvent: ObservationEvent? = nil
    @State private var rebindingPinID: UUID? = nil
    @State private var timelineFilter: TimelineFilter = .all
    @State private var timelineNewestFirst = false
    @State private var showFramesGrid = true
    @State private var showLatestTranscript = false
    private var details: Bool { center.showDetails }
    private var center: BotCenter { host.bots }

    private enum TimelineFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case audio = "声音"
        case frames = "画面"
        case alerts = "提醒"
        var id: String { rawValue }
    }

    private func isAudioEvent(_ event: ObservationEvent) -> Bool {
        event.source.hasSuffix("声音") || event.source == "麦克风"
    }

    private func matchesTimelineFilter(_ event: ObservationEvent, filter: TimelineFilter) -> Bool {
        switch filter {
        case .all: return true
        case .audio: return isAudioEvent(event)
        case .frames: return event.image != nil
        case .alerts: return event.handled != nil
        }
    }

    private enum FeedItem: Identifiable {
        case event(ObservationEvent)
        case exchange(BotExchange)

        var id: String {
            switch self {
            case let .event(e): return "ev-\(e.id.uuidString)"
            case let .exchange(x): return "ex-\(x.id.uuidString)"
            }
        }

        var at: Date {
            switch self {
            case let .event(e): return e.at
            case let .exchange(x): return x.at
            }
        }
    }

    var body: some View {
        Group {
            if details {
                detailPage
            } else {
                conversation
            }
        }
        .alert("修改关注要求", isPresented: $change) {
            TextField("只改变接下来关注的内容", text: $newFocus)
            Button("取消", role: .cancel) {}
            Button("保存要求") { run?.changeFocus(newFocus) }.disabled(newFocus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("只修改后续提醒，已选择的窗口不变。") }
        .sheet(item: $inspectedEvent) { event in
            evidenceInspectionSheet(event)
        }
        .sheet(isPresented: Binding(get: { rebindingPinID != nil }, set: { if !$0 { rebindingPinID = nil } })) {
            if let targetID = rebindingPinID, let run {
                BotWindowPickerSheet(
                    host: host,
                    lockedBundleID: run.bundle,
                    title: "重选关注窗口",
                    onSelect: { window in
                        host.pinWindow(window, observationOnly: true)
                        if let pin = host.sessions.first(where: { $0.record.source.windowID == window.windowID && $0.record.source.bundleID == window.bundleID }) {
                            host.syncLiveWindowTitle(for: pin)
                            Task { @MainActor in
                                for _ in 0..<30 where !pin.captureState.isHealthyStreaming {
                                    try? await Task.sleep(for: .milliseconds(100))
                                }
                                run.replace(targetID, with: pin)
                                center.releaseUnused()
                            }
                        }
                    },
                    onUseSystemPicker: {
                        host.chooseBotWindow { pin in
                            Task { @MainActor in
                                for _ in 0..<30 where !pin.captureState.isHealthyStreaming {
                                    try? await Task.sleep(for: .milliseconds(100))
                                }
                                run.replace(targetID, with: pin)
                                center.releaseUnused()
                            }
                        }
                    }
                )
            }
        }
    }

    private var alertEvents: [ObservationEvent] {
        file.events.filter { $0.handled != nil }
    }

    private var latestEventID: UUID? {
        alertEvents.last?.id
    }

    private func isEventExpanded(_ event: ObservationEvent) -> Bool {
        event.isPending || event.id == latestEventID || event.id == center.eventID || expandedEventIDs.contains(event.id)
    }

    private var conversation: some View {
        let alerts = alertEvents
        let collapsedHistory = alerts.filter { !isEventExpanded($0) }
        let hiddenHistoryIDs: Set<UUID> = (!showAllHistory && collapsedHistory.count > 5)
            ? Set(collapsedHistory.dropLast(5).map(\.id))
            : []
        let visibleEvents = alerts.filter { !hiddenHistoryIDs.contains($0.id) }

        let tagged: [(order: Int, item: FeedItem)] =
            visibleEvents.enumerated().map { ($0.offset, .event($0.element)) } +
            file.exchanges.enumerated().map { (visibleEvents.count + $0.offset, .exchange($0.element)) }
        let earliestVisibleAlertAt = visibleEvents.map(\.at).min() ?? .distantPast
        let lifecycleEvents = file.events.filter {
            $0.severity == "lifecycle" && $0.handled == nil && (hiddenHistoryIDs.isEmpty || $0.at >= earliestVisibleAlertAt)
        }
        let allTagged: [(order: Int, item: FeedItem)] =
            tagged +
            lifecycleEvents.enumerated().map { (visibleEvents.count + file.exchanges.count + $0.offset, .event($0.element)) }
        let feedItems = allTagged.sorted { lhs, rhs in
            if lhs.item.at != rhs.item.at { return lhs.item.at < rhs.item.at }
            return lhs.order < rhs.order
        }.map(\.item)
        let spansMultipleDaysOrPast: Bool = {
            guard let firstAt = feedItems.first?.at else { return false }
            if !Calendar.current.isDateInToday(firstAt) { return true }
            return feedItems.dropFirst().contains { !Calendar.current.isDate($0.at, inSameDayAs: firstAt) }
        }()

        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(file.title).font(.title2).lineLimit(2).id("top")
                        Spacer()
                        if !file.isConversation {
                            Button("时间线") { tab = 1; center.showDetails = true }.controlSize(.small)
                            if let section = file.noteSection {
                                Button(section.rawValue) { tab = 2; center.showDetails = true }.controlSize(.small)
                            }
                        }
                    }
                    if let run {
                        controls(run)
                    } else if file.isPersistent && !file.isExplicitlyArchived {
                        HStack(spacing: 8) {
                            Label("\(file.app) · 已停止", systemImage: "pause.circle")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("继续关注") {
                                center.resumeDormant(file, host: host)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Menu {
                                Button("归档此记录") { center.markArchived(file.id) }
                                Button("归档并新建会话") { center.archiveAndStartNew(file, host: host) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help("会话操作")
                        }
                    } else if !file.isConversation {
                        HStack {
                            Text("\(file.app) · \(file.isExplicitlyArchived ? "已归档" : "已结束") · \(file.started.formatted())")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if file.isExplicitlyArchived, let bundle = file.effectiveBundleID, let templateID = file.recipe?.templateID {
                                Button("新建关注") {
                                    center.quick.launch(
                                        BotQuickItem(bundle: bundle, name: file.app, templateID: templateID),
                                        host: host,
                                        edit: true,
                                        newTask: true,
                                        focus: file.focus ?? "",
                                        project: file.project ?? ""
                                    )
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    if let run, run.profile.templateID == "page", run.profile.local {
                        let targets = run.profile.keywords.isEmpty ? run.profile.template?.terms ?? [] : run.profile.keywords
                        Button { tab = 0; center.showDetails = true } label: {
                            Label("只看：" + targets.joined(separator: "、") + " · 修改条件", systemImage: "slider.horizontal.3")
                                .lineLimit(2).multilineTextAlignment(.leading)
                        }.buttonStyle(.link)
                    } else if let goal = file.focus?.nilIfEmptyBot ?? file.recipe?.purpose {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label("关注目标：\(goal)", systemImage: "target")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(3)
                            Spacer(minLength: 4)
                            if let run, !run.finishing {
                                Button("修改") { newFocus = run.focus; change = true }
                                    .buttonStyle(.link)
                                    .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.secondary.opacity(0.07), in: .rect(cornerRadius: 9))
                    }
                    if !file.isConversation {
                        let audioEvents = file.events.filter(isAudioEvent)
                        let frameEvents = file.events.filter { $0.image != nil }
                        if !file.events.isEmpty || run != nil {
                            captureSummaryStrip(audioEvents: audioEvents, frameCount: frameEvents.count)
                        }
                    }
                    if let run, run.profile.mode == "realtime", center.eventID == nil {
                        BotLiveQuestion(run: run)
                    }

                    if !hiddenHistoryIDs.isEmpty {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showAllHistory = true }
                            } label: {
                                Label("展开更早的 \(hiddenHistoryIDs.count) 条历史提醒", systemImage: "clock.arrow.circlepath")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(.secondary.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                    }

                    ForEach(Array(feedItems.enumerated()), id: \.element.id) { index, feedItem in
                        let showDayHeader = index == 0
                            ? spansMultipleDaysOrPast
                            : !Calendar.current.isDate(feedItems[index - 1].at, inSameDayAs: feedItem.at)
                        if showDayHeader {
                            dayDivider(feedItem.at)
                        }
                        switch feedItem {
                        case let .event(event) where event.severity == "lifecycle" && event.handled == nil:
                            lifecycleDivider(event)
                                .id(event.id)
                        case let .event(event):
                            if isEventExpanded(event) {
                                expandedEventCard(event, reader: reader)
                                    .id(event.id)
                            } else {
                                compactEventRow(event)
                                    .id(event.id)
                            }
                        case let .exchange(turn):
                            VStack(alignment: .leading, spacing: 8) {
                                questionBubble(turn.question)
                                MarkdownRichTextView(markdown: turn.response, ivoryInk: .primary)
                                HStack(spacing: 4) {
                                    Text(turn.model)
                                    Text("·")
                                    Text(turn.at.formatted(date: .omitted, time: .shortened))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .id(turn.id)
                        }
                    }

                    if file.hasNotes {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label(file.recipe?.mode == "realtime" ? "面试复盘" : "课程/会议笔记", systemImage: "note.text")
                                    .font(.headline)
                                Spacer()
                                Button("查看完整笔记") { tab = 2; center.showDetails = true }
                                    .controlSize(.small)
                            }
                            MarkdownRichTextView(markdown: file.notes, ivoryInk: .primary, collapsible: true, collapsedBlockLimit: 8)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.background, in: .rect(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                        }
                    }

                    if let pending = center.dialogue.questions[file.id] {
                        questionBubble(pending)
                        MarkdownRichTextView(markdown: center.dialogue.streaming[file.id]?.nilIfEmptyBot ?? "正在思考…", ivoryInk: .primary)
                    }

                    if let run, !run.paused {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color.green.opacity(0.85))
                                .frame(width: 7, height: 7)
                            Text(run.profile.audio
                                 ? "正在听 \(file.app) · 重要内容会记在这里"
                                 : "正在关注 \(file.app) · 有新动态会自动出现在这里")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if file.pending.count > 1 {
                                let visible = Set(file.pending.map(\.id))
                                Button("本对话 \(visible.count) 条全部已读") {
                                    center.updateInbox(visible, record: file.id)
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(.top, 2)
                    } else if feedItems.isEmpty, let run, run.paused {
                        Label("已暂停关注", systemImage: "pause.circle")
                            .foregroundStyle(.secondary)
                    }

                    Color.clear.frame(height: 1).id("bottom")
                }.padding(.horizontal, 4).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: center.eventID, initial: true) { _, targetID in
                guard let targetID else { return }
                expandedEventIDs.insert(targetID)
                showAllHistory = true
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.2)) {
                        reader.scrollTo(targetID, anchor: .center)
                    }
                }
            }
            .onChange(of: alerts.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: center.dialogue.streaming[file.id]) { _, _ in
                reader.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: file.exchanges.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo("bottom", anchor: .bottom) }
            }
            BotComposer(host: host, file: file)
                .id(file.id)
        }
    }

    private func statusDotColor(for event: ObservationEvent) -> Color {
        switch event.severity {
        case "critical": return .red
        case "warning": return .orange
        case "success": return .green
        default: return event.isPending ? .accentColor : .secondary.opacity(0.6)
        }
    }

    private func expandedEventCard(_ event: ObservationEvent, reader: ScrollViewProxy) -> some View {
        let dotColor = statusDotColor(for: event)
        let titleText = event.title ?? (file.app + " · " + (event.isPending ? "窗口提醒" : event.handled == true ? "窗口提醒 · 已查看" : "当时的记录"))
        let isHighlighted = event.isPending || event.id == center.eventID
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                Text(titleText)
                    .font(.headline)
                    .lineLimit(1)
                Text(event.isPending ? "未读" : "已查看")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(event.isPending ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((event.isPending ? Color.accentColor : Color.secondary).opacity(0.12), in: Capsule())
                Spacer(minLength: 6)
                Text(event.at.formatted(date: .omitted, time: .shortened))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            MarkdownRichTextView(markdown: event.bodyMarkdown, ivoryInk: .primary, collapsible: true)

            Text(event.source + " · " + event.at.formatted())
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if let pin = host.sessions.first(where: { $0.id == event.pinID }), run?.canOpen(pin) == true {
                    Button("打开原窗") {
                        if event.isPending { center.visit(event) }
                        else { host.locateSource(for: pin.id, acknowledge: false) }
                    }.buttonStyle(.borderedProminent)
                } else if event.isPending {
                    Button("移到历史") { center.handle(record: file.id, event: event.id) }
                }
                Button("追问这条") {
                    center.eventID = event.id
                    if (center.dialogue.drafts[file.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let label = event.title ?? event.source
                        center.dialogue.drafts[file.id] = "针对「\(label)」（\(event.at.formatted(date: .omitted, time: .shortened))），请帮我解读要点或确认下一步："
                    }
                    withAnimation(.easeOut(duration: 0.18)) { reader.scrollTo("bottom", anchor: .bottom) }
                }
                if event.isPending {
                    Button("标为已读") { center.handle(record: file.id, event: event.id, done: true) }
                } else if event.handled == true {
                    Button("标为未读") { center.handle(record: file.id, event: event.id, done: false) }
                }
                if !event.isPending && event.id != latestEventID {
                    Spacer(minLength: 4)
                    Button("收起") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            _ = expandedEventIDs.remove(event.id)
                            if center.eventID == event.id { center.eventID = nil }
                        }
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                }
            }

            if let frame = file.nearbyFrame(for: event), let path = frame.image, !path.contains("/"), path.hasSuffix(".jpg"),
               let image = NSImage(contentsOf: file.folder.appendingPathComponent(path)) {
                if frame.at != event.at { Text("附近的画面 · " + frame.at.formatted()).font(.caption) }
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 270).accessibilityLabel(frame.source)
            } else if file.recipe?.pictures == true {
                Text("这一刻没有可确认的画面").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isHighlighted ? dotColor.opacity(0.42) : .secondary.opacity(0.25), lineWidth: isHighlighted ? 1.1 : 0.9)
        }
    }

    private func compactEventRow(_ event: ObservationEvent) -> some View {
        let dotColor = statusDotColor(for: event)
        let titleText = event.title ?? event.source
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                _ = expandedEventIDs.insert(event.id)
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 3) {
                    Circle()
                        .fill(dotColor.opacity(0.85))
                        .frame(width: 7, height: 7)
                        .padding(.top, 5)
                    Rectangle()
                        .fill(.secondary.opacity(0.18))
                        .frame(width: 1.5)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(event.at.formatted(date: .omitted, time: .shortened))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(titleText)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(event.previewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 9))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    private func dayDivider(_ date: Date) -> some View {
        let label: String = {
            let cal = Calendar.current
            if cal.isDateInToday(date) { return "今天" }
            if cal.isDateInYesterday(date) { return "昨天" }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "zh_CN")
            fmt.dateFormat = cal.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
            return fmt.string(from: date)
        }()
        return HStack {
            Spacer()
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(.secondary.opacity(0.08), in: Capsule())
            Spacer()
        }
        .padding(.top, 2)
    }

    private func lifecycleDivider(_ event: ObservationEvent) -> some View {
        HStack(spacing: 8) {
            VStack { Divider() }
            Text("\(event.at.formatted(date: .omitted, time: .shortened)) · \(event.text)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.secondary.opacity(0.08), in: Capsule())
            VStack { Divider() }
        }
        .padding(.vertical, 2)
    }

    private func questionBubble(_ text: String) -> some View {
        Text(text).textSelection(.enabled).padding(11)
            .background(.secondary.opacity(0.12), in: .rect(cornerRadius: 12))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
    @ViewBuilder private func controls(_ run: BotRun) -> some View {
        HStack {
            Text("\(file.app) · \(run.targets.count - run.missingPins.count)/\(run.targets.count) 窗 · \(run.status)")
            Spacer()
            if !run.finishing {
                if run.profile.mode == "realtime" { Button("打开浮窗") { run.showCue() } }
                if run.profile.isPersistent {
                    Button(run.paused ? "继续关注" : "暂停关注") {
                        if run.paused {
                            if run.missingPins.isEmpty { run.resume() }
                            if run.paused { center.resumeDormant(file, host: host) }
                        } else {
                            run.pause("已暂停")
                        }
                    }
                    Menu {
                        Button("停止关注并释放窗口") { center.stopPersistent(run) }
                        Divider()
                        Button("归档并新建会话") { center.archiveAndStartNew(file, host: host) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("会话操作")
                } else {
                    Button(run.paused ? "继续" : "暂停") { if run.paused { run.resume() } else { run.pause() } }
                    Button(run.profile.mode == "realtime" ? "结束并复盘" : "结束") { center.finish(run) }
                }
            }
        }
        if !run.error.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(run.error)
                    .font(.callout)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.orange.opacity(0.10), in: .rect(cornerRadius: 10))
        }
        if run.paused && run.titleChangedPins.isEmpty && (run.status.contains("来源已变化") || !run.missingPins.isEmpty) {
            HStack(spacing: 8) {
                Label(run.status.isEmpty ? "窗口来源已变化" : run.status, systemImage: "macwindow.badge.plus")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重选窗口") {
                    rebindingPinID = run.missingPins.first ?? run.primary
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        ForEach(run.titleChangedPins.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { pinID in
            if let liveTitle = run.titleChangedPins[pinID] {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("浏览器标题已变更为「\(liveTitle)」· 已暂停采样")
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    Button("重选窗口") {
                        rebindingPinID = pinID
                    }
                    .controlSize(.small)
                    Button("继续关注当前页") {
                        run.acceptChangedBrowserTitle(for: pinID)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: .rect(cornerRadius: 10))
            }
        }
        if run.profile.supports("sessionRows") { Text("只看可见会话。蓝点表示新动态，不能证明验证通过。").font(.callout).foregroundStyle(.secondary) }
        if (details && tab == 0) || !run.missingPins.isEmpty {
            ForEach(run.targets.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                HStack {
                    Text(run.titles[id] ?? file.app).lineLimit(1)
                    if let at = run.lastSeen[id] { Text(at, style: .time).font(.caption).monospacedDigit() }
                    Spacer()
                    if run.missingPins.contains(id) {
                        Text("看不到了").foregroundStyle(.secondary)
                        Button("重选") { rebindingPinID = id }.controlSize(.small)
                    } else {
                        if !run.paused && run.profile.screen { Button("标记画面") { run.manual.insert(id) } }
                        Button("重选") { rebindingPinID = id }.controlSize(.small)
                        Button("原窗") { host.locateSource(for: id) }
                    }
                }
            }
        }
    }
}

private struct BotLibrary: View {
    let center: BotCenter
    @State private var search = ""
    var body: some View {
        VStack {
            HStack {
                Text("我的 Bot").font(.title2); Spacer()
                Button("新建 Bot") {
                    guard let item = BotTemplate.catalog.first(where: { $0.id == "region" }) else { return }
                    var custom = BotProfile(item); custom.name = ""; edit(custom)
                }
                Button("返回对话") { center.closePanels() }
            }
            TextField("查找名称、应用或用途", text: $search)
            List {
                ForEach(center.profiles.filter { matches($0.name + $0.purpose) }) { profile in
                    HStack {
                        Text(profile.name); Spacer()
                        Button("使用") { center.compose(profile) }
                        Button("编辑") { edit(profile) }
                        Button("复制") { var copy = profile.reusableCopy; copy.name += " · 副本"; edit(copy) }
                    }
                }
                Section("内置 Bot") {
                    ForEach(BotTemplate.catalog.filter { matches($0.name + $0.apps + $0.purpose) }) { item in
                        HStack {
                            VStack(alignment: .leading) { Label(item.name, systemImage: item.symbol); Text(item.purpose).font(.caption).foregroundStyle(.secondary) }
                            Spacer(); Button("使用") { center.compose(BotProfile(item)) }
                        }.padding(.vertical, 4)
                    }
                }
            }
        }.padding(8).frame(maxWidth: 700).frame(maxWidth: .infinity)
    }
    private func matches(_ value: String) -> Bool { search.isEmpty || value.localizedCaseInsensitiveContains(search) }
    private func edit(_ profile: BotProfile) { center.editingRecipe = true; center.edit(profile, focus: profile.defaultFocus ?? "") }
}

private struct BotEditor: View {
    let host: AppState
    @State var profile: BotProfile
    let initial: UUID?
    @State var focus: String
    @State private var selected: Set<UUID> = []
    @State private var expanded = false
    @State private var advanced = false
    @State private var remember = false
    @State private var available: [WindowIdentity] = []
    @State private var showWindowPicker = false
    private func dismiss() { host.bots.closePanels() }
    @State private var allowAI = false
    @State private var userSelectedMode = false
    @State private var autoSwitchedToHybrid = false
    var pins: [PinSession] { host.sessions.filter(\.botSelectable) }
    private var ready: Bool {
        !chosen.isEmpty && chosen.count == selected.count && profile.ready && (profile.local || allowAI) &&
        chosen.allSatisfy { $0.botEligible && $0.captureState.isHealthyStreaming &&
            !$0.record.watchConfig.hasAnyActiveRule && $0.listenCoordinator?.isListening != true }
    }
    private func choose(_ pin: PinSession) {
        guard pin.botSelectable else { host.bots.message = "这个窗口不可用，请选择其他应用窗口。"; return }
        let app = pin.record.source.bundleID
        if chosen.first?.record.source.bundleID != app { selected.removeAll() }
        allowAI = false
        host.bots.message = ""; selected.insert(pin.id)
    }
    private var configured: BotProfile {
        var copy = profile
        copy.apps.formUnion(chosen.map { $0.record.source.bundleID })
        copy.defaultFocus = focus
        copy.mic = profile.audio && profile.mic; copy.pictures = profile.screen && profile.pictures
        return copy
    }
    private func syncAutoHybridForFocus() {
        guard !host.bots.editingRecipe, !host.bots.quickDraft, !userSelectedMode,
              profile.mode != "realtime", host.hasConfiguredAIModel else { return }
        let intent = WatchIntentSpec.compile(
            focus: focus,
            templateID: profile.templateID,
            templatePurpose: profile.template?.purpose ?? ""
        )
        if intent.wantsSemanticAI && profile.local {
            profile.mode = "adaptive"
            allowAI = true
            autoSwitchedToHybrid = true
        } else if !intent.wantsSemanticAI && autoSwitchedToHybrid && profile.mode == "adaptive" {
            profile.mode = "local"
            autoSwitchedToHybrid = false
        }
    }
    var chosen: [PinSession] { pins.filter { selected.contains($0.id) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(host.bots.editingRecipe ? "编辑 Bot" : profile.mode == "realtime" ? "开始面试辅助" : "开始前，确认一下").font(.title3)
                Picker("Bot", selection: Binding(get: { profile.templateID }, set: { key in
                    if let t = BotTemplate.catalog.first(where: { $0.id == key }) {
                        var replacement = BotProfile(t)
                        if host.bots.editingRecipe { replacement.id = profile.id }
                        if !profile.name.isEmpty && profile.name != profile.template?.name { replacement.name = profile.name }
                        profile = replacement; focus = ""; allowAI = false; userSelectedMode = false; autoSwitchedToHybrid = false
                    }
                })) {
                    ForEach(BotTemplate.catalog) { Text($0.name).tag($0.id) }
                }.frame(maxWidth: 215)
                Spacer()
                if !host.bots.editingRecipe {
                    Button("添加窗口") { showWindowPicker = true }
                }
            }
            Text("\(profile.template?.apps ?? "")  ·  \(profile.template?.output ?? "")").foregroundStyle(.secondary)
            Form {
                Section(host.bots.editingRecipe ? "保存做法，使用时再选窗口" : "只查看这些窗口 · 同一应用可多选") {
                    if !host.bots.editingRecipe {
                        if pins.isEmpty && host.bots.suggestedWindows.isEmpty { Text("请先添加应用窗口。不支持整屏和隐私遮罩。") }
                        ForEach(host.bots.suggestedWindows.filter { source in !chosen.contains { $0.record.source.windowID == source.id } }) { window in
                            Button {
                                host.pinWindow(window, observationOnly: true)
                                if let pin = host.sessions.first(where: { $0.record.source.windowID == window.id && $0.record.source.bundleID == window.bundleID }) { choose(pin) }
                            } label: { Label(window.appName + " · " + window.title, systemImage: "plus.circle").lineLimit(1) }
                        }
                        ForEach(pins.filter { pin in chosen.isEmpty || selected.contains(pin.id) }) { pin in
                            HStack {
                                Toggle(pin.record.source.appName + " · " + host.studioWindowTitle(for: pin), isOn: Binding(get: { selected.contains(pin.id) }, set: { yes in
                                    if yes { choose(pin) } else { selected.remove(pin.id) }
                                })).lineLimit(1)
                                if let run = host.bots.current(pin.id) {
                                    Text("已有 \(host.bots.watching(pin.id).count) 项，独立运行").font(.caption).help(run.focus)
                                } else if pin.record.watchConfig.hasAnyActiveRule || pin.listenCoordinator?.isListening == true {
                                    Text("窗口正在使用，请先停止原任务")
                                } else if !pin.captureState.isHealthyStreaming {
                                    Text(pin.captureState == .initializing ? "正在接入…" : "还没收到画面")
                                }
                            }
                        }
                        if let first = chosen.first {
                            let more = available.filter { window in !chosen.contains { $0.record.source.windowID == window.id } }
                            if !more.isEmpty && host.bots.suggestedWindows.isEmpty {
                                Menu("再选同应用窗口") {
                                    ForEach(more) { window in
                                        Button(window.title.isEmpty ? window.appName : window.title) {
                                            guard window.bundleID == first.record.source.bundleID else { return }
                                            host.pinWindow(window, observationOnly: true)
                                            if let p = host.sessions.first(where: { $0.record.source.windowID == window.id }) { choose(p) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if host.bots.editingRecipe { TextField("Bot 名称", text: $profile.name) }
                    TextField(host.bots.editingRecipe ? "每次要做什么" : "我的要求", text: $focus, axis: .vertical)
                    if profile.supports("sessionRows") {
                        Text("只识别可见会话。蓝点表示有新动态，不代表验证通过。").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("只在失败或等我确认时提醒") { focus = "只在失败或等我确认时提醒" }
                            Button("也提醒新蓝点") { focus = "新动态、失败或等我确认时提醒" }
                        }
                    }
                    if profile.supports("spokenName") || profile.templateID == "messages" {
                        TextField(profile.supports("spokenName") ? "必填：称呼或话题" : "称呼或关键词（用逗号分隔）", text: $profile.keyword)
                    }
                    if profile.templateID == "page" {
                        TextField("等什么出现？例如：支付成功、审核通过（逗号分隔）", text: $profile.keyword)
                        Text("留空仅看：" + (profile.template?.terms ?? []).joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
                    }
                    if profile.supports("threshold") {
                        Picker("提醒条件", selection: $profile.below) { Text("超过").tag(false); Text("低于").tag(true) }
                        TextField("阈值（框选一个数值）", text: $profile.threshold)
                    }
                    HStack {
                        Toggle("看窗口画面", isOn: $profile.screen); Toggle("听应用声音", isOn: $profile.audio).disabled(profile.mode == "realtime")
                        if profile.audio { Toggle("麦克风", isOn: $profile.mic) }
                        if profile.screen { Toggle("精选插图", isOn: $profile.pictures) }
                    }
                    if profile.audio { Text("音源为整个应用 · 语音转写：" + host.persisted.listenConfig.sttEngine.displayName).font(.caption) }
                    if profile.screen, let pin = chosen.first {
                        DisclosureGroup("关注区域") { BotCrop(pin: pin, area: $profile.area) }
                    }
                }
                Toggle("重要事件提醒我", isOn: $profile.notify)
                DisclosureGroup("高级设置 · 模型与资料", isExpanded: $advanced) {
                    if !profile.supports("spokenName") && profile.templateID != "messages" && profile.templateID != "page" {
                        TextField("关键词（多个用逗号分隔）", text: $profile.keyword)
                    }
                    TextField("职责", text: $profile.purpose, axis: .vertical)
                    Picker("工作方式", selection: Binding(
                        get: { profile.mode },
                        set: { next in
                            userSelectedMode = true
                            autoSwitchedToHybrid = false
                            profile.mode = next
                        }
                    )) {
                        Text("仅本地 · 只按规则").tag("local"); Text("按需 AI").tag("adaptive"); Text("实时辅助").tag("realtime")
                    }
                    if !profile.local { modelSettings }
                    else { Text("仅本地按模板、关键词与阈值判断。需要理解复杂要求时，选择按需 AI。").font(.caption) }
                    if profile.audio && profile.mic { Text("开启麦克风的任务只能在电脑上启动和继续。").font(.caption) }
                }
            }.formStyle(.grouped)
            if !host.bots.editingRecipe && profile.mode != "realtime" {
                let intent = WatchIntentSpec.compile(
                    focus: focus,
                    templateID: profile.templateID,
                    templatePurpose: profile.template?.purpose ?? ""
                )
                let selectedModel = profile.model.isEmpty ? host.persisted.listenConfig.botModel : profile.model
                if host.hasConfiguredAIModel {
                    HStack(spacing: 10) {
                        Label("判断方式", systemImage: "sparkles").font(.callout)
                        Picker("判断方式", selection: Binding(
                            get: { profile.local ? "local" : "adaptive" },
                            set: { next in
                                userSelectedMode = true
                                autoSwitchedToHybrid = false
                                profile.mode = next
                                if next == "adaptive" { allowAI = true }
                            }
                        )) {
                            Text("混合智能（本机 + \(selectedModel)）").tag("adaptive")
                            Text("仅本机规则").tag("local")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                } else if intent.wantsSemanticAI {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        let hintText = intent.extractedKeywords.isEmpty
                            ? "未配置大模型 · 当前按本机模板规则判断"
                            : "未配置大模型 · 本机已提取关键词：\(intent.extractedKeywords.joined(separator: "、"))"
                        Text(hintText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button("配置模型") { host.openSettings(initialSection: .aiModel) }
                            .controlSize(.small)
                    }
                }
            }
            if !profile.local && !host.bots.editingRecipe {
                let selected = profile.model.isEmpty ? host.persisted.listenConfig.botModel : profile.model
                Toggle("允许 \(selected) 处理本次画面、原话和已选资料", isOn: $allowAI)
            }
            if !host.bots.editingRecipe {
                Toggle("下次快捷关注沿用这些规则和窗口", isOn: $remember)
                if remember && ((profile.audio && profile.mic) || !profile.documents.isEmpty) {
                    Text("涉及麦克风或资料，每次都需确认。").font(.caption).foregroundStyle(.secondary)
                }
                Text("\(chosen.first?.record.source.appName ?? "未选应用") · \(chosen.count) 窗 · \(focus.nilIfEmptyBot ?? profile.purpose) · \(profile.local ? "本机" : "AI") · \(profile.notify ? "提醒我" : "只记录")").font(.caption).lineLimit(2)
            }
            HStack {
                Button("取消") { dismiss() }
                if host.bots.editingRecipe && host.bots.profiles.contains(where: { $0.id == profile.id }) {
                    Button("删除 Bot", role: .destructive) { host.bots.save(profile, delete: true); if host.bots.message.isEmpty { dismiss() } }
                }
                Spacer()
                if host.bots.editingRecipe {
                    Button("保存 Bot") { host.bots.save(configured); if host.bots.message.isEmpty { dismiss(); host.bots.showLibrary = true } }
                        .disabled(!profile.ready).buttonStyle(.borderedProminent)
                } else {
                    Button(L10n.tr("bot.start", default: "开始关注")) {
                        let configuration = configured
                        let pins = chosen
                        for pin in pins {
                            host.syncLiveWindowTitle(for: pin)
                        }
                        guard let run = host.bots.start(
                            configuration,
                            pins: pins,
                            host: host,
                            focus: focus,
                            project: host.bots.project,
                            reuseExisting: !host.bots.forceNewSessionDraft,
                            targetRecordID: host.bots.resumingRecordID
                        ) else { return }
                        if remember && !run.paused { host.bots.quick.remember(configuration, pins: pins, host: host) }
                        else if !remember && host.bots.quickDraft { host.bots.quick.forget(profile: configuration.id) }
                        dismiss()
                    }.buttonStyle(.borderedProminent).disabled(!ready || (profile.mode == "realtime" && !profile.audio))
                }
            }
        }.padding(.vertical, 4).frame(maxWidth: 680).frame(maxWidth: .infinity)
        .onChange(of: profile.model) { if !profile.local { allowAI = false } }
        .onChange(of: profile.skills) { if !profile.local { allowAI = false } }
        .onChange(of: profile.documents) { if !profile.local { allowAI = false } }
        .onChange(of: chosen.first?.record.source.bundleID) { if !profile.local { allowAI = false } }
        .onChange(of: focus) { syncAutoHybridForFocus() }
        .task(id: chosen.first?.record.source.bundleID) {
            available = []
            if let app = chosen.first?.record.source.bundleID,
               let list = try? await WindowDiscovery.fetchSelectableTargets(bundleID: app), !Task.isCancelled {
                available = list.windows.filter { $0.bundleID == app }
            }
        }
        .onAppear {
            host.refreshCachedKnowledgeSources()
            for pin in pins {
                host.syncLiveWindowTitle(for: pin)
            }
            advanced = host.bots.editingRecipe
            remember = host.bots.quickDraft && (profile.local || host.bots.quick.saved.contains { $0.profile.id == profile.id })
            if profile.templateID == "messages" && profile.keyword.isEmpty && !host.bots.editingRecipe {
                profile.keyword = UserDefaults.standard.string(forKey: "tally.messageAliases") ?? ""
            }
            if focus.isEmpty { focus = profile.defaultFocus ?? "" }
            if let pin = pins.first(where: { $0.id == initial }) {
                selected = host.bots.initialSelection.isEmpty ? [pin.id] : host.bots.initialSelection
            }
            userSelectedMode = false
            autoSwitchedToHybrid = false
            syncAutoHybridForFocus()
        }
        .sheet(isPresented: $showWindowPicker) {
            BotWindowPickerSheet(
                host: host,
                title: "添加关注窗口",
                onSelect: { window in
                    host.pinWindow(window, observationOnly: true)
                    if let pin = host.sessions.first(where: { $0.record.source.windowID == window.windowID && $0.record.source.bundleID == window.bundleID }) {
                        host.syncLiveWindowTitle(for: pin)
                        choose(pin)
                    }
                },
                onUseSystemPicker: {
                    host.chooseBotWindow(choose)
                }
            )
        }
    }
    @ViewBuilder private var modelSettings: some View {
        let cfg = host.persisted.listenConfig
        TextField("模型 · \(cfg.preferredProvider.displayName)（留空跟随默认）", text: $profile.model)
        DisclosureGroup("技能与指定知识库", isExpanded: $expanded) {
            ForEach(host.companionAgentRuntime.enabledSkills) { skill in
                Toggle(skill.name, isOn: binding($profile.skills, skill.id))
            }
            ForEach(host.cachedKnowledgeSources, id: \.id) { doc in
                Toggle(doc.title, isOn: binding($profile.documents, doc.id))
            }
        }
    }
    private func binding(_ set: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: { if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) } })
    }
}

private struct BotCrop: View {
    let pin: PinSession
    @Binding var area: CGRect
    @State private var image: NSImage?
    var body: some View {
        DisclosureGroup("关注区域 · 拖动框选，默认整窗") {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 215).overlay {
                    GeometryReader { proxy in
                        let size = proxy.size
                        Rectangle().stroke(.blue, lineWidth: 2).background(.blue.opacity(0.08))
                            .frame(width: size.width * area.width, height: size.height * area.height)
                            .offset(x: size.width * area.minX, y: size.height * area.minY)
                    }.contentShape(Rectangle()).overlay {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle()).gesture(DragGesture().onChanged { drag in
                                let box = CGRect(x: drag.startLocation.x, y: drag.startLocation.y, width: drag.translation.width, height: drag.translation.height).standardized
                                    .intersection(CGRect(origin: .zero, size: geo.size))
                                if box.width > 8 && box.height > 8 { area = box.applying(.init(scaleX: 1 / geo.size.width, y: 1 / geo.size.height)) }
                            })
                        }
                    }
                }
                Button("恢复整窗") { area = CGRect(x: 0, y: 0, width: 1, height: 1) }
            }
        }.task(id: pin.id) {
            if let buf = pin.controller.snapshotLatestPixelBuffer(), let data = PinWatchRuntime.encodeJPEG(from: buf.buffer, maxWidth: 640, quality: 0.72) { image = NSImage(data: data) }
        }
    }
}

private struct BotRuleSettings: View {
    let run: BotRun
    let host: AppState
    @State private var keyword = ""
    @State private var notify = false
    @State private var pictures = false
    @State private var remember = false
    var body: some View {
        let messages = run.profile.templateID == "messages"
        VStack(alignment: .leading, spacing: 9) {
            if run.profile.supports("sessionRows") {
                HStack {
                    Button("只看失败") { keyword = ""; run.changeFocus("只在失败时提醒") }
                    Button("只等确认") { keyword = ""; run.changeFocus("只在需要确认时提醒") }
                    Button("只看完成") { keyword = ""; run.changeFocus("只在完成时提醒") }
                    Button("全部动态") { keyword = ""; run.changeFocus("") }
                }.controlSize(.small).disabled(!run.profile.keywords.isEmpty)
            }
            TextField(messages ? "我的称呼或重要词，用逗号分隔" : "自定关键词，用逗号分隔；留空按预设", text: $keyword)
            if run.profile.templateID == "page" {
                Text("留空仅看：" + (run.profile.template?.terms ?? []).joined(separator: "、") + "。填写后只看你设置的词，同一条件持续显示只提醒一次。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if messages { Text("默认识别 @我 和待办。填写姓名可同时识别提到你的新消息。").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Toggle("提醒我", isOn: $notify)
                if run.profile.screen { Toggle("精选插图", isOn: $pictures) }
                if run.profile.local && !run.profile.mic && run.profile.documents.isEmpty {
                    Toggle("下次沿用", isOn: $remember)
                }
                Spacer()
                Button("应用规则") {
                    run.updateRules(keyword: keyword, notify: notify, pictures: pictures)
                    if remember {
                        let pins = host.sessions.filter { run.targets[$0.id] != nil }
                        guard pins.count == run.targets.count && run.missingPins.isEmpty else { return }
                        var profile = run.profile; profile.defaultFocus = run.focus
                        host.bots.quick.remember(profile, pins: pins, host: host)
                    }
                    host.bots.quick.show("已更新后续提醒")
                }.disabled(run.profile.supports("spokenName") && keyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Toggle("同步提醒到已配对手机", isOn: Binding(get: { run.phoneSyncEnabled }, set: { run.setPhoneSharing($0) }))
                .disabled(run.finishing)
            if run.profile.mode != "realtime" {
                if host.hasConfiguredAIModel {
                    Toggle("开启混合 AI 语义判断（按自然语言要求提醒）", isOn: Binding(
                        get: { !run.profile.local },
                        set: { run.updateMode(useAI: $0) }
                    ))
                    .disabled(run.finishing)
                } else if run.profile.local {
                    HStack {
                        Text("未配置大模型 · 仅本机规则运行").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("配置模型") { host.openSettings(initialSection: .aiModel) }.controlSize(.small)
                    }
                }
            }
            Text(run.phoneSyncEnabled && host.companionController?.allowControl != true
                 ? "手机伴侣开启允许控制后将自动同步本任务。"
                 : "已配对手机连接后自动同步本任务动态与提醒；关闭后仅在本机查看。")
                .font(.caption).foregroundStyle(.secondary)
        }.onAppear { keyword = run.profile.keyword; notify = run.profile.notify; pictures = run.profile.pictures }
    }
}

private extension BotDetail {
    var detailPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(file.title).font(.title2).lineLimit(1)
            if !file.isConversation {
                Picker("详情", selection: $tab) {
                    Text("关注范围").tag(0); Text("时间线").tag(1)
                    if let section = file.noteSection { Text(section.rawValue).tag(2) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: file.noteSection == nil ? 210 : 310)
                .onChange(of: file.noteSection, initial: true) { _, section in
                    if section == nil && tab == 2 { tab = 1 }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case 1:
                        timelineTabContent
                    case 2:
                        notesTabContent
                    default:
                        if let profile = run?.profile ?? file.recipe {
                            Text("我的要求").font(.headline)
                            Text(file.focus?.nilIfEmptyBot ?? profile.purpose).textSelection(.enabled)
                            if let run, !run.finishing {
                                Button("修改要求") { newFocus = run.focus; change = true }
                                BotRuleSettings(run: run, host: host)
                                Button("同一窗口再建一项关注…") {
                                    center.edit(run.profile.reusableCopy, pin: run.primary, pins: Set(run.targets.keys))
                                }
                            }
                            EngravedLine()
                            Label(file.app + " · " + [profile.screen ? "所选窗口画面" : nil, profile.audio ? "应用声音" : nil, run?.profile.mic == true ? "麦克风" : nil].compactMap { $0 }.joined(separator: "、"), systemImage: "eye")
                            if let run { controls(run) }
                            Label(profile.local ? "本机规则" : (profile.model.isEmpty ? "默认模型" : profile.model), systemImage: "sparkles")
                            if let run, !run.profile.skills.isEmpty || !run.profile.documents.isEmpty {
                                Text("已引用 \(run.profile.skills.count) 项技能 · \(run.profile.documents.count) 份资料")
                            }
                        }
                        Menu {
                            Button("独立对话") { center.move(file.id, to: "") }
                            ForEach(center.projects, id: \.self) { name in Button(name) { center.move(file.id, to: name) } }
                        } label: { Label(file.project ?? "独立对话", systemImage: "folder") }.fixedSize()
                        HStack {
                            if let recipe = file.recipe {
                                Button("存为 Bot") {
                                    center.editingRecipe = true; center.edit(recipe.reusableCopy, focus: file.focus ?? "")
                                }
                                if run == nil {
                                    Button("再来一次") {
                                        center.compose(recipe.reusableCopy); center.project = file.project ?? ""
                                        if let goal = file.focus, !goal.isEmpty { center.composeText = goal }
                                    }
                                }
                            }
                            Button("删除对话…", role: .destructive) { center.removal = .conversation(file.id) }
                        }
                    }
                }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
            }
            if file.hasContent { Button(file.exportTitle) { do { try file.export() } catch { center.message = error.localizedDescription } } }
        }
    }
    @ViewBuilder
    private func captureSummaryStrip(audioEvents: [ObservationEvent], frameCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { tab = 1; center.showDetails = true } label: {
                    Label("已记录 \(audioEvents.count) 段声音 · \(frameCount) 张画面", systemImage: "waveform.path.ecg")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                if !audioEvents.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { showLatestTranscript.toggle() }
                    } label: {
                        Image(systemName: showLatestTranscript ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("查看最新语音原话")
                }
                Spacer(minLength: 4)
                if let run, !run.profile.local, run.profile.needsNotes, !run.finishing {
                    if run.noteGenerating {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("整理笔记中…").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Button(file.hasNotes ? "更新笔记" : "立即总结") {
                            run.generateNotesNow()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(file.events.isEmpty)
                    }
                }
            }
            if showLatestTranscript, let lastAudio = audioEvents.last {
                Text("\(lastAudio.at.formatted(date: .omitted, time: .shortened)) · \(lastAudio.text)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 9))
    }

    @ViewBuilder
    private var timelineTabContent: some View {
        let sortedEvents = file.events.sorted { timelineNewestFirst ? ($0.at > $1.at) : ($0.at < $1.at) }
        let visibleEvents = sortedEvents.filter { matchesTimelineFilter($0, filter: timelineFilter) }
        HStack(spacing: 6) {
            ForEach(TimelineFilter.allCases) { filter in
                let count = file.events.filter { matchesTimelineFilter($0, filter: filter) }.count
                let active = timelineFilter == filter
                Button {
                    timelineFilter = filter
                } label: {
                    Text("\(filter.rawValue) \(count)")
                        .font(.caption.weight(active ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(active ? Color.accentColor.opacity(0.16) : .secondary.opacity(0.08), in: Capsule())
                        .foregroundStyle(active ? Color.accentColor : .primary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button {
                timelineNewestFirst.toggle()
            } label: {
                Label(timelineNewestFirst ? "最新优先" : "最早优先", systemImage: "arrow.up.arrow.down")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        if visibleEvents.isEmpty {
            Text(file.events.isEmpty ? "还没有记录" : "当前筛选下暂无记录")
                .foregroundStyle(.secondary)
                .padding(.vertical, 12)
        } else {
            ForEach(visibleEvents) { event in
                if event.severity == "lifecycle" && event.handled == nil {
                    lifecycleDivider(event)
                } else {
                    Button { inspectedEvent = event } label: {
                        timelineRowView(event)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private func timelineRowView(_ event: ObservationEvent) -> some View {
        if let imageName = event.image, !imageName.contains("/"), imageName.hasSuffix(".jpg"),
           let picture = NSImage(contentsOf: file.folder.appendingPathComponent(imageName)) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 88, height: 54)
                    .clipped()
                    .clipShape(.rect(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo").font(.caption).foregroundStyle(.secondary)
                        Text(event.at.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(event.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    let summary = event.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(summary.isEmpty ? "关键画面" : summary)
                        .font(.callout)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        } else if isAudioEvent(event) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "waveform")
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(event.at.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(event.source)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(event.text)
                        .font(.callout)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        } else {
            HStack(alignment: .top, spacing: 8) {
                if event.handled != nil {
                    Circle()
                        .fill(statusDotColor(for: event))
                        .frame(width: 8, height: 8)
                        .padding(.top, 6)
                } else {
                    Image(systemName: "text.alignleft")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .padding(.top, 3)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(event.at.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(event.title ?? event.source)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(event.previewText)
                        .font(.callout)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private var notesTabContent: some View {
        let marked = file.noteSection == .review ? file.events.filter { $0.source == "已标记" } : []
        let frames = file.events.filter { $0.image != nil }
        HStack(spacing: 8) {
            if let run, !run.profile.local, !run.finishing {
                Button(run.noteGenerating ? "正在整理…" : (file.hasNotes ? "更新笔记" : "立即生成笔记")) {
                    run.generateNotesNow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(file.events.isEmpty || run.noteGenerating)
            }
            Spacer()
            Button("时间线") { tab = 1 }.controlSize(.small)
            if file.hasContent {
                Button(file.exportTitle) {
                    do { try file.export() } catch { center.message = error.localizedDescription }
                }
                .controlSize(.small)
            }
        }
        if !marked.isEmpty {
            Text("已标记的问题").font(.headline)
            ForEach(marked) { event in
                Button { inspectedEvent = event } label: { Label(event.line, systemImage: "bookmark.fill") }
                    .buttonStyle(.plain)
            }
        }
        if file.hasNotes {
            MarkdownRichTextView(markdown: file.notes, ivoryInk: .primary)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.2)) }
            let citations = file.noteCitations()
            if !citations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("引用溯源").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(citations, id: \.number) { item in
                                Button {
                                    inspectedEvent = item.event
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("[#\(item.number)]").fontWeight(.semibold)
                                        Text(item.event.at.formatted(date: .omitted, time: .shortened))
                                    }
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.secondary.opacity(0.1), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help(item.event.previewText)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
        } else if marked.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    file.noteSection == .frames ? "还没有保存关键画面" : "还没有生成笔记（已记录 \(file.events.count) 条素材）",
                    systemImage: file.noteSection == .frames ? "photo" : "note.text"
                )
                .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if let run, !run.profile.local, !run.finishing, !file.events.isEmpty {
                        Button(run.noteGenerating ? "正在整理…" : "立即生成笔记") { run.generateNotesNow() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(run.noteGenerating)
                    }
                    if !file.events.isEmpty {
                        Button("查看时间线") { tab = 1 }.buttonStyle(.link)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 12))
        }
        if !frames.isEmpty {
            DisclosureGroup("关键画面（\(frames.count) 张）", isExpanded: $showFramesGrid) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 10)], spacing: 10) {
                    ForEach(frames) { frame in
                        if let image = frame.image, !image.contains("/"), image.hasSuffix(".jpg"),
                           let picture = NSImage(contentsOf: file.folder.appendingPathComponent(image)) {
                            Button { inspectedEvent = frame } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Image(nsImage: picture)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(height: 104)
                                        .frame(maxWidth: .infinity)
                                        .clipped()
                                        .clipShape(.rect(cornerRadius: 8))
                                    Text(frame.at.formatted(date: .omitted, time: .standard))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(frame.previewText)
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private func evidenceInspectionSheet(_ event: ObservationEvent) -> some View {
        let frameEvent = file.nearbyFrame(for: event)
        let nearbySpeech = event.image != nil
            ? file.events.filter { isAudioEvent($0) && abs($0.at.timeIntervalSince(event.at)) <= 20 }.sorted { $0.at < $1.at }
            : []
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title ?? event.source).font(.headline)
                    Text(event.at.formatted()).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { inspectedEvent = nil }.controlSize(.small)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let frameEvent, let path = frameEvent.image, !path.contains("/"), path.hasSuffix(".jpg"),
                       let picture = NSImage(contentsOf: file.folder.appendingPathComponent(path)) {
                        if frameEvent.at != event.at {
                            Text("附近的画面 · " + frameEvent.at.formatted(date: .omitted, time: .standard))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Image(nsImage: picture)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 320)
                            .clipShape(.rect(cornerRadius: 8))
                    }
                    if !event.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        MarkdownRichTextView(markdown: event.bodyMarkdown, ivoryInk: .primary)
                            .textSelection(.enabled)
                    }
                    if !nearbySpeech.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("附近原话（±20 秒）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(nearbySpeech) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(item.at.formatted(date: .omitted, time: .standard))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(item.text).font(.callout).textSelection(.enabled)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.07), in: .rect(cornerRadius: 8))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("追问这条") {
                    center.eventID = event.id
                    if (center.dialogue.drafts[file.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let label = event.title ?? event.source
                        center.dialogue.drafts[file.id] = "针对「\(label)」（\(event.at.formatted(date: .omitted, time: .shortened))），请帮我解读要点或确认下一步："
                    }
                    inspectedEvent = nil
                    center.showDetails = false
                }
                .buttonStyle(.borderedProminent)
                if event.handled != nil {
                    Button("在对话中定位") {
                        center.eventID = event.id
                        inspectedEvent = nil
                        center.showDetails = false
                    }
                }
                Spacer()
            }
        }
        .padding(18)
        .frame(minWidth: 520, minHeight: 400)
    }

    func reveal(_ event: ObservationEvent) {
        if event.handled != nil {
            center.eventID = event.id; center.showDetails = false; tab = 0
        } else {
            inspectedEvent = event
        }
    }
}

private struct BotWindowPickerSheet: View {
    let host: AppState
    var lockedBundleID: String? = nil
    var title: String = "选择应用窗口"
    let onSelect: (WindowIdentity) -> Void
    var onUseSystemPicker: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var windows: [WindowIdentity] = []
    @State private var selectedBundle = ""
    @State private var query = ""
    @State private var loading = true
    @State private var failure = ""

    private var apps: [WindowIdentity] {
        var unique = Set<String>()
        return windows.filter { unique.insert($0.bundleID).inserted }
    }

    private var visibleApps: [WindowIdentity] {
        apps.filter { app in
            query.isEmpty || windows.contains {
                $0.bundleID == app.bundleID && ($0.botName + " " + $0.title).localizedCaseInsensitiveContains(query)
            }
        }
    }

    private var filteredWindows: [WindowIdentity] {
        windows.filter { win in
            let matchesBundle = lockedBundleID != nil ? win.bundleID == lockedBundleID : win.bundleID == selectedBundle
            guard matchesBundle else { return false }
            return query.isEmpty || (win.botName + " " + win.title).localizedCaseInsensitiveContains(query)
        }
    }

    @ViewBuilder
    private func icon(_ win: WindowIdentity, size: CGFloat) -> some View {
        if let image = AppIconCache.shared.icon(pid: win.processID, bundleID: win.bundleID) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "macwindow").frame(width: size, height: size)
        }
    }

    private func reload() async {
        loading = true
        failure = ""
        defer { loading = false }
        guard host.hasScreenRecordingPermission() else {
            failure = "需要屏幕录制权限才能读取窗口列表。"
            return
        }
        do {
            let snapshot = try await WindowDiscovery.fetchSelectableTargets(bundleID: lockedBundleID)
            windows = snapshot.windows.filter(\.canFollow)
            if let lockedBundleID {
                selectedBundle = lockedBundleID
            } else if !apps.contains(where: { $0.bundleID == selectedBundle }) {
                selectedBundle = apps.first?.bundleID ?? ""
            }
        } catch {
            failure = "读取窗口列表失败，请检查屏幕录制权限。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("刷新窗口列表")
            }
            TextField("搜索应用或窗口标题", text: $query)
                .textFieldStyle(.roundedBorder)
                .onChange(of: query) {
                    if lockedBundleID == nil && !visibleApps.contains(where: { $0.bundleID == selectedBundle }) {
                        selectedBundle = visibleApps.first?.bundleID ?? ""
                    }
                }
            if loading {
                Spacer()
                HStack { Spacer(); ProgressView("正在读取窗口…"); Spacer() }
                Spacer()
            } else if !failure.isEmpty {
                Spacer()
                Text(failure).foregroundStyle(.secondary)
                Spacer()
            } else if windows.isEmpty {
                Spacer()
                Text("没有可用的窗口，请先打开目标应用窗口后重试。").foregroundStyle(.secondary)
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 0) {
                    if lockedBundleID == nil {
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(visibleApps) { app in
                                    Button {
                                        selectedBundle = app.bundleID
                                    } label: {
                                        HStack {
                                            icon(app, size: 22)
                                            Text(app.botName).lineLimit(1)
                                            Spacer()
                                            Text(String(windows.filter { $0.bundleID == app.bundleID }.count))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(7)
                                        .background(selectedBundle == app.bundleID ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(6)
                        }
                        .frame(width: 180)
                        Divider()
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(filteredWindows) { win in
                                Button {
                                    onSelect(win)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        icon(win, size: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(win.title).lineLimit(2).multilineTextAlignment(.leading)
                                            Text(win.isOnScreen ? "可见窗口" : "后台窗口")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "plus.circle")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .padding(9)
                                    .background(.secondary.opacity(0.06), in: .rect(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(win.title)
                            }
                            if filteredWindows.isEmpty {
                                Text("没有匹配的窗口").foregroundStyle(.secondary).padding(12)
                            }
                        }
                        .padding(6)
                    }
                }
                .background(.background, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.2)) }
            }
            HStack {
                if let onUseSystemPicker {
                    Button("使用系统点选…") {
                        dismiss()
                        onUseSystemPicker()
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("取消") { dismiss() }
            }
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 380)
        .task { await reload() }
    }
}

private struct BotLiveQuestion: View {
    let run: BotRun
    @State private var more = false
    var body: some View {
        let question = run.artifact.events.first { $0.id == run.cueQuestionID } ?? run.artifact.latestCueSpeech
        VStack(alignment: .leading, spacing: 12) {
            Label(question?.text ?? "等待对方提问", systemImage: "waveform").font(.headline).textSelection(.enabled)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(BrushedReelTokens.light.readout).background(BrushedReelTokens.light.strip)
            if run.cueGenerating { ProgressView("正在整理要点…").padding(.horizontal, 14) }
            else if !run.answer.isEmpty {
                let cue = BotCueContent(run.answer)
                VStack(alignment: .leading, spacing: 8) {
                    if more { MarkdownRichTextView(markdown: run.answer, ivoryInk: .primary) }
                    else {
                        Text(cue.lead).font(.title3)
                        ForEach(Array(cue.points.enumerated()), id: \.offset) { n, point in Text("0\(n+1)　" + point) }
                    }
                }.padding(.horizontal, 14)
            }
            HStack {
                Button("分析上句") { run.analyzeCue() }.disabled(question == nil || run.paused || run.cueGenerating)
                if let question {
                    let marked = run.artifact.events.contains { $0.source == "已标记" && $0.at == question.at && $0.text == question.text }
                    Button(marked ? "已标记" : "记一下") { run.markCue(question) }.disabled(marked)
                }
                if !run.answer.isEmpty { Button(more ? "收起" : "展开思路") { more.toggle() } }
            }.padding([.horizontal, .bottom], 14)
        }.background(.background).clipShape(.rect(cornerRadius: 12))
    }
}
