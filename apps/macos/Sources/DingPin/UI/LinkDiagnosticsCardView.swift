import TallySharedUI
import DingPinCore
import SwiftUI

public struct LinkDiagnosticsCardView: View {
    @Bindable var companion: CompanionController
    @Bindable var diagnostics: LinkDiagnosticsCoordinator
    let palette: PrismPalette

    @State private var targetInput: String = ""
    @State private var pinInput: String = ""
    @State private var showTargetProbe: Bool = false
    @State private var showTechMetrics: Bool = false
    @State private var showGuides: Bool = false

    public init(
        companion: CompanionController,
        diagnostics: LinkDiagnosticsCoordinator,
        palette: PrismPalette
    ) {
        self.companion = companion
        self.diagnostics = diagnostics
        self.palette = palette
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if companion.openuuClientConnected {
                liveSessionControls
            }

            if showTargetProbe || !companion.openuuClientConnected {
                targetProbeControls
            }

            if diagnostics.isRunning {
                runningProgressView
            }

            if let err = diagnostics.errorMessage, !err.isEmpty, diagnostics.latestEvaluation == nil {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let report = diagnostics.latestReport, let eval = diagnostics.latestEvaluation {
                resultSummarySection(report: report, eval: eval)
            }
        }
        .padding(14)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 0.5)
        )
        .onChange(of: diagnostics.latestEvaluation?.showGuidesExpandedByDefault) { _, shouldExpand in
            if let shouldExpand {
                showGuides = shouldExpand
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(L10n.tr("tab.link_diagnostics", default: "Link Diagnostics"))
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if companion.openuuClientConnected {
                Text(L10n.tr("diag.live_session_tag", default: "Connected · Live Check"))
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.14), in: Capsule())
                    .foregroundStyle(.green)
            }
            if companion.openuuClientConnected {
                Button(showTargetProbe ? L10n.tr("btn.close", default: "收起目标探测") : L10n.tr("diag.select_device_header", default: "探测其他主机")) {
                    showTargetProbe.toggle()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
    }

    private var liveSessionControls: some View {
        HStack(spacing: 10) {
            Text(L10n.tr("diag.mode_live_desc", default: "Tests your active phone link without interrupting video or control."))
                .font(.system(size: 11.5))
                .foregroundStyle(palette.homeMuted)
            Spacer()
            if diagnostics.isRunning {
                Button(L10n.tr("btn.cancel", default: "Cancel")) {
                    companion.cancelLinkDiagnosis()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            } else {
                Button(
                    diagnostics.latestReport == nil
                        ? L10n.tr("diag.start_btn", default: "Start Check")
                        : L10n.tr("diag.retest_btn", default: "Run Again")
                ) {
                    companion.runActiveLinkDiagnosis()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var targetProbeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("diag.mode_probe_desc", default: "Runs a ~4-second encrypted speed & jitter check against another Tally host without disrupting active sessions."))
                .font(.system(size: 11))
                .foregroundStyle(palette.homeMuted)
            VStack(alignment: .leading, spacing: 6) {
                TextField(L10n.tr("settings.remote.device_code", default: "9-digit code or IP:Port"), text: $targetInput)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    SecureField(L10n.tr("diag.pw_placeholder", default: "Access PIN"), text: $pinInput)
                        .textFieldStyle(.roundedBorder)
                    if diagnostics.isRunning {
                        Button(L10n.tr("btn.cancel", default: "Cancel")) {
                            companion.cancelLinkDiagnosis()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    } else {
                        Button(L10n.tr("diag.start_btn", default: "Start Check")) {
                            companion.runTargetLinkDiagnosis(target: targetInput, pin: pinInput)
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .disabled(targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private var runningProgressView: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(diagnostics.progressMessage.isEmpty
                ? L10n.tr("diag.running_hint", default: "Exchanging encrypted probe packets (~3–5 seconds)…")
                : diagnostics.progressMessage)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.homeMuted)
        }
        .padding(.vertical, 4)
    }

    private func resultSummarySection(report: LinkDiagReportModel, eval: EvaluatedLinkDiagnosis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Hero Banner
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: iconName(for: eval.overallLevel))
                        .foregroundStyle(color(for: eval.overallLevel))
                    Text(eval.heroTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(eval.overallLevel.badgeText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(color(for: eval.overallLevel).opacity(0.16), in: Capsule())
                        .foregroundStyle(color(for: eval.overallLevel))
                }
                Text(eval.heroSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.homeMuted)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    badgePill(eval.localEnvBadge, tint: .blue)
                    badgePill(eval.remoteEnvBadge, tint: .purple)
                    if !eval.activeProxyBadge.isEmpty {
                        let pillText = ((report.local_tun_detected || report.local_proxy_detected) && !report.remote_tun_detected && !report.remote_proxy_detected)
                            ? String(format: L10n.tr("diag.proxy_detected_badge", default: "Proxy/TUN: %@"), eval.activeProxyBadge)
                            : eval.activeProxyBadge
                        badgePill(pillText, tint: .orange)
                    }
                }
            }
            .padding(10)
            .background(color(for: eval.overallLevel).opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            // Four Plain-Language Check Items
            ForEach(eval.items) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: iconName(for: item.level))
                        .font(.system(size: 12))
                        .foregroundStyle(color(for: item.level))
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.categoryTitle)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.homeMuted)
                            Text(item.headline)
                                .font(.system(size: 12, weight: .medium))
                        }
                        Text(item.plainExplanation)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.homeMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // Copyable Report + Guides Disclosure
            if report.ok {
                DisclosureGroup(
                    L10n.tr("diag.tech_toggle", default: "Technical Network & Codec Metrics"),
                    isExpanded: $showTechMetrics
                ) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text([L10n.tr("diag.tech_protocol", default: "Protocol & Peer:"),
                              report.link_mode, report.transport_protocol,
                              report.link_mode == "wan_relay" ? "" : report.remote_addr]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        Text("\(L10n.tr("diag.tech_rtt_detail", default: "RTT Min/Avg/Max:")) \(report.rtt_min_ms)/\(report.rtt_avg_ms)/\(report.rtt_max_ms) ms · Jitter \(report.jitter_ms) ms")
                        Text(String(format: "%@ %.1f Mbps · Loss %.1f%%", L10n.tr("diag.tech_bw_loss", default: "Downlink & Loss:"), report.downlink_mbps, report.loss_percent))
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.homeMuted)
                    .padding(.top, 4)
                }
                .font(.system(size: 11.5, weight: .medium))
            }

            DisclosureGroup(
                L10n.tr("diag.guide_section_title", default: "Direct P2P Router Setup & Proxy Bypass Guide"),
                isExpanded: $showGuides
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("diag.proxy_card_desc", default: "Keep Tally host/client traffic & STUN ports DIRECT in Clash, Mihomo, Surge, Sing-box, or v2rayN."))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Button(L10n.tr("diag.btn_copy_proxy_rules", default: "Copy Direct Rules")) {
                                companion.copyDiagDirectRules()
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)

                            Button(L10n.tr("diag.btn_copy_proxy_ai", default: "Copy Proxy AI Prompt")) {
                                companion.copyDiagProxyAIPrompt()
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                        Button(L10n.tr("diag.btn_copy_router_ai", default: "Copy Router AI Prompt")) {
                            companion.copyDiagRouterAIPrompt()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.top, 6)
            }
            .font(.system(size: 11.5, weight: .medium))

            HStack {
                if let copied = diagnostics.copiedBadgeText {
                    Text(copied)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("复制排障给 AI") {
                    companion.copyDiagAITroubleshootPrompt(
                        scenario: "链路诊断（\(report.link_mode) · RTT \(report.rtt_avg_ms)ms）",
                        error: eval.heroSummary
                    )
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Button(L10n.tr("diag.copy_report_btn", default: "Copy Report")) {
                    companion.copyDiagFullReport()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint)
            .lineLimit(1)
    }

    private func iconName(for level: DiagHealthLevel) -> String {
        switch level {
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        }
    }

    private func color(for level: DiagHealthLevel) -> Color {
        switch level {
        case .good: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
