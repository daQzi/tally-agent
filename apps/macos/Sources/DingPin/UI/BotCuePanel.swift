import AppKit
import DingPinCore
import SwiftUI

/// Only an explicit request surfaces a cue. New questions update the current
/// panel in place, without activating Tally or moving focus out of the call.
@MainActor
final class BotCuePanel {
    static let shared = BotCuePanel()
    private var panel: NSPanel?
    private var runID: UUID?
    private let compactHeight: CGFloat = 238

    func show(
        _ run: BotRun,
        analyze: @escaping (BotRun) -> Void,
        mark: @escaping (BotRun, ObservationEvent) -> Void,
        pause: @escaping (BotRun) -> Void,
        workspace: @escaping (BotRun) -> Void
    ) {
        guard !run.finishing, run.profile.mode == "realtime" else { return }
        if runID == run.id, let panel {
            panel.orderFrontRegardless()
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        dismiss()
        let area = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        let width = min(area.width, 380)
        let frame = CGRect(x: area.maxX - width, y: area.maxY - compactHeight, width: width, height: compactHeight)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Tally · " + run.profile.name
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        let view = BotCueView(
            run: run, analyze: analyze, mark: mark, pause: pause, workspace: workspace,
            hide: { [weak self] in self?.dismiss(run.id) },
            resize: { [weak self] expanded in self?.resize(run.id, expanded: expanded) }
        )
        window.contentView = FirstMouseHostingView(rootView: view)
        runID = run.id
        panel = window
        window.orderFrontRegardless()
    }

    func dismiss(_ id: UUID? = nil) {
        guard id == nil || runID == id else { return }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        runID = nil
    }

    private func resize(_ id: UUID, expanded: Bool) {
        guard id == runID, let panel, let frame = panel.screen?.visibleFrame else { return }
        let height = min(frame.height, expanded ? 390 : compactHeight)
        let y = max(frame.minY, min(frame.maxY, panel.frame.maxY) - height)
        panel.setFrame(CGRect(x: panel.frame.minX, y: y, width: panel.frame.width, height: height), display: true)
    }
}

private struct BotCueView: View {
    let run: BotRun
    let analyze: (BotRun) -> Void
    let mark: (BotRun, ObservationEvent) -> Void
    let pause: (BotRun) -> Void
    let workspace: (BotRun) -> Void
    let hide: () -> Void
    let resize: (Bool) -> Void
    @State private var expanded = false

    private var isDark: Bool { ThemeManager.shared.effectiveAppKitIsDark }
    private var paper: BrushedReelTokens.Palette { isDark ? BrushedReelTokens.dark : BrushedReelTokens.light }
    private var listening: Bool { !run.paused && run.listener?.isListening == true }
    private var status: String {
        if run.finishing { return "正在整理" }
        if run.paused { return run.status.isEmpty ? "已暂停" : run.status }
        if !listening { return "接入声音中" }
        return run.profile.mic ? "应用声音和麦克风" : "正在听"
    }

    var body: some View {
        let latest = run.artifact.latestCueSpeech
        // Keep the spoken question paired with its response while the user
        // answers, even as newer transcript, image and note events arrive.
        let question = run.cueQuestionID.flatMap { id in run.artifact.events.last { $0.id == id } }
        let current = question ?? latest
        let answer = question == nil || run.cueGenerating ? "" : run.answer
        let shape = RoundedRectangle(cornerRadius: BrushedReelTokens.panelRadius)
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let current {
                        HStack(spacing: 8) {
                            Text(question == nil ? "最近一句" : "当前问题")
                            Text(current.at, style: .time).monospacedDigit()
                            Spacer(minLength: 0)
                            Text(run.artifact.app).lineLimit(1)
                        }.font(.caption).foregroundStyle(paper.label)
                        Text(verbatim: current.text).font(.body).lineLimit(expanded ? nil : 2).truncationMode(.middle)
                        suggestion(answer)
                    } else {
                        Text(run.paused ? "已暂停听取新问题" : "等待对方提问")
                            .font(.headline)
                        Text("听到问题后会在这里显示要点。漏掉了问题，可以点「分析上句」。")
                            .foregroundStyle(paper.label)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
            }.scrollBounceBehavior(.basedOnSize).id(current?.id)
            EngravedLine()
            HStack(spacing: 9) {
                Button { analyze(run) } label: { Label("分析上句", systemImage: "sparkles") }
                    .disabled(run.paused || run.finishing || latest == nil || (run.cueGenerating && latest?.id == question?.id))
                    .help("分析对方最近的一句发言")
                let marked = current.map { item in
                    run.artifact.events.contains { $0.source == "已标记" && $0.at == item.at && $0.text == item.text }
                } ?? false
                Button {
                    if let current { mark(run, current) }
                } label: { Label(marked ? "已标记" : "标记", systemImage: marked ? "bookmark.fill" : "bookmark") }
                    .disabled(current == nil || marked || run.finishing)
                    .help("将当前这句标记到时间线")
                Spacer(minLength: 0)
                Button { expanded.toggle(); resize(expanded) } label: {
                    Label(expanded ? "收起" : "展开", systemImage: expanded ? "chevron.up" : "chevron.down")
                }.disabled(current == nil)
                Button { pause(run) } label: {
                    Label(run.paused ? "继续" : "暂停", systemImage: run.paused ? "play.fill" : "pause.fill")
                }.disabled(run.finishing)
            }.controlSize(.regular).padding(.horizontal, 10).frame(height: 44)
        }
        .foregroundStyle(paper.ink)
        .background(BrushedReelBackdrop(isDark: isDark))
        .clipShape(shape)
        .overlay(shape.strokeBorder(paper.engraveDark, lineWidth: 1).allowsHitTesting(false))
        .environment(\.colorScheme, isDark ? .dark : .light)
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(listening ? paper.signal : paper.sleeve).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(run.profile.name).font(.headline)
                Text(status).font(.caption).foregroundStyle(paper.sleeve)
                Spacer(minLength: 0)
            }.lineLimit(1).contentShape(Rectangle()).gesture(WindowDragGesture())
            .help(run.artifact.app + " · " + status)
            Button { workspace(run) } label: {
                Label("工作台", systemImage: "rectangle.split.2x1").frame(minHeight: 28)
            }.help("回到工作台查看记录或结束关注")
            Button(action: hide) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                .accessibilityLabel("隐藏提示窗").help("仅隐藏提示窗，不结束关注")
        }.buttonStyle(.plain).foregroundStyle(paper.readout)
        .padding(.leading, 14).padding(.trailing, 6).frame(height: 40).background(paper.strip)
    }

    @ViewBuilder private func suggestion(_ answer: String) -> some View {
        if run.cueGenerating {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在整理要点…").foregroundStyle(paper.label)
            }
        } else if !run.error.isEmpty {
            Label(run.error, systemImage: "exclamationmark.triangle").foregroundStyle(paper.label)
        } else if !answer.isEmpty {
            if expanded {
                Text(verbatim: answer).lineSpacing(3).textSelection(.enabled)
            } else {
                let content = BotCueContent(answer)
                Text(verbatim: content.lead).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if !content.points.isEmpty {
                    Text(verbatim: content.points.joined(separator: "  ·  ")).foregroundStyle(paper.label).lineLimit(2)
                }
            }
        } else if !run.paused {
            Text("还没有提示，可以点「分析上句」。").foregroundStyle(paper.label)
        }
    }
}
