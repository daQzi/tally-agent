import SwiftUI

public struct LinkDiagnosticsSheetView: View {
    public let store: LinkDiagnosticsStore
    public let coordURL: String
    public let relayURL: String
    public let enablePublicFallback: Bool
    public let hasActiveConnection: Bool
    public let defaultTarget: String
    public let defaultPin: String
    private let defaultMode: ConnectionMode
    @State private var mode: ConnectionMode
    public let onRunLive: () -> Void
    public let onRunTarget: (_ target: String, _ pin: String, _ mode: ConnectionMode) -> Void
    public let onCancel: () -> Void
    public let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var targetInput: String = ""
    @State private var pinInput: String = ""
    private let l10n = L10nStore.shared

    public init(
        store: LinkDiagnosticsStore,
        coordURL: String,
        relayURL: String,
        enablePublicFallback: Bool,
        hasActiveConnection: Bool,
        defaultTarget: String,
        defaultPin: String,
        defaultMode: ConnectionMode = .dingpin,
        onRunLive: @escaping () -> Void,
        onRunTarget: @escaping (_ target: String, _ pin: String, _ mode: ConnectionMode) -> Void,
        onCancel: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.coordURL = coordURL
        self.relayURL = relayURL
        self.enablePublicFallback = enablePublicFallback
        self.hasActiveConnection = hasActiveConnection
        self.defaultTarget = defaultTarget
        self.defaultPin = defaultPin
        self.defaultMode = defaultMode
        self._mode = State(initialValue: defaultMode)
        self.onRunLive = onRunLive
        self.onRunTarget = onRunTarget
        self.onCancel = onCancel
        self.onDismiss = onDismiss
        self._targetInput = State(initialValue: defaultTarget)
        self._pinInput = State(initialValue: defaultPin)
    }

    private func levelColor(_ level: DiagHealthLevel) -> Color {
        switch level {
        case .good: return Color(hex: 0x28CD41)
        case .warning: return Color(hex: 0xFF9F0A)
        case .critical: return Color(hex: 0xFF453A)
        }
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(l10n.t(!hasActiveConnection && mode == .tailscale ? "connection.diag_tailscale" : "diag.mode_probe_desc"))
                        .font(.caption)
                        .foregroundStyle(palette.muted)

                    if hasActiveConnection {
                        HStack(spacing: 10) {
                            Button(store.report == nil ? l10n.t("diag.live_session_tag") : l10n.t("diag.retest_btn")) {
                                onRunLive()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.azure)
                            .disabled(store.isRunning)

                            if store.isRunning {
                                Button(l10n.t("btn.cancel"), action: onCancel)
                                    .buttonStyle(.bordered)
                            }
                        }
                    } else {
                        VStack(spacing: 8) {
                            Picker(l10n.t("connection.mode"), selection: $mode) {
                                ForEach(ConnectionMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(store.isRunning)
                            .onChange(of: mode) { _, newMode in targetInput = newMode == defaultMode ? defaultTarget : "" }
                            TextField(l10n.t(mode == .tailscale ? "connection.tailscale_address" : "pair.target_label"), text: $targetInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            TextField(l10n.t("diag.pw_placeholder"), text: $pinInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            HStack(spacing: 10) {
                                Button(l10n.t("diag.start_btn")) {
                                    onRunTarget(
                                        targetInput.trimmingCharacters(in: .whitespacesAndNewlines),
                                        pinInput.trimmingCharacters(in: .whitespacesAndNewlines),
                                        mode
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.azure)
                                .disabled(store.isRunning || targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                if store.isRunning {
                                    Button(l10n.t("btn.cancel"), action: onCancel)
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                    }

                    if store.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(store.progressText.isEmpty ? l10n.t("diag.running_hint") : store.progressText)
                                .font(.caption)
                                .foregroundStyle(palette.azure)
                        }
                    }

                    if let report = store.report, let eval = store.evaluated {
                        let tint = levelColor(eval.overallLevel)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("[\(eval.overallLevel.badgeText)] \(eval.heroTitle)")
                                .font(.subheadline.bold())
                                .foregroundStyle(palette.ink)
                            Text(eval.heroSummary)
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                            Text("\(eval.localEnvBadge)  ·  \(eval.remoteEnvBadge)")
                                .font(.caption2)
                                .foregroundStyle(palette.azure)
                            if !eval.activeProxyBadge.isEmpty {
                                let badgeText = ((report.local_tun_detected || report.local_proxy_detected) && !report.remote_tun_detected && !report.remote_proxy_detected)
                                    ? String(format: l10n.t("diag.proxy_detected_badge"), eval.activeProxyBadge)
                                    : "Proxy/TUN: \(eval.activeProxyBadge)"
                                Text(badgeText)
                                    .font(.caption2)
                                    .foregroundStyle(palette.amber)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 1))

                        ForEach(eval.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(item.categoryTitle) · \(item.headline)")
                                    .font(.caption.bold())
                                    .foregroundStyle(levelColor(item.level))
                                Text(item.plainExplanation)
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 0.75))
                        }

                        if report.ok {
                            Text(String(
                                format: "%@ · %@ · RTT %d/%d/%d ms · Jitter %d ms · %.1f Mbps",
                                report.link_mode,
                                report.transport_protocol,
                                report.rtt_min_ms,
                                report.rtt_avg_ms,
                                report.rtt_max_ms,
                                report.jitter_ms,
                                report.downlink_mbps
                            ))
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.muted)
                        }

                        if report.link_mode != "tailscale" {
                            HStack(spacing: 8) {
                                Button(l10n.t("diag.btn_copy_proxy_rules")) {
                                    store.copy(LinkDiagnosisEvaluator.buildDirectRulesSnippet(
                                        coordURL: coordURL,
                                        relayURL: relayURL,
                                        enablePublicFallback: enablePublicFallback
                                    ))
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)

                                Button(l10n.t("diag.btn_copy_router_ai")) {
                                    store.copy(LinkDiagnosisEvaluator.buildRouterAIPrompt(report: report, evaluated: eval))
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)
                            }

                        }
                        HStack(spacing: 8) {
                            if report.link_mode != "tailscale" {
                                Button(l10n.t("diag.btn_copy_proxy_ai")) {
                                    store.copy(LinkDiagnosisEvaluator.buildProxyAIPrompt(
                                        report: report,
                                        evaluated: eval,
                                        coordURL: coordURL,
                                        relayURL: relayURL,
                                        enablePublicFallback: enablePublicFallback
                                    ))
                                }
                                .buttonStyle(.bordered)
                                .font(.caption)

                            }
                            Button(l10n.t("diag.copy_report_btn")) {
                                store.copy(LinkDiagnosisEvaluator.buildFullReport(report: report, evaluated: eval))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.azure)
                            .font(.caption)
                        }

                        if let copied = store.copiedBadge {
                            Text(copied)
                                .font(.caption2.bold())
                                .foregroundStyle(palette.emerald)
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.canvas)
            .navigationTitle(l10n.t("tab.link_diagnostics"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("btn.close"), action: onDismiss)
                }
            }
        }
    }
}
