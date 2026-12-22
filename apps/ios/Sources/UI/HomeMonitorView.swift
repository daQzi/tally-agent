import SwiftUI

public struct HomeMonitorView: View {
    public var viewModel: MobileSessionViewModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let l10n = L10nStore.shared

    private enum WorkbenchTab: Hashable {
        case agent
        case remote
        case listen
        case mine
    }

    @State private var selectedTab: WorkbenchTab = .agent
    @State private var searchQuery: String = ""
    @State private var appsSearchQuery: String = ""
    @State private var pickerSearch: String = ""
    @State private var showNewPinSheet: Bool = false
    @State private var showDisconnectConfirm: Bool = false
    @State private var showInstalled = false
    @State private var switchHost: DeviceBookEntry?

    public init(viewModel: MobileSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let hasAgentAttention = viewModel.agentHookSessions.contains(where: \.needsAttention)
        let hasLiveQA = viewModel.liveQATeleprompter?.active == true

        Group {
            switch selectedTab {
            case .agent:
                MobileAgentFeedView(viewModel: viewModel) {
                    showDisconnectConfirm = true
                }
                .transition(.opacity)
            case .remote:
                remoteControlHubContent(palette: palette)
                    .transition(.opacity)
            case .listen:
                MobileListenAssistantView(viewModel: viewModel)
                    .transition(.opacity)
            case .mine:
                MobileSettingsView(viewModel: viewModel, isConnected: true)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: Double(BrushedReelTokens.screenMs) / 1000), value: selectedTab)
        .background {
            ZStack {
                palette.canvas
                BrushedReelBackdrop(isDark: palette.isDark)
            }
            .ignoresSafeArea()
        }
        .safeAreaInset(edge: .bottom) {
            bottomWorkbenchTabBar(palette: palette, hasAgentBadge: hasAgentAttention, hasListenBadge: hasLiveQA)
        }
        .alert(item: $switchHost) { device in
            Alert(title: Text(l10n.t("workspace.switch_host") + " · " + device.displayAlias),
                  message: Text(l10n.t("home.disconnect_confirm_msg")),
                  primaryButton: .default(Text(l10n.t("workspace.switch_host"))) {
                      viewModel.disconnect()
                      viewModel.connectToDeviceBookEntry(device)
                  }, secondaryButton: .cancel(Text(l10n.t("btn.cancel"))))
        }
        .sheet(isPresented: $showNewPinSheet) {
            newPinCandidateSheet(palette: palette)
        }
        .alert(l10n.t("home.disconnect_confirm_title"), isPresented: $showDisconnectConfirm) {
            Button(l10n.t("btn.cancel"), role: .cancel) {}
            Button(l10n.t("btn.disconnect"), role: .destructive) {
                viewModel.disconnect()
            }
        } message: {
            Text(l10n.t("home.disconnect_confirm_msg"))
        }
    }

    // MARK: - Tab 1: Watch ("关注")

    private func watchTabContent(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 0) {
            workbenchHostTopBar(palette: palette, showAddWindow: false)

            if viewModel.hostScreenLocked {
                hostLockedBanner(palette: palette)
            }

            if let sync = viewModel.lastWatchSync {
                HStack(spacing: 4) {
                    Text(l10n.t("settings.synced"))
                    Text(sync, style: .time)
                }.font(.caption).foregroundStyle(palette.muted)
            }

            // Search and refresh
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.azure)
                    TextField(l10n.t("home.search_pins"), text: $searchQuery)
                        .font(.subheadline)
                        .foregroundStyle(palette.ink)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: BrushedReelTokens.searchHeight)
                .background(ReelPlate())

                Button {
                    viewModel.requestSnapshot()
                    viewModel.requestHostAppLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.azure)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("btn.refresh"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            ScrollView {
                let pins = filteredPins()
                let streamPins = watchedStreamPins(from: pins)
                let alerts = InboxRow.unread(pins, rules: viewModel.watchRules)
                let others = viewModel.savedDevices.filter { (viewModel.otherUnread[$0.id] ?? 0) > 0 }
                let local = localTasks

                if !others.isEmpty && searchQuery.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel("workspace.other_unread", count: others.reduce(0) { $0 + (viewModel.otherUnread[$1.id] ?? 0) })
                        ForEach(others) { device in
                            Button { switchHost = device } label: {
                                Label(device.displayAlias + " · \(viewModel.otherUnread[device.id] ?? 0)", systemImage: "desktopcomputer")
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }
                    }.padding(.horizontal, 12)
                }

                if !alerts.isEmpty {
                    let groupedAlerts = GroupedInboxAlert.group(alerts)
                    LazyVStack(alignment: .leading, spacing: 8) {
                        HStack {
                            sectionLabel("detail.alerts", count: alerts.count)
                            if viewModel.allowControl, viewModel.follows != nil {
                                Button(l10n.t("workspace.read_all")) { viewModel.markVisibleRead(alerts) }
                                    .font(.subheadline).foregroundStyle(palette.azure).fixedSize().frame(minHeight: 44)
                            }
                        }
                        ForEach(groupedAlerts) { group in groupedAlertCard(group, palette: palette) }
                    }.padding(.horizontal, 12)
                }

                if local.isEmpty && streamPins.isEmpty {
                    emptyWatchState(palette: palette)
                        .padding(.top, 14)
                } else {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        sectionLabel("workspace.following", count: local.count + streamPins.count)
                        ForEach(local) { task in localTaskRow(task, palette) }
                        ForEach(streamPins, id: \.id) { pin in
                            watchedStreamCard(pin: pin, palette: palette)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
            .refreshable { viewModel.requestSnapshot(); viewModel.requestHostAppLibrary() }
        }
    }

    // MARK: - Tab 2: Remote Control ("远控" = Apps + Host Controls)

    private func remoteControlHubContent(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 0) {
            workbenchHostTopBar(palette: palette, showAddWindow: false)

            if viewModel.hostScreenLocked {
                hostLockedBanner(palette: palette)
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.openFullDesktopFallback()
                } label: {
                    Label(l10n.t("device.full_desktop"), systemImage: "display")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.ctaInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 38)
                        .background(palette.azure, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.togglePrivacyCurtain(!viewModel.privacyCurtainEnabled, lockOnExit: viewModel.privacyLockOnExit)
                } label: {
                    Label(viewModel.privacyCurtainEnabled ? "防窥开启中" : "隐私防窥", systemImage: viewModel.privacyCurtainEnabled ? "eye.slash.fill" : "eye.slash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(viewModel.privacyCurtainEnabled ? palette.emerald : palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 38)
                        .background(viewModel.privacyCurtainEnabled ? palette.emeraldSoft : palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.wakeHostDisplay()
                } label: {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.azure)
                        .frame(width: 40, height: 38)
                        .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("home.wake_host"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.azure)
                    TextField(l10n.t("home.search_host_windows"), text: $appsSearchQuery)
                        .font(.subheadline)
                        .foregroundStyle(palette.ink)
                    if !appsSearchQuery.isEmpty {
                        Button { appsSearchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: BrushedReelTokens.searchHeight)
                .background(ReelPlate())

                Button {
                    viewModel.requestSnapshot()
                    viewModel.requestHostAppLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.azure)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("btn.refresh"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            ScrollView {
                let apps = allComputerApps
                let watchedBundles = Set(viewModel.watchedPins.map { $0.bundleID.lowercased() })
                if apps.isEmpty {
                    emptyAppsState(palette: palette)
                        .padding(.top, 14)
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        let running = apps.filter { $0.is_installed_only != true }
                        if !running.isEmpty {
                            Text(l10n.t("workspace.running"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 4)
                            VStack(spacing: 0) {
                                ForEach(Array(running.enumerated()), id: \.element.id) { idx, app in
                                    if idx > 0 { Divider().padding(.leading, 56) }
                                    appRow(app, palette, isWatched: watchedBundles.contains(app.bundle_id.lowercased()))
                                }
                            }
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
                        }
                        let installed = apps.filter { $0.is_installed_only == true }
                        if !installed.isEmpty {
                            DisclosureGroup(l10n.t("workspace.installed"), isExpanded: $showInstalled) {
                                VStack(spacing: 0) {
                                    ForEach(Array(installed.enumerated()), id: \.element.id) { idx, app in
                                        if idx > 0 { Divider().padding(.leading, 56) }
                                        appRow(app, palette, isWatched: watchedBundles.contains(app.bundle_id.lowercased()))
                                    }
                                }
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
                            }
                            .padding(.vertical, 6)
                        }
                    }.padding(12)
                }
            }
            .onChange(of: appsSearchQuery) { _, text in showInstalled = !text.isEmpty }
            .refreshable { viewModel.requestSnapshot(); viewModel.requestHostAppLibrary() }
        }
    }

    // MARK: - Tab 2: Apps ("应用")

    private func appsTabContent(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 0) {
            workbenchHostTopBar(palette: palette, showAddWindow: true)

            if viewModel.hostScreenLocked {
                hostLockedBanner(palette: palette)
            }

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.azure)
                    TextField(l10n.t("home.search_host_windows"), text: $appsSearchQuery)
                        .font(.subheadline)
                        .foregroundStyle(palette.ink)
                    if !appsSearchQuery.isEmpty {
                        Button {
                            appsSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: BrushedReelTokens.searchHeight)
                .background(ReelPlate())

                Button {
                    viewModel.requestSnapshot()
                    viewModel.requestHostAppLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.azure)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("btn.refresh"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            ScrollView {
                let apps = allComputerApps
                let watchedBundles = Set(viewModel.watchedPins.map { $0.bundleID.lowercased() })
                if apps.isEmpty {
                    emptyAppsState(palette: palette)
                        .padding(.top, 14)
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        let running = apps.filter { $0.is_installed_only != true }
                        if !running.isEmpty {
                            Text(l10n.t("workspace.running"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 4)
                            VStack(spacing: 0) {
                                ForEach(Array(running.enumerated()), id: \.element.id) { idx, app in
                                    if idx > 0 {
                                        Divider().padding(.leading, 56)
                                    }
                                    appRow(app, palette, isWatched: watchedBundles.contains(app.bundle_id.lowercased()))
                                }
                            }
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
                        }
                        let installed = apps.filter { $0.is_installed_only == true }
                        if !installed.isEmpty {
                            DisclosureGroup(l10n.t("workspace.installed"), isExpanded: $showInstalled) {
                                VStack(spacing: 0) {
                                    ForEach(Array(installed.enumerated()), id: \.element.id) { idx, app in
                                        if idx > 0 {
                                            Divider().padding(.leading, 56)
                                        }
                                        appRow(app, palette, isWatched: watchedBundles.contains(app.bundle_id.lowercased()))
                                    }
                                }
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
                            }
                            .padding(.vertical, 6)
                        }
                    }.padding(12)
                }
            }
            .onChange(of: appsSearchQuery) { _, text in showInstalled = !text.isEmpty }
            .refreshable { viewModel.requestSnapshot(); viewModel.requestHostAppLibrary() }
        }
    }

    private var localTasks: [FollowStatus] {
        (viewModel.follows ?? []).filter { $0.matches(searchQuery) }
    }

    private func localTaskRow(_ task: FollowStatus, _ palette: DingPinMobilePalette) -> some View {
        let app = viewModel.remoteApps.first { $0.bundle_id.caseInsensitiveCompare(task.bundleID) == .orderedSame }
        return HStack(spacing: 10) {
            Base64AppIconBadge(base64: app?.icon_png_b64, fallbackName: task.appName, size: 34, palette: palette)
            VStack(alignment: .leading, spacing: 4) {
                Text([task.appName, task.template].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(2)
                Text(l10n.t("workspace.status_only")).font(.caption).foregroundStyle(palette.muted)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(l10n.t(task.paused ? "activity.paused" : "activity.running"))
                .font(.caption.weight(.medium))
                .foregroundStyle(task.paused ? palette.muted : palette.emerald)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(task.paused ? palette.recessed : palette.emeraldSoft, in: Capsule())
        }.padding(12).background(ReelPlate())
    }

    private func sectionLabel(_ key: String, count: Int) -> some View {
        Text(l10n.t(key) + "  \(count)").font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }

    private func groupedAlertCard(_ group: GroupedInboxAlert, palette: DingPinMobilePalette) -> some View {
        let pin = group.primaryPin
        let app = viewModel.remoteApps.first { $0.bundle_id.caseInsensitiveCompare(pin.bundleID) == .orderedSame }
        let appTitle = pin.appName.isEmpty ? pin.title : pin.appName
        let winTitle = pin.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = [winTitle != appTitle ? winTitle : "", group.latestEntry?.timeText ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let isUrgent = group.highestSeverity == "critical" || group.highestSeverity == "warning"
        let badgeFg = isUrgent ? palette.amber : palette.azure
        let badgeBg = isUrgent ? palette.amberSoft : palette.azureSoft

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Base64AppIconBadge(base64: pin.iconBase64 ?? app?.icon_png_b64, fallbackName: appTitle, size: 28, palette: palette)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(appTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if group.count > 1 {
                            Text(l10n.f("home.unread_count_badge", Int32(group.count)))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(badgeFg)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(badgeBg, in: Capsule())
                        }
                    }
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    viewModel.openWatchedPinRemote(pin, entryID: group.latestEntry?.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.t("detail.handle_action"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(palette.azure)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.azureSoft, in: Capsule())
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button {
                viewModel.openPinDetail(pin.id, entryID: group.latestEntry?.id)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if !group.latestSummary.isEmpty {
                        Text(group.latestSummary)
                            .font(.subheadline)
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if !group.secondaryLines.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(group.secondaryLines.enumerated()), id: \.offset) { _, line in
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(palette.borderStrong)
                                        .frame(width: 2, height: 12)
                                    Text(line)
                                        .font(.caption)
                                        .foregroundStyle(palette.muted)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    if group.hiddenCount > 0 {
                        Text(l10n.f("home.more_alerts_hint", Int32(group.hiddenCount)))
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(palette.border.opacity(0.8))
                .frame(height: 0.6)

            HStack {
                Button {
                    viewModel.openPinDetail(pin.id, entryID: group.latestEntry?.id)
                } label: {
                    Text(group.count > 1 ? l10n.f("home.view_all_alerts", Int32(group.count)) : l10n.t("workspace.evidence"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.azure)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if viewModel.allowControl, viewModel.follows != nil {
                    Button {
                        if group.rows.contains(where: { $0.entry != nil }) {
                            viewModel.markVisibleRead(group.rows)
                        } else {
                            viewModel.markPinAllRead(pin.id)
                        }
                    } label: {
                        Text(l10n.t("detail.mark_read"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.muted)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isUrgent ? palette.amber.opacity(0.35) : palette.azure.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: palette.isDark ? .clear : Color.black.opacity(0.035), radius: 4, y: 1.5)
    }

    private func taskRow(_ pin: CompanionPinSummary, alert: Bool, palette: DingPinMobilePalette, entry: DingPinWatchTimelineItem? = nil) -> some View {
        let rule = viewModel.watchRules[pin.id]
        let activity = (entry ?? rule?.timelineItems.last(where: { $0.unread == true }))?.activity
        let status = activity.flatMap { ["idle", "waiting", "error", "done"].contains($0) ? l10n.t("activity." + $0) : nil }
        let title = [pin.appName, pin.title == pin.appName ? "" : pin.title, entry?.timeText ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let sources = [pin.isWatching == true ? l10n.t("workspace.see") : nil,
                       pin.isListening == true ? l10n.t("workspace.hear") : nil].compactMap { $0 }.joined(separator: " · ")
        let bot = rule?.live?.bot
        let summary = (alert ? [entry?.summary, entry?.headline, pin.alertSummary, pin.alertHeadline, pin.stateLabel] : [bot?.focus, rule?.workspaceStatus, rule?.focus, pin.stateLabel])
            .compactMap { $0 }.first { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Button { viewModel.openPinDetail(pin.id, entryID: entry?.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(title, systemImage: alert ? "bell.fill" : "waveform.path")
                            .font(.subheadline.weight(.semibold)).lineLimit(2)
                        if !alert, let bot, !bot.id.isEmpty {
                            Text(bot.name + " · " + bot.status).font(.caption).foregroundStyle(palette.azure)
                        } else if let status {
                            Text(status).font(.subheadline.weight(.medium)).foregroundStyle(palette.azure)
                        } else if !alert {
                            Text(l10n.t("activity.running") + " · " + sources).font(.caption).foregroundStyle(palette.azure)
                        }
                        if let summary { Text(summary).font(.subheadline).foregroundStyle(palette.muted).lineLimit(3) }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                Button(l10n.t("wb.card_remote")) { viewModel.openWatchedPinRemote(pin, entryID: entry?.id) }
                    .font(.caption.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
            }
            if alert {
                HStack(spacing: 16) {
                    Button(l10n.t("workspace.evidence")) { viewModel.openPinDetail(pin.id, entryID: entry?.id) }
                }.font(.subheadline.weight(.medium)).foregroundStyle(palette.azure).frame(minHeight: 44)
            }
        }.buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 8).background(ReelPlate())
    }

    private func appPins(_ pins: [CompanionPinSummary]) -> [CompanionPinSummary] {
        var seen = Set<String>()
        return pins.compactMap { pin in
            let key = pin.bundleID.lowercased()
            if pin.isFullDesktop == true || key.isEmpty { return pin }
            guard seen.insert(key).inserted else { return nil }
            guard let app = viewModel.remoteApps.first(where: { $0.bundle_id.lowercased() == key }) else { return pin }
            let target = viewModel.preferredWindow(app)
            return pins.first { $0.bundleID.lowercased() == key && $0.windowId == target } ?? pin
        }
    }

    private var allComputerApps: [RemoteAppSummary] {
        let q = appsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return viewModel.remoteApps.filter { app in
            (viewModel.allowControl || app.window_count > 0) &&
            (q.isEmpty || app.name.localizedCaseInsensitiveContains(q) || app.bundle_id.localizedCaseInsensitiveContains(q)
             || app.windows?.contains(where: { $0.title.localizedCaseInsensitiveContains(q) }) == true)
        }
    }

    private func appRow(_ app: RemoteAppSummary, _ palette: DingPinMobilePalette, isWatched: Bool) -> some View {
        HStack(spacing: 10) {
            Button { viewModel.openHostApp(app) } label: {
                HStack(spacing: 12) {
                    Base64AppIconBadge(base64: app.icon_png_b64, fallbackName: app.name, size: 34, palette: palette)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(app.name).font(.subheadline.weight(.medium)).foregroundStyle(palette.ink).lineLimit(1)
                            if isWatched {
                                Circle()
                                    .fill(palette.emerald)
                                    .frame(width: 6, height: 6)
                            }
                            if app.window_count > 1 {
                                Text(String(app.window_count))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(palette.muted)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(palette.recessed, in: Capsule())
                            }
                        }
                        if let win = app.windows?.first(where: { $0.id == viewModel.preferredWindow(app) }), !win.title.isEmpty {
                            Text(win.title).font(.caption).foregroundStyle(palette.muted).lineLimit(1)
                        }
                    }
                    Spacer()
                }.frame(minHeight: 54).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { viewModel.openHostApp(app) } label: {
                Image(systemName: app.window_count == 0 ? "arrow.up.forward.app" : "desktopcomputer")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.muted)
                    .frame(width: 34, height: 34)
                    .background(palette.recessed, in: Circle())
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
    }

    private func workbenchHostTopBar(palette: DingPinMobilePalette, showAddWindow: Bool) -> some View {
        let isRelay = ["wan_relay", "relay"].contains(viewModel.linkQuality.linkMode.lowercased())
        let dotColor = (isRelay || !viewModel.allowControl) ? palette.amber : palette.emerald
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { showDisconnectConfirm = true } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(l10n.t("lobby.back_to_devices"))
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.hostName.isEmpty ? l10n.t("device.default_host") : viewModel.hostName)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(dotColor).frame(width: 7, height: 7)
                        Text(linkLabel()).monospacedDigit().lineLimit(1).foregroundStyle(palette.muted)
                        if viewModel.privacyCurtainEnabled {
                            Text(l10n.t("home.privacy_on_badge"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.azure)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(palette.azureSoft, in: Capsule())
                        }
                    }
                    .font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if showAddWindow {
                    Button {
                        pickerSearch = ""
                        showNewPinSheet = true
                        viewModel.requestCandidates()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.azure)
                            .frame(width: 38, height: 38)
                            .background(palette.azureSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.t("home.new_pin_btn"))
                }
            }
            .padding(.leading, 6).padding(.trailing, 14).padding(.vertical, 6)
            .frame(minHeight: 54).background(palette.canvas)
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    private func hostLockedBanner(palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 10) {
            Text(l10n.t("home.locked_banner"))
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(l10n.t("home.wake_short")) {
                viewModel.wakeHostDisplay()
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(palette.amber)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(palette.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.amberSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func emptyWatchState(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 10) {
            Image(systemName: searchQuery.isEmpty ? "eye.slash" : "magnifyingglass")
                .font(.system(size: 32))
                .foregroundStyle(palette.muted)
            Text(searchQuery.isEmpty ? l10n.t("home.empty_watch_title") : l10n.t("home.empty_search"))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.ink)
            if searchQuery.isEmpty {
                Text(l10n.t("home.empty_watch_sub"))
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 16)
                Button {
                    selectedTab = .remote
                } label: {
                    Text(l10n.t("wb.tab_pins"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.azure)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(palette.azureSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .padding(.horizontal, 14)
    }

    private func emptyAppsState(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "macwindow")
                .font(.system(size: 32))
                .foregroundStyle(palette.muted)
            Text(appsSearchQuery.isEmpty ? l10n.t("home.empty_pins_title") : l10n.t("home.empty_search"))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.ink)
            if appsSearchQuery.isEmpty {
                Text(l10n.t("home.empty_pins_sub"))
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .padding(.horizontal, 14)
    }

    private func isFpsString(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^\d+\s*fps$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func watchedStreamPins(from pins: [CompanionPinSummary]) -> [CompanionPinSummary] {
        let cards = appPins(pins)
        return cards.enumerated().sorted { lhs, rhs in
            let lRule = viewModel.watchRules[lhs.element.id]
            let rRule = viewModel.watchRules[rhs.element.id]
            let lUnread = (lhs.element.unreadAlertCount ?? 0) > 0 || !(lRule?.live?.bot?.pending.isEmpty ?? true)
            let rUnread = (rhs.element.unreadAlertCount ?? 0) > 0 || !(rRule?.live?.bot?.pending.isEmpty ?? true)
            let lActive = lhs.element.isWatching == true || lhs.element.isListening == true || !(lRule?.live?.bot?.id.isEmpty ?? true)
            let rActive = rhs.element.isWatching == true || rhs.element.isListening == true || !(rRule?.live?.bot?.id.isEmpty ?? true)
            let lScore = lUnread ? 2 : (lActive ? 1 : 0)
            let rScore = rUnread ? 2 : (rActive ? 1 : 0)
            if lScore != rScore { return lScore > rScore }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func watchedStreamCard(pin: CompanionPinSummary, palette: DingPinMobilePalette) -> some View {
        let app = viewModel.remoteApps.first { $0.bundle_id.caseInsensitiveCompare(pin.bundleID) == .orderedSame }
        let rule = viewModel.watchRules[pin.id]
        let bot = rule?.live?.bot
        let thumb = viewModel.pinThumbnails[pin.id]
        let title = pin.appName.isEmpty ? pin.title : pin.appName
        let unreadCount = max(pin.unreadAlertCount ?? 0, bot?.pending.count ?? 0)
        let hasUnread = unreadCount > 0

        let hasBot = bot?.id.isEmpty == false
        let isPaused = (hasBot && bot?.paused == true) || rule?.focusPaused == true
        let isListening = pin.isListening == true
        let isActive = !isPaused && (hasBot || pin.isWatching == true || isListening || rule?.hasAnyActiveRule == true)

        let statusText: String
        let statusFg: Color
        let statusBg: Color
        let dotColor: Color
        if isActive {
            statusText = isListening ? l10n.t("workspace.hear") : l10n.t("home.watching_on")
            statusFg = palette.emerald
            statusBg = palette.emeraldSoft
            dotColor = palette.emerald
        } else if isPaused {
            statusText = l10n.t("activity.paused")
            statusFg = palette.muted
            statusBg = palette.recessed
            dotColor = palette.muted.opacity(0.6)
        } else {
            statusText = l10n.t("detail.status_standby")
            statusFg = palette.muted
            statusBg = palette.recessed
            dotColor = palette.muted.opacity(0.6)
        }

        let latestEntry = bot?.pending.last ?? rule?.timelineItems.last(where: { $0.unread == true }) ?? rule?.timelineItems.last
        let timeText = latestEntry?.timeText ?? ""
        let entrySummary = latestEntry.flatMap { !$0.summary.isEmpty ? $0.summary : $0.headline }
        let botSummary = [bot?.focus, bot?.status].compactMap { $0 }.first { !$0.isEmpty }
        let pinSummary = [
            entrySummary,
            hasUnread ? pin.alertSummary : nil,
            hasUnread ? pin.alertHeadline : nil,
            botSummary,
            rule?.focus,
            rule?.workspaceStatus,
            pin.alertHeadline,
            pin.ocrSummary,
            pin.stateLabel
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty && $0 != title && $0 != pin.appName && !isFpsString($0) }
        let displaySummary = MarkdownPlainText.strip(pinSummary ?? statusText)

        return HStack(spacing: 12) {
            Button { viewModel.openPinDetail(pin.id) } label: {
                HStack(spacing: 12) {
                    ZStack {
                        if let b64 = thumb?.imageBase64 {
                            Base64ThumbnailView(base64: b64, contentMode: .fill)
                                .frame(width: 76, height: 52)
                                .background(palette.recessed)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            Base64AppIconBadge(base64: pin.iconBase64 ?? app?.icon_png_b64, fallbackName: title, size: 48, palette: palette)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(palette.surface, lineWidth: 1.5))
                            .padding(4)
                    }
                    .overlay(alignment: .topTrailing) {
                        if unreadCount > 0 {
                            Text(unreadCount > 99 ? "99+" : unreadCount.formatted())
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(palette.vermilion, in: Capsule())
                                .offset(x: 4, y: -4)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(statusText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(statusFg)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(statusBg, in: Capsule())
                            Spacer(minLength: 4)
                            if !timeText.isEmpty {
                                Text(timeText)
                                    .font(.caption2)
                                    .foregroundStyle(palette.muted)
                                    .lineLimit(1)
                            }
                        }
                        if !pin.title.isEmpty && pin.title != title {
                            Text(pin.title)
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                                .lineLimit(1)
                        }
                        Text(displaySummary)
                            .font(.footnote)
                            .foregroundStyle(hasUnread ? palette.ink : palette.muted)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { viewModel.openWatchedPinRemote(pin) } label: {
                VStack(spacing: 3) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 14, weight: .semibold))
                    Text(l10n.t("wb.card_remote_short"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.azure)
                .frame(width: 48, height: 48)
                .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title + " · " + l10n.t("wb.card_remote"))
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(hasUnread ? palette.azure.opacity(0.35) : palette.border, lineWidth: hasUnread ? 1 : 0.8)
        )
        .shadow(color: palette.isDark ? .clear : Color.black.opacity(0.035), radius: 4, y: 1.5)
    }

    // MARK: - Tab 2: Device ("设备")

    private func deviceTabContent(palette: DingPinMobilePalette) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    WorkbenchTitle(title: l10n.t("wb.tab_devices"), palette: palette)
                    // Connected Host Status Card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            PrismBrandMark(size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(viewModel.hostName.isEmpty ? l10n.t("device.default_host") : viewModel.hostName)
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(palette.ink)
                                HStack(spacing: 6) {
                                    Circle().fill(palette.emerald).frame(width: 7, height: 7)
                                    Text(linkLabel())
                                        .font(.caption.monospaced())
                                        .foregroundStyle(palette.muted)
                                }
                            }
                            Spacer()
                            Text(l10n.t("common.connected"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.emerald)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(palette.emeraldSoft, in: RoundedRectangle(cornerRadius: 3))
                        }

                        HStack(spacing: 8) {
                            Button {
                                viewModel.wakeHostDisplay()
                            } label: {
                                Label(l10n.t("home.wake_host"), systemImage: "bolt.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.azure)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 42)
                                    .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                viewModel.openFullDesktopFallback()
                            } label: {
                                Label(l10n.t("device.full_desktop"), systemImage: "display")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.ink)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 42)
                                    .background(palette.recessed, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .background(ReelPlate())
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                    // Host Controls
                    VStack(alignment: .leading, spacing: 12) {
                        Text(l10n.t("wb.section_device_status"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.muted)

                        Toggle(
                            isOn: Binding(
                                get: { viewModel.keepAwakeActive },
                                set: { viewModel.toggleKeepAwake($0) }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("home.keep_awake_title"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(palette.ink)
                                Text(l10n.t("home.keep_awake_sub"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                        .tint(palette.azure)

                        Divider()

                        Toggle(
                            isOn: Binding(
                                get: { viewModel.privacyCurtainEnabled },
                                set: { viewModel.togglePrivacyCurtain($0, lockOnExit: viewModel.privacyLockOnExit) }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("home.privacy_title"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(palette.ink)
                                Text(l10n.t("home.privacy_sub"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                        .tint(palette.emerald)

                        if viewModel.privacyCurtainEnabled {
                            Divider()
                            Toggle(
                                l10n.t("wb.host_lock_on_exit"),
                                isOn: Binding(
                                    get: { viewModel.privacyLockOnExit },
                                    set: { viewModel.togglePrivacyCurtain(true, lockOnExit: $0) }
                                )
                            )
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.ink)
                            .tint(palette.emerald)
                        }
                    }
                    .padding(16)
                    .background(ReelPlate())
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                    // Disconnect
                    Button {
                        showDisconnectConfirm = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "power")
                                .font(.system(size: 15, weight: .semibold))
                            Text(l10n.t("lobby.back_to_devices"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(palette.vermilion)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(palette.vermilionSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(palette.vermilion.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, BrushedReelTokens.pageMargin)
                .padding(.bottom, 16)
            }
            .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Bottom 4-Tab Bar (Agent / 远控 / 听助 / 我的)

    private func bottomWorkbenchTabBar(palette: DingPinMobilePalette, hasAgentBadge: Bool, hasListenBadge: Bool) -> some View {
        HStack(spacing: 4) {
            tabPill(
                tab: .agent,
                title: l10n.t("mobile.tab.agent", default: "Agent"),
                showDot: hasAgentBadge,
                palette: palette
            )
            tabPill(
                tab: .remote,
                title: l10n.t("mobile.tab.remote", default: "远控"),
                showDot: false,
                palette: palette
            )
            tabPill(
                tab: .listen,
                title: l10n.t("mobile.tab.listen", default: "听助"),
                showDot: hasListenBadge,
                palette: palette
            )
            tabPill(
                tab: .mine,
                title: l10n.t("mobile.tab.mine", default: "我的"),
                showDot: viewModel.hasSilentUpdateBadge,
                palette: palette
            )
        }
        .padding(6)
        .frame(height: 64)
        .background(palette.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
        .shadow(color: .black.opacity(palette.isDark ? 0.24 : 0.06), radius: 22, y: 8)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func tabPill(
        tab: WorkbenchTab,
        title: String,
        showDot: Bool,
        palette: DingPinMobilePalette
    ) -> some View {
        let active = selectedTab == tab
        let iconName: String
        switch tab {
        case .agent: iconName = "terminal"
        case .remote: iconName = "desktopcomputer"
        case .listen: iconName = "waveform"
        case .mine: iconName = "person.crop.circle"
        }
        return Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: iconName)
                        .font(.system(size: 16, weight: active ? .semibold : .regular))
                    if showDot {
                        Circle().fill(palette.vermilion).frame(width: 6, height: 6).offset(x: 6, y: -2)
                    }
                }
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? palette.ink : palette.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(active ? palette.recessed : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - New Pin Candidate Sheet

    private func newPinCandidateSheet(palette: DingPinMobilePalette) -> some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.muted)
                    TextField(l10n.t("home.search_host_windows"), text: $pickerSearch)
                        .font(.subheadline)
                        .foregroundStyle(palette.ink)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 42)
                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)

                let items = candidateApps

                if items.isEmpty {
                    Spacer()
                    Text(l10n.t("home.no_host_windows"))
                        .font(.subheadline)
                        .foregroundStyle(palette.muted)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 150), spacing: 10)], spacing: 12) {
                            ForEach(items, id: \.window.windowId) { group in
                                let win = group.window
                                let app = viewModel.remoteApps.first { $0.bundle_id.caseInsensitiveCompare(win.bundleId) == .orderedSame }
                                Button {
                                    if let pin = viewModel.watchedPins.first(where: { $0.windowId == win.windowId }) {
                                        viewModel.openPinDetail(pin.id)
                                    } else {
                                        viewModel.pinHostWindow(windowId: win.windowId)
                                    }
                                    showNewPinSheet = false
                                } label: {
                                    VStack(spacing: 6) {
                                        Base64AppIconBadge(base64: win.iconBase64 ?? app?.icon_png_b64,
                                                           fallbackName: win.appName, size: 44, palette: palette)
                                            .overlay(alignment: .topTrailing) {
                                                if group.count > 1 {
                                                    Text(String(group.count)).font(.caption2.bold()).padding(4)
                                                        .foregroundStyle(palette.ctaInk).background(palette.azure, in: Circle())
                                                        .offset(x: 7, y: -5)
                                                }
                                            }
                                        Text(win.appName).font(.subheadline.weight(.medium)).lineLimit(1)
                                        Text(win.alreadyPinned ? l10n.t("home.already_pinned") : " ")
                                            .font(.caption2).foregroundStyle(palette.emerald).lineLimit(1)
                                    }.padding(.vertical, 10).frame(maxWidth: .infinity)
                                        .background(palette.recessed, in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain).disabled(!viewModel.allowControl && !win.alreadyPinned)
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
            .background(palette.canvas)
            .navigationTitle(l10n.t("home.new_pin_sheet_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.close")) {
                        showNewPinSheet = false
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        viewModel.requestCandidates()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private struct CandidateApp {
        let window: DingPinCandidateWindow
        let count: Int
    }

    private var candidateApps: [CandidateApp] {
        let q = pickerSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = viewModel.candidateWindows
        let key: (DingPinCandidateWindow) -> String = { $0.bundleId.isEmpty ? "#\($0.windowId)" : $0.bundleId.lowercased() }
        let groups = Dictionary(grouping: candidates, by: key)
        var seen = Set<String>()
        return candidates.compactMap { win in
            let id = key(win)
            guard seen.insert(id).inserted, let group = groups[id], q.isEmpty || group.contains(where: {
                $0.appName.localizedCaseInsensitiveContains(q) || $0.title.localizedCaseInsensitiveContains(q)
                    || $0.bundleId.localizedCaseInsensitiveContains(q)
            }) else { return nil }
            return CandidateApp(window: group.first(where: \.alreadyPinned) ?? win, count: group.count)
        }
    }

    private func filteredPins() -> [CompanionPinSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.watchedPins }
        return viewModel.watchedPins.filter {
            $0.appName.localizedCaseInsensitiveContains(q)
                || $0.title.localizedCaseInsensitiveContains(q)
                || $0.bundleID.localizedCaseInsensitiveContains(q)
        }
    }

    private func linkLabel() -> String {
        let mode: String
        switch viewModel.linkQuality.linkMode.lowercased() {
        case "lan": mode = l10n.t("link.lan")
        case "tailscale": mode = l10n.t("link.tailscale")
        case "wan_relay", "relay": mode = l10n.t("link.relay")
        default: mode = l10n.t("link.p2p")
        }
        return viewModel.linkQuality.rttMs > 0 ? "\(mode) \(viewModel.linkQuality.rttMs)ms" : mode
    }
}

private struct CompactPillLabelStyle: LabelStyle {
    let hideTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if !hideTitle {
                configuration.title
            }
        }
    }
}

struct WorkbenchTitle: View {
    let title: String
    let palette: DingPinMobilePalette

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 32, weight: .medium, design: .serif))
                .tracking(-0.6)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(palette.ink)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, -BrushedReelTokens.pageMargin)
    }
}
