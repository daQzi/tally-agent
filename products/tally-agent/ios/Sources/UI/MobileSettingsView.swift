import SwiftUI
import UniformTypeIdentifiers

/// Settings shared by the pairing and connected workspaces.
public struct MobileSettingsView: View {
    public var viewModel: MobileSessionViewModel
    public let isConnected: Bool

    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared

    @State private var showDiagSheet = false
    @State private var showConnectionMode = false
    @State private var showDesktopLoginScanner = false
    @State private var tailscaleAddress = ""

    public init(viewModel: MobileSessionViewModel, isConnected: Bool) {
        self.viewModel = viewModel
        self.isConnected = isConnected
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: BrushedReelTokens.sectionGap) {
                    WorkbenchTitle(title: l10n.t("mobile.tab.mine", default: "我的"), palette: palette)
                    if viewModel.cloudAccount.isCloudEnabled {
                        cloudAccountPlate(palette: palette)
                    }
                ReelSettingsSection {
                    Button {
                        showDiagSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "speedometer")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.ink)
                                .frame(width: 22)
                            Text(l10n.t("tab.link_diagnostics"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Toggle(
                        isOn: Binding(
                            get: { viewModel.autoReconnectLastHost },
                            set: { viewModel.setAutoReconnectLastHost($0) }
                        )
                    ) {
                        HStack(spacing: 12) {
                            Image(systemName: "bolt")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.ink)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("pair.auto_reconnect", default: "启动自动重连"))
                                    .foregroundStyle(palette.ink)
                                Text(l10n.t("connection.reconnect_method"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                    }
                    .tint(palette.vermilion)
                } header: {
                    Text(l10n.t("connection.device_group"))
                }

                // 1. Remote Control Experience (streamlined: frameless default, no redundant bezel picker)
                ReelSettingsSection {
                    NavigationLink {
                        MobileDisplayControlsView(viewModel: viewModel)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.ink)
                                .frame(width: 22)
                            Text(l10n.t("workspace.display_controls"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text(viewModel.streamQualityPreset.shortLabel)
                                .font(.subheadline)
                                .foregroundStyle(palette.muted)
                        }
                    }
                    if isConnected {
                        Picker(l10n.t("settings.layout"), selection: Binding(
                            get: { viewModel.displayMode }, set: { viewModel.setDisplayMode($0) }
                        )) {
                            if viewModel.supportsVirtualDisplay { Text(l10n.t("settings.dedicated")).tag("dedicated") }
                            Text(l10n.t("settings.fit")).tag("fit")
                            Text(l10n.t("settings.original")).tag("original")
                        }
                        .disabled(!viewModel.allowControl)
                    }
                } header: {
                    Text(l10n.t("settings.group_remote", default: "远控体验"))
                }

                // 2. General Preferences
                ReelSettingsSection {
                    NavigationLink {
                        AppearanceModePickerSubView(viewModel: viewModel, palette: palette)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.ink)
                                .frame(width: 22)
                            Text(l10n.t("theme.title", default: "外观主题"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text(l10n.t(viewModel.appearanceMode.labelKey))
                                .font(.subheadline)
                                .foregroundStyle(palette.muted)
                        }
                    }

                    NavigationLink {
                        LanguagePickerSubView(palette: palette)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "globe")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.ink)
                                .frame(width: 22)
                            Text(l10n.t("lang.title", default: "界面语言"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text(l10n.language.fixedDisplayName)
                                .font(.subheadline)
                                .foregroundStyle(palette.muted)
                        }
                    }

                    NavigationLink {
                        AboutDingPinSubView(
                            viewModel: viewModel,
                            palette: palette,
                            onOpenDiagnostics: { showDiagSheet = true }
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(palette.ink)
                                .frame(width: 22)
                            Text(l10n.t("update.about_title", default: "About & Updates"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text("v\(AppUpdateService.currentVersion)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }
                    }
                } header: {
                    Text(l10n.t("settings.group_general", default: "通用偏好"))
                }
                }
                .padding(.horizontal, BrushedReelTokens.pageMargin)
                .padding(.bottom, BrushedReelTokens.pageMargin)
                .foregroundStyle(palette.ink)
                .tint(palette.azure)
            }
            .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showConnectionMode) {
                NavigationStack {
                    if let device = viewModel.preferredDiagnosticDevice {
                        Form {
                            Picker(l10n.t("connection.mode"), selection: Binding(
                                get: { device.connectionMode },
                                set: { viewModel.changeConnectionMode(device, mode: $0) }
                            )) {
                                ForEach(ConnectionMode.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            if device.connectionMode == .tailscale {
                                TextField(l10n.t("connection.tailscale_address"), text: $tailscaleAddress)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                Button(l10n.t("btn.save")) {
                                    viewModel.changeConnectionMode(device, mode: .tailscale, tailscale: tailscaleAddress)
                                }
                                .disabled(tailscaleAddress == device.tailscaleAddress)
                            }
                        }
                        .navigationTitle(device.displayAlias)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(l10n.t("btn.back")) { showConnectionMode = false }
                            }
                        }
                    }
                }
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
            .fullScreenCover(isPresented: $showDesktopLoginScanner) {
                QRScannerSheet(palette: palette) { scanned in
                    if !viewModel.handleCloudLoginQRIfNeeded(scanned) {
                        viewModel.connectFromScannedQR(scanned, fromScanner: true)
                    }
                }
            }
        }
    }

    /// iOS App Store compliant read-only cloud account & membership plate in Porcelain Deck craft.
    private func cloudAccountPlate(palette: DingPinMobilePalette) -> some View {
        let account = viewModel.cloudAccount
        let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let ent = account.entitlement
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(account.user?.displayName.isEmpty == false ? account.user!.displayName : (account.user?.identifier ?? "Tally"))
                            .font(.system(size: 20, weight: .medium, design: .serif))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Text(ent.plan.badgeLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(account.isPro ? metal.chipButterInk : metal.chipMistInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(account.isPro ? metal.chipButter : metal.chipMist, in: Capsule())
                    }
                    if let email = account.user?.identifier, !email.isEmpty {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(palette.muted)
                    }
                }
                Spacer()
                Button {
                    Task { await account.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .frame(width: 38, height: 38)
                        .background(palette.recessed, in: Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                quotaChip(label: "绑定上限", value: "\(ent.limits.maxSyncedHosts) 台", palette: palette)
                quotaChip(label: "托管中继", value: ent.features.proRelay ? "Pro 已开" : "自动直连", palette: palette)
                quotaChip(label: "AI 额度", value: "\(ent.usage.aiCreditsUsed)/\(ent.usage.aiCreditsTotal)", palette: palette)
            }

            Text(l10n.t("cloud.ios.synced_readonly_note", default: "会员与配额状态已通过云端账号自动同步。"))
                .font(.caption)
                .foregroundStyle(palette.muted)

            HStack(spacing: 10) {
                Button {
                    showDesktopLoginScanner = true
                } label: {
                    Text("扫码登录电脑")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ctaInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background(palette.ctaStart, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    Task {
                        viewModel.disconnect()
                        await account.logout()
                    }
                } label: {
                    Text(l10n.t("cloud.account.logout", default: "退出登录"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(palette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
        .shadow(color: .black.opacity(palette.isDark ? 0 : 0.04), radius: 16, y: 5)
    }

    private func quotaChip(label: String, value: String, palette: DingPinMobilePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.muted)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.recessed, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct MobileDisplayControlsView: View {
    let viewModel: MobileSessionViewModel
    private let l10n = L10nStore.shared

    var body: some View {
        Form {
            Section(l10n.t("ws.quality_header")) {
                Picker(l10n.t("ws.quality_header"), selection: Binding(
                    get: { viewModel.streamQualityPreset },
                    set: viewModel.selectStreamQuality
                )) {
                    ForEach(StreamQualityPreset.allCases) { Text($0.shortLabel).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                Toggle(isOn: Binding(
                    get: { viewModel.highRefreshEnabled },
                    set: viewModel.setHighRefreshEnabled
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("ws.high_refresh_title", default: "极速高刷 90/120 FPS"))
                        Text(l10n.t("ws.high_refresh_desc", default: "局域网与极低延迟 P2P 直连时启用高刷，关闭默认 60 FPS 更省电"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(l10n.t("ws.zoom_label")) {
                Picker(l10n.t("ws.zoom_label"), selection: Binding(
                    get: { viewModel.videoFitMode },
                    set: { if $0 != viewModel.videoFitMode { viewModel.toggleVideoFitMode() } }
                )) {
                    ForEach(VideoFitMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section(l10n.t("workspace.gestures")) {
                Picker(l10n.t("workspace.gestures"), selection: Binding(
                    get: { viewModel.touchMode },
                    set: { if $0 != viewModel.touchMode { viewModel.toggleTouchMode() } }
                )) {
                    ForEach(TouchMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle(l10n.t("workspace.display_controls"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReelSettingsSection<Content: View, Header: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: () -> Content
    @ViewBuilder var header: () -> Header

    var body: some View {
        let p = scheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
        VStack(alignment: .leading, spacing: 10) {
            header()
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(p.secondary)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 16) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(BrushedReelTokens.cardPadding)
                .font(.system(size: 15, weight: .regular))
                .background(ReelPlate())
        }
    }
}

private struct SettingsBadgeIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 30, height: 30)
            .background(ReelKnob())
    }
}

private struct BezelModePickerSubView: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        List {
            Section {
                ForEach(RemoteBezelMode.allCases) { mode in
                    Button {
                        viewModel.setRemoteBezelMode(mode)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mode.label)
                                    .foregroundStyle(palette.ink)
                                Text(mode == .handheldBezel
                                     ? l10n.t("ws.display_frame_sub")
                                     : l10n.t("ws.bezel_frameless_desc", default: "画面铺满视口，控制条轻量悬浮"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                            Spacer()
                            if viewModel.remoteBezelMode == mode {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(palette.azure)
                            }
                        }
                    }
                }
            } footer: {
                Text(l10n.t("ws.display_frame_sub"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
        .navigationTitle(l10n.t("ws.display_frame_title", default: "远控显示外框"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppearanceModePickerSubView: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        List {
            Section {
                ForEach(AppAppearanceMode.allCases) { mode in
                    Button {
                        viewModel.setAppearanceMode(mode)
                    } label: {
                        HStack {
                            Text(l10n.t(mode.labelKey))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            if viewModel.appearanceMode == mode {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(palette.azure)
                            }
                        }
                    }
                }
            } footer: {
                Text(l10n.t("theme.subtitle"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
        .navigationTitle(l10n.t("theme.title", default: "外观主题"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LanguagePickerSubView: View {
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        List {
            Section {
                ForEach(AppLanguage.allCases) { lang in
                    Button {
                        l10n.setLanguage(lang)
                    } label: {
                        HStack {
                            Text(lang.fixedDisplayName)
                                .foregroundStyle(palette.ink)
                            Spacer()
                            if l10n.language == lang {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(palette.azure)
                            }
                        }
                    }
                }
            } footer: {
                Text(l10n.t("lang.subtitle"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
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
        List {
            Section {
                HStack(spacing: 14) {
                    PrismBrandMark(size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l10n.t("app.name")).font(.title2)
                        Text(l10n.t("app.tagline"))
                        Text(l10n.t("app.story")).font(.body).foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 6)


            }

            Section {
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
            if !DingPinTransportBridge.managedNetworkEndpoints.is_cloud_managed {
                Section(header: Text(l10n.t("ops.network.selfhost_section", default: "Self-Hosted Network Service"))) {
                    Text(l10n.t("ops.network.selfhost_desc", default: "LAN, direct IP, and Tailscale work without a server."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(l10n.t("ops.network.title", default: "Operations & Diagnostics")) {
                        showOperations = true
                    }
                }
            }

        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
        .navigationTitle(l10n.t("update.about_title", default: "About & Updates"))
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
