import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedUI

struct MeetingMainRootView: View {
    @Bindable var appState: MeetingAppState
    @Environment(\.colorScheme) private var colorScheme

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    var body: some View {
        if appState.cloudAccount.requiresLoginGate {
            CloudLoginGateView(
                cloud: appState.cloudAccount,
                palette: palette,
                productName: "Tally Meeting",
                productSubtitle: "会议总结 · 隐身实时解答（全功能免费）",
                features: [
                    CloudLoginFeatureItem(
                        title: "1. 双轨会议总结",
                        subtitle: "同时捕获系统声音与麦克风，支持 Apple 原生、本机离线 ONNX 与云端 Whisper，结束自动生成纪要与待办。"
                    ),
                    CloudLoginFeatureItem(
                        title: "2. 隐身实时解答与知识库",
                        subtitle: "关键场合边听边出答复，支持防录屏隐身提词浮窗与本地简历/文档全文检索。"
                    )
                ],
                footnote: "与 Tally Agent 共用同一个 Tally Cloud 账号登录；Tally Meeting 当前全功能免费开放，且不占用远程电脑绑定配额。"
            )
        } else {
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(paper.hairlineSoft).frame(width: 0.6)
                detailContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paper.plateTop)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TallyLogo().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Tally Meeting")
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                        .foregroundStyle(paper.ink)
                    Text("会议总结 · 实时解答")
                        .font(.system(size: 10.5))
                        .foregroundStyle(paper.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 28)
            .padding(.bottom, 14)

            ForEach(MeetingMainSection.allCases) { section in
                let selected = appState.selectedMainSection == section
                Button {
                    appState.selectedMainSection = section
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 13.5, weight: .medium))
                            .frame(width: 18)
                        Text(section.title)
                            .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                        Spacer()
                    }
                    .foregroundStyle(selected ? paper.ink : paper.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .background(selected ? paper.well : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if let user = appState.cloudAccount.user {
                Button {
                    appState.selectedMainSection = .settings
                    appState.selectedSettingsSection = .generalAndAccount
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(paper.chipSageInk)
                            .frame(width: 7, height: 7)
                        Text(user.displayName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.ink)
                            .lineLimit(1)
                        Spacer()
                        Text("FREE")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(paper.chipSageInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(paper.chipSage, in: Capsule())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(palette.homeSidebar)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedMainSection {
        case .meetingAndQA:
            MeetingAndQAHomeView(appState: appState, palette: palette, initialSection: .pastMeetings)
        case .knowledgeAndHistory:
            MeetingAndQAHomeView(appState: appState, palette: palette, initialSection: appState.requestedHubSection ?? .knowledgeBase)
        case .settings:
            MeetingSettingsView(appState: appState, palette: palette)
        }
    }
}
