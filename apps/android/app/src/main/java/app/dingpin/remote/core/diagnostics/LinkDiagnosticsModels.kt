package app.dingpin.remote.core.diagnostics

import org.json.JSONObject
import ren.onekb.openuu.L10n
import ren.onekb.openuu.ManagedNetworkEndpoints

enum class DiagHealthLevel {
    GOOD,
    WARNING,
    CRITICAL;

    fun badgeLabel(): String = when (this) {
        GOOD -> L10n.t("diag.level_good")
        WARNING -> L10n.t("diag.level_warn")
        CRITICAL -> L10n.t("diag.level_crit")
    }
}

data class LinkDiagReport(
    val ok: Boolean = false,
    val error: String = "",
    val isLiveSession: Boolean = false,
    val pathTrace: String = "",
    val hostName: String = "",
    val hostOs: String = "",
    val linkMode: String = "",
    val transportProtocol: String = "",
    val remoteAddr: String = "",
    val isIpv6: Boolean = false,
    val localHasIpv6: Boolean = false,
    val localTunDetected: Boolean = false,
    val localTunInterface: String = "",
    val localProxyDetected: Boolean = false,
    val localProxyDetail: String = "",
    val localNatType: String = "unknown",
    val remoteNatType: String = "unknown",
    val remoteHasIpv6: Boolean = false,
    val remoteHasPublicIpv4: Boolean = false,
    val remoteTunDetected: Boolean = false,
    val remoteTunInterface: String = "",
    val remoteProxyDetected: Boolean = false,
    val remoteProxyDetail: String = "",
    val sameLanSubnetMissed: Boolean = false,
    val candidatePathsCount: Int = 0,
    val rttMinMs: Int = 0,
    val rttAvgMs: Int = 0,
    val rttMaxMs: Int = 0,
    val jitterMs: Int = 0,
    val lossPercent: Double = 0.0,
    val handshakeMs: Int = 0,
    val downlinkMbps: Double = 0.0,
    val probeSupported: Boolean = true,
    val hostTargetFps: Int = 45,
    val hostDynamicRes: Boolean = true,
    val hostScreenPermOk: Boolean = true,
    val hostInputPermOk: Boolean = true,
    val hostActiveStreams: Int = 0
) {
    companion object {
        fun fromJson(raw: String): LinkDiagReport? = runCatching {
            val o = JSONObject(raw)
            LinkDiagReport(
                ok = o.optBoolean("ok", false),
                error = o.optString("error", ""),
                isLiveSession = o.optBoolean("is_live_session", false),
                pathTrace = o.optString("path_trace", ""),
                hostName = o.optString("host_name", ""),
                hostOs = o.optString("host_os", ""),
                linkMode = o.optString("link_mode", ""),
                transportProtocol = o.optString("transport_protocol", ""),
                remoteAddr = o.optString("remote_addr", ""),
                isIpv6 = o.optBoolean("is_ipv6", false),
                localHasIpv6 = o.optBoolean("local_has_ipv6", false),
                localTunDetected = o.optBoolean("local_tun_detected", false),
                localTunInterface = o.optString("local_tun_interface", ""),
                localProxyDetected = o.optBoolean("local_proxy_detected", false),
                localProxyDetail = o.optString("local_proxy_detail", ""),
                localNatType = o.optString("local_nat_type", "unknown"),
                remoteNatType = o.optString("remote_nat_type", "unknown"),
                remoteHasIpv6 = o.optBoolean("remote_has_ipv6", false),
                remoteHasPublicIpv4 = o.optBoolean("remote_has_public_ipv4", false),
                remoteTunDetected = o.optBoolean("remote_tun_detected", false),
                remoteTunInterface = o.optString("remote_tun_interface", ""),
                remoteProxyDetected = o.optBoolean("remote_proxy_detected", false),
                remoteProxyDetail = o.optString("remote_proxy_detail", ""),
                sameLanSubnetMissed = o.optBoolean("same_lan_subnet_missed", false),
                candidatePathsCount = o.optInt("candidate_paths_count", 0),
                rttMinMs = o.optInt("rtt_min_ms", 0),
                rttAvgMs = o.optInt("rtt_avg_ms", 0),
                rttMaxMs = o.optInt("rtt_max_ms", 0),
                jitterMs = o.optInt("jitter_ms", 0),
                lossPercent = o.optDouble("loss_percent", 0.0),
                handshakeMs = o.optInt("handshake_ms", 0),
                downlinkMbps = o.optDouble("downlink_mbps", 0.0),
                probeSupported = o.optBoolean("probe_supported", true),
                hostTargetFps = o.optInt("host_target_fps", 45),
                hostDynamicRes = o.optBoolean("host_dynamic_res", true),
                hostScreenPermOk = o.optBoolean("host_screen_perm_ok", true),
                hostInputPermOk = o.optBoolean("host_input_perm_ok", true),
                hostActiveStreams = o.optInt("host_active_streams", 0)
            )
        }.getOrNull()
    }
}

data class DiagCheckItem(
    val id: String,
    val categoryTitle: String,
    val level: DiagHealthLevel,
    val headline: String,
    val plainExplanation: String
)

data class EvaluatedLinkDiagnosis(
    val overallLevel: DiagHealthLevel,
    val heroTitle: String,
    val heroSummary: String,
    val punchFailureSummary: String,
    val localEnvBadge: String,
    val remoteEnvBadge: String,
    val activeProxyBadge: String,
    val showGuidesExpanded: Boolean,
    val items: List<DiagCheckItem>
)

object LinkDiagnosisEvaluator {
    private fun trf(key: String, fallback: String, vararg args: Any?): String {
        val raw = L10n.t(key)
        val tpl = if (raw == key) fallback else raw
        return runCatching { String.format(java.util.Locale.getDefault(), tpl, *args) }
            .getOrElse { tpl }
    }

    fun natLabel(natCode: String): String = when (natCode.lowercase()) {
        "cone" -> L10n.t("diag.nat_cone")
        "multi_exit" -> L10n.t("diag.nat_multi_exit")
        "symmetric" -> L10n.t("diag.nat_symmetric")
        "udp_blocked" -> L10n.t("diag.nat_udp_blocked")
        else -> L10n.t("diag.nat_unknown")
    }

    fun ipv6Note(localV6: Boolean, remoteV6: Boolean): String = when {
        !localV6 && !remoteV6 -> L10n.t("diag.v6_note_both_missing")
        !localV6 && remoteV6 -> L10n.t("diag.v6_note_local_missing")
        localV6 && !remoteV6 -> L10n.t("diag.v6_note_remote_missing")
        else -> L10n.t("diag.v6_yes")
    }

    fun evaluate(report: LinkDiagReport): EvaluatedLinkDiagnosis {
        val localV6Str = if (report.localHasIpv6) L10n.t("diag.v6_yes") else L10n.t("diag.v6_no")
        val remoteV6Str = if (report.remoteHasIpv6) L10n.t("diag.v6_yes") else L10n.t("diag.v6_no")
        val localBadge = L10n.t("diag.env_local_badge", localV6Str, natLabel(report.localNatType))
        val remoteBadge = L10n.t("diag.env_remote_badge", remoteV6Str, natLabel(report.remoteNatType))
        val localProxyStr = when {
            report.localTunDetected && report.localProxyDetected -> "${report.localTunInterface} · ${report.localProxyDetail}"
            report.localTunDetected -> report.localTunInterface
            report.localProxyDetected -> report.localProxyDetail
            else -> ""
        }
        val remoteProxyStr = when {
            report.remoteTunDetected && report.remoteProxyDetected -> "${report.remoteTunInterface} · ${report.remoteProxyDetail}"
            report.remoteTunDetected -> report.remoteTunInterface
            report.remoteProxyDetected -> report.remoteProxyDetail
            else -> ""
        }
        val proxyBadge = when {
            localProxyStr.isNotEmpty() && remoteProxyStr.isNotEmpty() ->
                "${trf("diag.proxy_side_local", "Local %s", localProxyStr)} · ${trf("diag.proxy_side_remote", "Remote %s", remoteProxyStr)}"
            localProxyStr.isNotEmpty() -> localProxyStr
            remoteProxyStr.isNotEmpty() -> trf("diag.proxy_side_remote", "Remote %s", remoteProxyStr)
            else -> ""
        }

        val isTailscale = report.linkMode == "tailscale"
        if (!report.ok) {
            val hint = when {
                isTailscale && report.error.contains("tailscale unavailable", ignoreCase = true) ->
                    L10n.t("connection.tailscale_enable_phone")
                isTailscale && report.error.contains("invalid tailscale address", ignoreCase = true) ->
                    L10n.t("connection.tailscale_invalid")
                isTailscale -> L10n.t("connection.diag_tailscale_fail")
                report.localTunDetected -> L10n.t("diag.fail_hint_tun", report.localTunInterface)
                report.localProxyDetected -> L10n.t("diag.proxy_relay_detour_note", report.localProxyDetail)
                else -> L10n.t("diag.fail_hint_general")
            }
            val punchSummary = if (isTailscale) "" else diagnosePunchFailure(report).first
            return EvaluatedLinkDiagnosis(
                overallLevel = DiagHealthLevel.CRITICAL,
                heroTitle = L10n.t("diag.fail_hero_title"),
                heroSummary = if (report.error.isBlank()) hint else "${report.error} — $hint",
                punchFailureSummary = punchSummary,
                localEnvBadge = localBadge,
                remoteEnvBadge = remoteBadge,
                activeProxyBadge = proxyBadge,
                showGuidesExpanded = true,
                items = emptyList()
            )
        }

        val isRelay = report.linkMode == "wan_relay"
        val isLan = report.linkMode == "lan"
        var punchSummary = ""
        val pathItem = when {
            isLan -> DiagCheckItem("path", L10n.t("diag.cat_path"), DiagHealthLevel.GOOD, L10n.t("diag.path_lan_title"), L10n.t("diag.path_lan_desc"))
            isTailscale -> DiagCheckItem("path", L10n.t("diag.cat_path"), DiagHealthLevel.GOOD, L10n.t("link.tailscale"), L10n.t("diag.path_p2p_desc"))
            !isRelay -> {
                val title = if (report.isIpv6) L10n.t("diag.path_p2p_v6_title") else L10n.t("diag.path_p2p_v4_title")
                var desc = L10n.t("diag.path_p2p_desc")
                if (report.localTunDetected) desc += " " + L10n.t("diag.path_tun_note", report.localTunInterface)
                if (report.remoteTunDetected) desc += " " + L10n.t("diag.path_remote_tun_note", report.remoteTunInterface)
                DiagCheckItem("path", L10n.t("diag.cat_path"), DiagHealthLevel.GOOD, title, desc)
            }
            else -> {
                val (h, d, lvl) = diagnosePunchFailure(report)
                punchSummary = "$h — $d"
                DiagCheckItem("path", L10n.t("diag.cat_path"), lvl, h, d)
            }
        }

        val rttSpread = (report.rttMaxMs - report.rttMinMs).coerceAtLeast(0)
        val isDirectWan = !isLan && !isRelay
        val hasMeasuredBw = report.probeSupported && report.downlinkMbps > 0.0
        val severeJitter = when {
            isLan -> report.lossPercent >= 2.0 || report.jitterMs > 30 || rttSpread >= 65
            isDirectWan -> report.lossPercent >= 2.0 || report.jitterMs > 35 || rttSpread >= 85
            else -> report.lossPercent >= 2.0 || report.jitterMs >= 42 || rttSpread >= 95
        }
        val severeLanRttOrBw = isLan && (
            report.rttAvgMs > 45 || (hasMeasuredBw && report.downlinkMbps < 10.0)
        )
        val highRtt = when {
            isLan -> report.rttAvgMs > 15 || report.jitterMs > 10 || report.lossPercent >= 0.5
            isDirectWan -> report.rttAvgMs > 50 || report.jitterMs > 20 || report.lossPercent >= 1.0
            else -> report.rttAvgMs >= 125
        }
        val lowBw = when {
            isLan -> hasMeasuredBw && report.downlinkMbps < 30.0
            isDirectWan -> hasMeasuredBw && report.downlinkMbps < 12.0
            else -> hasMeasuredBw && report.downlinkMbps < 2.4
        }
        val latencyItem = when {
            isLan && (severeJitter || severeLanRttOrBw) -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.CRITICAL,
                trf("diag.lan_high_rtt_title", "High LAN latency (%d ms · jitter %d ms)", report.rttAvgMs, report.jitterMs),
                trf("diag.lan_high_rtt_desc", "Ideal LAN latency should stay under 15 ms.")
            )
            isLan && highRtt -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.WARNING,
                trf("diag.lan_high_rtt_title", "High LAN latency (%d ms · jitter %d ms)", report.rttAvgMs, report.jitterMs),
                trf("diag.lan_high_rtt_desc", "Ideal LAN latency should stay under 15 ms.")
            )
            isLan && lowBw -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.WARNING,
                trf("diag.lan_low_bw_title", "LAN throughput below optimal (%s Mbps)", "%.1f".format(report.downlinkMbps)),
                trf("diag.lan_low_bw_desc", "Direct LAN typically exceeds 30 Mbps.")
            )
            isDirectWan && severeJitter -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.CRITICAL,
                trf("diag.direct_jitter_title", "Direct link jitter or loss (avg %d ms, peak %d ms)", report.rttAvgMs, report.rttMaxMs),
                trf("diag.direct_jitter_desc", "Jitter %d ms, loss %s%%.", report.jitterMs, "%.1f".format(report.lossPercent))
            )
            severeJitter -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.CRITICAL,
                L10n.t("diag.lag_jitter_title", report.rttAvgMs, report.rttMaxMs),
                L10n.t("diag.lag_jitter_desc", report.jitterMs, "%.1f".format(report.lossPercent))
            )
            highRtt -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.WARNING,
                L10n.t("diag.lag_high_rtt_title", report.rttAvgMs),
                L10n.t("diag.lag_high_rtt_desc")
            )
            lowBw -> DiagCheckItem(
                "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.WARNING,
                L10n.t("diag.lag_low_bw_title", "%.1f".format(report.downlinkMbps)),
                L10n.t("diag.lag_low_bw_desc")
            )
            else -> {
                val bwText = if (report.downlinkMbps > 0.0) "%.1f Mbps".format(report.downlinkMbps) else L10n.t("diag.bw_sufficient")
                DiagCheckItem(
                    "latency", L10n.t("diag.cat_lag"), DiagHealthLevel.GOOD,
                    L10n.t("diag.lag_good_title", report.rttAvgMs, bwText),
                    L10n.t("diag.lag_good_desc", report.jitterMs)
                )
            }
        }

        val clarityItem = when {
            isLan && (!hasMeasuredBw || report.downlinkMbps >= 30.0) -> DiagCheckItem(
                "clarity", L10n.t("diag.cat_clarity"), DiagHealthLevel.GOOD,
                L10n.t("diag.clarity_pred_uhd_title"), L10n.t("diag.clarity_pred_uhd_desc")
            )
            isLan && report.downlinkMbps >= 10.0 -> DiagCheckItem(
                "clarity", L10n.t("diag.cat_clarity"), DiagHealthLevel.GOOD,
                L10n.t("diag.clarity_pred_hd_title"), L10n.t("diag.clarity_pred_hd_desc")
            )
            !isLan && !isRelay && hasMeasuredBw && report.downlinkMbps >= 12.0 -> DiagCheckItem(
                "clarity", L10n.t("diag.cat_clarity"), DiagHealthLevel.GOOD,
                L10n.t("diag.clarity_pred_uhd_title"), L10n.t("diag.clarity_pred_uhd_desc")
            )
            !report.probeSupported || report.downlinkMbps >= 3.0 -> DiagCheckItem(
                "clarity", L10n.t("diag.cat_clarity"),
                if (isRelay && report.hostDynamicRes) DiagHealthLevel.WARNING else DiagHealthLevel.GOOD,
                if (isRelay) L10n.t("diag.clarity_pred_relay_ok_title") else L10n.t("diag.clarity_pred_hd_title"),
                if (isRelay) L10n.t("diag.clarity_pred_relay_ok_desc") else L10n.t("diag.clarity_pred_hd_desc")
            )
            else -> DiagCheckItem(
                "clarity", L10n.t("diag.cat_clarity"), DiagHealthLevel.WARNING,
                L10n.t("diag.clarity_pred_low_title", "%.1f".format(report.downlinkMbps)),
                L10n.t("diag.clarity_pred_low_desc")
            )
        }

        val missingPerm = report.probeSupported && (!report.hostScreenPermOk || !report.hostInputPermOk)
        val deviceItem = when {
            missingPerm -> DiagCheckItem("device", L10n.t("diag.cat_device"), DiagHealthLevel.CRITICAL, L10n.t("diag.dev_perm_missing_title"), L10n.t("diag.dev_perm_missing_desc"))
            !report.probeSupported -> DiagCheckItem("device", L10n.t("diag.cat_device"), DiagHealthLevel.GOOD, L10n.t("diag.dev_legacy_host_title"), L10n.t("diag.dev_legacy_host_desc"))
            else -> {
                val fps = if (report.hostTargetFps > 0) report.hostTargetFps else 45
                DiagCheckItem("device", L10n.t("diag.cat_device"), DiagHealthLevel.GOOD, L10n.t("diag.dev_good_title", fps), L10n.t("diag.dev_good_desc"))
            }
        }

        val items = listOf(pathItem, latencyItem, clarityItem, deviceItem)
        val overall = when {
            items.any { it.level == DiagHealthLevel.CRITICAL } -> DiagHealthLevel.CRITICAL
            items.any { it.level == DiagHealthLevel.WARNING } -> DiagHealthLevel.WARNING
            else -> DiagHealthLevel.GOOD
        }

        val (heroTitle, heroSummary) = when {
            missingPerm -> L10n.t("diag.hero_perm_title") to L10n.t("diag.dev_perm_missing_desc")
            report.sameLanSubnetMissed -> L10n.t("diag.hero_missed_lan_title") to L10n.t("diag.path_missed_lan_desc")
            isLan && (severeJitter || severeLanRttOrBw || highRtt || lowBw) ->
                trf("diag.hero_lan_warn_title", "LAN direct connected, but Wi-Fi latency/throughput can be improved") to latencyItem.plainExplanation
            severeJitter -> L10n.t("diag.hero_jitter_title") to latencyItem.plainExplanation
            isRelay -> L10n.t("diag.hero_relay_title") to pathItem.plainExplanation
            highRtt -> L10n.t("diag.hero_high_rtt_title") to latencyItem.plainExplanation
            lowBw -> L10n.t("diag.lag_low_bw_title", "%.1f".format(report.downlinkMbps)) to latencyItem.plainExplanation
            else -> L10n.t("diag.hero_excellent_title") to L10n.t("diag.hero_excellent_desc")
        }

        return EvaluatedLinkDiagnosis(
            overallLevel = overall,
            heroTitle = heroTitle,
            heroSummary = heroSummary,
            punchFailureSummary = punchSummary,
            localEnvBadge = localBadge,
            remoteEnvBadge = remoteBadge,
            activeProxyBadge = proxyBadge,
            showGuidesExpanded = isRelay || report.localTunDetected || report.localProxyDetected || report.remoteTunDetected || report.remoteProxyDetected,
            items = items
        )
    }

    private fun diagnosePunchFailure(report: LinkDiagReport): Triple<String, String, DiagHealthLevel> {
        if (report.sameLanSubnetMissed) {
            return Triple(L10n.t("diag.path_missed_lan_title"), L10n.t("diag.path_missed_lan_desc"), DiagHealthLevel.CRITICAL)
        }
        val v6 = ipv6Note(report.localHasIpv6, report.remoteHasIpv6)
        var (h, d) = when {
            report.localTunDetected && report.remoteTunDetected -> {
                val base = L10n.t("diag.path_relay_both_tun_desc", report.localTunInterface, report.remoteTunInterface)
                L10n.t("diag.path_relay_both_tun_title") to if (!report.localHasIpv6 || !report.remoteHasIpv6) "$base $v6" else base
            }
            report.localTunDetected -> {
                val base = L10n.t("diag.path_relay_tun_desc", report.localTunInterface)
                L10n.t("diag.path_relay_tun_title") to if (!report.localHasIpv6 || !report.remoteHasIpv6) "$base $v6" else base
            }
            report.remoteTunDetected -> {
                val base = L10n.t("diag.path_relay_remote_tun_desc", report.remoteTunInterface)
                L10n.t("diag.path_relay_remote_tun_title") to if (!report.localHasIpv6 || !report.remoteHasIpv6) "$base $v6" else base
            }
            report.localNatType == "multi_exit" || report.remoteNatType == "multi_exit" -> natLabel("multi_exit") to L10n.t("diag.punch_multi_exit_desc")
            report.localHasIpv6 && report.remoteHasIpv6 -> L10n.t("diag.punch_v6_blocked_title") to L10n.t("diag.punch_v6_blocked_desc")
            report.localNatType == "udp_blocked" || report.remoteNatType == "udp_blocked" -> L10n.t("diag.punch_udp_blocked_title") to L10n.t("diag.punch_udp_blocked_desc", v6)
            report.localNatType == "symmetric" && report.remoteNatType == "symmetric" -> L10n.t("diag.punch_both_sym_title") to L10n.t("diag.punch_both_sym_desc", v6)
            report.remoteNatType == "symmetric" -> L10n.t("diag.punch_remote_sym_title") to L10n.t("diag.punch_remote_sym_desc", v6)
            report.localNatType == "symmetric" -> L10n.t("diag.punch_local_sym_title") to L10n.t("diag.punch_local_sym_desc", v6)
            else -> L10n.t("diag.punch_unconfirmed_title") to L10n.t("diag.punch_unconfirmed_desc", v6)
        }
        if (!report.localTunDetected && report.localProxyDetected) {
            d += " " + L10n.t("diag.proxy_relay_detour_note", report.localProxyDetail)
        }
        if (!report.remoteTunDetected && report.remoteProxyDetected) {
            d += " " + L10n.t("diag.proxy_remote_detour_note", report.remoteProxyDetail)
        }
        return Triple(h, d, DiagHealthLevel.WARNING)
    }

    fun buildDirectRulesSnippet(coordUrl: String, relayUrl: String, enablePublicFallback: Boolean): String {
        val suffixes = ManagedNetworkEndpoints.current.directDomains
            .map { it.trim().lowercase().trimEnd('.') }
            .filter { it.isNotEmpty() }
            .distinct()
        val lines = mutableListOf(
            "# Tally Direct Rules (Clash / Mihomo / Surge)",
            "- PROCESS-NAME,Tally,DIRECT",
            "- PROCESS-NAME,Tally.exe,DIRECT",
            "- PROCESS-NAME,TallyService.exe,DIRECT",
            "- PROCESS-NAME,DingPin,DIRECT"
        )
        suffixes.forEach { lines.add("- DOMAIN-SUFFIX,$it,DIRECT") }
        if (enablePublicFallback) lines.add("- DOMAIN-SUFFIX,iroh.link,DIRECT")
        val seen = mutableSetOf<String>()
        ("$coordUrl,$relayUrl").split(',', ';', ' ', '\t', '\n').forEach { raw ->
            val clean = raw.trim()
            val host = runCatching { java.net.URI(clean).host?.lowercase()?.trimEnd('.') }.getOrNull()
            if (!host.isNullOrEmpty()
                && suffixes.none { host == it || host.endsWith(".$it") }
                && seen.add(host)
            ) {
                val rule = if (host.split('.').size == 4 && host.all { it in '0'..'9' || it == '.' }) {
                    "- IP-CIDR,$host/32,DIRECT,no-resolve"
                } else {
                    "- DOMAIN,$host,DIRECT"
                }
                lines.add(rule)
            }
        }
        ManagedNetworkEndpoints.current.stunHosts.forEach {
            val clean = it.trim().lowercase()
            if (clean.isNotEmpty()) lines.add("- DOMAIN,$clean,DIRECT")
        }
        return lines.joinToString("\n")
    }

    fun buildRouterAiPrompt(report: LinkDiagReport, eval: EvaluatedLinkDiagnosis): String {
        val localV6 = if (report.localHasIpv6) L10n.t("diag.v6_yes") else L10n.t("diag.v6_no")
        val remoteV6 = if (report.remoteHasIpv6) L10n.t("diag.v6_yes") else L10n.t("diag.v6_no")
        return L10n.t(
            "diag.router_ai_prompt_tpl",
            "$localV6, ${natLabel(report.localNatType)}",
            report.hostOs.ifBlank { "Desktop" },
            "$remoteV6, ${natLabel(report.remoteNatType)}",
            eval.punchFailureSummary.ifBlank { eval.heroSummary }
        )
    }

    fun buildProxyAiPrompt(eval: EvaluatedLinkDiagnosis, report: LinkDiagReport? = null): String {
        val onlyRemoteProxy = report != null &&
            !report.localTunDetected && !report.localProxyDetected &&
            (report.remoteTunDetected || report.remoteProxyDetected)
        val osLabel = if (onlyRemoteProxy) report!!.hostOs.ifBlank { "Desktop" } else "Android"
        val domainList = ManagedNetworkEndpoints.current.directDomains
            .map { it.trim().lowercase().trimEnd('.') }
            .filter { it.isNotEmpty() }
            .joinToString(", ") { "*.$it" }
            .ifBlank { "(configured Tally endpoints)" }
        return trf(
            "diag.proxy_ai_prompt_tpl",
            "Proxy bypass on %s (%s): %s | %s",
            osLabel,
            eval.activeProxyBadge.ifBlank { "System Proxy / VPN" },
            "Tally, Tally.exe",
            domainList
        )
    }

    fun buildCopyableReport(targetLabel: String, report: LinkDiagReport, eval: EvaluatedLinkDiagnosis): String {
        val lines = mutableListOf("=== Tally ${L10n.t("tab.link_diagnostics")} ===")
        if (targetLabel.isNotBlank()) lines.add(targetLabel)
        lines.add("[${eval.overallLevel.badgeLabel()}] ${eval.heroTitle}")
        lines.add(eval.heroSummary)
        lines.add("${eval.localEnvBadge} | ${eval.remoteEnvBadge}")
        if (eval.activeProxyBadge.isNotBlank()) {
            lines.add("Proxy/TUN: ${eval.activeProxyBadge}")
        }
        lines.add("")
        eval.items.forEach {
            lines.add("• [${it.categoryTitle}] ${it.headline}")
            lines.add("  ${it.plainExplanation}")
        }
        if (report.ok) {
            lines.add("")
            val techParts = mutableListOf("Test: ${if (report.isLiveSession) "live" else "standalone"}", "Mode: ${report.linkMode}", "Proto: ${report.transportProtocol}")
            if (report.remoteAddr.isNotBlank()) {
                techParts.add("Remote: ${report.remoteAddr}")
            }
            lines.add(techParts.joinToString(" | "))
            if (report.pathTrace.isNotBlank()) lines.add("Path: ${report.pathTrace}")
            lines.add("RTT ${report.rttMinMs}/${report.rttAvgMs}/${report.rttMaxMs} ms · Jitter ${report.jitterMs} ms · Loss ${"%.1f".format(report.lossPercent)}% · ${"%.1f".format(report.downlinkMbps)} Mbps")
        }
        return lines.joinToString("\n")
    }
}
