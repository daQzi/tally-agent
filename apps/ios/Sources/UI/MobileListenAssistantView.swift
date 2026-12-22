import SwiftUI

public struct MobileListenAssistantView: View {
    public var viewModel: MobileSessionViewModel

    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared
    @State private var selectedSession: RemoteListenSessionSummary?

    public init(viewModel: MobileSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let teleprompter = viewModel.liveQATeleprompter

        VStack(spacing: 0) {
            WorkbenchTitle(title: "听助与实时解答", palette: palette)
                .padding(.horizontal, BrushedReelTokens.pageMargin)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Physical Secondary-Screen Teleprompter Card (Live Q&A)
                    teleprompterCard(event: teleprompter, palette: palette, metal: metal)

                    // Meeting Summaries & Active Sessions synced from host
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(l10n.t("listen.mode.summary", default: "会议总结"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text("\(viewModel.listenSessions.count) 条会话")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }

                        if viewModel.listenSessions.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 26))
                                    .foregroundStyle(palette.muted)
                                Text("在电脑端开启「会议总结」或「实时解答」后，纪要与提词将自动同步到此手机。")
                                    .font(.caption)
                                    .multilineTextAlignment(.center)
                                    .foregroundStyle(palette.muted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 26)
                            .padding(.horizontal, 16)
                            .background(ReelPlate())
                        } else {
                            ForEach(viewModel.listenSessions) { session in
                                Button {
                                    selectedSession = session
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(session.title.isEmpty ? session.appName : session.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(palette.ink)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(session.elapsedClockText)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(session.isListening ? palette.emerald : palette.muted)
                                        }
                                        if !session.statusBanner.isEmpty {
                                            Text(session.statusBanner)
                                                .font(.caption)
                                                .foregroundStyle(palette.muted)
                                                .lineLimit(2)
                                        } else if let firstCard = session.cards.first {
                                            Text(firstCard.questionSummary)
                                                .font(.caption)
                                                .foregroundStyle(palette.muted)
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(ReelPlate())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, BrushedReelTokens.pageMargin)
                .padding(.vertical, 14)
            }
            .refreshable {
                viewModel.requestSnapshot()
            }
        }
        .sheet(item: $selectedSession) { session in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !session.cards.isEmpty {
                            ForEach(session.cards) { card in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(card.questionSummary)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.ink)
                                    Text(card.markdownAnswer)
                                        .font(.caption)
                                        .foregroundStyle(palette.muted)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(ReelPlate())
                            }
                        }
                        if !session.entries.isEmpty {
                            Text("转写摘录")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.muted)
                            ForEach(session.entries.suffix(20)) { entry in
                                let sec = max(0, Int(entry.elapsedSeconds))
                                let stamp = String(format: "%02d:%02d", sec / 60, sec % 60)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(entry.speaker) · \(stamp)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(palette.muted)
                                    Text(entry.text)
                                        .font(.caption)
                                        .foregroundStyle(palette.ink)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .padding(16)
                }
                .navigationTitle(session.title.isEmpty ? session.appName : session.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n.t("btn.close")) { selectedSession = nil }
                    }
                }
            }
        }
    }

    private func teleprompterCard(
        event: MobileLiveQATeleprompterEvent?,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let isActive = event?.active == true
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isActive ? metal.signal : metal.ledOff)
                    .frame(width: 8, height: 8)
                Text(l10n.t("listen.mode.live_qa", default: "实时解答") + " · 物理副屏")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(metal.readout)
                Spacer()
                if let e = event, e.elapsedSeconds > 0 {
                    Text(String(format: "%02d:%02d", e.elapsedSeconds / 60, e.elapsedSeconds % 60))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(metal.readoutDim)
                }
            }

            if let event, isActive {
                if !event.question.isEmpty {
                    Text("Q: \(event.question)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(metal.readoutDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(event.answerMarkdown.isEmpty ? (event.isStreaming ? "正在生成实时要点…" : "监听中，点击下方按钮随时触发解答") : event.answerMarkdown)
                    .font(.system(size: 16, weight: .medium))
                    .lineSpacing(5)
                    .foregroundStyle(metal.readout)
                    .fixedSize(horizontal: false, vertical: true)

                if !event.citedSources.isEmpty {
                    Text("来源：" + event.citedSources.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(metal.readoutDim)
                }
            } else {
                Text("电脑端开启「实时解答」并勾选同步到手机后，这里将变成低反光提词副屏，共享屏幕完全不可见。")
                    .font(.caption)
                    .foregroundStyle(metal.readoutDim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Remote quick trigger buttons (work whenever connected to host)
            HStack(spacing: 8) {
                teleprompterActionButton("帮我接话", icon: "sparkles", actionKind: "answerNow", metal: metal)
                teleprompterActionButton("建议反问", icon: "questionmark.bubble", actionKind: "suggestFollowUp", metal: metal)
                teleprompterActionButton("看屏解惑", icon: "viewfinder", actionKind: "explainScreen", metal: metal)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(metal.strip, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func teleprompterActionButton(
        _ title: String,
        icon: String,
        actionKind: String,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        Button {
            viewModel.triggerLiveQAAction(actionKind)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(metal.readout)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .background(metal.stripRaised, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
