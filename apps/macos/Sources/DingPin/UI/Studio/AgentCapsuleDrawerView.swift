import AppKit
import DingPinCore
import SwiftUI
import TallySharedUI

/// Expanded Agent Capsule command drawer: 100% focused on Coding Agent triage & one-tap jump-back.
struct AgentCapsuleDrawerView: View {
    @Bindable var appState: AppState
    let collapse: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedSessionIDs: Set<String> = []

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    private var sessions: [AgentSessionSnapshot] {
        appState.agentHooks.sessions.values.sorted { lhs, rhs in
            let lUrgent = lhs.phase == .needsAttention || lhs.phase == .failed
            let rUrgent = rhs.phase == .needsAttention || rhs.phase == .failed
            if lUrgent != rUrgent { return lUrgent }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private var urgentSessions: [AgentSessionSnapshot] {
        sessions.filter { $0.phase == .needsAttention || $0.phase == .failed }
    }

    private var unpinnedAlerts: [ObservationEvent] {
        appState.agentHooks.unpinnedAlerts
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Circle()
                    .fill(urgentSessions.isEmpty && unpinnedAlerts.isEmpty ? paper.chipSageInk : paper.signal)
                    .frame(width: 8, height: 8)
                Text(headerTitle)
                    .font(.system(size: 15, weight: .semibold, design: .serif))
                    .foregroundStyle(paper.ink)
                Spacer()
                if !unpinnedAlerts.isEmpty {
                    Button("全部已读") {
                        appState.agentHooks.markUnpinnedAlertsRead(Set(unpinnedAlerts.map(\.id)))
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(paper.well, in: Capsule())
                }
                Button(action: collapse) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(paper.secondary)
                        .frame(width: 26, height: 26)
                        .background(paper.surface, in: Circle())
                        .overlay(Circle().strokeBorder(paper.engraveDark, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起胶囊")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(paper.plateTop)

            Rectangle().fill(paper.hairlineSoft).frame(height: 0.5)

            // Agent sessions & alerts list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if sessions.isEmpty && unpinnedAlerts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("一切顺畅，暂无待处理项")
                                .font(.system(size: 16, weight: .medium, design: .serif))
                                .foregroundStyle(paper.ink)
                            Text("本机已安装的 Claude Code、Codex、Cursor 等 Agent 运行或请求确认时会自动在此浮现。")
                                .font(.system(size: 12))
                                .foregroundStyle(paper.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                        )
                    } else {
                        ForEach(sessions.prefix(6)) { session in
                            sessionRow(session)
                        }
                    }
                }
                .padding(14)
            }
            .background(paper.plateTop)

            Rectangle().fill(paper.hairlineSoft).frame(height: 0.5)

            // Footer
            HStack {
                let installedCount = appState.agentHooks.statuses.values.filter { $0 == .installed }.count
                Text("已自动接入 \(installedCount) 个编程工具")
                    .font(.system(size: 11.5))
                    .foregroundStyle(paper.tertiary)
                Spacer()
                Button("打开主工作台") {
                    collapse()
                    appState.openMainHome(section: .bots)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(paper.ink)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(paper.plateTop)
        }
        .background(paper.plateTop)
    }

    private var headerTitle: String {
        let count = max(urgentSessions.count, unpinnedAlerts.count)
        if count > 0 { return "有 \(count) 条会话等你处理" }
        let running = sessions.filter { $0.phase == .working }.count
        if running > 0 { return "\(running) 个会话正在运行" }
        return "Tally 灵动胶囊"
    }

    private func quickLauncher(title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? paper.surface : paper.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(active ? paper.ink : paper.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.clear : paper.sleeve, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    private func sessionRow(_ session: AgentSessionSnapshot) -> some View {
        let urgent = session.phase == .needsAttention || session.phase == .failed
        let showProject = !session.projectName.isEmpty && session.projectName != session.agent.displayName
        let fullText = session.effectiveMarkdown
        let isLong = fullText.count > 140 || fullText.contains("\n")
        let isExpanded = expandedSessionIDs.contains(session.sessionID)
        let phaseColors: (bg: Color, fg: Color) = switch session.phase {
        case .needsAttention: (paper.chipButter, paper.chipButterInk)
        case .failed: (paper.signal.opacity(0.14), paper.signal)
        case .working: (paper.chipSage, paper.chipSageInk)
        case .completed, .idle: (paper.chipMist, paper.chipMistInk)
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(session.agent.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(urgent ? paper.chipButterInk : paper.chipMistInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(urgent ? paper.chipButter : paper.chipMist, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                if showProject {
                    Text(session.projectName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(paper.secondary)
                        .lineLimit(1)
                }
                Text(session.phase.badgeText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(phaseColors.fg)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(phaseColors.bg, in: Capsule())
                Spacer()
                Text(session.updatedAt, style: .relative)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(paper.tertiary)
            }

            if !session.headline.isEmpty {
                Text(session.headline)
                    .font(.system(size: 14, weight: .medium, design: .serif))
                    .foregroundStyle(paper.ink)
                    .lineLimit(2)
            }

            if !fullText.isEmpty {
                let displayedBody = isExpanded
                    ? AgentHookNormalizer.formatMarkdownForNotification(fullText, maxLength: 6000)
                    : (session.detail.isEmpty ? AgentHookNormalizer.stripMarkdownForPreview(fullText, maxLength: 260) : session.detail)
                Text(displayedBody)
                    .font(.system(size: 12))
                    .foregroundStyle(paper.secondary)
                    .lineLimit(isExpanded ? nil : 2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if isLong {
                    Button(isExpanded ? "收起" : "查看完整回复") {
                        if isExpanded {
                            expandedSessionIDs.remove(session.sessionID)
                        } else {
                            expandedSessionIDs.insert(session.sessionID)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.ink)
                }
            }

            HStack(spacing: 8) {
                if urgent {
                    Button("稍后 / 已读") {
                        markSessionHandled(session)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(paper.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(paper.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(paper.sleeve, lineWidth: 0.6))
                }

                Button("跳回原窗口") {
                    collapse()
                    appState.agentHooks.activateSessionWindow(session)
                    if urgent {
                        markSessionHandled(session)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(paper.surface)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(paper.ink, in: Capsule())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(urgent ? paper.signal.opacity(0.55) : paper.engraveDark, lineWidth: urgent ? 0.9 : 0.6)
        )
    }

    private func markSessionHandled(_ session: AgentSessionSnapshot) {
        let matchingAlertIDs = Set(
            appState.agentHooks.unpinnedAlerts
                .filter { $0.source == session.agent.displayName }
                .map(\.id)
        )
        appState.agentHooks.markUnpinnedAlertsRead(matchingAlertIDs)
        appState.agentHooks.sessions[session.sessionID] = AgentSessionSnapshot(
            id: session.sessionID,
            agent: session.agent,
            sessionID: session.sessionID,
            cwd: session.cwd,
            projectName: session.projectName,
            sessionTitle: session.sessionTitle,
            phase: .completed,
            headline: session.headline,
            detail: session.detail,
            markdownBody: session.markdownBody,
            matchedPinID: session.matchedPinID,
            matchedWindowID: session.matchedWindowID,
            matchedPID: session.matchedPID,
            ancestorPIDs: session.ancestorPIDs,
            updatedAt: Date(),
            lastAlertAt: session.lastAlertAt
        )
        appState.agentHooks.onSessionsChanged?()
    }
}
