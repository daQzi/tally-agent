import SwiftUI
import UIKit

/// Compact Precision Utility Agent Inbox Triage Feed:
/// - Zero 325pt top greeting banner or prose bubbles; opens straight into filter + sessions.
/// - Tiered visual hierarchy: urgent attention cards (with vermilion rail + hold-to-speak/remote) vs compact history rows.
/// - Shows relative time, session title, short cwd, clean single Markdown reader sheet, and real Hold-to-Speak voice engine.
public struct MobileAgentFeedView: View {
    public var viewModel: MobileSessionViewModel
    public let onHostSwitchTap: () -> Void
    public var onOpenTerminalAtCwd: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared

    private enum FeedFilter: String, CaseIterable, Identifiable {
        case all
        case pending
        case working

        var id: String { rawValue }
    }

    @State private var activeFilter: FeedFilter = .all
    @State private var replyingSessionID: String?
    @State private var viewingSessionID: String?
    @State private var showClearConfirm: Bool = false
    @State private var draftText: String = ""
    @State private var submitOnSend: Bool = true
    @State private var voiceBaseDraft: String = ""
    @State private var isHoldingVoice: Bool = false
    @State private var cancelVoiceSwipe: Bool = false
    @State private var voiceEngine = MobileVoiceInputEngine()

    public init(
        viewModel: MobileSessionViewModel,
        onHostSwitchTap: @escaping () -> Void,
        onOpenTerminalAtCwd: ((String) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onHostSwitchTap = onHostSwitchTap
        self.onOpenTerminalAtCwd = onOpenTerminalAtCwd
    }

    private var sortedSessions: [MobileAgentHookSession] {
        viewModel.agentHookSessions.sorted { lhs, rhs in
            if lhs.needsAttention != rhs.needsAttention {
                return lhs.needsAttention
            }
            if lhs.isWorking != rhs.isWorking {
                return lhs.isWorking
            }
            return lhs.updatedAtMs > rhs.updatedAtMs
        }
    }

    private var filteredSessions: [MobileAgentHookSession] {
        switch activeFilter {
        case .all: return sortedSessions
        case .pending: return sortedSessions.filter(\.needsAttention)
        case .working: return sortedSessions.filter(\.isWorking)
        }
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let pendingCount = sortedSessions.filter(\.needsAttention).count
        let runningCount = sortedSessions.filter(\.isWorking).count

        VStack(spacing: 0) {
            // Flight Deck adaptive top host bar
            HStack(spacing: 10) {
                Button(action: onHostSwitchTap) {
                    HStack(spacing: 6) {
                        FlightDeckLiveDot(
                            color: pendingCount > 0 ? palette.stateAlert : palette.stateOk,
                            active: true,
                            size: 7
                        )
                        Text(viewModel.hostName.isEmpty ? l10n.t("device.default_host") : viewModel.hostName)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.muted)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button {
                    viewModel.requestAgentHooksFeed()
                    viewModel.requestSnapshot()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 34, height: 34)
                        .background(palette.surface, in: Circle())
                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .frame(height: 48)

            // Segmented Triage Filter Bar on dark cockpit stage
            HStack(spacing: 8) {
                filterChip(
                    .pending,
                    title: l10n.t("mobile.agent.filter.pending"),
                    count: pendingCount,
                    highlightUrgent: pendingCount > 0,
                    palette: palette
                )
                filterChip(
                    .working,
                    title: l10n.t("mobile.agent.filter.working"),
                    count: runningCount,
                    highlightUrgent: false,
                    palette: palette
                )
                filterChip(
                    .all,
                    title: l10n.t("mobile.agent.filter.all"),
                    count: sortedSessions.count,
                    highlightUrgent: false,
                    palette: palette
                )
                Spacer(minLength: 0)
                if !sortedSessions.isEmpty {
                    Button {
                        showClearConfirm = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                            Text("清空")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(palette.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(palette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 12)

            // Flight Deck 28pt Rising Reading Sheet
            FlightDeckRisingSheet(
                title: l10n.t("mobile.tab.agent"),
                meta: pendingCount > 0 ? "\(pendingCount) 待处理" : "\(filteredSessions.count) 条会话",
                palette: palette
            ) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if filteredSessions.isEmpty {
                            emptyStateView(palette: palette)
                                .padding(.horizontal, 16)
                                .padding(.top, 20)
                        } else {
                            ForEach(filteredSessions) { session in
                                SwipeToActionSpringRow(
                                    canSwipeRight: session.needsAttention,
                                    rightLabel: l10n.t("mobile.agent.mark_read"),
                                    rightIcon: "checkmark",
                                    rightColor: palette.stateOk,
                                    onSwipeRight: {
                                        viewModel.markAgentSessionHandled(session.sessionID)
                                    },
                                    canSwipeLeft: true,
                                    leftLabel: "删除",
                                    leftIcon: "trash",
                                    leftColor: palette.stateAlert,
                                    onSwipeLeft: {
                                        viewModel.dismissAgentSession(session.sessionID)
                                    },
                                    revealLeftButtonOnSwipe: true
                                ) {
                                    VStack(spacing: 0) {
                                        if session.needsAttention {
                                            urgentTriageCard(session, palette: palette, metal: metal)
                                        } else {
                                            compactHistoryRow(session, palette: palette, metal: metal)
                                        }
                                        Rectangle()
                                            .fill(palette.border)
                                            .frame(height: 0.5)
                                            .padding(.horizontal, 16)
                                    }
                                    .background(palette.isDark ? palette.stagePanel : palette.surface)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 24)
                }
                .refreshable {
                    viewModel.requestAgentHooksFeed()
                    viewModel.requestSnapshot()
                }
            }
        }
        .confirmationDialog("清空 Agent 会话列表？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("全部清空", role: .destructive) {
                viewModel.clearAgentSessions(keepWorking: false)
            }
            if runningCount > 0 {
                Button("仅清已完成") {
                    viewModel.clearAgentSessions(keepWorking: true)
                }
            }
            Button(l10n.t("btn.cancel"), role: .cancel) {}
        } message: {
            Text("将同步清除电脑端当前的会话记录，运行中的新进展后续仍会自动推送。")
        }
        .sheet(isPresented: Binding(
            get: { replyingSessionID != nil },
            set: { if !$0 { replyingSessionID = nil; voiceEngine.cancel() } }
        )) {
            if let sid = replyingSessionID,
               let session = viewModel.agentHookSessions.first(where: { $0.sessionID == sid }) {
                voiceDraftSheet(session: session, palette: palette, metal: metal)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
        .confirmationDialog("清空 Agent 会话列表？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("全部清空", role: .destructive) {
                viewModel.clearAgentSessions(keepWorking: false)
            }
            if runningCount > 0 {
                Button("仅清已完成") {
                    viewModel.clearAgentSessions(keepWorking: true)
                }
            }
            Button(l10n.t("btn.cancel"), role: .cancel) {}
        } message: {
            Text("将同步清除电脑端当前的会话记录，运行中的新进展后续仍会自动推送。")
        }
        .sheet(isPresented: Binding(
            get: { viewingSessionID != nil },
            set: { if !$0 { viewingSessionID = nil } }
        )) {
            if let sid = viewingSessionID,
               let session = viewModel.agentHookSessions.first(where: { $0.sessionID == sid }) {
                fullReplySheet(session: session, palette: palette, metal: metal)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private func filterChip(
        _ filter: FeedFilter,
        title: String,
        count: Int,
        highlightUrgent: Bool,
        palette: DingPinMobilePalette
    ) -> some View {
        let selected = activeFilter == filter
        let bg: Color = selected ? (highlightUrgent ? palette.stateAlert : palette.ctaStart) : palette.surface
        let fg: Color = selected ? (highlightUrgent ? .white : palette.ctaInk) : palette.ink
        return Button {
            activeFilter = filter
        } label: {
            HStack(spacing: 4) {
                if highlightUrgent && !selected {
                    Circle().fill(palette.stateAlert).frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(selected ? fg.opacity(0.78) : (highlightUrgent ? palette.stateAlert : palette.muted))
                }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(bg, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? .clear : palette.border, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    private func emptyStateView(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 8) {
            Image(systemName: activeFilter == .pending ? "checkmark.circle" : "terminal")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(palette.muted)
            Text(activeFilter == .pending ? l10n.t("mobile.agent.empty_pending") : l10n.t("mobile.agent.empty_all"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.ink)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
    }

    // MARK: - Urgent Triage Card (Needs Attention / Failed)

    private func urgentTriageCard(
        _ session: MobileAgentHookSession,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let meta = sessionMetaLine(session)
        let preview = compactPreviewText(session)

        return HStack(spacing: 0) {
            Rectangle()
                .fill(palette.vermilion)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(session.agentName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.vermilion)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.vermilionSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(relativeTime(session.updatedAtMs))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(palette.muted)

                    Button {
                        viewModel.markAgentSessionHandled(session.sessionID)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.muted)
                            .frame(width: 24, height: 24)
                            .background(palette.recessed, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.t("mobile.agent.mark_read"))
                }

                // Tappable content area -> clean full Markdown reader sheet (no duplicate inline collapse buttons)
                Button {
                    viewingSessionID = session.sessionID
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        if !session.headline.isEmpty {
                            Text(session.headline)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        if !preview.isEmpty {
                            Text(preview)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.muted)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Flight Deck single-row capsule action strip (clean hairline, zero thick borders)
                HStack(spacing: 8) {
                    Button {
                        openReplySheet(for: session, startVoiceImmediately: true)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text(l10n.t("mobile.agent.reply_action"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.ctaInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(palette.ctaStart, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.openAgentSessionRemote(session)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 12, weight: .medium))
                            Text(l10n.t("mobile.agent.locate_remote"))
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(palette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)

                    if let onOpenTerminalAtCwd, !session.cwd.isEmpty {
                        Button {
                            onOpenTerminalAtCwd(session.cwd)
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .frame(width: 34, height: 34)
                                .background(palette.tabWell, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.t("mobile.agent.open_terminal_here"))
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
    }

    // MARK: - Compact History / Working Row

    private func compactHistoryRow(
        _ session: MobileAgentHookSession,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let meta = sessionMetaLine(session)
        let preview = compactPreviewText(session)

        return Button {
            viewingSessionID = session.sessionID
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(session.isWorking ? palette.emerald : palette.muted.opacity(0.4))
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(session.agentName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        if !meta.isEmpty {
                            Text("· \(meta)")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(relativeTime(session.updatedAtMs))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(palette.muted)
                    }

                    Text(session.headline.isEmpty ? preview : session.headline)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    if !preview.isEmpty && preview != session.headline {
                        Text(preview)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.muted.opacity(0.5))
                    .padding(.top, 6)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Clean Full Reply Reader Sheet

    private func fullReplySheet(
        session: MobileAgentHookSession,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let meta = sessionMetaLine(session)
        return NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            Text(session.agentName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.azure)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            if !meta.isEmpty {
                                Text(meta)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.muted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(relativeTime(session.updatedAtMs))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }

                        if !session.cwd.isEmpty {
                            Text(session.cwd)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.muted)
                                .lineLimit(2)
                        }

                        if !session.headline.isEmpty {
                            Text(session.headline)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.ink)
                        }

                        if !session.fullReplyMarkdown.isEmpty {
                            MobileMarkdownView(
                                markdown: session.fullReplyMarkdown,
                                palette: palette,
                                collapsible: false,
                                onCopyCode: { code in
                                    UIPasteboard.general.string = code
                                    viewModel.showToast(l10n.t("mobile.agent.copied"))
                                }
                            )
                        }
                    }
                    .padding(16)
                }

                // Bottom action dock
                HStack(spacing: 10) {
                    Button {
                        viewingSessionID = nil
                        openReplySheet(for: session, startVoiceImmediately: false)
                    } label: {
                        Label(l10n.t("mobile.agent.reply_action"), systemImage: "mic.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.ctaInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(palette.ctaStart, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewingSessionID = nil
                        viewModel.openAgentSessionRemote(session)
                    } label: {
                        Label(l10n.t("mobile.agent.locate_remote"), systemImage: "desktopcomputer")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.surface)
                .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 0.5) }
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(l10n.t("mobile.agent.full_reply_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("btn.close", default: "关闭")) {
                        viewingSessionID = nil
                    }
                }
            }
        }
    }

    // MARK: - Voice & Text Reply Sheet (True Hold-to-Speak + Tap-to-Dictate)

    private func voiceDraftSheet(
        session: MobileAgentHookSession,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                // Context header
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(session.agentName)\(session.projectName.isEmpty ? "" : " · \(session.projectName)")")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.muted)
                    if !session.headline.isEmpty {
                        Text(session.headline)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                    }
                }

                // Quick chips (append rather than overwrite)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(["继续", "同意执行", "先运行测试再提交", "暂停一下"], id: \.self) { chip in
                            Button {
                                if draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    draftText = chip
                                } else {
                                    draftText = draftText.trimmingCharacters(in: .whitespacesAndNewlines) + " " + chip
                                }
                            } label: {
                                Text(chip)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(palette.recessed, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Draft editor
                TextEditor(text: $draftText)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.ink)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 110, maxHeight: 180)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(voiceEngine.isRecording ? palette.vermilion : palette.border, lineWidth: voiceEngine.isRecording ? 1.2 : 0.7)
                    )
                    .overlay(alignment: .topLeading) {
                        if draftText.isEmpty {
                            Text(l10n.t("mobile.agent.reply_placeholder"))
                                .font(.system(size: 14))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                    }

                // Visible Speech error + Settings link (never silently swallowed!)
                if let err = voiceEngine.errorText, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.vermilion)
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.ink)
                        Spacer()
                        if voiceEngine.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                            Button(l10n.t("mobile.open_settings")) {
                                UIApplication.shared.open(url)
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.azure)
                        }
                    }
                    .padding(10)
                    .background(palette.vermilionSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Toggle(isOn: $submitOnSend) {
                    Text(l10n.t("mobile.agent.submit_enter"))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.muted)
                }
                .tint(palette.azure)

                Spacer(minLength: 4)

                // Hold-to-Speak with Sonar Pulse + Paper Plane Flight Send + Listening Aurora Edge Glow
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                voiceEngine.isRecording
                                    ? (cancelVoiceSwipe ? palette.muted : palette.stateInfo)
                                    : palette.recessed
                            )
                        SonarPulseRingOverlay(active: voiceEngine.isRecording && !cancelVoiceSwipe)
                        HStack(spacing: 6) {
                            Image(systemName: voiceEngine.isRecording ? "waveform" : "mic.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text(
                                cancelVoiceSwipe
                                    ? l10n.t("mobile.agent.voice_release_cancel")
                                    : (voiceEngine.isRecording ? l10n.t("mobile.agent.voice_listening") : l10n.t("mobile.agent.voice_btn"))
                            )
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        }
                        .foregroundStyle(voiceEngine.isRecording ? Color.white : palette.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(voiceEngine.isRecording ? palette.selectedViolet : palette.border, lineWidth: 0.75)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if !isHoldingVoice {
                                    isHoldingVoice = true
                                    cancelVoiceSwipe = false
                                    beginVoiceRecording()
                                }
                                cancelVoiceSwipe = value.translation.height < -48
                            }
                            .onEnded { _ in
                                let shouldCancel = cancelVoiceSwipe
                                isHoldingVoice = false
                                cancelVoiceSwipe = false
                                if shouldCancel {
                                    voiceEngine.cancel()
                                    draftText = voiceBaseDraft
                                } else {
                                    voiceEngine.stopGracefully()
                                }
                            }
                    )

                    SendPaperPlaneButton(
                        title: l10n.t("mobile.agent.send_btn"),
                        enabled: !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        palette: palette
                    ) {
                        voiceEngine.stopGracefully()
                        viewModel.sendAgentVoiceReply(
                            sessionID: session.sessionID,
                            agent: session.agent,
                            text: draftText,
                            submit: submitOnSend
                        )
                        replyingSessionID = nil
                    }
                }
                ListeningAuroraEdgeGlow(active: voiceEngine.isRecording && !cancelVoiceSwipe, palette: palette)
            }
            .padding(16)
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(l10n.t("mobile.agent.reply_action"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.cancel")) {
                        voiceEngine.cancel()
                        replyingSessionID = nil
                    }
                }
            }
        }
    }

    private func openReplySheet(for session: MobileAgentHookSession, startVoiceImmediately: Bool) {
        draftText = ""
        voiceBaseDraft = ""
        submitOnSend = true
        replyingSessionID = session.sessionID
        if startVoiceImmediately {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                if replyingSessionID == session.sessionID && !voiceEngine.isRecording {
                    beginVoiceRecording()
                }
            }
        }
    }

    private func beginVoiceRecording() {
        voiceBaseDraft = draftText
        voiceEngine.start { text, _ in
            let prefix = voiceBaseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            draftText = prefix.isEmpty ? text : "\(prefix) \(text)"
        }
    }

    private func sessionMetaLine(_ session: MobileAgentHookSession) -> String {
        var parts: [String] = []
        let proj = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !proj.isEmpty && proj.caseInsensitiveCompare(session.agentName) != .orderedSame {
            parts.append(proj)
        }
        let title = session.sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty && title.caseInsensitiveCompare(proj) != .orderedSame {
            parts.append(title)
        }
        if parts.isEmpty, !session.cwd.isEmpty {
            parts.append(URL(fileURLWithPath: session.cwd).lastPathComponent)
        }
        return parts.joined(separator: " / ")
    }

    private func compactPreviewText(_ session: MobileAgentHookSession) -> String {
        let raw = session.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? session.fullReplyMarkdown
            : session.detail
        let cleaned = raw
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: "[code]", options: .regularExpression)
            .replacingOccurrences(of: "[#*_`>]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(180))
    }

    private func relativeTime(_ updatedAtMs: Int64) -> String {
        guard updatedAtMs > 0 else { return "" }
        let delta = max(0, Int(Date().timeIntervalSince1970 - Double(updatedAtMs) / 1000.0))
        if delta < 60 { return l10n.t("mobile.agent.time.just_now") }
        if delta < 3600 { return l10n.f("mobile.agent.time.minutes_ago", delta / 60) }
        if delta < 86400 { return l10n.f("mobile.agent.time.hours_ago", delta / 3600) }
        let date = Date(timeIntervalSince1970: Double(updatedAtMs) / 1000.0)
        return date.formatted(.dateTime.month().day())
    }
}
