import DingPinCore
import SwiftUI
import TallySharedUI

/// Compact in-place detail page for the Agent guard block.
/// Keeps session triage and tool integration inside the 388×500 companion card.
struct CompactAgentDetailView: View {
    @Bindable var appState: AppState
    let onBack: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showAllTools = false
    @State private var expandedSessionIDs: Set<String> = []

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var sessions: [AgentSessionSnapshot] {
        appState.agentHooks.sessions.values.sorted { lhs, rhs in
            let lhsPending = lhs.phase == .needsAttention || lhs.phase == .failed
            let rhsPending = rhs.phase == .needsAttention || rhs.phase == .failed
            if lhsPending != rhsPending { return lhsPending }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private var detectedTools: [AgentKind] {
        AgentKind.installableCases.filter {
            (appState.agentHooks.statuses[$0] ?? .notDetected) != .notDetected
        }
    }

    private var undetectedTools: [AgentKind] {
        AgentKind.installableCases.filter {
            (appState.agentHooks.statuses[$0] ?? .notDetected) == .notDetected
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.tr("common.back", default: "返回"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(paper.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()
                Text(L10n.tr("agent.compact.guard_title", default: "Agent 守护"))
                    .font(.system(size: 15, weight: .semibold, design: .serif))
                    .foregroundStyle(paper.ink)
                Spacer()

                Button {
                    appState.agentHooks.autoInstallDetectedAgents()
                } label: {
                    Text("重检")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(paper.secondary)
                        .padding(.horizontal, 4)
                        .frame(height: 28)
                }
                .buttonStyle(.plain)
                .help("重新检测工具")
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                Rectangle().fill(paper.hairlineSoft).frame(height: 0.5)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("会话状态")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(paper.secondary)
                            Spacer()
                            if !appState.agentHooks.unpinnedAlerts.isEmpty {
                                Button("全部已读") {
                                    appState.agentHooks.markUnpinnedAlertsRead(
                                        Set(appState.agentHooks.unpinnedAlerts.map(\.id))
                                    )
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(paper.ink)
                            }
                        }

                        if sessions.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("尚未收到会话事件")
                                    .font(.system(size: 13, weight: .semibold, design: .serif))
                                    .foregroundStyle(paper.ink)
                                Text("启动 Claude Code、Codex 或 Cursor 后，这里会显示实时状态。")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(paper.secondary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(paper.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            VStack(spacing: 8) {
                                ForEach(sessions, id: \.sessionID) { session in
                                    sessionCard(session)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("工具接入（已检测 \(detectedTools.count) / 支持 \(AgentKind.installableCases.count)）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(paper.secondary)

                        if !detectedTools.isEmpty {
                            toolGrid(detectedTools)
                        }

                        if !undetectedTools.isEmpty {
                            DisclosureGroup(isExpanded: $showAllTools) {
                                toolGrid(undetectedTools)
                                    .padding(.top, 8)
                            } label: {
                                Text("其余支持工具（\(undetectedTools.count)）")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(paper.secondary)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(paper.plateTop)
        .foregroundStyle(paper.ink)
    }

    private func sessionCard(_ session: AgentSessionSnapshot) -> some View {
        let isExpanded = expandedSessionIDs.contains(session.sessionID)
        let fullText = session.effectiveMarkdown
        let detail = session.detail.isEmpty
            ? AgentHookNormalizer.stripMarkdownForPreview(fullText, maxLength: 120)
            : session.detail
        let showProject = !session.projectName.isEmpty && session.projectName != session.agent.displayName

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(phaseColor(session.phase)).frame(width: 6, height: 6)
                Text(session.agent.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(paper.label)
                if showProject {
                    Text("· \(session.projectName)")
                        .font(.system(size: 10))
                        .foregroundStyle(paper.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(phaseText(session.phase))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(phaseColor(session.phase))
            }

            if !session.headline.isEmpty {
                Text(session.headline)
                    .font(.system(size: 13.5, weight: .semibold, design: .serif))
                    .foregroundStyle(paper.ink)
                    .lineLimit(2)
            }

            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(paper.secondary)
                    .lineLimit(isExpanded ? nil : 3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Text(session.updatedAt, style: .relative)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(paper.tertiary)
                if fullText.count > 120 || fullText.contains("\n") {
                    Button(isExpanded ? "收起" : "展开") {
                        if isExpanded { expandedSessionIDs.remove(session.sessionID) }
                        else { expandedSessionIDs.insert(session.sessionID) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(paper.secondary)
                }
                Spacer(minLength: 4)
                Button("跳转") {
                    appState.agentHooks.activateSessionWindow(session)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(paper.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(paper.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.5))
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.5)
        )
    }

    private func toolGrid(_ tools: [AgentKind]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(tools, id: \.self) { kind in
                let installed = (appState.agentHooks.statuses[kind] ?? .notDetected) == .installed
                Button {
                    if installed {
                        appState.agentHooks.uninstall(kind)
                    } else {
                        appState.agentHooks.install(kind)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(installed ? paper.chipSageInk : paper.tertiary.opacity(0.5))
                            .frame(width: 5, height: 5)
                        Text(kind.displayName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(paper.ink)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(installed ? "开" : "关")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(installed ? paper.chipSageInk : paper.tertiary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .help(installed ? "点击停用 \(kind.displayName)" : "点击启用 \(kind.displayName)")
            }
        }
    }

    private func phaseColor(_ phase: AgentHookPhase) -> Color {
        switch phase {
        case .needsAttention, .failed: return paper.signal
        case .working: return paper.chipSageInk
        case .completed, .idle: return paper.tertiary
        }
    }

    private func phaseText(_ phase: AgentHookPhase) -> String {
        switch phase {
        case .needsAttention: return "等你确认"
        case .failed: return "执行报错"
        case .working: return "运行中"
        case .completed: return "已完成"
        case .idle: return "空闲"
        }
    }
}
