import SwiftUI

public struct HomeMonitorView: View {
    public var viewModel: MobileSessionViewModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let l10n = L10nStore.shared

    private enum WorkbenchTab: Hashable {
        case agent
        case remote
        case mine
    }

    @State private var selectedTab: WorkbenchTab = .agent
    @State private var appsSearchQuery: String = ""
    @State private var showDisconnectConfirm: Bool = false
    @State private var showInstalled = false

    public init(viewModel: MobileSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let hasAgentAttention = viewModel.agentHookSessions.contains(where: \.needsAttention)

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
            bottomWorkbenchTabBar(palette: palette, hasAgentBadge: hasAgentAttention)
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

    // MARK: - Remote Control Hub

    private func remoteControlHubContent(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 0) {
            workbenchHostTopBar(palette: palette)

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
                    Label(
                        viewModel.privacyCurtainEnabled ? l10n.t("home.privacy_on_badge") : l10n.t("ws.quick_privacy"),
                        systemImage: viewModel.privacyCurtainEnabled ? "eye.slash.fill" : "eye.slash"
                    )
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
                            LazyVStack(spacing: 0) {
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
                                LazyVStack(spacing: 0) {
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

    private func workbenchHostTopBar(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 0) {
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
                    HostLinkStatusSubline(viewModel: viewModel, palette: palette)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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

    // MARK: - Bottom 3-Tab Bar (Agent / 远控 / 我的)

    private func bottomWorkbenchTabBar(palette: DingPinMobilePalette, hasAgentBadge: Bool) -> some View {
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
}

/// Isolates live `linkQuality` RTT observation from the app list so periodic RTT jitter doesn't redraw rows.
private struct HostLinkStatusSubline: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        let isRelay = ["wan_relay", "relay"].contains(viewModel.linkQuality.linkMode.lowercased())
        let dotColor = (isRelay || !viewModel.allowControl) ? palette.amber : palette.emerald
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
