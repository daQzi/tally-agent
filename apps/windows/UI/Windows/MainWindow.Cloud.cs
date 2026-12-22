using System;
using System.Linq;
using System.Windows;
using DingPin.Windows.Models;

namespace DingPin.Windows.UI.Windows;

public partial class MainWindow
{
    private bool _cloudLoginIsRegister;

    private void InitializeCloudUi()
    {
        _cloudAccount.StateChanged += () => Dispatcher.BeginInvoke(RefreshCloudUi);
        RefreshCloudUi();
    }

    private void RefreshCloudUi()
    {
        var enabled = _cloudAccount.IsFeatureEnabled;
        AccountSettingsTab.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        SidebarAccountCard.Visibility = enabled && _cloudAccount.IsAuthenticated ? Visibility.Visible : Visibility.Collapsed;

        var showGate = CanUseApp && LaunchIntro.Visibility != Visibility.Visible && _cloudAccount.RequiresLoginGate;
        CloudLoginGate.Visibility = showGate ? Visibility.Visible : Visibility.Collapsed;
        if (showGate)
        {
            MainNavigation.IsEnabled = false;
            MainContent.IsEnabled = false;
        }

        if (!enabled) return;

        var user = _cloudAccount.User;
        var ent = _cloudAccount.Entitlement;
        var planBadge = _cloudAccount.IsPro ? "PRO" : "FREE";
        var displayName = !string.IsNullOrWhiteSpace(user?.DisplayName) ? user!.DisplayName : (user?.Identifier ?? "Tally Cloud");

        SidebarAccountNameText.Text = displayName;
        SidebarAccountPlanBadge.Text = planBadge;

        AccountProfileTitle.Text = $"{displayName}  [{planBadge}]";
        var serverHost = _cloudAccount.Config.NormalizedCloudUrl
            .Replace("https://", string.Empty, StringComparison.OrdinalIgnoreCase)
            .Replace("http://", string.Empty, StringComparison.OrdinalIgnoreCase);
        CloudLoginSubtitleText.Text = $"四端共享账号 · 已连接 Tally 服务器 {serverHost}";
        AccountProfileSubtitle.Text = !string.IsNullOrWhiteSpace(_cloudAccount.PlanExpiresAtText)
            ? $"Pro 有效期至 {_cloudAccount.PlanExpiresAtText} · 云端服务器 {serverHost}"
            : $"{user?.Identifier ?? ""} · 云端服务器 {serverHost}";

        var features = ent.Features ?? new EntitlementFeatures();
        var frozenHint = _cloudAccount.IsCurrentHostFrozen ? "（本机超出配额已冻结，请在账号页激活或升级 Pro）" : string.Empty;
        AccountQuotaSummaryText.Text =
            $"已绑定电脑：{_cloudAccount.ActiveHostCount} / {_cloudAccount.EffectiveMaxBoundHosts} 台{frozenHint}\n" +
            $"托管中继通道：{(features.ProRelay ? $"Pro 托管中继已开启（{serverHost}）" : "Free（自动直连：局域网 / Tailscale / P2P）")}\n" +
            $"实时中继票据：{(_cloudAccount.RelayToken is not null ? "已签发并自动续租（55s TTL）" : "已自动同步账号 · 手机登录即可一键直连")}\n" +
            $"已同步设备：{_cloudAccount.SyncedDevices.Count} 台";

        UseCloudManagedAiCheck.IsChecked = _settings.Current.UseTallyCloudManagedAi;
        UseCloudManagedSttCheck.IsChecked = _settings.Current.UseTallyCloudManagedStt;
        AccountDevicesText.Text = _cloudAccount.SyncedDevices.Count == 0
            ? "暂未同步其他设备。"
            : string.Join("\n", _cloudAccount.SyncedDevices.Select(d =>
                $"• {d.DeviceName} ({d.Platform.ToUpperInvariant()} · {(d.IsFrozenOverQuota ? "超出配额已冻结" : (d.Online ? "在线" : "离线"))})"));
        AccountRedeemHistoryText.Text = _cloudAccount.RedeemHistory.Count == 0
            ? string.Empty
            : string.Join("\n", _cloudAccount.RedeemHistory.Take(5).Select(r => $"✓ {r.Code} · {r.RewardLabel}"));

        PromptHostQuotaExceededIfNeeded();
    }

    private bool _showingHostQuotaPrompt;

    private void PromptHostQuotaExceededIfNeeded()
    {
        var info = _cloudAccount.PendingHostQuotaExceeded;
        if (info is null || _showingHostQuotaPrompt) return;
        _showingHostQuotaPrompt = true;
        try
        {
            var candidate = info.ActiveHosts.FirstOrDefault(h => !h.Online) ?? info.ActiveHosts.FirstOrDefault();
            var listSummary = string.Join("\n", info.ActiveHosts.Select(h => $"• {h.DisplayName} ({h.Platform.ToUpperInvariant()} · {(h.Online ? "在线" : "离线")})"));
            var message = candidate is not null
                ? $"当前账号已达电脑绑定上限（{info.MaxBoundHosts} 台）：\n{listSummary}\n\n点击「是」将替换「{candidate.DisplayName}」并绑定本机；点击「否」可暂不绑定或前往账号页兑换 Pro 解锁 4 台。"
                : $"当前账号已达电脑绑定上限（{info.MaxBoundHosts} 台）。请前往账号页解绑旧电脑或升级 Pro 解锁 4 台。";
            var result = MessageBox.Show(
                this,
                message,
                "已达账号绑定电脑上限",
                candidate is not null ? MessageBoxButton.YesNo : MessageBoxButton.OK,
                MessageBoxImage.Information);
            if (result == MessageBoxResult.Yes && candidate is not null)
            {
                _ = _cloudAccount.ReplaceAndBindCurrentHostAsync(candidate.HostId);
            }
            else
            {
                _cloudAccount.DismissHostQuotaExceededPrompt();
            }
        }
        finally
        {
            _showingHostQuotaPrompt = false;
        }
    }

    private void OnCloudLoginModeChanged(object sender, RoutedEventArgs e)
    {
        if (CloudConfirmPasswordRow is null || CloudLoginSubmitBtn is null) return;
        _cloudLoginIsRegister = CloudLoginRegisterRadio.IsChecked == true;
        CloudConfirmPasswordRow.Visibility = _cloudLoginIsRegister ? Visibility.Visible : Visibility.Collapsed;
        CloudLoginSubmitBtn.Content = _cloudLoginIsRegister ? "注册并进入工作台" : "登录并进入工作台";
        CloudLoginStatusText.Text = string.Empty;
    }

    private async void OnSubmitCloudLoginClicked(object sender, RoutedEventArgs e)
    {
        if (_cloudLoginIsRegister && CloudConfirmPasswordBox.Password != CloudPasswordBox.Password)
        {
            CloudLoginStatusText.Text = "两次输入的密码不一致。";
            return;
        }
        CloudLoginStatusText.Text = _cloudLoginIsRegister ? "正在注册账号…" : "正在登录…";
        try
        {
            if (_cloudLoginIsRegister)
                await _cloudAccount.RegisterWithPasswordAsync(CloudIdentifierBox.Text, CloudPasswordBox.Password);
            else
                await _cloudAccount.LoginWithPasswordAsync(CloudIdentifierBox.Text, CloudPasswordBox.Password);

            CloudLoginStatusText.Text = string.Empty;
            RefreshUpdateGate();
            RefreshCloudUi();
        }
        catch (Exception ex)
        {
            CloudLoginStatusText.Text = ex.Message;
        }
    }

    private async void OnRedeemCodeClicked(object sender, RoutedEventArgs e)
    {
        RedeemStatusText.Text = "正在核销卡密…";
        try
        {
            var resp = await _cloudAccount.RedeemCodeAsync(RedeemCodeBox.Text);
            RedeemCodeBox.Text = string.Empty;
            RedeemStatusText.Text = $"兑换成功：{resp.RewardLabel}（高速中继已热生效，手机端自动同步）";
            RefreshCloudUi();
        }
        catch (Exception ex)
        {
            RedeemStatusText.Text = ex.Message;
        }
    }

    private async void OnRefreshCloudAccountClicked(object sender, RoutedEventArgs e)
    {
        await _cloudAccount.SyncAccountStateSilentlyAsync();
        RefreshCloudUi();
    }

    private async void OnLogoutCloudAccountClicked(object sender, RoutedEventArgs e)
    {
        await _cloudAccount.LogoutAsync();
        RefreshUpdateGate();
        RefreshCloudUi();
    }

    private void OnCloudManagedOptionsChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.UseTallyCloudManagedAi = UseCloudManagedAiCheck.IsChecked == true;
        _settings.Current.UseTallyCloudManagedStt = UseCloudManagedSttCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnSidebarAccountClicked(object sender, RoutedEventArgs e)
    {
        SwitchSection("settings");
        SettingsTabs.SelectedItem = AccountSettingsTab;
    }

    private void OnStartSummaryModeClicked(object sender, RoutedEventArgs e)
    {
        StartDualLineListenMode(isLiveQa: false);
    }

    private void OnStartLiveQaModeClicked(object sender, RoutedEventArgs e)
    {
        StartDualLineListenMode(isLiveQa: true);
    }

    private void StartDualLineListenMode(bool isLiveQa)
    {
        _settings.Current.ListenMode = isLiveQa ? "interview" : "meeting";
        _settings.Current.SyncLiveQaToMobile = LiveQaSyncMobileCheck.IsChecked == true;
        _settings.Save();

        if (_listenEngine.Busy)
        {
            RefreshListenView();
            return;
        }

        var model = SelectedModel;
        if (!model.Installed)
        {
            ListenWorkspaceStatusText.Text = "尚未安装本地语音转写模型，请先在「设置 → 语音转写」下载或导入模型。";
            SwitchSection("settings");
            return;
        }

        _listenEngine.SelectSession(DingPin.Windows.Services.ListenEngine.Desktop);
        var shareToMobile = isLiveQa && LiveQaSyncMobileCheck.IsChecked == true;
        ListenWorkspaceStatusText.Text = isLiveQa
            ? "正在启动「实时解答（边听边答）」…"
            : "正在启动「会议总结（听完出纪要）」…";
        _ = _listenEngine.StartAsync(
            model,
            _settings.Current.ListenHotwords,
            study: false,
            microphone: true,
            autoFinish: true,
            share: shareToMobile);
        RefreshListenView();
    }

    private void OnStopListenWorkspaceClicked(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Busy)
        {
            _listenEngine.Stop(summarize: true);
            RefreshListenView();
        }
    }

    private void OnAskLiveQaNowClicked(object sender, RoutedEventArgs e)
    {
        if (!_listenEngine.IsListening) return;
        _ = _listenEngine.AskCopilotAsync(
            "结合刚刚对话内容，直接给出清晰、可直接口播的回答要点。",
            instruction: "Output concise bullet points in the user's language.");
        RefreshListenView();
    }
}
