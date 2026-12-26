import SwiftUI
import UniformTypeIdentifiers

/// Compact Precision Utility Settings & Profile screen shared by lobby and connected workspaces.
public struct MobileSettingsView: View {
    public var viewModel: MobileSessionViewModel
    public let isConnected: Bool

    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared

    @State private var showDiagSheet = false
    @State private var showLogoutConfirm = false
    @State private var showPaywallSheet = false
    @AppStorage("tally.ios.unlimited_direct_quality") private var allowUnlimitedDirectQuality: Bool = false
    @AppStorage("tally.ios.mac_native_gestures") private var macNativeGesturesEnabled: Bool = false

    public init(viewModel: MobileSessionViewModel, isConnected: Bool) {
        self.viewModel = viewModel
        self.isConnected = isConnected
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)

        NavigationStack {
            ZStack {
                FlightDeckStageBackground(palette: palette)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(l10n.t("mobile.tab.mine", default: "我的"))
                                .font(.system(size: 24, weight: .bold))
                                .tracking(-0.4)
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text("v\(AppUpdateService.currentVersion)")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(palette.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)

                        if viewModel.cloudAccount.isCloudEnabled {
                            compactAccountCard(palette: palette)
                                .padding(.horizontal, 16)
                        }

                        FlightDeckRisingSheet(
                            title: l10n.t("mobile.settings.section_remote"),
                            meta: l10n.t("settings.group_general", default: "通用"),
                            palette: palette
                        ) {
                            VStack(alignment: .leading, spacing: 14) {
                                // Group 1: Remote Control preferences
                                PrecisionSettingsGroup(title: "", palette: palette) {
                                    Toggle(
                                        isOn: Binding(
                                            get: { viewModel.autoReconnectLastHost },
                                            set: { viewModel.setAutoReconnectLastHost($0) }
                                        )
                                    ) {
                                        settingsIconLabel("bolt.fill", l10n.t("pair.auto_reconnect", default: "启动自动重连"), palette: palette)
                                    }
                                    .tint(palette.stateOk)

                                    Divider().overlay(palette.border)

                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(l10n.t("ws.default_quality"))
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.ink)
                                        compactQualitySegmentBar(palette: palette)
                                    }

                                    Divider().overlay(palette.border)

                                    Toggle(isOn: $macNativeGesturesEnabled) {
                                        settingsIconLabel("hand.draw", l10n.t("mobile.settings.mac_native_gestures"), palette: palette)
                                    }
                                    .tint(palette.stateOk)
                                    .onChange(of: macNativeGesturesEnabled) { _, _ in
                                        viewModel.refreshRemotePreferences()
                                    }

                                    Divider().overlay(palette.border)

                                    Toggle(isOn: $allowUnlimitedDirectQuality) {
                                        settingsIconLabel("sparkles.tv", l10n.t("mobile.settings.unlimited_quality"), palette: palette)
                                    }
                                    .tint(palette.stateOk)
                                    .onChange(of: allowUnlimitedDirectQuality) { _, _ in
                                        viewModel.refreshRemotePreferences()
                                    }
                                }

                                // Group 2: General & Notifications
                                PrecisionSettingsGroup(title: l10n.t("settings.group_general", default: "通用"), palette: palette) {
                                    Toggle(
                                        isOn: Binding(
                                            get: { viewModel.alertHideDetails },
                                            set: { viewModel.setAlertHideDetails($0) }
                                        )
                                    ) {
                                        settingsIconLabel("eye.slash", "锁屏通知隐藏具体内容", palette: palette)
                                    }
                                    .tint(palette.stateOk)

                                    Divider().overlay(palette.border)

                                    Button {
                                        viewModel.sendTestAgentNotification()
                                    } label: {
                                        settingsNavRow(
                                            icon: "bell.badge",
                                            title: "发送一条测试通知",
                                            value: "即时验证",
                                            palette: palette
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Divider().overlay(palette.border)

                                    Button {
                                        if let url = URL(string: UIApplication.openSettingsURLString) {
                                            UIApplication.shared.open(url)
                                        }
                                    } label: {
                                        settingsNavRow(
                                            icon: "bell",
                                            title: "系统通知与横幅设置",
                                            value: "前往系统",
                                            palette: palette
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Divider().overlay(palette.border)

                                    NavigationLink {
                                        AppearanceModePickerSubView(viewModel: viewModel, palette: palette)
                                    } label: {
                                        settingsNavRow(
                                            icon: "circle.lefthalf.filled",
                                            title: l10n.t("theme.title", default: "外观主题"),
                                            value: l10n.t(viewModel.appearanceMode.labelKey),
                                            palette: palette
                                        )
                                    }

                                    Divider().overlay(palette.border)

                                    NavigationLink {
                                        LanguagePickerSubView(palette: palette)
                                    } label: {
                                        settingsNavRow(
                                            icon: "globe",
                                            title: l10n.t("lang.title", default: "界面语言"),
                                            value: l10n.language.fixedDisplayName,
                                            palette: palette
                                        )
                                    }
                                }

                                // Group 3: Advanced & About
                                PrecisionSettingsGroup(title: l10n.t("mobile.settings.section_advanced"), palette: palette) {
                                    Button {
                                        showDiagSheet = true
                                    } label: {
                                        settingsNavRow(
                                            icon: "speedometer",
                                            title: l10n.t("tab.link_diagnostics"),
                                            value: "",
                                            palette: palette
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Divider().overlay(palette.border)

                                    Button {
                                        viewModel.copyAITroubleshootPrompt(scenario: "iOS 远控或推送异常排查")
                                    } label: {
                                        settingsNavRow(
                                            icon: "sparkles",
                                            title: "复制排障信息给 AI",
                                            value: "已脱敏",
                                            palette: palette
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    Divider().overlay(palette.border)

                                    NavigationLink {
                                        AboutDingPinSubView(
                                            viewModel: viewModel,
                                            palette: palette,
                                            onOpenDiagnostics: { showDiagSheet = true }
                                        )
                                    } label: {
                                        settingsNavRow(
                                            icon: "info.circle",
                                            title: l10n.t("update.about_title", default: "关于与更新"),
                                            value: "v\(AppUpdateService.currentVersion)",
                                            palette: palette
                                        )
                                    }
                                }

                                // Anti-misclick Hold-to-Confirm Logout (hold-to-confirm-fill-button)
                                if viewModel.cloudAccount.isCloudEnabled {
                                    HoldToConfirmFillButton(
                                        text: "长按 \(l10n.t("cloud.account.logout", default: "退出登录"))",
                                        holdingHint: "继续按住退出账号…",
                                        nudgeText: "请长按 1 秒以防误触",
                                        doneText: "正在退出…",
                                        accentColor: palette.stateAlert,
                                        palette: palette
                                    ) {
                                        Task {
                                            viewModel.disconnect()
                                            await viewModel.cloudAccount.logout()
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.top, 6)
                                }
                            }
                            .padding(.bottom, 28)
                            .foregroundStyle(palette.ink)
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .alert(l10n.t("mobile.settings.logout_confirm_title"), isPresented: $showLogoutConfirm) {
                Button(l10n.t("btn.cancel"), role: .cancel) {}
                Button(l10n.t("cloud.account.logout", default: "退出登录"), role: .destructive) {
                    Task {
                        viewModel.disconnect()
                        await viewModel.cloudAccount.logout()
                    }
                }
            } message: {
                Text(l10n.t("mobile.settings.logout_confirm_body"))
            }
            .sheet(isPresented: $showPaywallSheet) {
                ProUpgradePaywallSheetView(
                    cloudAccount: viewModel.cloudAccount,
                    onDismiss: { showPaywallSheet = false }
                )
            }
            .sheet(isPresented: $showDiagSheet) {
                LinkDiagnosticsSheetView(
                    store: viewModel.diagStore,
                    coordURL: "",
                    relayURL: "",
                    enablePublicFallback: false,
                    hasActiveConnection: isConnected,
                    defaultTarget: viewModel.preferredDiagnosticDevice?.connectionTarget ?? "",
                    defaultPin: viewModel.preferredDiagnosticDevice?.savedPin ?? "",
                    defaultMode: viewModel.preferredDiagnosticDevice?.connectionMode ?? .dingpin,
                    onRunLive: { viewModel.startLiveLinkDiagnosis() },
                    onRunTarget: { t, p, mode in viewModel.startTargetLinkDiagnosis(target: t, pin: p, mode: mode) },
                    onCancel: { viewModel.cancelLinkDiagnosis() },
                    onDismiss: { showDiagSheet = false }
                )
            }
        }
    }

    private func settingsIconLabel(_ icon: String, _ title: String, palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.muted)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(palette.ink)
        }
    }

    private func settingsNavRow(icon: String, title: String, value: String, palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.muted)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(palette.ink)
            Spacer()
            if !value.isEmpty {
                Text(value)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(palette.muted)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.muted.opacity(0.6))
        }
        .contentShape(Rectangle())
    }

    private func compactQualitySegmentBar(palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 3) {
            ForEach(StreamQualityPreset.compactCases) { tier in
                let selected = viewModel.streamQualityPreset.compactTier == tier
                Button {
                    if viewModel.streamQualityPreset != tier {
                        viewModel.selectStreamQuality(tier)
                    }
                } label: {
                    Text(tier.compactLabel)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.ctaInk : palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(selected ? palette.ctaStart : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(palette.recessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    /// Flight Deck cockpit account panel with 3-col telemetry strip and Pro upgrade trigger.
    private func compactAccountCard(palette: DingPinMobilePalette) -> some View {
        let account = viewModel.cloudAccount
        let ent = account.entitlement
        let displayName = account.user?.displayName.isEmpty == false
            ? account.user!.displayName
            : (account.user?.identifier ?? "Tally")

        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                Circle()
                    .fill(palette.surface)
                    .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.75))
                    .frame(width: 42, height: 42)
                    .overlay {
                        Text(String(displayName.prefix(1)).uppercased())
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.ink)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(displayName)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if account.isPro {
                            FlightDeckStatePill(
                                ent.plan.badgeLabel,
                                tone: .ok,
                                palette: palette
                            )
                        } else {
                            Text(ent.plan.badgeLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(palette.tabWell, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
                        }
                    }
                    if !account.planExpiresAtText.isEmpty {
                        Text(account.planExpiresAtText)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    Task { await account.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 36, height: 36)
                        .background(palette.surface, in: Circle())
                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }

            FlightDeckStatStrip(
                items: [
                    ("主机配额", "\(viewModel.savedDevices.count) / \(account.effectiveMaxBoundHosts)"),
                    ("全球中继", ent.features.proRelay ? "已开通" : "Pro 专属"),
                    ("当前方案", account.isPro ? "PRO" : "FREE")
                ],
                palette: palette
            )

            Button {
                showPaywallSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                    Text(account.isPro ? "续费或兑换 Pro 权益" : "升级 Tally Pro")
                }
            }
            .buttonStyle(
                FlightDeckButtonStyle(
                    background: palette.ctaStart,
                    foreground: palette.ctaInk,
                    minHeight: 44
                )
            )
        }
    }
}

private struct PrecisionSettingsGroup<Content: View>: View {
    let title: String
    let palette: DingPinMobilePalette
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.tertiary)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                Rectangle().fill(palette.border).frame(height: 0.5)
            }
            VStack(alignment: .leading, spacing: 11) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }
}

private struct AppearanceModePickerSubView: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.t("theme.subtitle"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.tertiary)
                    .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(AppAppearanceMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            Rectangle().fill(palette.border).frame(height: 0.5).padding(.horizontal, 16)
                        }
                        Button {
                            viewModel.setAppearanceMode(mode)
                        } label: {
                            HStack {
                                Text(l10n.t(mode.labelKey))
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                if viewModel.appearanceMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.selectedViolet)
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
            }
            .padding(BrushedReelTokens.pageMargin)
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(l10n.t("theme.title", default: "外观主题"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LanguagePickerSubView: View {
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.t("lang.subtitle"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.tertiary)
                    .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(AppLanguage.allCases.enumerated()), id: \.element.id) { idx, lang in
                        if idx > 0 {
                            Rectangle().fill(palette.border).frame(height: 0.5).padding(.horizontal, 16)
                        }
                        Button {
                            l10n.setLanguage(lang)
                        } label: {
                            HStack {
                                Text(lang.fixedDisplayName)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                if l10n.language == lang {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.selectedViolet)
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
            }
            .padding(BrushedReelTokens.pageMargin)
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(l10n.t("lang.title", default: "界面语言"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutDingPinSubView: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    let onOpenDiagnostics: () -> Void
    private let l10n = L10nStore.shared
    @State private var versionTaps = 0
    @State private var lastVersionTap: ContinuousClock.Instant?
    @State private var showOperations = false
    @State private var openDiagnosticsOnDismiss = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        PrismBrandMark(size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("app.name")).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
                            Text(l10n.t("app.tagline")).font(.system(size: 12.5)).foregroundStyle(palette.muted)
                        }
                    }
                    Text(l10n.t("app.story"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.muted)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))

                VStack(alignment: .leading, spacing: 10) {
                    UpdateCheckSection(
                        channel: viewModel.updateChannel,
                        state: viewModel.updateState,
                        palette: palette,
                        onSelectChannel: { viewModel.setUpdateChannel($0) },
                        onCheck: { viewModel.checkForUpdates() },
                        onVersionTap: {
                            let now = ContinuousClock().now
                            if let lastVersionTap, lastVersionTap.duration(to: now) >= .seconds(2) {
                                versionTaps = 0
                            }
                            lastVersionTap = now
                            versionTaps += 1
                            if versionTaps == 10 {
                                versionTaps = 0
                                showOperations = true
                            }
                        }
                    )
                }
                .padding(14)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))

                if !DingPinTransportBridge.managedNetworkEndpoints.is_cloud_managed {
                    Button(l10n.t("ops.network.title", default: "自建与网络运维")) {
                        showOperations = true
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.azure)
                    .padding(.horizontal, 4)
                }
            }
            .padding(BrushedReelTokens.pageMargin)
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(l10n.t("update.about_title", default: "关于与更新"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showOperations, onDismiss: {
            if openDiagnosticsOnDismiss {
                openDiagnosticsOnDismiss = false
                onOpenDiagnostics()
            }
        }) {
            NetworkOperationsSheet(exportLog: viewModel.diagnosticLog) {
                openDiagnosticsOnDismiss = true
                showOperations = false
            }
        }
    }
}

private struct NetworkOperationsSheet: View {
    let exportLog: () -> String
    let onOpenDiagnostics: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = NetworkOperationsSettings.load()
    @State private var result: Int32?
    @State private var checking = false
    @State private var discovering = false
    @State private var message: String?
    @State private var showExport = false
    @State private var document = DiagnosticLogDocument(text: "")
    private let l10n = L10nStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section(footer: Text(l10n.t("ops.network.selfhost_desc", default: "LAN, direct IP, and Tailscale work without a server."))) {
                    TextField(l10n.t("ops.network.coord"), text: $draft.coord_url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField(l10n.t("ops.network.relay"), text: $draft.relay_url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(l10n.t("ops.network.token"), text: $draft.relay_auth_token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button(l10n.t("ops.network.restore")) { draft = .defaults }
                    Button(action: discoverBootstrap) {
                        HStack {
                            Text(l10n.t(discovering ? "ops.network.discovering" : "ops.network.discover"))
                            if discovering { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(discovering || checking || draft.coord_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(action: checkConnectivity) {
                        HStack {
                            Text(l10n.t("ops.network.test"))
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(checking || discovering)
                    if let result {
                        LabeledContent(
                            l10n.t("ops.network.coord"),
                            value: status(configured: (result & 4) != 0 || !draft.coord_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reachable: (result & 1) != 0)
                        )
                        LabeledContent(
                            l10n.t("ops.network.relay"),
                            value: status(configured: (result & 8) != 0 || !draft.relay_url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reachable: (result & 2) != 0)
                        )
                    }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button(l10n.t("tab.link_diagnostics"), action: onOpenDiagnostics)
                    Button(l10n.t("ops.network.export")) {
                        document = DiagnosticLogDocument(text: exportLog())
                        showExport = true
                    }
                }
            }
            .navigationTitle(l10n.t("ops.network.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("common.save")) {
                        switch draft.save() {
                        case 0: message = l10n.t("ops.network.saved")
                        case -3: message = l10n.t("ops.network.invalid")
                        default: message = l10n.t("ops.network.save_failed")
                        }
                    }
                }
            }
            .onChange(of: draft) {
                result = nil
                message = nil
            }
            .fileExporter(
                isPresented: $showExport,
                document: document,
                contentType: .plainText,
                defaultFilename: "Tally-Diagnostics"
            ) { response in
                switch response {
                case .success: message = l10n.t("ops.network.exported")
                case .failure: message = l10n.t("ops.network.export_failed")
                }
            }
        }
    }

    private func status(configured: Bool, reachable: Bool) -> String {
        if !configured { return l10n.t("ops.network.unconfigured") }
        return l10n.t(reachable ? "ops.network.reachable" : "ops.network.unreachable")
    }

    private func discoverBootstrap() {
        let coordURL = draft.coord_url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !coordURL.isEmpty else { return }
        discovering = true
        message = nil
        result = nil
        Task {
            let resp = await DingPinTransportBridge.fetchSelfHostedBootstrap(coordURL: coordURL)
            discovering = false
            if resp.ok {
                if let c = resp.coord_url, !c.isEmpty { draft.coord_url = c }
                if let relays = resp.relay_urls, !relays.isEmpty {
                    draft.relay_url = relays.joined(separator: ",")
                }
                message = l10n.t("ops.network.discover_ok")
            } else {
                message = l10n.t("ops.network.discover_failed")
            }
        }
    }

    private func checkConnectivity() {
        let settings = draft
        checking = true
        message = nil
        result = nil
        Task {
            let response = await settings.checkConnectivity()
            checking = false
            guard settings == draft else { return }
            if response >= 0 {
                result = response
            } else {
                message = l10n.t(response == -3 ? "ops.network.invalid" : "ops.network.test_failed")
            }
        }
    }
}

private struct DiagnosticLogDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
