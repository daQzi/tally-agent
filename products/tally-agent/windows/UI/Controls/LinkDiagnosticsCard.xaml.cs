using System;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.Services.Diagnostics;

namespace DingPin.Windows.UI.Controls;

public partial class LinkDiagnosticsCard : System.Windows.Controls.UserControl
{
    private RemoteHostController? _remoteHost;
    private LinkDiagReport? _lastReport;
    private EvaluatedLinkDiagnosis? _lastEval;
    private string _lastTargetLabel = string.Empty;

    public LinkDiagnosticsCard()
    {
        InitializeComponent();
        RefreshLocalizedText();
    }

    public void Bind(RemoteHostController remoteHost)
    {
        _remoteHost = remoteHost;
        UpdateConnectionState();
    }

    public void RefreshLocalizedText()
    {
        var l = L10nService.Instance;
        TitleText.Text = l.Get("tab.link_diagnostics", "Link Diagnostics");
        ModeDescText.Text = l.Get("diag.mode_probe_desc", "Runs a ~4-second encrypted speed & jitter check without disrupting active sessions.");
        StartTargetBtn.Content = l.Get("diag.start_btn", "Start Check");
        StartLiveBtn.Content = l.Get("diag.live_session_tag", "Check Live Link");
        CancelDiagBtn.Content = l.Get("btn.cancel", "Cancel");
        CopyRulesBtn.Content = l.Get("diag.btn_copy_proxy_rules", "Copy Direct Rules");
        CopyProxyAiBtn.Content = l.Get("diag.btn_copy_proxy_ai", "Copy Proxy AI Prompt");
        CopyRouterAiBtn.Content = l.Get("diag.btn_copy_router_ai", "Copy Router AI Prompt");
        CopyReportBtn.Content = l.Get("diag.copy_report_btn", "Copy Report");
    }

    public void UpdateConnectionState()
    {
        var connected = _remoteHost?.IsClientConnected == true;
        LiveTagText.Text = L10nService.Instance.Get("diag.live_session_tag", "Connected · Live Check");
        LiveTagText.Visibility = connected ? Visibility.Visible : Visibility.Collapsed;
        StartLiveBtn.Visibility = connected ? Visibility.Visible : Visibility.Collapsed;
    }

    private void SetRunningUi(bool running)
    {
        StartTargetBtn.IsEnabled = !running;
        StartLiveBtn.IsEnabled = !running;
        CancelDiagBtn.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        ProgressStatusText.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        if (running)
        {
            ProgressStatusText.Text = L10nService.Instance.Get("diag.stage_handshake", "Opening encrypted diagnostic channel...");
        }
    }

    private void OnStartLiveDiagClicked(object sender, RoutedEventArgs e)
    {
        if (_remoteHost == null) return;
        _lastTargetLabel = L10nService.Instance.Get("diag.live_session_tag", "Live Session");
        SetRunningUi(true);
        if (!_remoteHost.StartActiveLinkDiagnosis(OnDiagProgress, OnDiagResult))
        {
            SetRunningUi(false);
        }
    }

    private void OnStartTargetDiagClicked(object sender, RoutedEventArgs e)
    {
        if (_remoteHost == null) return;
        var target = TargetCodeBox.Text.Trim();
        if (string.IsNullOrEmpty(target)) return;
        _lastTargetLabel = target;
        SetRunningUi(true);
        if (!_remoteHost.StartTargetLinkDiagnosis(target, TargetPinBox.Password.Trim(), OnDiagProgress, OnDiagResult))
        {
            SetRunningUi(false);
        }
    }

    private void OnCancelDiagClicked(object sender, RoutedEventArgs e)
    {
        _remoteHost?.CancelLinkDiagnosis();
        SetRunningUi(false);
    }

    private void OnDiagProgress(string step)
    {
        Dispatcher.BeginInvoke(() =>
        {
            ProgressStatusText.Text = step switch
            {
                "handshake" => L10nService.Instance.Get("diag.stage_handshake", step),
                "path" => L10nService.Instance.Get("diag.stage_path", step),
                "latency" => L10nService.Instance.Get("diag.stage_latency", step),
                "bandwidth" => L10nService.Instance.Get("diag.stage_bandwidth", step),
                "summary" => L10nService.Instance.Get("diag.stage_summary", step),
                _ => step
            };
        });
    }

    private void OnDiagResult(string json)
    {
        Dispatcher.BeginInvoke(() =>
        {
            SetRunningUi(false);
            try
            {
                var rep = JsonSerializer.Deserialize<LinkDiagReport>(json);
                if (rep == null) return;
                var eval = LinkDiagnosticsService.Evaluate(rep);
                _lastReport = rep;
                _lastEval = eval;
                ResultPanel.Visibility = Visibility.Visible;
                HeroTitleText.Text = eval.HeroTitle;
                HeroSummaryText.Text = eval.HeroSummary;
                EnvBadgesText.Text = string.IsNullOrEmpty(eval.ActiveProxyBadge)
                    ? $"{eval.LocalEnvBadge}  |  {eval.RemoteEnvBadge}"
                    : $"{eval.LocalEnvBadge}  |  {eval.RemoteEnvBadge}  |  {eval.ActiveProxyBadge}";
                ChecksList.ItemsSource = eval.Items;
                var peerAddress = rep.LinkMode == "wan_relay" || string.IsNullOrEmpty(rep.RemoteAddr) ? "" : $" · {rep.RemoteAddr}";
                TechMetricsText.Text = rep.Ok
                    ? $"{rep.LinkMode} · {rep.TransportProtocol}{peerAddress} | RTT {rep.RttMinMs}/{rep.RttAvgMs}/{rep.RttMaxMs} ms · Jitter {rep.JitterMs} ms · Loss {rep.LossPercent:F1}% · {rep.DownlinkMbps:F1} Mbps"
                    : rep.Error;
            }
            catch
            {
            }
        });
    }

    private void OnCopyRulesClicked(object sender, RoutedEventArgs e)
    {
        var raw = DingPin.Windows.Bridge.DingPinTransportBridge.GetManagedNetworkEndpointsJson();
        var managed = raw is null
            ? new DingPin.Windows.Models.ManagedNetworkEndpoints()
            : (System.Text.Json.JsonSerializer.Deserialize<DingPin.Windows.Models.ManagedNetworkEndpoints>(raw) ?? new());
        CopyWithHint(LinkDiagnosticsService.BuildProxyDirectRulesSnippet(
            managed.CoordUrl,
            managed.RelayUrl,
            false,
            managed.DirectDomains,
            managed.StunHosts));
    }

    private void OnCopyProxyAiClicked(object sender, RoutedEventArgs e)
    {
        if (_lastEval == null) return;
        var raw = DingPin.Windows.Bridge.DingPinTransportBridge.GetManagedNetworkEndpointsJson();
        var managed = raw is null
            ? new DingPin.Windows.Models.ManagedNetworkEndpoints()
            : (System.Text.Json.JsonSerializer.Deserialize<DingPin.Windows.Models.ManagedNetworkEndpoints>(raw) ?? new());
        CopyWithHint(LinkDiagnosticsService.BuildProxyAiPrompt(_lastEval, _lastReport, managed.DirectDomains));
    }

    private void OnCopyRouterAiClicked(object sender, RoutedEventArgs e)
    {
        if (_lastReport == null || _lastEval == null) return;
        CopyWithHint(LinkDiagnosticsService.BuildRouterAiPrompt(_lastReport, _lastEval));
    }

    internal string ExportMetrics()
    {
        if (_lastReport is not { } report) return "";
        return $"diagnosis ok={report.Ok} rtt={report.RttAvgMs}ms jitter={report.JitterMs}ms " +
               $"loss={report.LossPercent:F1}% downlink={report.DownlinkMbps:F1}Mbps";
    }

    private void OnCopyReportClicked(object sender, RoutedEventArgs e)
    {
        if (_lastReport == null || _lastEval == null) return;
        CopyWithHint(LinkDiagnosticsService.BuildCopyableReport(_lastTargetLabel, _lastReport, _lastEval));
    }

    private void CopyWithHint(string text)
    {
        try
        {
            System.Windows.Clipboard.SetText(text);
            CopiedHintText.Text = L10nService.Instance.Get("diag.copied_btn", "Copied");
        }
        catch
        {
        }
    }
}
