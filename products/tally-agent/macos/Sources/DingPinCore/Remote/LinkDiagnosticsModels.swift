import Foundation

public struct LinkDiagReportModel: Codable, Sendable, Equatable {
    public var ok: Bool
    public var error: String
    public var is_live_session: Bool
    public var path_trace: String
    public var host_name: String
    public var host_os: String
    public var link_mode: String
    public var transport_protocol: String
    public var remote_addr: String
    public var is_ipv6: Bool
    public var local_has_ipv6: Bool
    public var local_tun_detected: Bool
    public var local_tun_interface: String
    public var local_proxy_detected: Bool
    public var local_proxy_detail: String
    public var local_nat_type: String
    public var remote_nat_type: String
    public var remote_has_ipv6: Bool
    public var remote_has_public_ipv4: Bool
    public var remote_tun_detected: Bool
    public var remote_tun_interface: String
    public var remote_proxy_detected: Bool
    public var remote_proxy_detail: String
    public var same_lan_subnet_missed: Bool
    public var candidate_paths_count: UInt32
    public var rtt_min_ms: UInt32
    public var rtt_avg_ms: UInt32
    public var rtt_max_ms: UInt32
    public var jitter_ms: UInt32
    public var loss_percent: Double
    public var handshake_ms: UInt32
    public var downlink_mbps: Double
    public var probe_supported: Bool
    public var host_target_fps: UInt32
    public var host_dynamic_res: Bool
    public var host_screen_perm_ok: Bool
    public var host_input_perm_ok: Bool
    public var host_active_streams: UInt32

    public init(
        ok: Bool = false,
        error: String = "",
        is_live_session: Bool = false,
        path_trace: String = "",
        host_name: String = "",
        host_os: String = "",
        link_mode: String = "",
        transport_protocol: String = "",
        remote_addr: String = "",
        is_ipv6: Bool = false,
        local_has_ipv6: Bool = false,
        local_tun_detected: Bool = false,
        local_tun_interface: String = "",
        local_proxy_detected: Bool = false,
        local_proxy_detail: String = "",
        local_nat_type: String = "unknown",
        remote_nat_type: String = "unknown",
        remote_has_ipv6: Bool = false,
        remote_has_public_ipv4: Bool = false,
        remote_tun_detected: Bool = false,
        remote_tun_interface: String = "",
        remote_proxy_detected: Bool = false,
        remote_proxy_detail: String = "",
        same_lan_subnet_missed: Bool = false,
        candidate_paths_count: UInt32 = 0,
        rtt_min_ms: UInt32 = 0,
        rtt_avg_ms: UInt32 = 0,
        rtt_max_ms: UInt32 = 0,
        jitter_ms: UInt32 = 0,
        loss_percent: Double = 0,
        handshake_ms: UInt32 = 0,
        downlink_mbps: Double = 0,
        probe_supported: Bool = true,
        host_target_fps: UInt32 = 45,
        host_dynamic_res: Bool = true,
        host_screen_perm_ok: Bool = true,
        host_input_perm_ok: Bool = true,
        host_active_streams: UInt32 = 0
    ) {
        self.ok = ok
        self.error = error
        self.is_live_session = is_live_session
        self.path_trace = path_trace
        self.host_name = host_name
        self.host_os = host_os
        self.link_mode = link_mode
        self.transport_protocol = transport_protocol
        self.remote_addr = remote_addr
        self.is_ipv6 = is_ipv6
        self.local_has_ipv6 = local_has_ipv6
        self.local_tun_detected = local_tun_detected
        self.local_tun_interface = local_tun_interface
        self.local_proxy_detected = local_proxy_detected
        self.local_proxy_detail = local_proxy_detail
        self.local_nat_type = local_nat_type
        self.remote_nat_type = remote_nat_type
        self.remote_has_ipv6 = remote_has_ipv6
        self.remote_has_public_ipv4 = remote_has_public_ipv4
        self.remote_tun_detected = remote_tun_detected
        self.remote_tun_interface = remote_tun_interface
        self.remote_proxy_detected = remote_proxy_detected
        self.remote_proxy_detail = remote_proxy_detail
        self.same_lan_subnet_missed = same_lan_subnet_missed
        self.candidate_paths_count = candidate_paths_count
        self.rtt_min_ms = rtt_min_ms
        self.rtt_avg_ms = rtt_avg_ms
        self.rtt_max_ms = rtt_max_ms
        self.jitter_ms = jitter_ms
        self.loss_percent = loss_percent
        self.handshake_ms = handshake_ms
        self.downlink_mbps = downlink_mbps
        self.probe_supported = probe_supported
        self.host_target_fps = host_target_fps
        self.host_dynamic_res = host_dynamic_res
        self.host_screen_perm_ok = host_screen_perm_ok
        self.host_input_perm_ok = host_input_perm_ok
        self.host_active_streams = host_active_streams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
        is_live_session = try c.decodeIfPresent(Bool.self, forKey: .is_live_session) ?? false
        path_trace = try c.decodeIfPresent(String.self, forKey: .path_trace) ?? ""
        host_name = try c.decodeIfPresent(String.self, forKey: .host_name) ?? ""
        host_os = try c.decodeIfPresent(String.self, forKey: .host_os) ?? ""
        link_mode = try c.decodeIfPresent(String.self, forKey: .link_mode) ?? ""
        transport_protocol = try c.decodeIfPresent(String.self, forKey: .transport_protocol) ?? ""
        remote_addr = try c.decodeIfPresent(String.self, forKey: .remote_addr) ?? ""
        is_ipv6 = try c.decodeIfPresent(Bool.self, forKey: .is_ipv6) ?? false
        local_has_ipv6 = try c.decodeIfPresent(Bool.self, forKey: .local_has_ipv6) ?? false
        local_tun_detected = try c.decodeIfPresent(Bool.self, forKey: .local_tun_detected) ?? false
        local_tun_interface = try c.decodeIfPresent(String.self, forKey: .local_tun_interface) ?? ""
        local_proxy_detected = try c.decodeIfPresent(Bool.self, forKey: .local_proxy_detected) ?? false
        local_proxy_detail = try c.decodeIfPresent(String.self, forKey: .local_proxy_detail) ?? ""
        local_nat_type = try c.decodeIfPresent(String.self, forKey: .local_nat_type) ?? "unknown"
        remote_nat_type = try c.decodeIfPresent(String.self, forKey: .remote_nat_type) ?? "unknown"
        remote_has_ipv6 = try c.decodeIfPresent(Bool.self, forKey: .remote_has_ipv6) ?? false
        remote_has_public_ipv4 = try c.decodeIfPresent(Bool.self, forKey: .remote_has_public_ipv4) ?? false
        remote_tun_detected = try c.decodeIfPresent(Bool.self, forKey: .remote_tun_detected) ?? false
        remote_tun_interface = try c.decodeIfPresent(String.self, forKey: .remote_tun_interface) ?? ""
        remote_proxy_detected = try c.decodeIfPresent(Bool.self, forKey: .remote_proxy_detected) ?? false
        remote_proxy_detail = try c.decodeIfPresent(String.self, forKey: .remote_proxy_detail) ?? ""
        same_lan_subnet_missed = try c.decodeIfPresent(Bool.self, forKey: .same_lan_subnet_missed) ?? false
        candidate_paths_count = try c.decodeIfPresent(UInt32.self, forKey: .candidate_paths_count) ?? 0
        rtt_min_ms = try c.decodeIfPresent(UInt32.self, forKey: .rtt_min_ms) ?? 0
        rtt_avg_ms = try c.decodeIfPresent(UInt32.self, forKey: .rtt_avg_ms) ?? 0
        rtt_max_ms = try c.decodeIfPresent(UInt32.self, forKey: .rtt_max_ms) ?? 0
        jitter_ms = try c.decodeIfPresent(UInt32.self, forKey: .jitter_ms) ?? 0
        loss_percent = try c.decodeIfPresent(Double.self, forKey: .loss_percent) ?? 0
        handshake_ms = try c.decodeIfPresent(UInt32.self, forKey: .handshake_ms) ?? 0
        downlink_mbps = try c.decodeIfPresent(Double.self, forKey: .downlink_mbps) ?? 0
        probe_supported = try c.decodeIfPresent(Bool.self, forKey: .probe_supported) ?? true
        host_target_fps = try c.decodeIfPresent(UInt32.self, forKey: .host_target_fps) ?? 45
        host_dynamic_res = try c.decodeIfPresent(Bool.self, forKey: .host_dynamic_res) ?? true
        host_screen_perm_ok = try c.decodeIfPresent(Bool.self, forKey: .host_screen_perm_ok) ?? true
        host_input_perm_ok = try c.decodeIfPresent(Bool.self, forKey: .host_input_perm_ok) ?? true
        host_active_streams = try c.decodeIfPresent(UInt32.self, forKey: .host_active_streams) ?? 0
    }
}

public struct VideoStreamDiagnosticsSnapshot: Sendable, Equatable {
    public let logicalWidth: Int
    public let encodedWidth: Int
    public let encodedHeight: Int
    public let scaleRatio: Double
    public let codecName: String
    public let avgDecodeMs: Double
    public let maxGapMs: UInt32
    public let updatedAt: CFAbsoluteTime

    public init(
        logicalWidth: Int,
        encodedWidth: Int,
        encodedHeight: Int,
        scaleRatio: Double,
        codecName: String,
        avgDecodeMs: Double,
        maxGapMs: UInt32,
        updatedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) {
        self.logicalWidth = logicalWidth
        self.encodedWidth = encodedWidth
        self.encodedHeight = encodedHeight
        self.scaleRatio = scaleRatio
        self.codecName = codecName
        self.avgDecodeMs = avgDecodeMs
        self.maxGapMs = maxGapMs
        self.updatedAt = updatedAt
    }
}

public enum DiagHealthLevel: Equatable, Sendable {
    case good
    case warning
    case critical

    public var badgeText: String {
        switch self {
        case .good: return L10n.tr("diag.level_good", default: "Excellent")
        case .warning: return L10n.tr("diag.level_warn", default: "Suboptimal")
        case .critical: return L10n.tr("diag.level_crit", default: "Issue Found")
        }
    }
}

public struct DiagCheckItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let icon: String
    public let categoryTitle: String
    public let level: DiagHealthLevel
    public let headline: String
    public let plainExplanation: String

    public init(
        id: String,
        icon: String,
        categoryTitle: String,
        level: DiagHealthLevel,
        headline: String,
        plainExplanation: String
    ) {
        self.id = id
        self.icon = icon
        self.categoryTitle = categoryTitle
        self.level = level
        self.headline = headline
        self.plainExplanation = plainExplanation
    }
}

public struct EvaluatedLinkDiagnosis: Sendable, Equatable {
    public let overallLevel: DiagHealthLevel
    public let heroTitle: String
    public let heroSummary: String
    public let punchFailureSummary: String
    public let localEnvBadge: String
    public let remoteEnvBadge: String
    public let activeProxyBadge: String
    public let showGuidesExpandedByDefault: Bool
    public let recommendSmoothPreset: Bool
    public let recommendHighClarityPreset: Bool
    public let items: [DiagCheckItem]
}

public enum LinkDiagnosisEvaluator {
    private static func tr(_ key: String, default fallback: String = "") -> String {
        L10n.tr(key, default: fallback.isEmpty ? key : fallback)
    }

    private static func trf(_ key: String, _ args: CVarArg...) -> String {
        let format = L10n.tr(key, default: key)
        return String(format: format, locale: Locale.current, arguments: args)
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

    public static func diagnoseHolePunchFailure(
        report: LinkDiagReportModel
    ) -> (headline: String, detail: String, level: DiagHealthLevel) {
        if report.same_lan_subnet_missed {
            return (
                tr("diag.path_missed_lan_title"),
                tr("diag.path_missed_lan_desc"),
                .critical
            )
        }

        let v6Note = ipv6StatusNote(localV6: report.local_has_ipv6, remoteV6: report.remote_has_ipv6)
        var headline: String
        var detail: String

        if report.local_tun_detected && report.remote_tun_detected {
            headline = tr("diag.path_relay_both_tun_title")
            detail = trf("diag.path_relay_both_tun_desc", report.local_tun_interface, report.remote_tun_interface)
            if !report.local_has_ipv6 || !report.remote_has_ipv6 {
                detail += " " + v6Note
            }
        } else if report.local_tun_detected {
            headline = tr("diag.path_relay_tun_title")
            detail = trf("diag.path_relay_tun_desc", report.local_tun_interface)
            if !report.local_has_ipv6 || !report.remote_has_ipv6 {
                detail += " " + v6Note
            }
        } else if report.remote_tun_detected {
            headline = tr("diag.path_relay_remote_tun_title")
            detail = trf("diag.path_relay_remote_tun_desc", report.remote_tun_interface)
            if !report.local_has_ipv6 || !report.remote_has_ipv6 {
                detail += " " + v6Note
            }
        } else if report.local_nat_type == "multi_exit" || report.remote_nat_type == "multi_exit" {
            headline = natLabel("multi_exit")
            detail = tr("diag.punch_multi_exit_desc")
        } else if report.local_has_ipv6 && report.remote_has_ipv6 {
            headline = tr("diag.punch_v6_blocked_title")
            detail = tr("diag.punch_v6_blocked_desc")
        } else if report.local_nat_type == "udp_blocked" || report.remote_nat_type == "udp_blocked" {
            headline = tr("diag.punch_udp_blocked_title")
            detail = trf("diag.punch_udp_blocked_desc", v6Note)
        } else if report.local_nat_type == "symmetric" && report.remote_nat_type == "symmetric" {
            headline = tr("diag.punch_both_sym_title")
            detail = trf("diag.punch_both_sym_desc", v6Note)
        } else if report.remote_nat_type == "symmetric" {
            headline = tr("diag.punch_remote_sym_title")
            detail = trf("diag.punch_remote_sym_desc", v6Note)
        } else if report.local_nat_type == "symmetric" {
            headline = tr("diag.punch_local_sym_title")
            detail = trf("diag.punch_local_sym_desc", v6Note)
        } else {
            headline = tr("diag.punch_unconfirmed_title")
            detail = trf("diag.punch_unconfirmed_desc", v6Note)
        }

        if !report.local_tun_detected && report.local_proxy_detected {
            detail += " " + trf("diag.proxy_relay_detour_note", report.local_proxy_detail)
        }
        if !report.remote_tun_detected && report.remote_proxy_detected {
            detail += " " + trf("diag.proxy_remote_detour_note", report.remote_proxy_detail)
        }
        return (headline, detail, .warning)
    }

    public static func evaluate(
        report: LinkDiagReportModel,
        liveTelemetry: VideoStreamDiagnosticsSnapshot? = nil
    ) -> EvaluatedLinkDiagnosis {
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
            } else {
                return ""
            }
        }()
        let remoteProxyStr: String = {
            if report.remote_tun_detected && report.remote_proxy_detected {
                return "\(report.remote_tun_interface) · \(report.remote_proxy_detail)"
            } else if report.remote_tun_detected {
                return report.remote_tun_interface
            } else if report.remote_proxy_detected {
                return report.remote_proxy_detail
            } else {
                return ""
            }
        }()
        let proxyBadge: String = {
            if !localProxyStr.isEmpty && !remoteProxyStr.isEmpty {
                return "\(L10n.format("diag.proxy_side_local", default: "Local %@", localProxyStr)) · \(L10n.format("diag.proxy_side_remote", default: "Remote %@", remoteProxyStr))"
            } else if !localProxyStr.isEmpty {
                return localProxyStr
            } else if !remoteProxyStr.isEmpty {
                return L10n.format("diag.proxy_side_remote", default: "Remote %@", remoteProxyStr)
            } else {
                return ""
            }
        }()

        if !report.ok {
            var extraHint = tr("diag.fail_hint_general")
            if report.local_tun_detected {
                extraHint = trf("diag.fail_hint_tun", report.local_tun_interface)
            } else if report.local_proxy_detected {
                extraHint = trf("diag.proxy_relay_detour_note", report.local_proxy_detail)
            }
            let punch = diagnoseHolePunchFailure(report: report)
            let errSummary = report.error.isEmpty ? extraHint : "\(report.error) — \(extraHint)"
            return EvaluatedLinkDiagnosis(
                overallLevel: .critical,
                heroTitle: tr("diag.fail_hero_title"),
                heroSummary: errSummary,
                punchFailureSummary: punch.headline,
                localEnvBadge: localBadge,
                remoteEnvBadge: remoteBadge,
                activeProxyBadge: proxyBadge,
                showGuidesExpandedByDefault: true,
                recommendSmoothPreset: false,
                recommendHighClarityPreset: false,
                items: []
            )
        }

        // 1. Path & Routing Check
        let pathItem: DiagCheckItem
        let isRelay = report.link_mode == "wan_relay"
        let isLan = report.link_mode == "lan"
        var punchSummary = ""
        if isLan {
            pathItem = DiagCheckItem(
                id: "path",
                icon: "point.3.connected.trianglepath.dotted",
                categoryTitle: tr("diag.cat_path"),
                level: .good,
                headline: tr("diag.path_lan_title"),
                plainExplanation: tr("diag.path_lan_desc")
            )
        } else if !isRelay {
            let modeTitle = report.is_ipv6
                ? tr("diag.path_p2p_v6_title")
                : tr("diag.path_p2p_v4_title")
            var desc = tr("diag.path_p2p_desc")
            if report.local_tun_detected {
                desc += " " + trf("diag.path_tun_note", report.local_tun_interface)
            }
            if report.remote_tun_detected {
                desc += " " + trf("diag.path_remote_tun_note", report.remote_tun_interface)
            }
            pathItem = DiagCheckItem(
                id: "path",
                icon: "point.3.connected.trianglepath.dotted",
                categoryTitle: tr("diag.cat_path"),
                level: .good,
                headline: modeTitle,
                plainExplanation: desc
            )
        } else {
            let punch = diagnoseHolePunchFailure(report: report)
            punchSummary = "\(punch.headline) — \(punch.detail)"
            pathItem = DiagCheckItem(
                id: "path",
                icon: "point.3.connected.trianglepath.dotted",
                categoryTitle: tr("diag.cat_path"),
                level: punch.level,
                headline: punch.headline,
                plainExplanation: punch.detail
            )
        }

        // 2. Lag, Jitter & Bandwidth Check
        let rttSpread = report.rtt_max_ms > report.rtt_min_ms ? (report.rtt_max_ms - report.rtt_min_ms) : 0
        let liveIdle: Bool = {
            guard let t = liveTelemetry else { return true }
            return (CFAbsoluteTimeGetCurrent() - t.updatedAt) >= 1.2
        }()
        let liveSpike = (!liveIdle ? (liveTelemetry?.maxGapMs ?? 0) : 0)
        let hasSevereJitterOrLoss = report.loss_percent >= 2.0
            || report.jitter_ms >= 42
            || rttSpread >= 95
            || liveSpike >= 190
        let hasHighLatency = report.rtt_avg_ms >= 125
        let hasLowBandwidth = report.probe_supported && report.downlink_mbps > 0 && report.downlink_mbps < 2.4

        let latencyItem: DiagCheckItem
        if hasSevereJitterOrLoss {
            latencyItem = DiagCheckItem(
                id: "latency",
                icon: "waveform.path.ecg",
                categoryTitle: tr("diag.cat_lag"),
                level: .critical,
                headline: trf("diag.lag_jitter_title", Int(report.rtt_avg_ms), Int(report.rtt_max_ms)),
                plainExplanation: trf(
                    "diag.lag_jitter_desc",
                    Int(report.jitter_ms),
                    String(format: "%.1f", report.loss_percent)
                )
            )
        } else if hasHighLatency {
            latencyItem = DiagCheckItem(
                id: "latency",
                icon: "waveform.path.ecg",
                categoryTitle: tr("diag.cat_lag"),
                level: .warning,
                headline: trf("diag.lag_high_rtt_title", Int(report.rtt_avg_ms)),
                plainExplanation: tr("diag.lag_high_rtt_desc")
            )
        } else if hasLowBandwidth {
            latencyItem = DiagCheckItem(
                id: "latency",
                icon: "waveform.path.ecg",
                categoryTitle: tr("diag.cat_lag"),
                level: .warning,
                headline: trf("diag.lag_low_bw_title", String(format: "%.1f", report.downlink_mbps)),
                plainExplanation: tr("diag.lag_low_bw_desc")
            )
        } else {
            let bwText = report.downlink_mbps > 0
                ? String(format: "%.1f Mbps", report.downlink_mbps)
                : tr("diag.bw_sufficient")
            latencyItem = DiagCheckItem(
                id: "latency",
                icon: "waveform.path.ecg",
                categoryTitle: tr("diag.cat_lag"),
                level: .good,
                headline: trf("diag.lag_good_title", Int(report.rtt_avg_ms), bwText),
                plainExplanation: trf("diag.lag_good_desc", Int(report.jitter_ms))
            )
        }

        // 3. Clarity & Codec Check
        let clarityItem: DiagCheckItem
        var isScaledDownBlur = false
        var canOfferHighClarityPreset = false
        if let tele = liveTelemetry, tele.logicalWidth > 0 {
            let isMacHost = report.host_os.lowercased().contains("mac")
            let expectedScale = isMacHost ? 1.55 : 0.92
            if tele.scaleRatio < expectedScale {
                isScaledDownBlur = true
                canOfferHighClarityPreset = true
                let pct = min(99, max(25, Int((tele.scaleRatio / (isMacHost ? 2.0 : 1.0)) * 100.0)))
                clarityItem = DiagCheckItem(
                    id: "clarity",
                    icon: "sparkles.tv",
                    categoryTitle: tr("diag.cat_clarity"),
                    level: .warning,
                    headline: trf("diag.clarity_scaled_title", pct),
                    plainExplanation: trf(
                        "diag.clarity_scaled_desc",
                        "\(tele.encodedWidth)×\(tele.encodedHeight)",
                        tele.codecName
                    )
                )
            } else if isRelay && tele.codecName == "H.264" {
                clarityItem = DiagCheckItem(
                    id: "clarity",
                    icon: "sparkles.tv",
                    categoryTitle: tr("diag.cat_clarity"),
                    level: .warning,
                    headline: tr("diag.clarity_h264_relay_title"),
                    plainExplanation: tr("diag.clarity_h264_relay_desc")
                )
            } else {
                clarityItem = DiagCheckItem(
                    id: "clarity",
                    icon: "sparkles.tv",
                    categoryTitle: tr("diag.cat_clarity"),
                    level: .good,
                    headline: trf("diag.clarity_live_good_title", "\(tele.encodedWidth)×\(tele.encodedHeight)", tele.codecName),
                    plainExplanation: tr("diag.clarity_live_good_desc")
                )
            }
        } else {
            let mbps = report.downlink_mbps
            if (report.probe_supported && mbps >= 8.0 && !isRelay) || isLan {
                clarityItem = DiagCheckItem(
                    id: "clarity",
                    icon: "sparkles.tv",
                    categoryTitle: tr("diag.cat_clarity"),
                    level: .good,
                    headline: tr("diag.clarity_pred_uhd_title"),
                    plainExplanation: tr("diag.clarity_pred_uhd_desc")
                )
            } else if !report.probe_supported || mbps >= 3.0 {
                let level: DiagHealthLevel = isRelay && report.host_dynamic_res ? .warning : .good
                let title = isRelay
                    ? tr("diag.clarity_pred_relay_ok_title")
                    : tr("diag.clarity_pred_hd_title")
                let desc = isRelay
                    ? tr("diag.clarity_pred_relay_ok_desc")
                    : tr("diag.clarity_pred_hd_desc")
                if isRelay && report.host_dynamic_res {
                    canOfferHighClarityPreset = true
                }
                clarityItem = DiagCheckItem(
                    id: "clarity",
                    icon: "sparkles.tv",
                    categoryTitle: tr("diag.cat_clarity"),
                    level: level,
                    headline: title,
                    plainExplanation: desc
                )
            } else {
                canOfferHighClarityPreset = true
                clarityItem = DiagCheckItem(
                    id: "clarity",
                    icon: "sparkles.tv",
                    categoryTitle: tr("diag.cat_clarity"),
                    level: .warning,
                    headline: trf("diag.clarity_pred_low_title", String(format: "%.1f", mbps)),
                    plainExplanation: tr("diag.clarity_pred_low_desc")
                )
            }
        }

        // 4. Dual-End Hardware & Permissions Check
        let deviceItem: DiagCheckItem
        let missingPerm = report.probe_supported && (!report.host_screen_perm_ok || !report.host_input_perm_ok)
        let slowDecode = (liveTelemetry?.avgDecodeMs ?? 0) >= 16.5
        if missingPerm {
            deviceItem = DiagCheckItem(
                id: "device",
                icon: "cpu",
                categoryTitle: tr("diag.cat_device"),
                level: .critical,
                headline: tr("diag.dev_perm_missing_title"),
                plainExplanation: tr("diag.dev_perm_missing_desc")
            )
        } else if slowDecode, let decMs = liveTelemetry?.avgDecodeMs {
            deviceItem = DiagCheckItem(
                id: "device",
                icon: "cpu",
                categoryTitle: tr("diag.cat_device"),
                level: .warning,
                headline: trf("diag.dev_slow_decode_title", String(format: "%.1f", decMs)),
                plainExplanation: tr("diag.dev_slow_decode_desc")
            )
        } else if !report.probe_supported {
            deviceItem = DiagCheckItem(
                id: "device",
                icon: "cpu",
                categoryTitle: tr("diag.cat_device"),
                level: .good,
                headline: tr("diag.dev_legacy_host_title"),
                plainExplanation: tr("diag.dev_legacy_host_desc")
            )
        } else {
            let fpsCap = report.host_target_fps > 0 ? Int(report.host_target_fps) : 45
            deviceItem = DiagCheckItem(
                id: "device",
                icon: "cpu",
                categoryTitle: tr("diag.cat_device"),
                level: .good,
                headline: trf("diag.dev_good_title", fpsCap),
                plainExplanation: tr("diag.dev_good_desc")
            )
        }

        let items = [pathItem, latencyItem, clarityItem, deviceItem]
        let overall: DiagHealthLevel
        if items.contains(where: { $0.level == .critical }) {
            overall = .critical
        } else if items.contains(where: { $0.level == .warning }) {
            overall = .warning
        } else {
            overall = .good
        }

        let heroTitle: String
        let heroSummary: String
        if missingPerm {
            heroTitle = tr("diag.hero_perm_title")
            heroSummary = tr("diag.dev_perm_missing_desc")
        } else if report.same_lan_subnet_missed {
            heroTitle = tr("diag.hero_missed_lan_title")
            heroSummary = tr("diag.path_missed_lan_desc")
        } else if hasSevereJitterOrLoss {
            heroTitle = tr("diag.hero_jitter_title")
            heroSummary = latencyItem.plainExplanation
        } else if isScaledDownBlur {
            heroTitle = tr("diag.hero_blur_title")
            heroSummary = clarityItem.plainExplanation
        } else if hasLowBandwidth || isRelay {
            heroTitle = tr("diag.hero_relay_title")
            heroSummary = pathItem.plainExplanation
        } else if hasHighLatency {
            heroTitle = tr("diag.hero_high_rtt_title")
            heroSummary = latencyItem.plainExplanation
        } else {
            heroTitle = tr("diag.hero_excellent_title")
            heroSummary = tr("diag.hero_excellent_desc")
        }

        let recommendSmooth = hasSevereJitterOrLoss || hasLowBandwidth || hasHighLatency || slowDecode
        let recommendHighClarity = canOfferHighClarityPreset && !hasSevereJitterOrLoss && (report.downlink_mbps >= 2.0 || !report.probe_supported)
        let showGuides = isRelay || report.local_tun_detected || report.local_proxy_detected || report.remote_tun_detected || report.remote_proxy_detected

        return EvaluatedLinkDiagnosis(
            overallLevel: overall,
            heroTitle: heroTitle,
            heroSummary: heroSummary,
            punchFailureSummary: punchSummary,
            localEnvBadge: localBadge,
            remoteEnvBadge: remoteBadge,
            activeProxyBadge: proxyBadge,
            showGuidesExpandedByDefault: showGuides,
            recommendSmoothPreset: recommendSmooth,
            recommendHighClarityPreset: recommendHighClarity,
            items: items
        )
    }

    private static func extractHostFromURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        }
        return nil
    }

    private static func isIPv4Literal(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { UInt8($0) != nil }
    }

    public static func collectDirectDomains(
        coordURL: String,
        relayURL: String,
        enablePublicFallback: Bool,
        directDomains: [String] = [],
        stunHosts: [String] = []
    ) -> (domainSuffixes: [String], exactDomains: [String], ipCidrs: [String]) {
        var suffixes: [String] = []
        var exact: [String] = []
        var ips: [String] = []

        for raw in directDomains {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !clean.isEmpty && !suffixes.contains(clean) {
                suffixes.append(clean)
            }
        }
        let rawList = [coordURL] + relayURL.components(separatedBy: CharacterSet(charactersIn: ",; \t\n"))
        for item in rawList {
            guard let host = extractHostFromURL(item) else { continue }
            if suffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                continue
            }
            if isIPv4Literal(host) {
                let cidr = "\(host)/32"
                if !ips.contains(cidr) { ips.append(cidr) }
            } else if !host.contains(":") {
                if !exact.contains(host) { exact.append(host) }
            }
        }
        if enablePublicFallback && !suffixes.contains("iroh.link") {
            suffixes.append("iroh.link")
        }
        for stun in stunHosts {
            let clean = stun.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty && !exact.contains(clean) { exact.append(clean) }
        }
        return (suffixes, exact, ips)
    }

    public static func buildProxyDirectRulesSnippet(
        coordURL: String,
        relayURL: String,
        enablePublicFallback: Bool,
        directDomains: [String] = [],
        stunHosts: [String] = []
    ) -> String {
        let collected = collectDirectDomains(
            coordURL: coordURL,
            relayURL: relayURL,
            enablePublicFallback: enablePublicFallback,
            directDomains: directDomains,
            stunHosts: stunHosts
        )
        var lines: [String] = [
            "# Tally Direct Rules (Clash / Mihomo / Surge)",
            "- PROCESS-NAME,Tally,DIRECT",
            "- PROCESS-NAME,Tally.exe,DIRECT",
            "- PROCESS-NAME,TallyService.exe,DIRECT"
        ]
        for s in collected.domainSuffixes {
            lines.append("- DOMAIN-SUFFIX,\(s),DIRECT")
        }
        for d in collected.exactDomains {
            lines.append("- DOMAIN,\(d),DIRECT")
        }
        for ip in collected.ipCidrs {
            lines.append("- IP-CIDR,\(ip),DIRECT,no-resolve")
        }
        return lines.joined(separator: "\n")
    }

    public static func buildRouterAIPrompt(
        report: LinkDiagReportModel,
        evaluated: EvaluatedLinkDiagnosis
    ) -> String {
        let localV6 = report.local_has_ipv6 ? tr("diag.v6_yes") : tr("diag.v6_no")
        let remoteV6 = report.remote_has_ipv6 ? tr("diag.v6_yes") : tr("diag.v6_no")
        let localDesc = "\(localV6), \(natLabel(report.local_nat_type))"
        let remoteDesc = "\(remoteV6), \(natLabel(report.remote_nat_type))"
        let punchReason = evaluated.punchFailureSummary.isEmpty ? evaluated.heroSummary : evaluated.punchFailureSummary
        let hostOS = report.host_os.isEmpty ? "Desktop" : report.host_os
        return trf("diag.router_ai_prompt_tpl", localDesc, hostOS, remoteDesc, punchReason)
    }

    public static func buildProxyAIPrompt(
        report: LinkDiagReportModel,
        evaluated: EvaluatedLinkDiagnosis,
        coordURL: String,
        relayURL: String,
        enablePublicFallback: Bool,
        directDomains: [String] = [],
        stunHosts: [String] = []
    ) -> String {
        let collected = collectDirectDomains(
            coordURL: coordURL,
            relayURL: relayURL,
            enablePublicFallback: enablePublicFallback,
            directDomains: directDomains,
            stunHosts: stunHosts
        )
        let domainSummary = (collected.domainSuffixes.map { "*.\($0)" }
            + collected.exactDomains.filter { !$0.hasPrefix("stun.") }
            + collected.ipCidrs).joined(separator: ", ")
        let detectedText = evaluated.activeProxyBadge.isEmpty ? "System Proxy / TUN" : evaluated.activeProxyBadge
        let procList = "Tally (Windows: Tally.exe)"
        let onlyRemoteProxy = !report.local_tun_detected && !report.local_proxy_detected && (report.remote_tun_detected || report.remote_proxy_detected)
        let targetOS = onlyRemoteProxy ? (report.host_os.isEmpty ? "Desktop" : report.host_os) : "macOS"
        return L10n.format(
            "diag.proxy_ai_prompt_tpl",
            default: "Proxy bypass on %@ (%@): %@ | %@",
            targetOS,
            detectedText,
            procList,
            domainSummary
        )
    }

    public static func buildCopyableReport(
        targetLabel: String,
        report: LinkDiagReportModel,
        liveTelemetry: VideoStreamDiagnosticsSnapshot? = nil,
        evaluated: EvaluatedLinkDiagnosis
    ) -> String {
        var lines: [String] = []
        lines.append("=== Tally \(tr("tab.link_diagnostics")) ===")
        if !targetLabel.isEmpty {
            lines.append(targetLabel)
        }
        lines.append("[\(evaluated.overallLevel.badgeText)] \(evaluated.heroTitle)")
        lines.append(evaluated.heroSummary)
        lines.append("\(evaluated.localEnvBadge) | \(evaluated.remoteEnvBadge)")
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
            lines.append("--- Technical Metrics ---")
            var techParts = ["Test: \(report.is_live_session ? "live" : "standalone")", "Mode: \(report.link_mode)", "Proto: \(report.transport_protocol)"]
            if !report.remote_addr.isEmpty {
                techParts.append("Remote: \(report.remote_addr)")
            }
            lines.append(techParts.joined(separator: " | "))
            if !report.path_trace.isEmpty { lines.append("Path: \(report.path_trace)") }
            lines.append(String(
                format: "RTT min/avg/max: %d/%d/%d ms | Jitter: %d ms | Loss: %.1f%% | Downlink: %.1f Mbps",
                report.rtt_min_ms,
                report.rtt_avg_ms,
                report.rtt_max_ms,
                report.jitter_ms,
                report.loss_percent,
                report.downlink_mbps
            ))
            if let tele = liveTelemetry, tele.logicalWidth > 0 {
                lines.append(String(
                    format: "Video: %dx%d (%@) · Scale %.2fx · Decode %.1f ms",
                    tele.encodedWidth,
                    tele.encodedHeight,
                    tele.codecName,
                    tele.scaleRatio,
                    tele.avgDecodeMs
                ))
            }
        }
        return lines.joined(separator: "\n")
    }
}
