using System;
using System.Collections.Generic;
using System.Text.Json.Serialization;

namespace DingPin.Windows.Services.Diagnostics;

public sealed class LinkDiagReport
{
    [JsonPropertyName("ok")] public bool Ok { get; set; }
    [JsonPropertyName("error")] public string Error { get; set; } = string.Empty;
    [JsonPropertyName("is_live_session")] public bool IsLiveSession { get; set; }
    [JsonPropertyName("path_trace")] public string PathTrace { get; set; } = string.Empty;
    [JsonPropertyName("host_name")] public string HostName { get; set; } = string.Empty;
    [JsonPropertyName("host_os")] public string HostOs { get; set; } = string.Empty;
    [JsonPropertyName("link_mode")] public string LinkMode { get; set; } = string.Empty;
    [JsonPropertyName("transport_protocol")] public string TransportProtocol { get; set; } = string.Empty;
    [JsonPropertyName("remote_addr")] public string RemoteAddr { get; set; } = string.Empty;
    [JsonPropertyName("is_ipv6")] public bool IsIpv6 { get; set; }
    [JsonPropertyName("local_has_ipv6")] public bool LocalHasIpv6 { get; set; }
    [JsonPropertyName("local_tun_detected")] public bool LocalTunDetected { get; set; }
    [JsonPropertyName("local_tun_interface")] public string LocalTunInterface { get; set; } = string.Empty;
    [JsonPropertyName("local_proxy_detected")] public bool LocalProxyDetected { get; set; }
    [JsonPropertyName("local_proxy_detail")] public string LocalProxyDetail { get; set; } = string.Empty;
    [JsonPropertyName("local_nat_type")] public string LocalNatType { get; set; } = "unknown";
    [JsonPropertyName("remote_nat_type")] public string RemoteNatType { get; set; } = "unknown";
    [JsonPropertyName("remote_has_ipv6")] public bool RemoteHasIpv6 { get; set; }
    [JsonPropertyName("remote_has_public_ipv4")] public bool RemoteHasPublicIpv4 { get; set; }
    [JsonPropertyName("remote_tun_detected")] public bool RemoteTunDetected { get; set; }
    [JsonPropertyName("remote_tun_interface")] public string RemoteTunInterface { get; set; } = string.Empty;
    [JsonPropertyName("remote_proxy_detected")] public bool RemoteProxyDetected { get; set; }
    [JsonPropertyName("remote_proxy_detail")] public string RemoteProxyDetail { get; set; } = string.Empty;
    [JsonPropertyName("same_lan_subnet_missed")] public bool SameLanSubnetMissed { get; set; }
    [JsonPropertyName("candidate_paths_count")] public uint CandidatePathsCount { get; set; }
    [JsonPropertyName("rtt_min_ms")] public uint RttMinMs { get; set; }
    [JsonPropertyName("rtt_avg_ms")] public uint RttAvgMs { get; set; }
    [JsonPropertyName("rtt_max_ms")] public uint RttMaxMs { get; set; }
    [JsonPropertyName("jitter_ms")] public uint JitterMs { get; set; }
    [JsonPropertyName("loss_percent")] public double LossPercent { get; set; }
    [JsonPropertyName("handshake_ms")] public uint HandshakeMs { get; set; }
    [JsonPropertyName("downlink_mbps")] public double DownlinkMbps { get; set; }
    [JsonPropertyName("probe_supported")] public bool ProbeSupported { get; set; } = true;
    [JsonPropertyName("host_target_fps")] public uint HostTargetFps { get; set; } = 45;
    [JsonPropertyName("host_dynamic_res")] public bool HostDynamicRes { get; set; } = true;
    [JsonPropertyName("host_screen_perm_ok")] public bool HostScreenPermOk { get; set; } = true;
    [JsonPropertyName("host_input_perm_ok")] public bool HostInputPermOk { get; set; } = true;
    [JsonPropertyName("host_active_streams")] public uint HostActiveStreams { get; set; }
}

public enum DiagHealthLevel
{
    Good,
    Warning,
    Critical
}

public sealed record DiagCheckItem(
    string Id,
    string CategoryTitle,
    DiagHealthLevel Level,
    string Headline,
    string PlainExplanation);

public sealed record EvaluatedLinkDiagnosis(
    DiagHealthLevel OverallLevel,
    string HeroTitle,
    string HeroSummary,
    string PunchFailureSummary,
    string LocalEnvBadge,
    string RemoteEnvBadge,
    string ActiveProxyBadge,
    bool ShowGuidesExpandedByDefault,
    IReadOnlyList<DiagCheckItem> Items);

public static class LinkDiagnosticsService
{
    public static string NatLabel(string natCode) => (natCode ?? string.Empty).ToLowerInvariant() switch
    {
        "cone" => L10nService.Instance.Get("diag.nat_cone", "Cone NAT (P2P Friendly)"),
        "multi_exit" => L10nService.Instance.Get("diag.nat_multi_exit", "Multiple IPv4 exits"),
        "symmetric" => L10nService.Instance.Get("diag.nat_symmetric", "Symmetric NAT4 (Strict)"),
        "udp_blocked" => L10nService.Instance.Get("diag.nat_udp_blocked", "No STUN replies"),
        _ => L10nService.Instance.Get("diag.nat_unknown", "Unknown")
    };

    public static string Ipv6Note(bool localV6, bool remoteV6)
    {
        if (!localV6 && !remoteV6) return L10nService.Instance.Get("diag.v6_note_both_missing");
        if (!localV6 && remoteV6) return L10nService.Instance.Get("diag.v6_note_local_missing");
        if (localV6 && !remoteV6) return L10nService.Instance.Get("diag.v6_note_remote_missing");
        return L10nService.Instance.Get("diag.v6_yes");
    }

    public static EvaluatedLinkDiagnosis Evaluate(LinkDiagReport report)
    {
        var l = L10nService.Instance;
        var localV6Str = report.LocalHasIpv6 ? l.Get("diag.v6_yes") : l.Get("diag.v6_no");
        var remoteV6Str = report.RemoteHasIpv6 ? l.Get("diag.v6_yes") : l.Get("diag.v6_no");
        var localBadge = l.Format("diag.env_local_badge", localV6Str, NatLabel(report.LocalNatType));
        var remoteBadge = l.Format("diag.env_remote_badge", remoteV6Str, NatLabel(report.RemoteNatType));

        var localProxyStr = (report.LocalTunDetected, report.LocalProxyDetected) switch
        {
            (true, true) => $"{report.LocalTunInterface} · {report.LocalProxyDetail}",
            (true, false) => report.LocalTunInterface,
            (false, true) => report.LocalProxyDetail,
            _ => string.Empty
        };
        var remoteProxyStr = (report.RemoteTunDetected, report.RemoteProxyDetected) switch
        {
            (true, true) => $"{report.RemoteTunInterface} · {report.RemoteProxyDetail}",
            (true, false) => report.RemoteTunInterface,
            (false, true) => report.RemoteProxyDetail,
            _ => string.Empty
        };
        var proxyBadge = (string.IsNullOrEmpty(localProxyStr), string.IsNullOrEmpty(remoteProxyStr)) switch
        {
            (false, false) => $"{l.Format("diag.proxy_side_local", localProxyStr)} · {l.Format("diag.proxy_side_remote", remoteProxyStr)}",
            (false, true) => localProxyStr,
            (true, false) => l.Format("diag.proxy_side_remote", remoteProxyStr),
            _ => string.Empty
        };

        if (!report.Ok)
        {
            var hint = report.LocalTunDetected
                ? l.Format("diag.fail_hint_tun", report.LocalTunInterface)
                : report.LocalProxyDetected
                    ? l.Format("diag.proxy_relay_detour_note", report.LocalProxyDetail)
                    : l.Get("diag.fail_hint_general");
            var punch = DiagnoseHolePunchFailure(report);
            var errText = string.IsNullOrWhiteSpace(report.Error) ? hint : $"{report.Error} — {hint}";
            return new EvaluatedLinkDiagnosis(
                DiagHealthLevel.Critical,
                l.Get("diag.fail_hero_title"),
                errText,
                punch.Headline,
                localBadge,
                remoteBadge,
                proxyBadge,
                true,
                Array.Empty<DiagCheckItem>());
        }

        var isRelay = string.Equals(report.LinkMode, "wan_relay", StringComparison.OrdinalIgnoreCase);
        var isLan = string.Equals(report.LinkMode, "lan", StringComparison.OrdinalIgnoreCase);
        var punchSummary = string.Empty;
        DiagCheckItem pathItem;
        if (isLan)
        {
            pathItem = new DiagCheckItem("path", l.Get("diag.cat_path"), DiagHealthLevel.Good,
                l.Get("diag.path_lan_title"), l.Get("diag.path_lan_desc"));
        }
        else if (!isRelay)
        {
            var modeTitle = report.IsIpv6 ? l.Get("diag.path_p2p_v6_title") : l.Get("diag.path_p2p_v4_title");
            var desc = l.Get("diag.path_p2p_desc");
            if (report.LocalTunDetected)
            {
                desc += " " + l.Format("diag.path_tun_note", report.LocalTunInterface);
            }
            if (report.RemoteTunDetected)
            {
                desc += " " + l.Format("diag.path_remote_tun_note", report.RemoteTunInterface);
            }
            pathItem = new DiagCheckItem("path", l.Get("diag.cat_path"), DiagHealthLevel.Good, modeTitle, desc);
        }
        else
        {
            var punch = DiagnoseHolePunchFailure(report);
            punchSummary = $"{punch.Headline} — {punch.Detail}";
            pathItem = new DiagCheckItem("path", l.Get("diag.cat_path"), punch.Level, punch.Headline, punch.Detail);
        }

        var rttSpread = report.RttMaxMs > report.RttMinMs ? report.RttMaxMs - report.RttMinMs : 0u;
        var severeJitter = report.LossPercent >= 2.0 || report.JitterMs >= 42 || rttSpread >= 95;
        var highRtt = report.RttAvgMs >= 125;
        var lowBw = report.ProbeSupported && report.DownlinkMbps > 0 && report.DownlinkMbps < 2.4;

        DiagCheckItem latencyItem;
        if (severeJitter)
        {
            latencyItem = new DiagCheckItem("latency", l.Get("diag.cat_lag"), DiagHealthLevel.Critical,
                l.Format("diag.lag_jitter_title", report.RttAvgMs, report.RttMaxMs),
                l.Format("diag.lag_jitter_desc", report.JitterMs, $"{report.LossPercent:F1}"));
        }
        else if (highRtt)
        {
            latencyItem = new DiagCheckItem("latency", l.Get("diag.cat_lag"), DiagHealthLevel.Warning,
                l.Format("diag.lag_high_rtt_title", report.RttAvgMs),
                l.Get("diag.lag_high_rtt_desc"));
        }
        else if (lowBw)
        {
            latencyItem = new DiagCheckItem("latency", l.Get("diag.cat_lag"), DiagHealthLevel.Warning,
                l.Format("diag.lag_low_bw_title", $"{report.DownlinkMbps:F1}"),
                l.Get("diag.lag_low_bw_desc"));
        }
        else
        {
            var bwText = report.DownlinkMbps > 0 ? $"{report.DownlinkMbps:F1} Mbps" : l.Get("diag.bw_sufficient");
            latencyItem = new DiagCheckItem("latency", l.Get("diag.cat_lag"), DiagHealthLevel.Good,
                l.Format("diag.lag_good_title", report.RttAvgMs, bwText),
                l.Format("diag.lag_good_desc", report.JitterMs));
        }

        var mbps = report.DownlinkMbps;
        DiagCheckItem clarityItem;
        if ((report.ProbeSupported && mbps >= 8.0 && !isRelay) || isLan)
        {
            clarityItem = new DiagCheckItem("clarity", l.Get("diag.cat_clarity"), DiagHealthLevel.Good,
                l.Get("diag.clarity_pred_uhd_title"), l.Get("diag.clarity_pred_uhd_desc"));
        }
        else if (!report.ProbeSupported || mbps >= 3.0)
        {
            clarityItem = new DiagCheckItem("clarity", l.Get("diag.cat_clarity"),
                isRelay && report.HostDynamicRes ? DiagHealthLevel.Warning : DiagHealthLevel.Good,
                isRelay ? l.Get("diag.clarity_pred_relay_ok_title") : l.Get("diag.clarity_pred_hd_title"),
                isRelay ? l.Get("diag.clarity_pred_relay_ok_desc") : l.Get("diag.clarity_pred_hd_desc"));
        }
        else
        {
            clarityItem = new DiagCheckItem("clarity", l.Get("diag.cat_clarity"), DiagHealthLevel.Warning,
                l.Format("diag.clarity_pred_low_title", $"{mbps:F1}"),
                l.Get("diag.clarity_pred_low_desc"));
        }

        var missingPerm = report.ProbeSupported && (!report.HostScreenPermOk || !report.HostInputPermOk);
        DiagCheckItem deviceItem;
        if (missingPerm)
        {
            deviceItem = new DiagCheckItem("device", l.Get("diag.cat_device"), DiagHealthLevel.Critical,
                l.Get("diag.dev_perm_missing_title"), l.Get("diag.dev_perm_missing_desc"));
        }
        else if (!report.ProbeSupported)
        {
            deviceItem = new DiagCheckItem("device", l.Get("diag.cat_device"), DiagHealthLevel.Good,
                l.Get("diag.dev_legacy_host_title"), l.Get("diag.dev_legacy_host_desc"));
        }
        else
        {
            var fpsCap = report.HostTargetFps > 0 ? report.HostTargetFps : 45u;
            deviceItem = new DiagCheckItem("device", l.Get("diag.cat_device"), DiagHealthLevel.Good,
                l.Format("diag.dev_good_title", fpsCap), l.Get("diag.dev_good_desc"));
        }

        var items = new[] { pathItem, latencyItem, clarityItem, deviceItem };
        var overall = DiagHealthLevel.Good;
        foreach (var it in items)
        {
            if (it.Level == DiagHealthLevel.Critical) { overall = DiagHealthLevel.Critical; break; }
            if (it.Level == DiagHealthLevel.Warning) overall = DiagHealthLevel.Warning;
        }

        string heroTitle, heroSummary;
        if (missingPerm) { heroTitle = l.Get("diag.hero_perm_title"); heroSummary = l.Get("diag.dev_perm_missing_desc"); }
        else if (report.SameLanSubnetMissed) { heroTitle = l.Get("diag.hero_missed_lan_title"); heroSummary = l.Get("diag.path_missed_lan_desc"); }
        else if (severeJitter) { heroTitle = l.Get("diag.hero_jitter_title"); heroSummary = latencyItem.PlainExplanation; }
        else if (lowBw || isRelay) { heroTitle = l.Get("diag.hero_relay_title"); heroSummary = pathItem.PlainExplanation; }
        else if (highRtt) { heroTitle = l.Get("diag.hero_high_rtt_title"); heroSummary = latencyItem.PlainExplanation; }
        else { heroTitle = l.Get("diag.hero_excellent_title"); heroSummary = l.Get("diag.hero_excellent_desc"); }

        var showGuides = isRelay || report.LocalTunDetected || report.LocalProxyDetected || report.RemoteTunDetected || report.RemoteProxyDetected;
        return new EvaluatedLinkDiagnosis(
            overall,
            heroTitle,
            heroSummary,
            punchSummary,
            localBadge,
            remoteBadge,
            proxyBadge,
            showGuides,
            items);
    }

    private static (string Headline, string Detail, DiagHealthLevel Level) DiagnoseHolePunchFailure(LinkDiagReport report)
    {
        var l = L10nService.Instance;
        if (report.SameLanSubnetMissed)
        {
            return (l.Get("diag.path_missed_lan_title"), l.Get("diag.path_missed_lan_desc"), DiagHealthLevel.Critical);
        }
        var v6 = Ipv6Note(report.LocalHasIpv6, report.RemoteHasIpv6);
        string headline, detail;
        if (report.LocalTunDetected && report.RemoteTunDetected)
        {
            headline = l.Get("diag.path_relay_both_tun_title");
            detail = l.Format("diag.path_relay_both_tun_desc", report.LocalTunInterface, report.RemoteTunInterface);
            if (!report.LocalHasIpv6 || !report.RemoteHasIpv6) detail += " " + v6;
        }
        else if (report.LocalTunDetected)
        {
            headline = l.Get("diag.path_relay_tun_title");
            detail = l.Format("diag.path_relay_tun_desc", report.LocalTunInterface);
            if (!report.LocalHasIpv6 || !report.RemoteHasIpv6) detail += " " + v6;
        }
        else if (report.RemoteTunDetected)
        {
            headline = l.Get("diag.path_relay_remote_tun_title");
            detail = l.Format("diag.path_relay_remote_tun_desc", report.RemoteTunInterface);
            if (!report.LocalHasIpv6 || !report.RemoteHasIpv6) detail += " " + v6;
        }
        else if (report.LocalNatType == "multi_exit" || report.RemoteNatType == "multi_exit")
        {
            headline = NatLabel("multi_exit");
            detail = l.Get("diag.punch_multi_exit_desc");
        }
        else if (report.LocalHasIpv6 && report.RemoteHasIpv6)
        {
            headline = l.Get("diag.punch_v6_blocked_title");
            detail = l.Get("diag.punch_v6_blocked_desc");
        }
        else if (report.LocalNatType == "udp_blocked" || report.RemoteNatType == "udp_blocked")
        {
            headline = l.Get("diag.punch_udp_blocked_title");
            detail = l.Format("diag.punch_udp_blocked_desc", v6);
        }
        else if (report.LocalNatType == "symmetric" && report.RemoteNatType == "symmetric")
        {
            headline = l.Get("diag.punch_both_sym_title");
            detail = l.Format("diag.punch_both_sym_desc", v6);
        }
        else if (report.RemoteNatType == "symmetric")
        {
            headline = l.Get("diag.punch_remote_sym_title");
            detail = l.Format("diag.punch_remote_sym_desc", v6);
        }
        else if (report.LocalNatType == "symmetric")
        {
            headline = l.Get("diag.punch_local_sym_title");
            detail = l.Format("diag.punch_local_sym_desc", v6);
        }
        else
        {
            headline = l.Get("diag.punch_unconfirmed_title");
            detail = l.Format("diag.punch_unconfirmed_desc", v6);
        }

        if (!report.LocalTunDetected && report.LocalProxyDetected)
        {
            detail += " " + l.Format("diag.proxy_relay_detour_note", report.LocalProxyDetail);
        }
        if (!report.RemoteTunDetected && report.RemoteProxyDetected)
        {
            detail += " " + l.Format("diag.proxy_remote_detour_note", report.RemoteProxyDetail);
        }
        return (headline, detail, DiagHealthLevel.Warning);
    }

    public static string BuildProxyDirectRulesSnippet(
        string coordUrl,
        string relayUrl,
        bool enablePublicFallback,
        IEnumerable<string>? directDomains = null,
        IEnumerable<string>? stunHosts = null)
    {
        var suffixes = new List<string>();
        foreach (var raw in directDomains ?? Array.Empty<string>())
        {
            var clean = (raw ?? string.Empty).Trim().ToLowerInvariant().TrimEnd('.');
            if (!string.IsNullOrEmpty(clean) && !suffixes.Contains(clean)) suffixes.Add(clean);
        }
        var lines = new List<string>
        {
            "# Tally Direct Rules (Clash / Mihomo / Surge)",
            "- PROCESS-NAME,TallyService.exe,DIRECT",
            "- PROCESS-NAME,Tally,DIRECT",
            "- PROCESS-NAME,Tally.exe,DIRECT",
            "- PROCESS-NAME,DingPin,DIRECT"
        };
        foreach (var s in suffixes)
        {
            lines.Add($"- DOMAIN-SUFFIX,{s},DIRECT");
        }
        var extra = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var raw in (coordUrl + "," + relayUrl).Split(new[] { ',', ';', ' ', '\t', '\n' }, StringSplitOptions.RemoveEmptyEntries))
        {
            if (Uri.TryCreate(raw.Trim(), UriKind.Absolute, out var uri) && !string.IsNullOrEmpty(uri.Host))
            {
                var h = uri.Host.TrimEnd('.').ToLowerInvariant();
                if (!suffixes.Any(s => h == s || h.EndsWith("." + s, StringComparison.Ordinal)))
                {
                    extra.Add(h);
                }
            }
        }
        if (enablePublicFallback) lines.Add("- DOMAIN-SUFFIX,iroh.link,DIRECT");
        foreach (var h in extra)
        {
            lines.Add(Uri.CheckHostName(h) == UriHostNameType.IPv4
                ? $"- IP-CIDR,{h}/32,DIRECT,no-resolve"
                : $"- DOMAIN,{h},DIRECT");
        }
        foreach (var stun in stunHosts ?? Array.Empty<string>())
        {
            var clean = (stun ?? string.Empty).Trim().ToLowerInvariant();
            if (!string.IsNullOrEmpty(clean)) lines.Add($"- DOMAIN,{clean},DIRECT");
        }
        return string.Join("\n", lines);
    }

    public static string BuildRouterAiPrompt(LinkDiagReport report, EvaluatedLinkDiagnosis eval)
    {
        var l = L10nService.Instance;
        var localV6 = report.LocalHasIpv6 ? l.Get("diag.v6_yes") : l.Get("diag.v6_no");
        var remoteV6 = report.RemoteHasIpv6 ? l.Get("diag.v6_yes") : l.Get("diag.v6_no");
        var localDesc = $"{localV6}, {NatLabel(report.LocalNatType)}";
        var remoteDesc = $"{remoteV6}, {NatLabel(report.RemoteNatType)}";
        var punchReason = string.IsNullOrWhiteSpace(eval.PunchFailureSummary) ? eval.HeroSummary : eval.PunchFailureSummary;
        var hostOs = string.IsNullOrWhiteSpace(report.HostOs) ? "Desktop" : report.HostOs;
        return l.Format("diag.router_ai_prompt_tpl", localDesc, hostOs, remoteDesc, punchReason);
    }

    public static string BuildProxyAiPrompt(
        EvaluatedLinkDiagnosis eval,
        LinkDiagReport? report = null,
        IEnumerable<string>? directDomains = null)
    {
        var l = L10nService.Instance;
        var detected = string.IsNullOrWhiteSpace(eval.ActiveProxyBadge) ? "System Proxy / TUN" : eval.ActiveProxyBadge;
        const string procList = "Tally.exe (macOS: Tally)";
        var onlyRemoteProxy = report != null
            && !report.LocalTunDetected && !report.LocalProxyDetected
            && (report.RemoteTunDetected || report.RemoteProxyDetected);
        var osLabel = onlyRemoteProxy
            ? (string.IsNullOrWhiteSpace(report!.HostOs) ? "Desktop" : report.HostOs)
            : "Windows";
        var domainList = (directDomains ?? Array.Empty<string>())
            .Select(d => (d ?? string.Empty).Trim().ToLowerInvariant().TrimEnd('.'))
            .Where(d => !string.IsNullOrEmpty(d))
            .Distinct()
            .Select(d => $"*.{d}")
            .ToArray();
        var summary = domainList.Length > 0 ? string.Join(", ", domainList) : "(configured Tally endpoints)";
        return l.Format("diag.proxy_ai_prompt_tpl", osLabel, detected, procList, summary);
    }

    public static string BuildCopyableReport(string targetLabel, LinkDiagReport report, EvaluatedLinkDiagnosis eval)
    {
        var lines = new List<string>
        {
            $"=== Tally {L10nService.Instance.Get("tab.link_diagnostics")} ==="
        };
        if (!string.IsNullOrWhiteSpace(targetLabel)) lines.Add(targetLabel);
        lines.Add($"[{eval.OverallLevel}] {eval.HeroTitle}");
        lines.Add(eval.HeroSummary);
        lines.Add($"{eval.LocalEnvBadge} | {eval.RemoteEnvBadge}");
        if (!string.IsNullOrWhiteSpace(eval.ActiveProxyBadge)) lines.Add($"Proxy/TUN: {eval.ActiveProxyBadge}");
        lines.Add("");
        foreach (var item in eval.Items)
        {
            lines.Add($"• [{item.CategoryTitle}] {item.Headline}");
            lines.Add($"  {item.PlainExplanation}");
        }
        if (report.Ok)
        {
            lines.Add("");
            var techParts = new List<string> { $"Test: {(report.IsLiveSession ? "live" : "standalone")}", $"Mode: {report.LinkMode}", $"Proto: {report.TransportProtocol}" };
            if (!string.IsNullOrWhiteSpace(report.RemoteAddr)) techParts.Add($"Remote: {report.RemoteAddr}");
            lines.Add(string.Join(" | ", techParts));
            if (!string.IsNullOrWhiteSpace(report.PathTrace)) lines.Add($"Path: {report.PathTrace}");
            lines.Add($"RTT: {report.RttMinMs}/{report.RttAvgMs}/{report.RttMaxMs} ms | Jitter: {report.JitterMs} ms | Loss: {report.LossPercent:F1}% | Downlink: {report.DownlinkMbps:F1} Mbps");
        }
        return string.Join("\n", lines);
    }
}
