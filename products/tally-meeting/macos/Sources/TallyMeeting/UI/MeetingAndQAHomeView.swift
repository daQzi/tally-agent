import TallyMeetingCore
import TallySharedUI
import SwiftUI

/// Business Line 2 Home: Porcelain Deck Dual-Mode Meeting Summary (会议总结) & Live Q&A (实时解答)
/// with integrated Knowledge Base (本地知识库), Past Meetings, Brief & Dictionary, and Export.
struct MeetingAndQAHomeView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    var initialSection: ListenHubSection = .pastMeetings
    @Environment(\.colorScheme) private var colorScheme
    @State private var hubSection: ListenHubSection = .pastMeetings
    @State private var appliedInitial = false

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var activeCoordinator: ListenSessionCoordinator? {
        appState.resolveListenHubCoordinator()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("会议与实时解答")
                        .font(.system(size: 30, weight: .medium, design: .serif))
                        .foregroundStyle(paper.ink)
                    Text("随时开启双轨会议总结或隐身实时解答，全部核心功能免费使用。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(paper.secondary)
                }

                // Dual Hero Mode Cards: 会议总结 + 实时解答
                HStack(alignment: .top, spacing: 16) {
                    summaryModeCard
                    liveQAModeCard
                }

                // Embedded Listen Hub (includes merged 本地知识库)
                VStack(alignment: .leading, spacing: 14) {
                    Picker("会议与知识资料", selection: $hubSection) {
                        Text("历史纪要").tag(ListenHubSection.pastMeetings)
                        Text("背景卡与热词").tag(ListenHubSection.briefAndDictionary)
                        Text("本地知识库").tag(ListenHubSection.knowledgeBase)
                        Text("速记与导出").tag(ListenHubSection.notesAndExport)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 460)

                    if let coordinator = activeCoordinator {
                        ListenHubEmbeddedContentView(
                            coordinator: coordinator,
                            section: hubSection,
                            onOpenSettings: { appState.openSettings(initialSection: .aiModel) }
                        )
                        .frame(minHeight: 360)
                        .background(paper.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                        )
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 840, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(paper.plateTop)
        .onAppear {
            if !appliedInitial {
                hubSection = initialSection
                appliedInitial = true
            }
        }
    }

    private var summaryModeCard: some View {
        let isRunningSummary = appState.isMeetingSummaryActive
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("会议总结")
                    .font(.system(size: 20, weight: .medium, design: .serif))
                    .foregroundStyle(paper.ink)
                Spacer()
                Text(isRunningSummary ? "记录中" : "双轨纪要")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isRunningSummary ? paper.signal : paper.chipMistInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(isRunningSummary ? paper.chipButter : paper.chipMist, in: Capsule())
            }
            Text("后台安静伴听，顶部胶囊显示波形与一键「标重点」；结束自动生成结构化纪要与待办。")
                .font(.system(size: 13))
                .foregroundStyle(paper.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(
                "同时采集麦克风（双轨分人）",
                isOn: Binding(
                    get: { appState.persisted.listenConfig.micDualTrackEnabled },
                    set: {
                        appState.persisted.listenConfig.micDualTrackEnabled = $0
                        appState.schedulePersist()
                    }
                )
            )
            .font(.system(size: 12.5))
            .tint(paper.signal)

            Spacer(minLength: 4)

            Button {
                appState.toggleDualLineListen(modeID: "meeting")
            } label: {
                Text(isRunningSummary ? "展开实时字幕与笔记" : "开始会议总结")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 208, alignment: .topLeading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 14, y: 5)
    }

    private var liveQAModeCard: some View {
        let isRunningQA = appState.isLiveQAActive
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实时解答")
                    .font(.system(size: 20, weight: .medium, design: .serif))
                    .foregroundStyle(paper.ink)
                Spacer()
                Text(isRunningQA ? "隐身解答中" : "共享隐身")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.chipSageInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(paper.chipSage, in: Capsule())
            }
            Text("边听边出要点答案，融合背景卡与本地知识库；支持胶囊一键「看屏解惑」与手机防录屏副屏。")
                .font(.system(size: 13))
                .foregroundStyle(paper.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 14) {
                Toggle(
                    "共享隐身",
                    isOn: Binding(
                        get: { appState.persisted.listenConfig.stealthShareHidden },
                        set: {
                            appState.persisted.listenConfig.stealthShareHidden = $0
                            appState.persisted.stealthInScreenShare = $0
                            appState.isStealthEnabled = $0
                            appState.schedulePersist()
                        }
                    )
                )
                .tint(paper.signal)

                Toggle(
                    "同步手机副屏",
                    isOn: Binding(
                        get: { appState.persisted.listenConfig.syncLiveQAToMobile },
                        set: {
                            appState.persisted.listenConfig.syncLiveQAToMobile = $0
                            appState.schedulePersist()
                        }
                    )
                )
                .tint(paper.signal)
            }
            .font(.system(size: 12.5))

            Picker(
                "回答长度",
                selection: Binding(
                    get: { appState.persisted.listenConfig.answerLength },
                    set: {
                        appState.persisted.listenConfig.answerLength = $0
                        appState.schedulePersist()
                    }
                )
            ) {
                ForEach(ListenAnswerLength.allCases) { len in
                    Text(len.displayName).tag(len)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Button {
                appState.toggleDualLineListen(modeID: "interview")
            } label: {
                Text(isRunningQA ? "展开实时提词卡" : "开启实时解答")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 208, alignment: .topLeading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 14, y: 5)
    }
}
