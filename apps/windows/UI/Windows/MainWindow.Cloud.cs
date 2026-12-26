using System;
using System.Linq;
using System.Windows;
using DingPin.Windows.Models;
using DingPin.Windows.Services;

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
        AccountSettingsCard.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;

        var showGate = CanUseApp && LaunchIntro.Visibility != Visibility.Visible && _cloudAccount.RequiresLoginGate;
        CloudLoginGate.Visibility = showGate ? Visibility.Visible : Visibility.Collapsed;
        if (showGate)
        {
            TopNavigationBar.IsEnabled = false;
            MainContent.IsEnabled = false;
        }
        AccessGateChanged?.Invoke();

        if (!enabled) return;

        var user = _cloudAccount.User;
        var ent = _cloudAccount.Entitlement;
        var planBadge = _cloudAccount.IsPro ? "PRO" : "FREE";
        var displayName = !string.IsNullOrWhiteSpace(user?.DisplayName) ? user!.DisplayName : (user?.Identifier ?? "Tally Cloud");

        AccountProfileTitle.Text = $"{displayName}  [{planBadge}]";
        AccountHostQuotaBadge.Text = L10nService.Instance.Format(
            "settings.compact.bound_hosts",
            _cloudAccount.ActiveHostCount,
            _cloudAccount.EffectiveMaxBoundHosts);
        CloudLoginSubtitleText.Text = "四端共享账号 · 已连接 Tally 云服务";
        AccountProfileSubtitle.Text = !string.IsNullOrWhiteSpace(_cloudAccount.PlanExpiresAtText)
            ? $"Pro 有效期至 {_cloudAccount.PlanExpiresAtText}"
            : $"{user?.Identifier ?? ""}";

        var features = ent.Features ?? new EntitlementFeatures();
        var frozenHint = _cloudAccount.IsCurrentHostFrozen ? "（本机超出配额已冻结，请在账号页激活或升级 Pro）" : string.Empty;
        AccountQuotaSummaryText.Text =
            $"已绑定电脑：{_cloudAccount.ActiveHostCount} / {_cloudAccount.EffectiveMaxBoundHosts} 台{frozenHint}\n" +
            $"托管中继通道：{(features.ProRelay ? "Pro 托管中继已开启" : "Free（自动直连：局域网 / Tailscale / P2P）")}\n" +
            $"实时中继票据：{(_cloudAccount.RelayToken is not null ? "已签发并自动续租（55s TTL）" : "已自动同步账号 · 手机登录即可一键直连")}\n" +
            $"已同步设备：{_cloudAccount.SyncedDevices.Count} 台";

        AccountDevicesText.Text = _cloudAccount.SyncedDevices.Count == 0
            ? "暂未同步其他设备。"
            : string.Join("\n", _cloudAccount.SyncedDevices.Select(d =>
                $"• {d.DeviceName} ({d.Platform.ToUpperInvariant()} · {(d.IsFrozenOverQuota ? "超出配额已冻结" : (d.Online ? "在线" : "离线"))})"));
        AccountRedeemHistoryText.Text = _cloudAccount.RedeemHistory.Count == 0
            ? string.Empty
            : string.Join("\n", _cloudAccount.RedeemHistory.Take(5).Select(r => $"✓ {r.Code} · {r.RewardLabel}"));

        PromptHostQuotaExceededIfNeeded();
    }

    private string _selectedReplaceHostId = string.Empty;

    private void PromptHostQuotaExceededIfNeeded()
    {
        var info = _cloudAccount.PendingHostQuotaExceeded;
        if (info is null)
        {
            HostQuotaOverlay.Visibility = Visibility.Collapsed;
            return;
        }
        HostQuotaBodyText.Text = $"当前套餐最多绑定 {info.MaxBoundHosts} 台电脑。请选择一台要替换的旧电脑，或升级 Pro 解锁最多 4 台。";
        HostQuotaChoicesPanel.Children.Clear();
        _selectedReplaceHostId = info.ActiveHosts.FirstOrDefault(h => !h.Online)?.HostId
            ?? info.ActiveHosts.FirstOrDefault()?.HostId
            ?? string.Empty;

        foreach (var host in info.ActiveHosts)
        {
            var rb = new System.Windows.Controls.RadioButton
            {
                GroupName = "HostQuotaReplaceGroup",
                Content = $"{host.DisplayName} ({host.Platform.ToUpperInvariant()} · {(host.Online ? "在线" : "离线")})",
                IsChecked = host.HostId == _selectedReplaceHostId,
                Margin = new Thickness(0, 3, 0, 3),
                Tag = host.HostId
            };
            rb.Checked += (_, _) => _selectedReplaceHostId = host.HostId;
            HostQuotaChoicesPanel.Children.Add(rb);
        }
        HostQuotaReplaceBtn.IsEnabled = !string.IsNullOrEmpty(_selectedReplaceHostId);
        HostQuotaUpgradeBtn.Visibility = _cloudAccount.IsPro ? Visibility.Collapsed : Visibility.Visible;
        HostQuotaOverlay.Visibility = Visibility.Visible;
    }

    private void OnHostQuotaReplaceClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrEmpty(_selectedReplaceHostId)) return;
        HostQuotaOverlay.Visibility = Visibility.Collapsed;
        _ = _cloudAccount.ReplaceAndBindCurrentHostAsync(_selectedReplaceHostId);
    }

    private void OnHostQuotaUpgradeClicked(object sender, RoutedEventArgs e)
    {
        HostQuotaOverlay.Visibility = Visibility.Collapsed;
        _cloudAccount.DismissHostQuotaExceededPrompt();
        SwitchSection("settings");
        AccountDetailsExpander.IsExpanded = true;
    }

    private void OnHostQuotaDismissClicked(object sender, RoutedEventArgs e)
    {
        HostQuotaOverlay.Visibility = Visibility.Collapsed;
        _cloudAccount.DismissHostQuotaExceededPrompt();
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
}
