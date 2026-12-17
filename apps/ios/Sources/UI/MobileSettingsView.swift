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
                    WorkbenchTitle(title: l10n.t("wb.tab_settings", default: "设置"), palette: palette)
                ReelSettingsSection {
                    if let device = viewModel.preferredDiagnosticDevice {
                        Button {
                            tailscaleAddress = device.tailscaleAddress
                            showConnectionMode = true
                        } label: {
                            LabeledContent(l10n.t("connection.mode"), value: device.connectionMode.label)
                        }
                    }
                    Button {
                        showDiagSheet = true
                    } label: {
                        Label(l10n.t("tab.link_diagnostics"), systemImage: "speedometer")
                    }
                    NavigationLink {
                        AdvancedNetworkSettingsSubView(viewModel: viewModel, palette: palette)
                    } label: {
                        Label(l10n.t("wb.open_advanced_network"), systemImage: "network")
                    }
                    Toggle(
                        isOn: Binding(
                            get: { viewModel.autoReconnectLastHost },
                            set: { viewModel.setAutoReconnectLastHost($0) }
                        )
                    ) {
                        HStack(spacing: 12) {
                            SettingsBadgeIcon(systemName: "bolt.fill", color: palette.azure)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(l10n.t("pair.auto_reconnect", default: "启动自动重连"))
                                    .foregroundStyle(palette.ink)
                                Text(l10n.t("connection.reconnect_method"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                    }
                    .tint(palette.emerald)
                } header: {
                    Text(l10n.t("connection.device_group"))
                }

                // 1. Remote Control Experience
                ReelSettingsSection {
                    NavigationLink {
                        MobileDisplayControlsView(viewModel: viewModel)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsBadgeIcon(systemName: "slider.horizontal.3", color: palette.azure)
                            Text(l10n.t("workspace.display_controls"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text(viewModel.streamQualityPreset.shortLabel)
                                .font(.subheadline)
                                .foregroundStyle(palette.muted)
                        }
                    }
                    Toggle(
                        isOn: Binding(
                            get: { viewModel.virtualDisplayEnabled },
                            set: { viewModel.toggleVirtualDisplayAdapt($0) }
                        )
                    ) {
                        HStack(spacing: 12) {
                            SettingsBadgeIcon(systemName: "display.2", color: palette.azure)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("settings.vd_title", default: "虚拟屏无感隔离"))
                                    .font(.body)
                                    .foregroundStyle(palette.ink)
                                Text(l10n.t("settings.vd_sub", default: "电脑主屏不乱跳，退出自动还原尺寸"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                        }
                    }
                    .tint(palette.emerald)

                    NavigationLink {
                        BezelModePickerSubView(viewModel: viewModel, palette: palette)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsBadgeIcon(systemName: "iphone", color: palette.azure)
                            Text(l10n.t("ws.display_frame_title", default: "远控显示外框"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text(viewModel.remoteBezelMode.label)
                                .font(.subheadline)
                                .foregroundStyle(palette.muted)
                        }
                    }

                    if isConnected {
                        Button {
                            viewModel.requestRestoreAllHostWindows()
                        } label: {
                            HStack(spacing: 12) {
                                SettingsBadgeIcon(systemName: "arrow.up.left.and.down.right.magnifyingglass", color: palette.azure)
                                Text(l10n.t("settings.restore_windows_title", default: "一键还原电脑窗口尺寸"))
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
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
                            SettingsBadgeIcon(systemName: "circle.lefthalf.filled", color: palette.azure)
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
                            SettingsBadgeIcon(systemName: "globe", color: palette.azure)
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
                            PrismBrandMark(size: 28)
                            Text(l10n.t("update.about_title", default: "About & Updates"))
                                .foregroundStyle(palette.ink)
                            Spacer()
                            Text("v\(AppUpdateService.currentVersion)")
                                .font(.subheadline.monospaced())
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
        }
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
        VStack(alignment: .leading, spacing: 8) {
            header().font(.system(size: 17, weight: .light))
            VStack(alignment: .leading, spacing: 16) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(BrushedReelTokens.cardPadding)
                .font(.system(size: 14, weight: .semibold))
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
    @State private var message: String?
    @State private var showExport = false
    @State private var document = DiagnosticLogDocument(text: "")
    private let l10n = L10nStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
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
                    Button(action: checkConnectivity) {
                        HStack {
                            Text(l10n.t("ops.network.test"))
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(checking)
                    if let result {
                        LabeledContent(l10n.t("ops.network.coord"), value: status(result & 1 != 0))
                        LabeledContent(l10n.t("ops.network.relay"), value: status(result & 2 != 0))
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

    private func status(_ reachable: Bool) -> String {
        l10n.t(reachable ? "ops.network.reachable" : "ops.network.unreachable")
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

private struct AdvancedNetworkSettingsSubView: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        Form {
            Section {
                Toggle(l10n.t("net.mode_direct_only"), isOn: Binding(
                    get: { viewModel.directOnlyNoRelay },
                    set: { viewModel.setDirectOnlyNoRelay($0) }
                ))
            } footer: {
                Text(l10n.t("net.mode_direct_only_desc"))
            }
        }
        .scrollContentBackground(.hidden)
        .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
        .navigationTitle(l10n.t("wb.open_advanced_network"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
