import TallySharedUI
import DingPinCore
import SwiftUI

/// Business Line 1 Home: Coding Agent Companion in Porcelain Deck style.
/// Decision-first triage cards with zero legacy watch/pin window prerequisites.
struct AgentCompanionView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme
    @State private var showAllTools = false
    @State private var expandedDecisionIDs: Set<String> = []

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var allSessions: [AgentSessionSnapshot] {
        appState.agentHooks.sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var needsActionSessions: [AgentSessionSnapshot] {
        allSessions.filter { $0.phase == .needsAttention || $0.phase == .failed }
    }

    private var activeAndRecentSessions: [AgentSessionSnapshot] {
        allSessions.filter { $0.phase != .needsAttention && $0.phase != .failed }
    }

    var body: some View {
        let hooks = appState.agentHooks
        let runningCount = activeAndRecentSessions.filter { $0.phase == .working }.count
        let detectedTools = AgentKind.installableCases.filter {
            (hooks.statuses[$0] ?? .notDetected) != .notDetected
        }
        let undetectedTools = AgentKind.installableCases.filter {
            (hooks.statuses[$0] ?? .notDetected) == .notDetected
        }

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Editorial Serif Headline + Assistant Bubble
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(needsActionSessions.isEmpty ? "一切顺畅，暂无待处理项" : "有 \(needsActionSessions.count) 件事等你处理")
                            .font(.system(size: 30, weight: .medium, design: .serif))
                            .foregroundStyle(paper.ink)
                        Spacer()
                        HStack(spacing: 8) {
                            if !hooks.unpinnedAlerts.isEmpty {
                                Button("全部已读") {
                                    hooks.markUnpinnedAlertsRead(Set(hooks.unpinnedAlerts.map(\.id)))
                                }
                                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                            }
                            Button("重新检测工具") {
                                hooks.autoInstallDetectedAgents()
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        }
                    }

                    // Porcelain Deck soft grey assistant bubble (no border, no tail)
                    HStack(spacing: 12) {
                        Circle()
                            .fill(needsActionSessions.isEmpty ? paper.chipSageInk : paper.signal)
                            .frame(width: 8, height: 8)
                        Text(assistantBubbleCopy(running: runningCount, detected: detectedTools.count))
                            .font(.system(size: 14))
                            .foregroundStyle(paper.label)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if appState.companionController?.hasConnectedMobileClient == true {
                            Text("手机在线")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(paper.chipSageInk)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(paper.chipSage, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(paper.bubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }

                if !hooks.statusMessage.isEmpty {
                    HStack {
                        Text(hooks.statusMessage)
                            .font(.system(size: 12.5))
                            .foregroundStyle(paper.secondary)
                        Spacer()
                        Button("关闭") { hooks.statusMessage = "" }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(paper.tertiary)
                    }
                }

                // Section 1: Pending Decisions Deck
                if !needsActionSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("等你拍板")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(paper.secondary)

                        ForEach(Array(needsActionSessions.enumerated()), id: \.element.id) { index, session in
                            decisionCard(
                                session,
                                counter: "\(index + 1) / \(needsActionSessions.count)",
                                isUrgent: true
                            )
                        }
                    }
                }

                // Section 2: Running & Handled Timeline
                VStack(alignment: .leading, spacing: 12) {
                    Text("运行中与最近完成")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(paper.secondary)

                    if activeAndRecentSessions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("尚未收到会话事件")
                                .font(.system(size: 16, weight: .medium, design: .serif))
                                .foregroundStyle(paper.ink)
                            Text("已检测到的工具默认自动接入提醒。启动 Claude Code、Codex 或 Cursor 后，顶部胶囊会自动浮现动态。")
                                .font(.system(size: 13))
                                .foregroundStyle(paper.secondary)
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(paper.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                        )
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(activeAndRecentSessions.enumerated()), id: \.element.id) { idx, session in
                                if idx > 0 {
                                    Rectangle()
                                        .fill(paper.hairlineSoft)
                                        .frame(height: 0.5)
                                        .padding(.leading, 18)
                                }
                                timelineRow(session)
                            }
                        }
                        .background(paper.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                        )
                    }
                }

                // Section 3: Local Coding Agent Hooks Matrix (detected first, undetected collapsed)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("本机编程工具自动接入（已检测 \(detectedTools.count) / 支持 \(AgentKind.installableCases.count)）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(paper.secondary)
                        Spacer()
                        if !hooks.codexStatus.isEmpty {
                            Text("Codex：\(hooks.codexStatus)")
                                .font(.system(size: 12))
                                .foregroundStyle(paper.tertiary)
                        }
                    }

                    if !detectedTools.isEmpty {
                        toolMatrixGrid(detectedTools, hooks: hooks)
                    } else {
                        Text("暂未自动检测到已安装的编程工具，可展开下方列表手动接入。")
                            .font(.system(size: 13))
                            .foregroundStyle(paper.secondary)
                    }

                    if !undetectedTools.isEmpty {
                        DisclosureGroup(isExpanded: $showAllTools) {
                            toolMatrixGrid(undetectedTools, hooks: hooks)
                                .padding(.top, 10)
                        } label: {
                            Text(showAllTools ? "收起未检测到的工具（\(undetectedTools.count)）" : "展开其余支持工具（\(undetectedTools.count)）")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(paper.secondary)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(paper.plateTop)
    }

    private func assistantBubbleCopy(running: Int, detected: Int) -> String {
        if !needsActionSessions.isEmpty {
            return "已自动接入本机 \(detected) 个编程工具，当前有 \(needsActionSessions.count) 项阻塞等待你确认，同时已同步到顶部胶囊。"
        }
        if running > 0 {
            return "有 \(running) 个编程会话正在后台推进；需要审批或完成后，顶部胶囊会立刻浮出卡片，离开电脑 45 秒自动转推手机。"
        }
        return "已自动接入本机 \(detected) 个编程工具，无需手动关注窗口；启动任意 Agent 即可由顶部胶囊全程伴随提醒。"
    }

    private func decisionCard(_ session: AgentSessionSnapshot, counter: String, isUrgent: Bool) -> some View {
        let showProject = !session.projectName.isEmpty && session.projectName != session.agent.displayName
        let fullText = session.effectiveMarkdown
        let isLong = fullText.count > 160 || fullText.contains("\n")
        let isExpanded = expandedDecisionIDs.contains(session.sessionID)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(session.agent.displayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isUrgent ? paper.chipButterInk : paper.chipMistInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(isUrgent ? paper.chipButter : paper.chipMist, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                if showProject {
                    Text(session.projectName)
                        .font(.system(size: 13))
                        .foregroundStyle(paper.secondary)
                }
                Spacer()
                Text(counter)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(paper.tertiary)
            }

            if !session.headline.isEmpty {
                Text(session.headline)
                    .font(.system(size: 20, weight: .medium, design: .serif))
                    .foregroundStyle(paper.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !fullText.isEmpty {
                let displayedBody = isExpanded
                    ? AgentHookNormalizer.formatMarkdownForNotification(fullText, maxLength: 6000)
                    : (session.detail.isEmpty ? AgentHookNormalizer.stripMarkdownForPreview(fullText, maxLength: 260) : session.detail)
                Text(displayedBody)
                    .font(.system(size: 14))
                    .foregroundStyle(paper.secondary)
                    .lineLimit(isExpanded ? nil : 3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if isLong {
                    Button(isExpanded ? "收起" : "展开完整回复") {
                        if isExpanded {
                            expandedDecisionIDs.remove(session.sessionID)
                        } else {
                            expandedDecisionIDs.insert(session.sessionID)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(paper.ink)
                }
            }

            HStack(spacing: 10) {
                Button("稍后 / 已读") {
                    markHandled(session)
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, palette: palette))

                Button("跳回原窗口") {
                    appState.agentHooks.activateSessionWindow(session)
                    markHandled(session)
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))

                Spacer()
                Text(session.updatedAt, style: .relative)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(paper.tertiary)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 14, y: 5)
    }

    private func timelineRow(_ session: AgentSessionSnapshot) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(session.headline.isEmpty ? session.agent.displayName : session.headline)
                        .font(.system(size: 15, weight: .medium, design: .serif))
                        .foregroundStyle(paper.ink)
                        .lineLimit(1)
                    Text(phaseLabel(session.phase))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(session.phase == .working ? paper.chipSageInk : paper.chipMistInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(session.phase == .working ? paper.chipSage : paper.chipMist, in: Capsule())
                }
                let subtitleParts = [
                    session.agent.displayName,
                    session.projectName == session.agent.displayName ? "" : session.projectName,
                    session.detail
                ].filter { !$0.isEmpty }
                Text(subtitleParts.joined(separator: " · "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(paper.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(session.updatedAt, style: .relative)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(paper.tertiary)
            Button("跳转") {
                appState.agentHooks.activateSessionWindow(session)
            }
            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func toolMatrixGrid(_ kinds: [AgentKind], hooks: AgentHookCenter) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 10)], spacing: 10) {
            ForEach(kinds, id: \.self) { kind in
                let status = hooks.statuses[kind] ?? .notDetected
                let installed = status == .installed
                Button {
                    if installed {
                        hooks.uninstall(kind)
                    } else {
                        hooks.install(kind)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(installed ? paper.chipSageInk : paper.tertiary.opacity(0.45))
                            .frame(width: 7, height: 7)
                        Text(kind.displayName)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(paper.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(installed ? "已自动提醒" : "点击启用")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(installed ? paper.chipSageInk : paper.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(installed ? paper.chipSage : paper.well, in: Capsule())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func markHandled(_ session: AgentSessionSnapshot) {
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

    private func phaseLabel(_ phase: AgentHookPhase) -> String {
        switch phase {
        case .needsAttention: return "等你确认"
        case .failed: return "执行报错"
        case .working: return "运行中"
        case .completed: return "已完成"
        case .idle: return "空闲"
        }
    }
}
