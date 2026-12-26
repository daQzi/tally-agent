import AppKit
import CoreImage
import DingPinCore
import SwiftUI
import TallySharedUI

/// Unified Precision Utility `会话` triage tab for macOS (420×560):
/// - Direct session list (urgent first with vermilion rail, running, recent) with zero dead subpage hops.
/// - Unified unread count matching Capsule/Dock, mute-30m pill, mark-all-read, and collapsible detected/undetected tools.
struct CompactCompanionHomeView: View {
    @Bindable var appState: AppState
    let onOpenSettings: () -> Void
    let onOpenRemote: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedSessionIDs: Set<String> = []
    @State private var showToolsDrawer = false
    @State private var showUndetectedTools = false

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var sortedSessions: [AgentSessionSnapshot] {
        appState.agentHooks.sessions.values.sorted { lhs, rhs in
            let lUrgent = lhs.phase == .needsAttention || lhs.phase == .failed
            let rUrgent = rhs.phase == .needsAttention || rhs.phase == .failed
            if lUrgent != rUrgent { return lUrgent }
            if (lhs.phase == .working) != (rhs.phase == .working) { return lhs.phase == .working }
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
        let unreadCount = appState.totalUnreadCapsuleCount
        let runningCount = sortedSessions.filter { $0.phase == .working }.count

        VStack(spacing: 0) {
            // Compact triage action bar
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(unreadCount > 0 ? paper.signal : (runningCount > 0 ? paper.chipSageInk : paper.tertiary))
                        .frame(width: 6, height: 6)
                    Text(statusSummary(unreadCount: unreadCount, runningCount: runningCount))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(paper.label)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // Mute 30m / Resume pill
                Button {
                    if appState.isAlertsMutedEffective {
                        appState.resumeAlerts()
                    } else {
                        appState.muteAlertsFor(minutes: 30)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: appState.isAlertsMutedEffective ? "bell.slash.fill" : "bell.slash")
                            .font(.system(size: 10))
                        Text(appState.isAlertsMutedEffective ? "恢复提醒" : "静音 30m")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(appState.isAlertsMutedEffective ? paper.signal : paper.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(appState.isAlertsMutedEffective ? paper.signal.opacity(0.12) : paper.well, in: Capsule())
                }
                .buttonStyle(.plain)

                if unreadCount > 0 {
                    Button {
                        appState.markAllCapsuleAlertsRead()
                    } label: {
                        Text("全部已读")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(paper.chipMistInk)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(paper.chipMist, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(paper.hairlineSoft).frame(height: 0.5)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if sortedSessions.isEmpty {
                        emptySessionsCard
                    } else {
                        VStack(spacing: 8) {
                            ForEach(sortedSessions, id: \.sessionID) { session in
                                sessionCard(session)
                            }
                        }
                    }

                    // Collapsible local Coding Agent tools strip (split detected / undetected)
                    toolsCard
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if hasMissingCorePermission {
                inlinePermissionsBanner
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
        .background(paper.plateTop)
        .foregroundStyle(paper.ink)
        .onAppear {
            appState.agentHooks.refreshStatuses()
        }
    }

    private func statusSummary(unreadCount: Int, runningCount: Int) -> String {
        if appState.isAlertsMutedEffective { return "提醒已静音" }
        if unreadCount > 0 { return "\(unreadCount) 条待处理" }
        if runningCount > 0 { return "\(runningCount) 个运行中" }
        return "已守护 \(detectedTools.count) 个工具"
    }

    private var emptySessionsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("当前没有活跃的 Agent 会话")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(paper.ink)
            Text("启动 Claude Code、Codex、Cursor 或 Gemini CLI 后，待确认或异常事件会自动聚合在此；切回原窗口时提醒会自动消退。")
                .font(.system(size: 11.5))
                .foregroundStyle(paper.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
    }

    private func sessionCard(_ session: AgentSessionSnapshot) -> some View {
        let urgent = session.phase == .needsAttention || session.phase == .failed
        let isExpanded = expandedSessionIDs.contains(session.sessionID)
        let fullText = session.effectiveMarkdown
        let preview = session.detail.isEmpty
            ? AgentHookNormalizer.stripMarkdownForPreview(fullText, maxLength: 140)
            : session.detail
        let showProject = !session.projectName.isEmpty && session.projectName != session.agent.displayName
        let shortPath = shortenPath(session.cwd)

        return HStack(spacing: 0) {
            if urgent {
                Rectangle()
                    .fill(paper.signal)
                    .frame(width: 3)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(session.agent.displayName)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(urgent ? paper.signal : paper.label)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(urgent ? paper.signal.opacity(0.12) : paper.well, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    if showProject {
                        Text(session.projectName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .lineLimit(1)
                    } else if !shortPath.isEmpty {
                        Text(shortPath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(paper.tertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Circle().fill(phaseColor(session.phase)).frame(width: 5.5, height: 5.5)
                    Text(phaseText(session.phase))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(urgent ? paper.signal : paper.secondary)
                    Text(session.updatedAt, style: .relative)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(paper.tertiary)
                }

                if !session.headline.isEmpty {
                    Text(session.headline)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(paper.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !preview.isEmpty && preview != session.headline {
                    Text(isExpanded ? fullText : preview)
                        .font(.system(size: 11.5))
                        .foregroundStyle(paper.secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button {
                        appState.agentHooks.activateSessionWindow(session)
                        appState.agentHooks.markSessionHandled(session.sessionID)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.system(size: 10, weight: .semibold))
                            Text("定位会话")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(urgent ? paper.onInk : paper.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(urgent ? paper.ink : paper.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if urgent {
                        Button {
                            appState.agentHooks.markSessionHandled(session.sessionID)
                        } label: {
                            Text("已处理")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(paper.secondary)
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(paper.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    if fullText.count > 120 || fullText.contains("\n") {
                        Button(isExpanded ? "收起" : "完整回复") {
                            if isExpanded { expandedSessionIDs.remove(session.sessionID) }
                            else { expandedSessionIDs.insert(session.sessionID) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(paper.accent)
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(urgent ? paper.signal.opacity(0.45) : paper.engraveDark, lineWidth: urgent ? 0.9 : 0.6)
        )
    }

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { showToolsDrawer.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(paper.secondary)
                    Text("已接入工具 \(detectedTools.count) / \(AgentKind.installableCases.count)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(paper.label)
                    Spacer()
                    Button("重检") {
                        appState.agentHooks.autoInstallDetectedAgents()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(paper.accent)
                    Image(systemName: showToolsDrawer ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(paper.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showToolsDrawer {
                if !detectedTools.isEmpty {
                    toolGrid(detectedTools)
                }
                if !undetectedTools.isEmpty {
                    DisclosureGroup(isExpanded: $showUndetectedTools) {
                        toolGrid(undetectedTools).padding(.top, 6)
                    } label: {
                        Text("未检测到（\(undetectedTools.count)）")
                            .font(.system(size: 11))
                            .foregroundStyle(paper.secondary)
                    }
                }
            }
        }
        .padding(11)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
    }

    private func toolGrid(_ tools: [AgentKind]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(tools, id: \.self) { kind in
                let installed = (appState.agentHooks.statuses[kind] ?? .notDetected) == .installed
                Button {
                    if installed { appState.agentHooks.uninstall(kind) }
                    else { appState.agentHooks.install(kind) }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(installed ? paper.chipSageInk : paper.tertiary.opacity(0.45))
                            .frame(width: 5, height: 5)
                        Text(kind.displayName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(paper.ink)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(installed ? "开" : "关")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(installed ? paper.chipSageInk : paper.tertiary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(paper.well, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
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
        case .needsAttention: return "待确认"
        case .failed: return "异常"
        case .working: return "运行中"
        case .completed: return "已完成"
        case .idle: return "空闲"
        }
    }

    private func shortenPath(_ cwd: String) -> String {
        let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.split(separator: "/")
        return parts.suffix(2).joined(separator: "/")
    }

    private var hasMissingCorePermission: Bool {
        !appState.hasScreenRecordingPermission() || !appState.passthroughPermissionStatus().isFullyVerified
    }

    private var inlinePermissionsBanner: some View {
        let screenOK = appState.hasScreenRecordingPermission()
        let axStatus = appState.passthroughPermissionStatus()
        let axOK = axStatus.isFullyVerified

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(paper.chipButterInk)
                Text("完成以下两项授权即可正常远控与定位会话")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("完整清单") {
                    appState.showStartupCorePermissionGuideIfNeeded(force: true)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(paper.chipButterInk)
                .buttonStyle(.plain)
            }

            VStack(spacing: 5) {
                inlinePermissionRow(
                    symbol: "macwindow",
                    title: "屏幕录制",
                    granted: screenOK,
                    actionLabel: "去开启",
                    primary: !screenOK
                ) {
                    _ = appState.requestScreenRecordingPermission()
                }
                inlinePermissionRow(
                    symbol: "hand.tap.fill",
                    title: "辅助功能",
                    granted: axOK,
                    actionLabel: axStatus.needsRelaunchForPostEventCache ? "重启生效" : "去开启",
                    primary: screenOK && !axOK
                ) {
                    if axStatus.needsRelaunchForPostEventCache {
                        appState.relaunchApplication()
                    } else {
                        _ = appState.requestEventPassthroughPermission()
                    }
                }
            }
        }
        .padding(10)
        .background(paper.chipButter.opacity(0.62), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(paper.chipButterInk.opacity(0.28), lineWidth: 0.75)
        )
    }

    private func inlinePermissionRow(
        symbol: String,
        title: String,
        granted: Bool,
        actionLabel: String,
        primary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(granted ? paper.chipSageInk : paper.secondary)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(paper.ink)
            Spacer()
            if granted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(paper.chipSageInk)
            } else {
                Button(actionLabel, action: action)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(primary ? paper.onInk : paper.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(primary ? paper.ink : paper.surface, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(primary ? Color.clear : paper.hairlineSoft, lineWidth: 0.6)
                    )
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Dedicated Precision Utility `远控` peer tab for macOS (420×560):
/// - Clear host switch (never silently force-starts if user stopped), QR + 9-digit code, active session card,
///   and host permission toggles (Control, Remote Terminal, Remote Files, Unlimited Direct Quality).
struct CompactRemoteHubView: View {
    @Bindable var appState: AppState
    let onOpenNetworkSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var controller: CompanionController?
    @State private var copiedCodeFeedback = false

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let controller {
                    if controller.openuuClientConnected {
                        connectedCard(controller)
                    } else if !controller.isRunning && !controller.isStarting {
                        stoppedCard(controller)
                    } else if controller.isStarting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("agent.compact.starting_remote", default: "正在启动手机远控…"))
                                .font(.system(size: 12))
                                .foregroundStyle(paper.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))
                    } else {
                        pairingCard(controller)
                    }

                    // Quick Host Permissions & Remote Tools Policy
                    VStack(alignment: .leading, spacing: 0) {
                        hostToggleRow(
                            symbol: "hand.tap",
                            title: L10n.tr("remote.allow_control", default: "允许手机操控电脑"),
                            isOn: Binding(
                                get: { controller.allowControl },
                                set: { controller.allowControl = $0 }
                            )
                        )
                        Rectangle().fill(paper.hairlineSoft).frame(height: 0.5).padding(.leading, 36)
                        hostToggleRow(
                            symbol: "terminal",
                            title: "允许手机远程终端 (PTY)",
                            isOn: Binding(
                                get: { appState.persisted.allowRemoteTerminal },
                                set: {
                                    appState.persisted.allowRemoteTerminal = $0
                                    appState.schedulePersist()
                                    controller.syncRemoteToolsPolicy()
                                }
                            )
                        )
                        Rectangle().fill(paper.hairlineSoft).frame(height: 0.5).padding(.leading, 36)
                        hostToggleRow(
                            symbol: "folder",
                            title: "允许手机远程文件管理",
                            isOn: Binding(
                                get: { appState.persisted.allowRemoteFiles },
                                set: {
                                    appState.persisted.allowRemoteFiles = $0
                                    appState.schedulePersist()
                                    controller.syncRemoteToolsPolicy()
                                }
                            )
                        )
                        Rectangle().fill(paper.hairlineSoft).frame(height: 0.5).padding(.leading, 36)
                        hostToggleRow(
                            symbol: "sparkles.tv",
                            title: "直连原画不限码率 (LAN / P2P)",
                            isOn: Binding(
                                get: { appState.persisted.allowUnlimitedDirectQuality },
                                set: {
                                    appState.persisted.allowUnlimitedDirectQuality = $0
                                    appState.schedulePersist()
                                }
                            )
                        )
                    }
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))

                    HStack(spacing: 8) {
                        Button {
                            if controller.isPrivacyCurtainActive {
                                controller.disablePrivacyCurtainLocally()
                            } else {
                                _ = controller.enablePrivacyCurtainLocally(lockOnDisconnect: false)
                            }
                        } label: {
                            Label(
                                controller.isPrivacyCurtainActive ? "解除防窥" : "熄屏防窥",
                                systemImage: controller.isPrivacyCurtainActive ? "eye.slash.fill" : "eye.slash"
                            )
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(controller.isPrivacyCurtainActive ? paper.chipSageInk : paper.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(controller.isPrivacyCurtainActive ? paper.chipSage : paper.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)

                        Button(action: onOpenNetworkSettings) {
                            Label("网络与诊断", systemImage: "waveform.path.ecg")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(paper.ink)
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                                .background(paper.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("agent.compact.preparing_remote", default: "正在准备手机远控…"))
                            .font(.system(size: 12))
                            .foregroundStyle(paper.secondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(14)
        }
        .background(paper.plateTop)
        .foregroundStyle(paper.ink)
        .onAppear(perform: prepareCompanion)
    }

    private func hostToggleRow(symbol: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(paper.secondary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(paper.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(paper.accent)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func stoppedCard(_ controller: CompanionController) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(paper.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("agent.compact.remote_off", default: "手机远控已关闭"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(paper.ink)
                Text(L10n.tr("agent.compact.remote_off_hint", default: "开启后显示配对二维码与 9 位识别码"))
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
            }
            Spacer(minLength: 4)
            Button(L10n.tr("agent.compact.start_remote", default: "开启远控")) {
                Task { @MainActor in await controller.start() }
            }
            .buttonStyle(CompactPillButtonStyle(kind: .primary, paper: paper))
            .frame(width: 84)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))
    }

    private func pairingCard(_ controller: CompanionController) -> some View {
        let qrImage = controller.openuuPairQRString.flatMap { CompactQRCode.image(from: $0) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 100, height: 100)
                        .padding(6)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(paper.hairlineSoft, lineWidth: 0.5))
                } else {
                    VStack(spacing: 5) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(paper.tertiary)
                        Text(controller.errorMessage ?? L10n.tr("connection.qr_waiting", default: "等待配对信息…"))
                            .font(.system(size: 10))
                            .foregroundStyle(paper.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .frame(width: 100, height: 100)
                    .padding(6)
                    .background(paper.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.tr("agent.compact.scan_title", default: "扫码连接这台 Mac"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Text(L10n.tr("agent.compact.scan_hint", default: "打开 Tally 手机端扫一扫即可直连"))
                        .font(.system(size: 11))
                        .foregroundStyle(paper.secondary)

                    HStack(spacing: 5) {
                        Text(controller.openuuFormattedCode.isEmpty ? "--- --- ---" : controller.openuuFormattedCode)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(paper.ink)
                            .textSelection(.enabled)
                        Button {
                            copyDeviceCode(controller)
                        } label: {
                            Image(systemName: copiedCodeFeedback ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(copiedCodeFeedback ? paper.chipSageInk : paper.secondary)
                                .frame(width: 24, height: 24)
                                .background(paper.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(controller.openuuFormattedCode.isEmpty)
                    }
                    .padding(.top, 2)

                    HStack(spacing: 6) {
                        if appState.cloudAccount.isFeatureEnabled,
                           appState.cloudAccount.isAuthenticated,
                           !appState.cloudAccount.boundHostID.isEmpty {
                            Text(L10n.tr("agent.compact.same_account", default: "同账号免扫码"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(paper.chipSageInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(paper.chipSage, in: Capsule())
                        }
                        Button(L10n.tr("settings.remote.rotate_pin", default: "重置密码")) {
                            controller.rotateOpenUUPin()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(paper.accent)
                    }
                }
            }

            HStack {
                Text("远控监听运行中")
                    .font(.system(size: 10.5))
                    .foregroundStyle(paper.tertiary)
                Spacer()
                Button("暂停远控") {
                    controller.stopRemoteAccess()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(paper.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))
    }

    private func connectedCard(_ controller: CompanionController) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(paper.chipSageInk).frame(width: 7, height: 7)
                Text(L10n.tr("agent.compact.phone_connected", default: "手机已连接"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(paper.ink)
                Text(controller.openuuLinkBadge)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(paper.chipSageInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(paper.chipSage, in: Capsule())
                Spacer()
            }

            HStack(spacing: 8) {
                Button(L10n.tr("agent.compact.restore_window", default: "还原窗口")) {
                    Task { await controller.restoreAllRemoteHostWindows() }
                }
                .buttonStyle(CompactPillButtonStyle(kind: .secondary, paper: paper))

                Button(L10n.tr("agent.compact.disconnect", default: "断开连接")) {
                    controller.stopRemoteAccess()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(paper.signal)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(paper.signal.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.chipSageInk.opacity(0.35), lineWidth: 0.8))
    }

    private func copyDeviceCode(_ controller: CompanionController) {
        let text = controller.openuuFormattedCode.isEmpty ? controller.openuuDeviceCode : controller.openuuFormattedCode
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedCodeFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            copiedCodeFeedback = false
        }
    }

    private func prepareCompanion() {
        guard controller == nil else { return }
        let created = appState.ensureCompanionController()
        created.refreshNetworkAddresses()
        controller = created
    }
}

private struct CompactPillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }

    let kind: Kind
    let paper: BrushedReelTokens.Palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(kind == .primary ? paper.onInk : paper.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(
                kind == .primary ? paper.ink : paper.well,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

@MainActor
private enum CompactQRCode {
    private static let context = CIContext()
    private static var cachedString = ""
    private static var cachedImage: NSImage?

    static func image(from string: String) -> NSImage? {
        if cachedString == string, let cachedImage { return cachedImage }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        cachedString = string
        cachedImage = image
        return image
    }
}
