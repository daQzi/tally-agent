import Foundation
import Observation
import UIKit

public enum DiagHealthLevel: Equatable, Sendable {
    case good
    case warning
    case critical

    @MainActor
    public var badgeText: String {
        switch self {
        case .good: return L10nStore.shared.t("diag.level_good", default: "Excellent")
        case .warning: return L10nStore.shared.t("diag.level_warn", default: "Suboptimal")
        case .critical: return L10nStore.shared.t("diag.level_crit", default: "Issue Found")
        }
    }
}

public struct DiagCheckItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let categoryTitle: String
    public let level: DiagHealthLevel
    public let headline: String
    public let plainExplanation: String
}

public struct EvaluatedLinkDiagnosis: Sendable, Equatable {
    public let overallLevel: DiagHealthLevel
    public let heroTitle: String
    public let heroSummary: String
    public let punchFailureSummary: String
    public let localEnvBadge: String
    public let remoteEnvBadge: String
    public let activeProxyBadge: String
    public let items: [DiagCheckItem]
}

@MainActor
public enum LinkDiagnosisEvaluator {
    private static func tr(_ key: String, default fallback: String = "") -> String {
        L10nStore.shared.t(key, default: fallback.isEmpty ? key : fallback)
    }

    private static func trf(_ key: String, _ args: CVarArg...) -> String {
        let format = L10nStore.shared.t(key, default: key)
        return String(format: format, locale: L10nStore.shared.effectiveLocale, arguments: args)
    }

    public static func natLabel(_ natCode: String) -> String {
        switch natCode.lowercased() {
        case "cone": return tr("diag.nat_cone", default: "Cone NAT")
        case "multi_exit": return tr("diag.nat_multi_exit", default: "Multiple IPv4 exits")
        case "symmetric": return tr("diag.nat_symmetric", default: "Symmetric NAT4")
        case "udp_blocked": return tr("diag.nat_udp_blocked", default: "No STUN replies")
        default: return tr("diag.nat_unknown", default: "Unknown")
        }
    }

    public static func ipv6StatusNote(localV6: Bool, remoteV6: Bool) -> String {
        if !localV6 && !remoteV6 {
            return tr("diag.v6_note_both_missing")
        } else if !localV6 && remoteV6 {
            return tr("diag.v6_note_local_missing")
        } else if localV6 && !remoteV6 {
            return tr("diag.v6_note_remote_missing")
        } else {
            return tr("diag.v6_yes")
        }
    }

    public static func evaluate(report: LinkDiagReportModel) -> EvaluatedLinkDiagnosis {
        let localV6Str = report.local_has_ipv6 ? tr("diag.v6_yes") : tr("diag.v6_no")
        let remoteV6Str = report.remote_has_ipv6 ? tr("diag.v6_yes") : tr("diag.v6_no")
        let localBadge = trf("diag.env_local_badge", localV6Str, natLabel(report.local_nat_type))
        let remoteBadge = trf("diag.env_remote_badge", remoteV6Str, natLabel(report.remote_nat_type))

        let localProxyStr: String = {
            if report.local_tun_detected && report.local_proxy_detected {
                return "\(report.local_tun_interface) · \(report.local_proxy_detail)"
            } else if report.local_tun_detected {
                return report.local_tun_interface
            } else if report.local_proxy_detected {
                return report.local_proxy_detail
            }
            return ""
        }()
        let remoteProxyStr: String = {
            if report.remote_tun_detected && report.remote_proxy_detected {
                return "\(report.remote_tun_interface) · \(report.remote_proxy_detail)"
            } else if report.remote_tun_detected {
                return report.remote_tun_interface
            } else if report.remote_proxy_detected {
                return report.remote_proxy_detail
            }
            return ""
        }()
        let proxyBadge: String = {
            if !localProxyStr.isEmpty && !remoteProxyStr.isEmpty {
                let localFmt = tr("diag.proxy_side_local", default: "Local %@")
                let remoteFmt = tr("diag.proxy_side_remote", default: "Remote %@")
                return "\(String(format: localFmt, locale: L10nStore.shared.effectiveLocale, localProxyStr)) · \(String(format: remoteFmt, locale: L10nStore.shared.effectiveLocale, remoteProxyStr))"
            } else if !localProxyStr.isEmpty {
                return localProxyStr
            } else if !remoteProxyStr.isEmpty {
                let remoteFmt = tr("diag.proxy_side_remote", default: "Remote %@")
                return String(format: remoteFmt, locale: L10nStore.shared.effectiveLocale, remoteProxyStr)
            }
            return ""
        }()

        let v6Note = ipv6StatusNote(localV6: report.local_has_ipv6, remoteV6: report.remote_has_ipv6)
        let punchInfo: (headline: String, detail: String, level: DiagHealthLevel) = {
            if report.same_lan_subnet_missed {
                return (tr("diag.path_missed_lan_title"), tr("diag.path_missed_lan_desc"), .critical)
            }
            var title = ""
            var desc = ""
            if report.local_tun_detected && report.remote_tun_detected {
                title = tr("diag.path_relay_both_tun_title")
                desc = trf("diag.path_relay_both_tun_desc", report.local_tun_interface, report.remote_tun_interface)
                if !report.local_has_ipv6 || !report.remote_has_ipv6 { desc += " " + v6Note }
            } else if report.local_tun_detected {
                title = tr("diag.path_relay_tun_title")
                desc = trf("diag.path_relay_tun_desc", report.local_tun_interface)
                if !report.local_has_ipv6 || !report.remote_has_ipv6 { desc += " " + v6Note }
            } else if report.remote_tun_detected {
                title = tr("diag.path_relay_remote_tun_title")
                desc = trf("diag.path_relay_remote_tun_desc", report.remote_tun_interface)
                if !report.local_has_ipv6 || !report.remote_has_ipv6 { desc += " " + v6Note }
            } else if report.local_nat_type == "multi_exit" || report.remote_nat_type == "multi_exit" {
                title = natLabel("multi_exit")
                desc = tr("diag.punch_multi_exit_desc")
            } else if report.local_has_ipv6 && report.remote_has_ipv6 {
                title = tr("diag.punch_v6_blocked_title")
                desc = tr("diag.punch_v6_blocked_desc")
            } else if report.local_nat_type == "udp_blocked" || report.remote_nat_type == "udp_blocked" {
                title = tr("diag.punch_udp_blocked_title")
                desc = trf("diag.punch_udp_blocked_desc", v6Note)
            } else if report.local_nat_type == "symmetric" && report.remote_nat_type == "symmetric" {
                title = tr("diag.punch_both_sym_title")
                desc = trf("diag.punch_both_sym_desc", v6Note)
            } else if report.remote_nat_type == "symmetric" {
                title = tr("diag.punch_remote_sym_title")
                desc = trf("diag.punch_remote_sym_desc", v6Note)
            } else if report.local_nat_type == "symmetric" {
                title = tr("diag.punch_local_sym_title")
                desc = trf("diag.punch_local_sym_desc", v6Note)
            } else {
                title = tr("diag.punch_unconfirmed_title")
                desc = trf("diag.punch_unconfirmed_desc", v6Note)
            }
            if !report.local_tun_detected && report.local_proxy_detected {
                desc += " " + trf("diag.proxy_relay_detour_note", report.local_proxy_detail)
            }
            if !report.remote_tun_detected && report.remote_proxy_detected {
                desc += " " + trf("diag.proxy_remote_detour_note", report.remote_proxy_detail)
            }
            return (title, desc, .warning)
        }()

        if !report.ok {
            var hint = tr("diag.fail_hint_general")
            if report.link_mode == "tailscale" {
                if report.error.localizedCaseInsensitiveContains("tailscale unavailable") {
                    hint = tr("connection.tailscale_enable_phone")
                } else if report.error.localizedCaseInsensitiveContains("invalid tailscale address") {
                    hint = tr("connection.tailscale_invalid")
                } else {
                    hint = tr("connection.diag_tailscale_fail")
                }
            } else if report.local_tun_detected {
                hint = trf("diag.fail_hint_tun", report.local_tun_interface)
            } else if report.local_proxy_detected {
                hint = trf("diag.proxy_relay_detour_note", report.local_proxy_detail)
            }
            let summary = report.error.isEmpty ? hint : "\(report.error) — \(hint)"
            return EvaluatedLinkDiagnosis(
                overallLevel: .critical,
                heroTitle: tr("diag.fail_hero_title"),
                heroSummary: summary,
                punchFailureSummary: report.link_mode == "tailscale" ? "" : punchInfo.headline,
                localEnvBadge: localBadge,
                remoteEnvBadge: remoteBadge,
                activeProxyBadge: proxyBadge,
                items: []
            )
        }

        let isRelay = report.link_mode == "wan_relay"
        let isLan = report.link_mode == "lan"
        let isTailscale = report.link_mode == "tailscale"
        let pathItem: DiagCheckItem
        var punchSummary = ""
        if isLan {
            pathItem = DiagCheckItem(
                id: "path",
                categoryTitle: tr("diag.cat_path"),
                level: .good,
                headline: tr("diag.path_lan_title"),
                plainExplanation: tr("diag.path_lan_desc")
            )
        } else if isTailscale {
            pathItem = DiagCheckItem(
                id: "path",
                categoryTitle: tr("diag.cat_path"),
                level: .good,
                headline: tr("link.tailscale"),
                plainExplanation: tr("diag.path_p2p_desc")
            )
        } else if !isRelay {
            let modeTitle = report.is_ipv6 ? tr("diag.path_p2p_v6_title") : tr("diag.path_p2p_v4_title")
            var desc = tr("diag.path_p2p_desc")
            if report.local_tun_detected {
                desc += " " + trf("diag.path_tun_note", report.local_tun_interface)
            }
            if report.remote_tun_detected {
                desc += " " + trf("diag.path_remote_tun_note", report.remote_tun_interface)
            }
            pathItem = DiagCheckItem(
                id: "path",
                categoryTitle: tr("diag.cat_path"),
                level: .good,
                headline: modeTitle,
                plainExplanation: desc
            )
        } else {
            punchSummary = "\(punchInfo.headline) — \(punchInfo.detail)"
            pathItem = DiagCheckItem(
                id: "path",
                categoryTitle: tr("diag.cat_path"),
                level: punchInfo.level,
                headline: punchInfo.headline,
                plainExplanation: punchInfo.detail
            )
        }

        let rttSpread = report.rtt_max_ms > report.rtt_min_ms ? (report.rtt_max_ms - report.rtt_min_ms) : 0
        let isDirectWan = !isLan && !isRelay
        let hasMeasuredBw = report.probe_supported && report.downlink_mbps > 0
        let hasSevereJitterOrLoss: Bool = {
            if isLan {
                return report.loss_percent >= 2.0 || report.jitter_ms > 30 || rttSpread >= 65
            } else if isDirectWan {
                return report.loss_percent >= 2.0 || report.jitter_ms > 35 || rttSpread >= 85
            } else {
                return report.loss_percent >= 2.0 || report.jitter_ms >= 42 || rttSpread >= 95
            }
        }()
        let hasSevereLanRttOrBw = isLan && (
            report.rtt_avg_ms > 45 || (hasMeasuredBw && report.downlink_mbps < 10.0)
        )
        let hasHighLatency: Bool = {
            if isLan {
                return report.rtt_avg_ms > 15 || report.jitter_ms > 10 || report.loss_percent >= 0.5
            } else if isDirectWan {
                return report.rtt_avg_ms > 50 || report.jitter_ms > 20 || report.loss_percent >= 1.0
            } else {
                return report.rtt_avg_ms >= 125
            }
        }()
        let hasLowBandwidth: Bool = {
            guard hasMeasuredBw else { return false }
            if isLan { return report.downlink_mbps < 30.0 }
            if isDirectWan { return report.downlink_mbps < 12.0 }
            return report.downlink_mbps < 2.4
        }()

        let latencyItem: DiagCheckItem
        if isLan && (hasSevereJitterOrLoss || hasSevereLanRttOrBw) {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .critical,
                headline: trf("diag.lan_high_rtt_title", Int(report.rtt_avg_ms), Int(report.jitter_ms)),
                plainExplanation: tr("diag.lan_high_rtt_desc")
            )
        } else if isLan && hasHighLatency {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .warning,
                headline: trf("diag.lan_high_rtt_title", Int(report.rtt_avg_ms), Int(report.jitter_ms)),
                plainExplanation: tr("diag.lan_high_rtt_desc")
            )
        } else if isLan && hasLowBandwidth {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .warning,
                headline: trf("diag.lan_low_bw_title", String(format: "%.1f", report.downlink_mbps)),
                plainExplanation: tr("diag.lan_low_bw_desc")
            )
        } else if isDirectWan && hasSevereJitterOrLoss {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .critical,
                headline: trf("diag.direct_jitter_title", Int(report.rtt_avg_ms), Int(report.rtt_max_ms)),
                plainExplanation: trf("diag.direct_jitter_desc", Int(report.jitter_ms), String(format: "%.1f", report.loss_percent))
            )
        } else if hasSevereJitterOrLoss {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .critical,
                headline: trf("diag.lag_jitter_title", Int(report.rtt_avg_ms), Int(report.rtt_max_ms)),
                plainExplanation: trf("diag.lag_jitter_desc", Int(report.jitter_ms), String(format: "%.1f", report.loss_percent))
            )
        } else if hasHighLatency {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .warning,
                headline: trf("diag.lag_high_rtt_title", Int(report.rtt_avg_ms)),
                plainExplanation: tr("diag.lag_high_rtt_desc")
            )
        } else if hasLowBandwidth {
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .warning,
                headline: trf("diag.lag_low_bw_title", String(format: "%.1f", report.downlink_mbps)),
                plainExplanation: tr("diag.lag_low_bw_desc")
            )
        } else {
            let bwText = report.downlink_mbps > 0 ? String(format: "%.1f Mbps", report.downlink_mbps) : tr("diag.bw_sufficient")
            latencyItem = DiagCheckItem(
                id: "latency",
                categoryTitle: tr("diag.cat_lag"),
                level: .good,
                headline: trf("diag.lag_good_title", Int(report.rtt_avg_ms), bwText),
                plainExplanation: trf("diag.lag_good_desc", Int(report.jitter_ms))
            )
        }

        let mbps = report.downlink_mbps
        let clarityItem: DiagCheckItem
        if isLan && (!hasMeasuredBw || mbps >= 30.0) {
            clarityItem = DiagCheckItem(
                id: "clarity",
                categoryTitle: tr("diag.cat_clarity"),
                level: .good,
                headline: tr("diag.clarity_pred_uhd_title"),
                plainExplanation: tr("diag.clarity_pred_uhd_desc")
            )
        } else if isLan && mbps >= 10.0 {
            clarityItem = DiagCheckItem(
                id: "clarity",
                categoryTitle: tr("diag.cat_clarity"),
                level: .good,
                headline: tr("diag.clarity_pred_hd_title"),
                plainExplanation: tr("diag.clarity_pred_hd_desc")
            )
        } else if !isLan && !isRelay && hasMeasuredBw && mbps >= 12.0 {
            clarityItem = DiagCheckItem(
                id: "clarity",
                categoryTitle: tr("diag.cat_clarity"),
                level: .good,
                headline: tr("diag.clarity_pred_uhd_title"),
                plainExplanation: tr("diag.clarity_pred_uhd_desc")
            )
        } else if !report.probe_supported || mbps >= 3.0 {
            clarityItem = DiagCheckItem(
                id: "clarity",
                categoryTitle: tr("diag.cat_clarity"),
                level: isRelay && report.host_dynamic_res ? .warning : .good,
                headline: isRelay ? tr("diag.clarity_pred_relay_ok_title") : tr("diag.clarity_pred_hd_title"),
                plainExplanation: isRelay ? tr("diag.clarity_pred_relay_ok_desc") : tr("diag.clarity_pred_hd_desc")
            )
        } else {
            clarityItem = DiagCheckItem(
                id: "clarity",
                categoryTitle: tr("diag.cat_clarity"),
                level: .warning,
                headline: trf("diag.clarity_pred_low_title", String(format: "%.1f", mbps)),
                plainExplanation: tr("diag.clarity_pred_low_desc")
            )
        }

        let missingPerm = report.probe_supported && (!report.host_screen_perm_ok || !report.host_input_perm_ok)
        let deviceItem: DiagCheckItem
        if missingPerm {
            deviceItem = DiagCheckItem(
                id: "device",
                categoryTitle: tr("diag.cat_device"),
                level: .critical,
                headline: tr("diag.dev_perm_missing_title"),
                plainExplanation: tr("diag.dev_perm_missing_desc")
            )
        } else if !report.probe_supported {
            deviceItem = DiagCheckItem(
                id: "device",
                categoryTitle: tr("diag.cat_device"),
                level: .good,
                headline: tr("diag.dev_legacy_host_title"),
                plainExplanation: tr("diag.dev_legacy_host_desc")
            )
        } else {
            let fpsCap = report.host_target_fps > 0 ? Int(report.host_target_fps) : 45
            deviceItem = DiagCheckItem(
                id: "device",
                categoryTitle: tr("diag.cat_device"),
                level: .good,
                headline: trf("diag.dev_good_title", fpsCap),
                plainExplanation: tr("diag.dev_good_desc")
            )
        }

        let items = [pathItem, latencyItem, clarityItem, deviceItem]
        let overall: DiagHealthLevel = items.contains { $0.level == .critical }
            ? .critical
            : (items.contains { $0.level == .warning } ? .warning : .good)

        let heroTitle: String
        let heroSummary: String
        if missingPerm {
            heroTitle = tr("diag.hero_perm_title")
            heroSummary = tr("diag.dev_perm_missing_desc")
        } else if report.same_lan_subnet_missed {
            heroTitle = tr("diag.hero_missed_lan_title")
            heroSummary = tr("diag.path_missed_lan_desc")
        } else if isLan && (hasSevereJitterOrLoss || hasSevereLanRttOrBw || hasHighLatency || hasLowBandwidth) {
            heroTitle = tr("diag.hero_lan_warn_title")
            heroSummary = latencyItem.plainExplanation
        } else if hasSevereJitterOrLoss {
            heroTitle = tr("diag.hero_jitter_title")
            heroSummary = latencyItem.plainExplanation
        } else if isRelay {
            heroTitle = tr("diag.hero_relay_title")
            heroSummary = pathItem.plainExplanation
        } else if hasHighLatency {
            heroTitle = tr("diag.hero_high_rtt_title")
            heroSummary = latencyItem.plainExplanation
        } else if hasLowBandwidth {
            heroTitle = trf("diag.lag_low_bw_title", String(format: "%.1f", report.downlink_mbps))
            heroSummary = latencyItem.plainExplanation
        } else {
            heroTitle = tr("diag.hero_excellent_title")
            heroSummary = tr("diag.hero_excellent_desc")
        }

        return EvaluatedLinkDiagnosis(
            overallLevel: overall,
            heroTitle: heroTitle,
            heroSummary: heroSummary,
            punchFailureSummary: punchSummary,
            localEnvBadge: localBadge,
            remoteEnvBadge: remoteBadge,
            activeProxyBadge: proxyBadge,
            items: items
        )
    }

    public static func buildDirectRulesSnippet(
        coordURL: String,
        relayURL: String,
        enablePublicFallback: Bool,
        directDomains: [String] = DingPinTransportBridge.managedNetworkEndpoints.direct_domains,
        stunHosts: [String] = DingPinTransportBridge.managedNetworkEndpoints.stun_hosts
    ) -> String {
        var suffixes: [String] = []
        for raw in directDomains {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !clean.isEmpty && !suffixes.contains(clean) { suffixes.append(clean) }
        }
        if enablePublicFallback && !suffixes.contains("iroh.link") { suffixes.append("iroh.link") }
        var lines = [
            "# Tally Direct Rules (Clash / Mihomo / Surge / Shadowrocket)",
            "- PROCESS-NAME,Tally,DIRECT",
            "- PROCESS-NAME,Tally.exe,DIRECT",
            "- PROCESS-NAME,TallyService.exe,DIRECT",
            "- PROCESS-NAME,DingPin,DIRECT"
        ]
        for s in suffixes {
            lines.append("- DOMAIN-SUFFIX,\(s),DIRECT")
        }
        var seen = Set<String>()
        for item in ([coordURL] + relayURL.components(separatedBy: CharacterSet(charactersIn: ",; \t\n"))) {
            if let host = URL(string: item.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased(),
               !host.isEmpty,
               !suffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") }),
               seen.insert(host).inserted {
                if host.split(separator: ".").count == 4 && host.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) {
                    lines.append("- IP-CIDR,\(host)/32,DIRECT,no-resolve")
                } else {
                    lines.append("- DOMAIN,\(host),DIRECT")
                }
            }
        }
        for stun in stunHosts {
            let clean = stun.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty { lines.append("- DOMAIN,\(clean),DIRECT") }
        }
        return lines.joined(separator: "\n")
    }

    public static func buildRouterAIPrompt(report: LinkDiagReportModel, evaluated: EvaluatedLinkDiagnosis) -> String {
        let localV6 = report.local_has_ipv6 ? tr("diag.v6_yes") : tr("diag.v6_no")
        let remoteV6 = report.remote_has_ipv6 ? tr("diag.v6_yes") : tr("diag.v6_no")
        let localDesc = "\(localV6), \(natLabel(report.local_nat_type))"
        let remoteDesc = "\(remoteV6), \(natLabel(report.remote_nat_type))"
        let reason = evaluated.punchFailureSummary.isEmpty ? evaluated.heroSummary : evaluated.punchFailureSummary
        return trf("diag.router_ai_prompt_tpl", localDesc, report.host_os.isEmpty ? "Desktop" : report.host_os, remoteDesc, reason)
    }

    public static func buildProxyAIPrompt(
        report: LinkDiagReportModel,
        evaluated: EvaluatedLinkDiagnosis,
        coordURL: String,
        relayURL: String,
        enablePublicFallback: Bool,
        directDomains: [String] = DingPinTransportBridge.managedNetworkEndpoints.direct_domains
    ) -> String {
        var domains = directDomains
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
            .map { "*.\($0)" }
        if enablePublicFallback { domains.append("*.iroh.link") }
        for item in [coordURL, relayURL] {
            if let host = URL(string: item.trimmingCharacters(in: .whitespacesAndNewlines))?.host, !host.isEmpty {
                domains.append(host)
            }
        }
        let domainList = domains.isEmpty ? "(configured Tally endpoints)" : domains.joined(separator: ", ")
        let proxyBadge = evaluated.activeProxyBadge.isEmpty ? "iOS VPN / Surge / Shadowrocket" : evaluated.activeProxyBadge
        let onlyRemoteProxy = !report.local_tun_detected && !report.local_proxy_detected && (report.remote_tun_detected || report.remote_proxy_detected)
        let targetOS = onlyRemoteProxy ? (report.host_os.isEmpty ? "Desktop" : report.host_os) : "iOS"
        let tpl = tr("diag.proxy_ai_prompt_tpl", default: "Proxy bypass on %@ (%@): %@ | %@")
        return String(format: tpl, locale: L10nStore.shared.effectiveLocale, targetOS, proxyBadge, "Tally (macOS/Windows/iOS)", domainList)
    }

    public static func buildFullReport(report: LinkDiagReportModel, evaluated: EvaluatedLinkDiagnosis) -> String {
        var lines = [
            "=== Tally \(tr("tab.link_diagnostics")) ===",
            "[\(evaluated.overallLevel.badgeText)] \(evaluated.heroTitle)",
            evaluated.heroSummary,
            "\(evaluated.localEnvBadge) | \(evaluated.remoteEnvBadge)"
        ]
        if !evaluated.activeProxyBadge.isEmpty {
            lines.append("Proxy/TUN: \(evaluated.activeProxyBadge)")
        }
        lines.append("")
        for item in evaluated.items {
            lines.append("• [\(item.categoryTitle)] \(item.headline)")
            lines.append("  \(item.plainExplanation)")
        }
        if report.ok {
            lines.append("")
            var techParts = ["Test: \(report.is_live_session ? "live" : "standalone")", "Mode: \(report.link_mode)", "Proto: \(report.transport_protocol)"]
            if !report.remote_addr.isEmpty {
                techParts.append("Remote: \(report.remote_addr)")
            }
            lines.append(techParts.joined(separator: " | "))
            if !report.path_trace.isEmpty { lines.append("Path: \(report.path_trace)") }
            lines.append(String(format: "RTT min/avg/max: %d/%d/%d ms | Jitter: %d ms | Loss: %.1f%% | Downlink: %.1f Mbps",
                                report.rtt_min_ms, report.rtt_avg_ms, report.rtt_max_ms, report.jitter_ms, report.loss_percent, report.downlink_mbps))
        }
        return lines.joined(separator: "\n")
    }
}

@MainActor
@Observable
public final class LinkDiagnosticsStore {
    public var isRunning: Bool = false
    public var progressText: String = ""
    public var report: LinkDiagReportModel?
    public var evaluated: EvaluatedLinkDiagnosis?
    public var copiedBadge: String?

    private var copiedResetTask: Task<Void, Never>?

    public init() {}

    public func beginRun() {
        isRunning = true
        progressText = L10nStore.shared.t("diag.stage_handshake")
    }

    public func handleProgress(_ rawStep: String) {
        switch rawStep.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "handshake", "stage_handshake": progressText = L10nStore.shared.t("diag.stage_handshake")
        case "path", "stage_path": progressText = L10nStore.shared.t("diag.stage_path")
        case "latency", "stage_latency": progressText = L10nStore.shared.t("diag.stage_latency")
        case "bandwidth", "stage_bandwidth": progressText = L10nStore.shared.t("diag.stage_bandwidth")
        case "summary", "stage_summary": progressText = L10nStore.shared.t("diag.stage_summary")
        default: progressText = rawStep
        }
    }

    public func handleResultJSON(_ json: String) {
        isRunning = false
        progressText = ""
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LinkDiagReportModel.self, from: data)
        else { return }
        report = decoded
        evaluated = LinkDiagnosisEvaluator.evaluate(report: decoded)
    }

    public func failEarly() {
        isRunning = false
        progressText = ""
    }

    public func copy(_ text: String) {
        UIPasteboard.general.string = text
        copiedBadge = L10nStore.shared.t("diag.copied_btn")
        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            self?.copiedBadge = nil
        }
    }
}
