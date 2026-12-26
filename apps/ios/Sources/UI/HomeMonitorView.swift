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
    @State private var showHostSwitcher: Bool = false
    @State private var showInstalled = false
    @State private var showRemoteTerminal: Bool = false
    @State private var showRemoteFiles: Bool = false
    @State private var showUnlockPasswordSheet: Bool = false
    @State private var terminalInitialCwd: String? = nil

    public init(viewModel: MobileSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let hasAgentAttention = viewModel.agentHookSessions.contains(where: \.needsAttention)

        Group {
            switch selectedTab {
            case .agent:
                MobileAgentFeedView(
                    viewModel: viewModel,
                    onHostSwitchTap: { showHostSwitcher = true },
                    onOpenTerminalAtCwd: { cwd in
                        terminalInitialCwd = cwd
                        showRemoteTerminal = true
                    }
                )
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
        .background(FlightDeckStageBackground(palette: palette))
        .safeAreaInset(edge: .bottom) {
            bottomWorkbenchTabBar(palette: palette, hasAgentBadge: hasAgentAttention)
        }
        .sheet(isPresented: $showHostSwitcher) {
            hostSwitcherSheet(palette: palette)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showRemoteTerminal) {
            RemoteTerminalView(
                viewModel: viewModel,
                initialCwd: terminalInitialCwd,
                onClose: { showRemoteTerminal = false }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showRemoteFiles) {
            RemoteFileManagerView(
                viewModel: viewModel,
                onClose: { showRemoteFiles = false }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showUnlockPasswordSheet) {
            UnlockHostPasswordSheet(
                hostName: viewModel.hostName,
                biometricAvailable: BiometricHostVault.isBiometricAvailable(),
                biometricLabel: BiometricHostVault.biometricLabel(),
                hasSavedCredential: viewModel.hasSavedUnlockCredential,
                isUnlocking: viewModel.hostUnlocking,
                feedback: viewModel.hostUnlockFeedback,
                onSubmit: { pwd, save in
                    viewModel.unlockHostWithPassword(pwd, saveForBiometric: save)
                },
                onWakeOnly: { viewModel.wakeHostDisplay() },
                onClearSaved: { viewModel.clearSavedUnlockCredential() }
            )
        }
    }

    // MARK: - Host Switcher Sheet

    private func hostSwitcherSheet(palette: DingPinMobilePalette) -> some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    // Current connected host card with anti-misclick Hold-to-Confirm Disconnect
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            FlightDeckLiveDot(color: palette.stateOk, active: true, size: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(viewModel.hostName.isEmpty ? l10n.t("device.default_host") : viewModel.hostName)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                HostLinkStatusSubline(viewModel: viewModel, palette: palette)
                            }
                            Spacer(minLength: 0)
                        }
                        HoldToConfirmFillButton(
                            text: "长按 \(l10n.t("btn.disconnect"))",
                            holdingHint: "继续按住断开当前主机…",
                            nudgeText: "请长按 1 秒确认断开",
                            doneText: "已断开",
                            holdDuration: 0.95,
                            accentColor: palette.stateAlert,
                            height: 42,
                            palette: palette
                        ) {
                            showHostSwitcher = false
                            viewModel.disconnect()
                        }
                    }
                    .padding(12)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))

                    let others = viewModel.savedDevices.filter {
                        $0.displayAlias.caseInsensitiveCompare(viewModel.hostName) != .orderedSame
                    }
                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(others.enumerated()), id: \.element.id) { idx, entry in
                                if idx > 0 {
                                    Rectangle().fill(palette.border).frame(height: 0.5).padding(.leading, 36)
                                }
                                let online = viewModel.probeResults[entry.id]?.online == true
                                Button {
                                    showHostSwitcher = false
                                    viewModel.disconnect()
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(250))
                                        viewModel.connectToDeviceBookEntry(entry)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(online ? palette.emerald : palette.muted.opacity(0.4))
                                            .frame(width: 7, height: 7)
                                        Text(entry.displayAlias)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(l10n.t(online ? "btn.connect" : "lobby.offline"))
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(online ? palette.azure : palette.muted)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
                    }
                }
                .padding(BrushedReelTokens.pageMargin)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(l10n.t("mobile.host_switcher.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.close")) { showHostSwitcher = false }
                }
            }
        }
    }

    private func remoteToolsPlaceholderSheet(title: String, subtitle: String, palette: DingPinMobilePalette) -> some View {
        NavigationStack {
            VStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.muted)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.muted)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.close")) {
                        showRemoteTerminal = false
                        showRemoteFiles = false
                    }
                }
            }
        }
    }

    // MARK: - Remote Control Hub

    private func remoteControlHubContent(palette: DingPinMobilePalette) -> some View {
        let modeLabel: String = {
            switch viewModel.linkQuality.linkMode.lowercased() {
            case "lan": return l10n.t("link.lan")
            case "tailscale": return l10n.t("link.tailscale")
            case "wan_relay", "relay": return l10n.t("link.relay")
            default: return l10n.t("link.p2p")
            }
        }()
        let rttLabel = viewModel.linkQuality.rttMs > 0 ? "\(viewModel.linkQuality.rttMs) ms" : "—"

        return VStack(spacing: 0) {
            workbenchHostTopBar(palette: palette)

            FlightDeckStatStrip(
                items: [
                    ("链路", modeLabel),
                    ("延迟", rttLabel),
                    ("控制", viewModel.allowControl ? "已授权" : "只读"),
                    ("隐私", viewModel.privacyCurtainEnabled ? "黑屏中" : "待命")
                ],
                palette: palette
            )
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 12)

            FlightDeckRisingSheet(
                title: l10n.t("device.full_desktop"),
                meta: "\(allComputerApps.count) 个窗口",
                palette: palette
            ) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if viewModel.hostScreenLocked {
                            hostLockedBanner(palette: palette)
                        }

                        // Flight Deck 2x2 monochrome precision control tiles
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                FlightDeckControlTile(
                                    title: l10n.t("device.full_desktop"),
                                    subtitle: "60fps · 全画幅",
                                    systemImage: "desktopcomputer",
                                    stateTone: .ok,
                                    active: true,
                                    palette: palette
                                ) {
                                    viewModel.openFullDesktopFallback()
                                }

                                FlightDeckControlTile(
                                    title: l10n.t("mobile.remote.terminal"),
                                    subtitle: "PTY · 远程终端",
                                    systemImage: "terminal",
                                    stateTone: .info,
                                    palette: palette
                                ) {
                                    terminalInitialCwd = nil
                                    showRemoteTerminal = true
                                }
                            }

                            HStack(spacing: 8) {
                                FlightDeckControlTile(
                                    title: l10n.t("mobile.remote.files"),
                                    subtitle: "上传 · 下载文件",
                                    systemImage: "folder",
                                    stateTone: .neutral,
                                    palette: palette
                                ) {
                                    showRemoteFiles = true
                                }

                                FlightDeckControlTile(
                                    title: viewModel.privacyCurtainEnabled ? l10n.t("home.privacy_on_badge") : l10n.t("ws.quick_privacy"),
                                    subtitle: viewModel.privacyCurtainEnabled ? "主机已黑屏" : "一键黑屏保护",
                                    systemImage: viewModel.privacyCurtainEnabled ? "eye.slash" : "eye",
                                    stateTone: viewModel.privacyCurtainEnabled ? .ok : .neutral,
                                    active: viewModel.privacyCurtainEnabled,
                                    palette: palette
                                ) {
                                    viewModel.togglePrivacyCurtain(!viewModel.privacyCurtainEnabled, lockOnExit: viewModel.privacyLockOnExit)
                                }
                            }
                        }

                    // Compact single-row search bar
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.muted)
                        TextField(l10n.t("home.search_host_windows"), text: $appsSearchQuery)
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.ink)
                        if !appsSearchQuery.isEmpty {
                            Button { appsSearchQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.muted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))

                    let apps = allComputerApps
                    let watchedBundles = Set(viewModel.watchedPins.map { $0.bundleID.lowercased() })
                    if apps.isEmpty {
                        emptyAppsState(palette: palette)
                            .padding(.top, 8)
                    } else {
                        let running = apps.filter { $0.is_installed_only != true }
                        if !running.isEmpty {
                            Text(l10n.t("workspace.running"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 2)
                                .padding(.top, 2)
                            LazyVStack(spacing: 0) {
                                ForEach(Array(running.enumerated()), id: \.element.id) { idx, app in
                                    if idx > 0 {
                                        Rectangle()
                                            .fill(palette.border)
                                            .frame(height: 0.5)
                                            .padding(.leading, 54)
                                    }
                                    appRow(app, palette, isWatched: watchedBundles.contains(app.bundle_id.lowercased()))
                                }
                            }
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
                        }

                        let installed = apps.filter { $0.is_installed_only == true }
                        if !installed.isEmpty {
                            DisclosureGroup(l10n.t("workspace.installed"), isExpanded: $showInstalled) {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(installed.enumerated()), id: \.element.id) { idx, app in
                                        if idx > 0 {
                                            Rectangle()
                                                .fill(palette.border)
                                                .frame(height: 0.5)
                                                .padding(.leading, 54)
                                        }
                                        appRow(app, palette, isWatched: watchedBundles.contains(app.bundle_id.lowercased()))
                                    }
                                }
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.muted)
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(.horizontal, BrushedReelTokens.pageMargin)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .onChange(of: appsSearchQuery) { _, text in showInstalled = !text.isEmpty }
            .refreshable {
                viewModel.requestSnapshot()
                viewModel.requestHostAppLibrary()
            }
            }
        }
    }

    private func remoteQuickTile(
        title: String,
        symbol: String,
        prominent: Bool,
        active: Bool,
        palette: DingPinMobilePalette,
        action: @escaping () -> Void
    ) -> some View {
        let fg: Color = {
            if prominent { return palette.ctaInk }
            if active { return palette.emerald }
            return palette.ink
        }()
        let bg: Color = {
            if prominent { return palette.ctaStart }
            if active { return palette.emeraldSoft }
            return palette.surface
        }()
        return Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if !prominent {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(active ? palette.emerald.opacity(0.45) : palette.border, lineWidth: 0.6)
                }
            }
        }
        .buttonStyle(.plain)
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
        Button {
            viewModel.openHostApp(app)
        } label: {
            HStack(spacing: 11) {
                Base64AppIconBadge(base64: app.icon_png_b64, fallbackName: app.name, size: 32, palette: palette)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if isWatched {
                            Circle()
                                .fill(palette.emerald)
                                .frame(width: 6, height: 6)
                        }
                        if app.window_count > 1 {
                            Text(String(app.window_count))
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(palette.recessed, in: Capsule())
                        }
                    }
                    if let win = app.windows?.first(where: { $0.id == viewModel.preferredWindow(app) }), !win.title.isEmpty {
                        Text(win.title)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: app.window_count == 0 ? "arrow.up.forward.app" : "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted.opacity(0.65))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func workbenchHostTopBar(palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 8) {
            Button {
                showHostSwitcher = true
            } label: {
                HStack(spacing: 6) {
                    HostLinkStatusDot(viewModel: viewModel, palette: palette)
                    Text(viewModel.hostName.isEmpty ? l10n.t("device.default_host") : viewModel.hostName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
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
                viewModel.wakeHostDisplay()
            } label: {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
                    .background(palette.surface, in: Circle())
                    .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("home.wake_host"))

            Button {
                viewModel.requestSnapshot()
                viewModel.requestHostAppLibrary()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
                    .background(palette.surface, in: Circle())
                    .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("btn.refresh"))
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private func hostLockedBanner(palette: DingPinMobilePalette) -> some View {
        let canBio = viewModel.hasSavedUnlockCredential && BiometricHostVault.isBiometricAvailable()
        return HStack(spacing: 10) {
            Text(l10n.t("home.locked_banner"))
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(viewModel.hostUnlocking ? "解锁中…" : (canBio ? "\(BiometricHostVault.biometricLabel())解锁" : "解锁电脑")) {
                if canBio {
                    viewModel.triggerBiometricUnlock {
                        showUnlockPasswordSheet = true
                    }
                } else {
                    viewModel.hostUnlockFeedback = nil
                    showUnlockPasswordSheet = true
                }
            }
            .disabled(viewModel.hostUnlocking)
            .font(.caption.weight(.bold))
            .foregroundStyle(palette.amber)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(palette.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.amberSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func emptyAppsState(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "macwindow")
                .font(.system(size: 26))
                .foregroundStyle(palette.muted)
            Text(appsSearchQuery.isEmpty ? l10n.t("home.empty_pins_title") : l10n.t("home.empty_search"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.ink)
            if appsSearchQuery.isEmpty {
                Text(l10n.t("home.empty_pins_sub"))
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.muted)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.6)
        )
    }

    // MARK: - Bottom 3-Tab Bar (Flight Deck Floating Capsule, DESIGN.md §4)

    private func bottomWorkbenchTabBar(palette: DingPinMobilePalette, hasAgentBadge: Bool) -> some View {
        HStack(spacing: 4) {
            tabPill(
                tab: .agent,
                title: l10n.t("mobile.tab.agent"),
                showDot: hasAgentBadge,
                palette: palette
            )
            tabPill(
                tab: .remote,
                title: l10n.t("mobile.tab.remote"),
                showDot: false,
                palette: palette
            )
            tabPill(
                tab: .mine,
                title: l10n.t("mobile.tab.mine"),
                showDot: viewModel.hasSilentUpdateBadge,
                palette: palette
            )
        }
        .padding(6)
        .frame(height: 62)
        .background(palette.dockGlass, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
        .shadow(color: .black.opacity(palette.isDark ? 0.28 : 0.10), radius: 20, y: 6)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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
        let fg = active ? palette.selectedViolet : palette.ink
        return Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: iconName)
                        .font(.system(size: 18, weight: active ? .semibold : .medium))
                    if showDot {
                        Circle()
                            .fill(palette.stateAlert)
                            .frame(width: 7, height: 7)
                            .offset(x: 6, y: -2)
                    }
                }
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)
            .background(active ? palette.tabWell : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct HostLinkStatusDot: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette

    var body: some View {
        let isRelay = ["wan_relay", "relay"].contains(viewModel.linkQuality.linkMode.lowercased())
        let dotColor = (isRelay || !viewModel.allowControl) ? palette.amber : palette.emerald
        Circle().fill(dotColor).frame(width: 7, height: 7)
    }
}

/// Isolates live `linkQuality` RTT observation from the app list so periodic RTT jitter doesn't redraw rows.
private struct HostLinkStatusSubline: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        HStack(spacing: 5) {
            Text(linkLabel())
                .font(.system(size: 11.5).monospacedDigit())
                .lineLimit(1)
                .foregroundStyle(palette.muted)
            if viewModel.privacyCurtainEnabled {
                Text(l10n.t("home.privacy_on_badge"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.emerald)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(palette.emeraldSoft, in: Capsule())
            }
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

struct WorkbenchTitle: View {
    let title: String
    let palette: DingPinMobilePalette

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .tracking(-0.3)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(palette.ink)
            Spacer()
        }
        .padding(.horizontal, BrushedReelTokens.pageMargin)
        .frame(height: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, -BrushedReelTokens.pageMargin)
    }
}
