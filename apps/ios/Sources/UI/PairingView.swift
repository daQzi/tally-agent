import SwiftUI

public struct PairingView: View {
    public var viewModel: MobileSessionViewModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let l10n = L10nStore.shared

    private enum LobbyTab: Hashable {
        case devices
        case settings
    }

    @State private var selectedTab: LobbyTab = .devices
    @State private var targetInput: String = ""
    @State private var pinInput: String = ""
    @State private var manualMode: ConnectionMode = .dingpin
    @State private var tailscaleInput = ""
    @State private var retryPin = ""
    @State private var showPin: Bool = false
    @State private var showAddDeviceSheet: Bool = false
    @State private var showScannerSheet: Bool = false
    @State private var pendingOpenScanner: Bool = false
    @State private var editingDevice: DeviceBookEntry?

    public init(viewModel: MobileSessionViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        @Bindable var model = viewModel
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let isConnecting = viewModel.connectionPhase.isConnecting

        Group {
            if selectedTab == .devices {
                VStack(spacing: 0) {
                    headerBar(palette: palette, metal: metal, isConnecting: isConnecting)

                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                savedComputersSection(palette: palette, metal: metal, isConnecting: isConnecting)

                                nearbyDiscoveryArea(palette: palette, metal: metal, isConnecting: isConnecting)
                            }
                            .padding(.horizontal, BrushedReelTokens.pageMargin)
                            .padding(.top, 8)
                            .padding(.bottom, 24)
                        }
                        .refreshable {
                            if !isConnecting {
                                viewModel.refreshDiscovery()
                                viewModel.probeSavedDevicesOnline()
                            }
                        }
                        .task(id: viewModel.connectionSource) {
                            let source = viewModel.connectionSource
                            guard !source.isEmpty, source != "manual", source != "scan" else { return }
                            scroll.scrollTo(source, anchor: .center)
                        }
                        .onChange(of: isConnecting) { _, connecting in
                            guard connecting else { return }
                            let source = viewModel.connectionSource
                            guard source != "manual", source != "scan" else { return }
                            scroll.scrollTo(source, anchor: .center)
                        }
                    }
                }
                .background {
                    ZStack {
                        palette.canvas
                        BrushedReelBackdrop(isDark: palette.isDark)
                    }
                    .ignoresSafeArea()
                }
                .transition(.opacity)
            } else {
                MobileSettingsView(viewModel: viewModel, isConnected: false)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: selectedTab)
        .safeAreaInset(edge: .bottom) {
            bottomLobbyTabBar(palette: palette)
        }
        .task {
            while !Task.isCancelled {
                viewModel.refreshTailscaleState()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: viewModel.scannedPairing) { _, scanned in
            if scanned != nil {
                selectedTab = .devices
                if !showScannerSheet {
                    showAddDeviceSheet = true
                }
            }
        }
        .onChange(of: viewModel.connectionSource) { _, source in
            if !source.isEmpty { selectedTab = .devices }
            if (source == "manual" || source == "scan") &&
                (viewModel.connectionPhase.isConnecting || connectionError(source: source) != nil) &&
                !showScannerSheet {
                showAddDeviceSheet = true
            }
        }
        .onChange(of: isConnecting) { _, connecting in
            if connecting {
                selectedTab = .devices
                let source = viewModel.connectionSource
                if (source == "manual" || source == "scan") && !showScannerSheet {
                    showAddDeviceSheet = true
                }
            }
        }
        .alert(l10n.t("pair.pin_label"), isPresented: $model.showsPairingPinPrompt) {
            SecureField(l10n.t("pair.pin_placeholder"), text: $retryPin)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(l10n.t("btn.connect")) {
                viewModel.retryPairing(pin: retryPin)
                retryPin = ""
            }
            .disabled(retryPin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(l10n.t("btn.cancel"), role: .cancel) { retryPin = "" }
        }
        .sheet(item: $editingDevice) { entry in
            SavedDeviceOptionsView(viewModel: viewModel, entry: entry)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAddDeviceSheet, onDismiss: {
            if pendingOpenScanner {
                pendingOpenScanner = false
                showScannerSheet = true
            } else if viewModel.scannedPairing != nil && !viewModel.connectionPhase.isConnecting {
                viewModel.dismissScannedPairing()
            }
        }) {
            addDeviceSheet(palette: palette, metal: metal, isConnecting: isConnecting)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(
                    isConnecting && (viewModel.connectionSource == "manual" || viewModel.connectionSource == "scan")
                )
        }
        .fullScreenCover(isPresented: $showScannerSheet, onDismiss: {
            let source = viewModel.connectionSource
            let hasSheetConnection = (source == "manual" || source == "scan") &&
                (viewModel.connectionPhase.isConnecting || connectionError(source: source) != nil)
            if viewModel.scannedPairing != nil || hasSheetConnection {
                showAddDeviceSheet = true
            }
        }) {
            QRScannerSheet(palette: palette) { scanned in
                viewModel.connectFromScannedQR(scanned, fromScanner: true)
            }
        }
    }

    // MARK: - Bottom Bar

    private func bottomLobbyTabBar(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(palette.border).frame(height: 0.5)
            HStack(spacing: 10) {
                lobbyTabButton(
                    tab: .devices,
                    title: l10n.t("lobby.recent_devices"),
                    palette: palette
                )
                lobbyTabButton(
                    tab: .settings,
                    title: l10n.t("wb.tab_settings", default: "设置"),
                    palette: palette
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
        .background(palette.dockGlass.ignoresSafeArea(edges: .bottom))
    }

    private func lobbyTabButton(
        tab: LobbyTab,
        title: String,
        palette: DingPinMobilePalette
    ) -> some View {
        let active = selectedTab == tab
        return Button {
            if !viewModel.connectionPhase.isConnecting { selectedTab = tab }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab == .devices ? "desktopcomputer" : "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(active ? palette.azure : palette.muted)
                    .frame(width: 52, height: 30)
                    .background(active ? palette.azureSoft : .clear, in: Capsule())
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? palette.azure : palette.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Header Strip

    private func headerBar(
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette,
        isConnecting: Bool
    ) -> some View {
        let savedDevices = viewModel.savedDevices
        let onlineCount = savedDevices.filter { viewModel.probeResults[$0.id]?.online == true }.count
        let isCheckingInitialStatus = !savedDevices.isEmpty &&
            savedDevices.allSatisfy { viewModel.probeResults[$0.id] == nil }
        let litOnline = !savedDevices.isEmpty && onlineCount > 0

        let readoutText: String = {
            if savedDevices.isEmpty {
                return l10n.t("app.tagline")
            }
            if isCheckingInitialStatus {
                return l10n.t("lobby.checking_status")
            }
            return l10n.f("lobby.online_summary", "\(onlineCount)", "\(savedDevices.count)")
        }()

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TallyLogo()
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Text(l10n.t("app.name"))
                        .font(.system(size: 24, weight: .semibold))
                        .tracking(-0.4)
                        .foregroundStyle(palette.ink)
                    Spacer(minLength: 0)
                    Button {
                        showAddDeviceSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(isConnecting ? palette.muted : palette.azure)
                            .frame(width: 38, height: 38)
                            .background(palette.azureSoft, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isConnecting)
                    .accessibilityLabel(l10n.t("lobby.add_device"))
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(litOnline ? palette.emerald : palette.muted.opacity(0.4))
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)

                    Text(readoutText)
                        .font(.system(size: 12.5, weight: litOnline ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(litOnline ? palette.ink : palette.muted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, BrushedReelTokens.pageMargin)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.canvas)
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    // MARK: - Saved Devices Section

    private func savedComputersSection(
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette,
        isConnecting: Bool
    ) -> some View {
        let savedDevices = viewModel.savedDevices
        return VStack(alignment: .leading, spacing: 12) {
            sectionHeaderBar(
                title: l10n.t("lobby.recent_devices"),
                metal: metal,
                canRefresh: !isConnecting,
                refreshing: viewModel.isDiscoveringNearby && !savedDevices.isEmpty,
                onRefresh: {
                    viewModel.refreshDiscovery()
                    viewModel.probeSavedDevicesOnline()
                }
            )

            if savedDevices.isEmpty {
                emptyDeviceDeckCard(palette: palette, metal: metal, enabled: !isConnecting)
            } else {
                ForEach(savedDevices) { entry in
                    savedComputerCard(entry, palette: palette, metal: metal, isConnecting: isConnecting)
                }
            }
        }
    }

    private func emptyDeviceDeckCard(
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette,
        enabled: Bool
    ) -> some View {
        let ctaFill = palette.isDark ? metal.ink : metal.strip
        let ctaInk = palette.isDark ? metal.strip : metal.readout

        return VStack(spacing: 12) {
            TapeReel()
                .frame(width: 64, height: 64)
                .opacity(0.65)

            Text(l10n.t("lobby.saved_empty"))
                .font(.system(size: 13.5))
                .foregroundStyle(metal.label)
                .multilineTextAlignment(.center)

            Button {
                showAddDeviceSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                    Text(l10n.t("lobby.add_device"))
                        .font(.system(size: 14, weight: .medium))
                }
                .foregroundStyle(ctaInk)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(ctaFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
        .background(ReelPlate())
    }

    private func savedComputerCard(
        _ entry: DeviceBookEntry,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette,
        isConnecting: Bool
    ) -> some View {
        let probe = viewModel.probeResults[entry.id]
        let status = probe.map { $0.online ? $0.label : l10n.t("lobby.offline") } ?? l10n.t("lobby.status_unknown")
        return DeviceDeckCard(
            name: entry.displayAlias,
            subtitle: savedDeviceSubtitle(entry),
            status: status,
            online: probe?.online == true,
            connecting: isConnecting && viewModel.connectionSource == entry.id,
            canConnect: !isConnecting,
            error: connectionError(source: entry.id),
            favorite: entry.favorite,
            isDark: palette.isDark,
            metal: metal,
            onConnect: { viewModel.connectToDeviceBookEntry(entry) },
            onCancel: { viewModel.disconnect() },
            onOptions: { editingDevice = entry }
        )
        .id(entry.id)
    }

    // MARK: - Nearby Wi-Fi Discovery

    @ViewBuilder
    private func nearbyDiscoveryArea(
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette,
        isConnecting: Bool
    ) -> some View {
        let isScanning = viewModel.isDiscoveringNearby
        let savedDevices = viewModel.savedDevices
        let nearbyPeers = viewModel.discoveredPeers.filter { !isPeerInDeviceBook($0, savedDevices: savedDevices) }

        if !nearbyPeers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeaderBar(
                    title: l10n.t("lobby.nearby_devices"),
                    metal: metal,
                    canRefresh: false,
                    refreshing: false,
                    onRefresh: nil
                )
                .padding(.top, 4)

                ForEach(nearbyPeers) { peer in
                    let source = "nearby:\(peer.device_id)"
                    let name = peer.device_name.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                    DeviceDeckCard(
                        name: name,
                        subtitle: formattedPeerCode(peer),
                        status: l10n.t("online.lan"),
                        online: true,
                        connecting: isConnecting && viewModel.connectionSource == source,
                        canConnect: !isConnecting,
                        error: connectionError(source: source),
                        favorite: false,
                        isDark: palette.isDark,
                        metal: metal,
                        onConnect: {
                            viewModel.connectToDiscoveredPeer(peer, pin: pinInput.trimmingCharacters(in: .whitespacesAndNewlines))
                        },
                        onCancel: viewModel.disconnect,
                        onOptions: nil
                    )
                    .id(source)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if !savedDevices.isEmpty {
                    EngravedLine().opacity(0.45)
                }
                HStack(spacing: 8) {
                    if isScanning {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(metal.secondary)
                        Text(l10n.t("lobby.scanning_nearby"))
                            .font(.caption)
                            .foregroundStyle(metal.secondary)
                    } else {
                        Image(systemName: "wifi")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(metal.secondary)
                            .accessibilityHidden(true)
                        Text(l10n.t("lobby.nearby_new_empty"))
                            .font(.caption)
                            .foregroundStyle(metal.secondary)
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private func sectionHeaderBar(
        title: String,
        metal: BrushedReelTokens.Palette,
        canRefresh: Bool,
        refreshing: Bool,
        onRefresh: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .tracking(0.4)
                    .foregroundStyle(metal.label)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let onRefresh {
                    Button(action: onRefresh) {
                        Group {
                            if refreshing {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(metal.label)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(canRefresh ? metal.label : metal.secondary)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.t("btn.refresh"))
                    .disabled(!canRefresh)
                }
            }
            .frame(minHeight: 38)

            EngravedLine()
        }
    }

    // MARK: - Add Device Sheet

    private func addDeviceSheet(
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette,
        isConnecting: Bool
    ) -> some View {
        let source = viewModel.connectionSource
        let lockClose = isConnecting && (source == "manual" || source == "scan")
        let ctaFill = palette.isDark ? metal.ink : metal.strip
        let ctaInk = palette.isDark ? metal.strip : metal.readout

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text(viewModel.scannedPairing?.displayAlias ?? l10n.t("lobby.add_device"))
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(metal.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        if !lockClose {
                            showAddDeviceSheet = false
                            if viewModel.scannedPairing != nil {
                                viewModel.dismissScannedPairing()
                            }
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(lockClose ? metal.secondary : metal.label)
                            .frame(width: 36, height: 36)
                            .background(metal.ink.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(lockClose)
                    .accessibilityLabel(l10n.t("btn.close"))
                }

                if let scanned = viewModel.scannedPairing {
                    deviceActions(scanned, source: "scan", palette: palette, isConnecting: isConnecting)
                    if !isConnecting {
                        Button(l10n.t("btn.cancel")) {
                            viewModel.dismissScannedPairing()
                            showAddDeviceSheet = false
                        }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                } else {
                    Button {
                        pendingOpenScanner = true
                        showAddDeviceSheet = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 19, weight: .medium))
                            Text(l10n.t("lobby.scan_cta"))
                                .font(.system(size: 15.5, weight: .medium))
                            Spacer()
                            Image(systemName: "arrow.right")
                                .font(.system(size: 14, weight: .semibold))
                                .opacity(0.85)
                        }
                        .foregroundStyle(ctaInk)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 52)
                        .background(
                            ctaFill,
                            in: RoundedRectangle(cornerRadius: BrushedReelTokens.plateRadius, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isConnecting)

                    Text(l10n.t("pair.scan_prompt"))
                        .font(.caption)
                        .foregroundStyle(metal.label)
                        .fixedSize(horizontal: false, vertical: true)

                    EngravedLine()
                        .padding(.vertical, 2)

                    HStack(spacing: 8) {
                        Image(systemName: "number.square")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(metal.label)
                        Text(l10n.t("lobby.otp_connect"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(metal.label)
                    }

                    connectionModePicker(mode: $manualMode)
                        .disabled(isConnecting)

                    TextField(
                        l10n.t(manualMode == .tailscale ? "connection.tailscale_address" : "lobby.otp_placeholder"),
                        text: manualMode == .tailscale ? $tailscaleInput : $targetInput
                    )
                    .disabled(isConnecting)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 46)
                    .background(
                        palette.recessed,
                        in: RoundedRectangle(cornerRadius: BrushedReelTokens.plateRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: BrushedReelTokens.plateRadius, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                    HStack(spacing: 8) {
                        Group {
                            if showPin {
                                TextField(l10n.t("lobby.pin_placeholder"), text: $pinInput)
                            } else {
                                SecureField(l10n.t("lobby.pin_placeholder"), text: $pinInput)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .foregroundStyle(palette.ink)

                        Button {
                            showPin.toggle()
                        } label: {
                            Image(systemName: showPin ? "eye.slash" : "eye")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.muted)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .frame(minHeight: 46)
                    .background(
                        palette.recessed,
                        in: RoundedRectangle(cornerRadius: BrushedReelTokens.plateRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: BrushedReelTokens.plateRadius, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                    let tailnet = manualMode == .tailscale
                    let target = tailnet ? tailscaleInput : targetInput
                    if tailnet && !viewModel.tailscaleReady && !isConnecting && connectionError(source: "manual") == nil {
                        connectionMessage(l10n.t("connection.tailscale_enable_phone"), palette: palette)
                    }
                    connectionAction(
                        source: "manual",
                        palette: palette,
                        isConnecting: isConnecting,
                        canConnect: !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        viewModel.connectSmart(target: target, pin: pinInput, mode: manualMode)
                    }
                }
            }
            .padding(.horizontal, BrushedReelTokens.pageMargin)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
        .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
    }

    // MARK: - Helpers

    @ViewBuilder
    private func deviceActions(
        _ entry: DeviceBookEntry, source: String, palette: DingPinMobilePalette, isConnecting: Bool
    ) -> some View {
        connectionModePicker(mode: Binding(
            get: { entry.connectionMode },
            set: { viewModel.changeConnectionMode(entry, mode: $0) }
        ))
        .disabled(isConnecting)
        if entry.connectionMode == .tailscale && !isConnecting {
            TailnetAddressField(address: entry.tailscaleAddress, palette: palette) {
                viewModel.changeConnectionMode(entry, mode: .tailscale, tailscale: $0)
            }
            .id(entry.tailscaleAddress)
            if !viewModel.tailscaleReady && connectionError(source: source) == nil {
                connectionMessage(l10n.t("connection.tailscale_enable_phone"), palette: palette)
            }
        } else if !entry.dingPinAvailable && entry.connectionMode == .dingpin && !isConnecting {
            connectionMessage(l10n.t("connection.dingpin_enable_computer"), palette: palette)
        }
        connectionAction(
            source: source, palette: palette, isConnecting: isConnecting,
            canConnect: entry.connectionMode == .tailscale ? !entry.tailscaleAddress.isEmpty : entry.dingPinAvailable
        ) {
            viewModel.connectToDeviceBookEntry(entry)
        }
    }

    private func connectionModePicker(mode: Binding<ConnectionMode>) -> some View {
        Picker(l10n.t("connection.mode"), selection: mode) {
            ForEach(ConnectionMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private func connectionError(source: String) -> String? {
        if viewModel.connectionSource == source, case .error(let message) = viewModel.connectionPhase { return message }
        return nil
    }

    private func connectionMessage(_ message: String, palette: DingPinMobilePalette) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(palette.vermilion)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func connectionAction(
        source: String, palette: DingPinMobilePalette, isConnecting: Bool, canConnect: Bool,
        onConnect: @escaping () -> Void
    ) -> some View {
        if isConnecting && viewModel.connectionSource == source {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.azure)
                Text(l10n.t("btn.connecting"))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button(l10n.t("btn.cancel"), action: viewModel.disconnect)
                    .buttonStyle(.borderless)
            }
            .frame(minHeight: 44)
        } else {
            if let error = connectionError(source: source) {
                connectionMessage(error, palette: palette)
            }
            Button(action: onConnect) {
                Text(l10n.t("btn.connect"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canConnect && !isConnecting ? palette.ctaInk : palette.muted)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .background(
                        canConnect && !isConnecting ? palette.azure : palette.recessed,
                        in: RoundedRectangle(cornerRadius: BrushedReelTokens.plateRadius, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canConnect || isConnecting)
        }
    }

    private func savedDeviceSubtitle(_ entry: DeviceBookEntry) -> String? {
        if entry.connectionMode == .tailscale && !entry.tailscaleAddress.isEmpty {
            return "Tailscale · \(entry.tailscaleAddress)"
        }
        if entry.deviceCode.count == 9 {
            let digits = Array(entry.deviceCode)
            return "\(String(digits[0..<3])) \(String(digits[3..<6])) \(String(digits[6..<9]))"
        }
        let target = entry.displayTarget
        if !target.isEmpty && target != entry.displayAlias {
            return target
        }
        return nil
    }

    private func formattedPeerCode(_ peer: DiscoveredPeerModel) -> String? {
        guard let code = peer.device_code, code.count == 9 else { return nil }
        let digits = Array(code)
        return "\(String(digits[0..<3])) \(String(digits[3..<6])) \(String(digits[6..<9]))"
    }

    private func isPeerInDeviceBook(_ peer: DiscoveredPeerModel, savedDevices: [DeviceBookEntry]) -> Bool {
        savedDevices.contains { entry in
            (!peer.device_id.isEmpty && entry.remoteDeviceId == peer.device_id) ||
                ((peer.device_code?.count ?? 0) == 9 && entry.deviceCode == peer.device_code)
        }
    }
}

private struct DeckCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? BrushedReelTokens.pressScale : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct DeviceDeckCard: View {
    let name: String
    let subtitle: String?
    let status: String
    let online: Bool
    let connecting: Bool
    let canConnect: Bool
    let error: String?
    let favorite: Bool
    let isDark: Bool
    let metal: BrushedReelTokens.Palette
    let onConnect: () -> Void
    let onCancel: () -> Void
    let onOptions: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicType
    private let l10n = L10nStore.shared

    private var deviceSymbol: String {
        let low = name.lowercased()
        let laptop = low.contains("macbook") || low.contains("laptop") || low.contains("notebook") ||
            low.contains("thinkpad") || low.contains("matebook")
        return laptop ? "laptopcomputer" : "desktopcomputer"
    }

    var body: some View {
        Button {
            if connecting {
                onCancel()
            } else if canConnect {
                onConnect()
            }
        } label: {
            cardContent
        }
        .buttonStyle(DeckCardButtonStyle())
        .disabled(!connecting && !canConnect)
        .accessibilityElement(children: .combine)
        .overlay(alignment: .topTrailing) {
            if let onOptions {
                Button(action: onOptions) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(metal.label)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("lobby.device_options"))
                .disabled(!canConnect)
                .padding(.top, 8)
                .padding(.trailing, 8)
            }
        }
    }

    private var cardContent: some View {
        let bottomLayout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: deviceSymbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(online || connecting ? metal.ink : metal.secondary)
                    .frame(width: 42, height: 42)
                    .background(ReelKnob())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(name)
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(online || connecting ? metal.ink : metal.label)
                            .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                        if favorite {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(metal.label)
                                .accessibilityHidden(true)
                        }
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(metal.label.opacity(0.82))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if onOptions != nil {
                    Color.clear
                        .frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                }
            }

            EngravedLine().opacity(0.45)

            bottomLayout {
                HStack(spacing: 7) {
                    if connecting {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(metal.ink)
                        Text(l10n.t("btn.connecting"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(metal.ink)
                            .lineLimit(1)
                    } else if online {
                        ZStack {
                            Circle()
                                .fill(metal.ink.opacity(0.16))
                                .frame(width: 14, height: 14)
                            Circle()
                                .fill(metal.ink)
                                .frame(width: 7, height: 7)
                        }
                        .accessibilityHidden(true)
                        Text(status)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(metal.ink)
                            .lineLimit(1)
                    } else {
                        Circle()
                            .strokeBorder(metal.secondary, lineWidth: 1.3)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(status)
                            .font(.system(size: 12.5))
                            .foregroundStyle(metal.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                machinedConnectKey
            }

            if let error {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(metal.ink)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(metal.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    metal.strip.opacity(isDark ? 0.55 : 0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ReelPlate().opacity(online || connecting ? 1.0 : 0.65)
        }
    }

    private var machinedConnectKey: some View {
        let keyBg: Color = {
            if connecting { return metal.ink.opacity(0.08) }
            if online { return isDark ? metal.ink : metal.strip }
            return metal.ink.opacity(0.07)
        }()
        let keyInk: Color = {
            if connecting { return metal.ink }
            if online { return isDark ? metal.strip : metal.readout }
            return metal.label
        }()

        return HStack(spacing: 4) {
            Text(l10n.t(connecting ? "btn.cancel" : "btn.connect"))
                .font(.system(size: 12.5, weight: .medium))
            if online && !connecting {
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
            }
        }
        .foregroundStyle(keyInk)
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(keyBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            if !online || connecting {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(metal.engraveDark, lineWidth: 1)
            }
        }
    }
}

private struct SavedDeviceOptionsView: View {
    let viewModel: MobileSessionViewModel
    let initialEntry: DeviceBookEntry

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var mode: ConnectionMode
    @State private var address: String
    @State private var confirmRemove = false
    private let l10n = L10nStore.shared

    init(viewModel: MobileSessionViewModel, entry: DeviceBookEntry) {
        self.viewModel = viewModel
        self.initialEntry = entry
        _mode = State(initialValue: entry.connectionMode)
        _address = State(initialValue: entry.tailscaleAddress)
    }

    var body: some View {
        let entry = viewModel.savedDevices.first { $0.id == initialEntry.id } ?? initialEntry
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let cleanAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            Form {
                Text(entry.displayAlias)
                    .font(.headline)
                Section(l10n.t("connection.mode")) {
                    Picker(l10n.t("connection.mode"), selection: $mode) {
                        ForEach(ConnectionMode.allCases) { choice in
                            Text(choice.label).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    if mode == .tailscale {
                        TextField(l10n.t("connection.tailscale_address"), text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !viewModel.tailscaleReady {
                            Text(l10n.t("connection.tailscale_enable_phone"))
                                .font(.caption)
                                .foregroundStyle(palette.vermilion)
                        }
                    } else if !entry.dingPinAvailable {
                        Text(l10n.t("connection.dingpin_enable_computer"))
                            .font(.caption)
                            .foregroundStyle(palette.vermilion)
                    } else if !entry.target.isEmpty {
                        let dingPinEntry = withDingPinMode(entry)
                        Text(dingPinEntry.displayTarget).foregroundStyle(palette.muted)
                    }
                }
                Section {
                    Button(l10n.t(entry.favorite ? "lobby.unfavorite" : "lobby.favorite")) {
                        viewModel.toggleSavedDeviceFavorite(id: entry.id)
                    }
                    Button(l10n.t("btn.delete"), role: .destructive) { confirmRemove = true }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.canvas)
            .navigationTitle(l10n.t("lobby.device_options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.close")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("btn.save")) {
                        viewModel.changeConnectionMode(entry, mode: mode, tailscale: cleanAddress)
                        dismiss()
                    }
                    .disabled(mode == entry.connectionMode && cleanAddress == entry.tailscaleAddress)
                }
            }
            .alert(l10n.t("lobby.remove_confirm"), isPresented: $confirmRemove) {
                Button(l10n.t("btn.delete"), role: .destructive) {
                    viewModel.removeSavedDevice(id: entry.id)
                    dismiss()
                }
                Button(l10n.t("btn.cancel"), role: .cancel) {}
            } message: {
                Text(entry.displayAlias)
            }
        }
    }

    private func withDingPinMode(_ entry: DeviceBookEntry) -> DeviceBookEntry {
        var updated = entry
        updated.connectionMode = .dingpin
        return updated
    }
}

private struct TailnetAddressField: View {
    let address: String
    let palette: DingPinMobilePalette
    let onSave: (String) -> Void
    @State private var input: String

    init(address: String, palette: DingPinMobilePalette, onSave: @escaping (String) -> Void) {
        self.address = address
        self.palette = palette
        self.onSave = onSave
        _input = State(initialValue: address)
    }

    var body: some View {
        let l10n = L10nStore.shared
        HStack(spacing: 8) {
            TextField(l10n.t("connection.tailscale_address"), text: $input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.subheadline)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 11))
            if input != address {
                Button(l10n.t("btn.save")) { onSave(input) }
                    .buttonStyle(.bordered)
            }
        }
    }
}
