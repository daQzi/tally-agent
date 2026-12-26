using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.Services.Service;
using DingPin.Windows.UI.Styles;

namespace DingPin.Windows.UI.Windows;

public partial class MainWindow : Window
{
    private readonly SettingsStore _settings;
    private readonly DpapiSecretStore _secrets;
    private readonly AgentHookService _agentHooks;
    private readonly RemoteHostController _remoteHost;
    private readonly CloudAccountService _cloudAccount;

    private bool _initializingControls = true;
    private UpdateReleaseInfo? _pendingUpdate;
    private bool _isUpdating;
    private UpdateReleaseInfo? _requiredUpdate;
    private bool _showLaunchUpdate;
    private bool _startupUpdateCheckComplete;
    private bool _hasRenderedContent;
    private string? _gateStatus;
    public bool CanRunBackground => _startupUpdateCheckComplete && _requiredUpdate is null;
    public bool CanUseApp => CanRunBackground && !_showLaunchUpdate;
    public event Action? UpdateCheckCompleted;
    public event Action? AccessGateChanged;
    public event Action<bool>? CapsuleVisibilityChanged;
    public event Action<bool>? CapsuleAutoTuckChanged;
    public event Action<bool>? CapsuleStealthChanged;

    private string? _lastQrPayloadRendered;
    private readonly DispatcherTimer _pairingRefreshTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private RemoteAccessWindow? _accessWindow;
    private RemoteAccessState? _serviceAccess;
    private bool _accessChangePending;
    private int _accessRevision;
    private ServicePairingState? _servicePairing;
    private bool _servicePairingLoading;
    private bool _connectionModesSaving;
    private int _versionClicks;
    private long _lastVersionClick;

    private sealed record ServicePairingState(string DeviceId, string Fingerprint, string Code, string FormattedCode, ushort Port, string Lan);
    private Action<bool>? _themeHandler;
    private Action? _agentSessionsHandler;
    private Action? _remoteChangedHandler;
    private PropertyChangedEventHandler? _l10nChangedHandler;

    internal MainWindow(
        SettingsStore settings,
        DpapiSecretStore secrets,
        AgentHookService agentHooks,
        RemoteHostController remoteHost,
        CloudAccountService cloudAccount)
    {
        InitializeComponent();
        _settings = settings;
        _secrets = secrets;
        _agentHooks = agentHooks;
        _remoteHost = remoteHost;
        _cloudAccount = cloudAccount;

        _agentSessionsHandler = () => Dispatcher.BeginInvoke(() =>
        {
            if (!IsVisible || WindowState == WindowState.Minimized) return;
            if (AgentPanel.IsVisible) RefreshAgentSessionsView();
            if (SettingsPanel.IsVisible && AgentHooksExpander?.IsExpanded == true) RefreshAgentHookRows();
        });
        _remoteChangedHandler = () => Dispatcher.BeginInvoke(RefreshRemoteView);
        _l10nChangedHandler = (_, _) => Dispatcher.BeginInvoke(RefreshLocalizedLabels);

        _agentHooks.SessionsChanged += _agentSessionsHandler;
        _remoteHost.StateChanged += _remoteChangedHandler;
        L10nService.Instance.PropertyChanged += _l10nChangedHandler;

        _pairingRefreshTimer.Tick += async (_, _) => await RefreshPairingDetailsAsync();
        RemotePanel.IsVisibleChanged += (_, _) => SyncPairingRefresh();
        PopulateInitialControls();
        SyncPairingRefresh();
        InitializeCloudUi();
        SwitchSection("agent");
        LinkDiagnosticsPanel.Bind(_remoteHost);
        RefreshAgentSessionsView();
        RefreshRemoteView();

        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyWindowTheme(this, ThemeService.Instance.IsCurrentlyDark);
            DwmThemeHelper.SetExcludeFromCapture(this, _settings.Current.HideInScreenShare);
        };
        _themeHandler = isDark => Dispatcher.BeginInvoke(() => DwmThemeHelper.ApplyWindowTheme(this, isDark));
        ThemeService.Instance.ThemeApplied += _themeHandler;
        LaunchIntro.Finished += RefreshUpdateGate;
        ContentRendered += (_, _) =>
        {
            _hasRenderedContent = true;
            RefreshLaunchIntro();
        };
        StateChanged += (_, _) =>
        {
            RefreshLaunchIntro();
            SyncPairingRefresh();
            if (IsVisible && WindowState != WindowState.Minimized)
            {
                RefreshAgentSessionsView();
                RefreshRemoteView();
            }
        };
        _requiredUpdate = UpdateService.LoadRequiredUpdate();
        RefreshUpdateGate();
        IsVisibleChanged += (_, _) =>
        {
            RefreshLaunchIntro();
            SyncPairingRefresh();
            if (IsVisible)
            {
                RefreshAgentSessionsView();
                RefreshRemoteView();
                RefreshUpdateGate();
            }
        };
        Closed += (_, _) =>
        {
            LaunchIntro.ResetWhileHidden();
            _pairingRefreshTimer.Stop();
            _accessWindow?.Hide();
            _accessWindow?.Close();
            if (_agentSessionsHandler is not null) _agentHooks.SessionsChanged -= _agentSessionsHandler;
            if (_remoteChangedHandler is not null) _remoteHost.StateChanged -= _remoteChangedHandler;
            if (_l10nChangedHandler is not null) L10nService.Instance.PropertyChanged -= _l10nChangedHandler;
            if (_themeHandler is not null)
            {
                ThemeService.Instance.ThemeApplied -= _themeHandler;
                _themeHandler = null;
            }
        };
    }

    private void RefreshLaunchIntro()
    {
        if (!IsVisible || WindowState == WindowState.Minimized)
        {
            LaunchIntro.ResetWhileHidden();
        }
        else if (_hasRenderedContent)
        {
            Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() =>
            {
                if (IsVisible && WindowState != WindowState.Minimized) LaunchIntro.Play();
            }));
        }
    }

    public void NavigateToAgent() => SwitchSection("agent");

    public void NavigateToSettings() => SwitchSection("settings");

    private void PopulateInitialControls()
    {
        _initializingControls = true;
        try
        {
            SelectComboTag(AppearanceCombo, _settings.Current.AppearanceMode switch
            {
                AppAppearanceMode.Light => "light",
                AppAppearanceMode.Dark => "dark",
                _ => "system"
            });
            SelectComboTag(LanguageCombo, _settings.Current.LanguageCode);
            SelectComboTag(UpdateChannelCombo, _settings.Current.UpdateChannel);
            SelfHostNetworkRow.Visibility = _cloudAccount.IsFeatureEnabled ? Visibility.Collapsed : Visibility.Visible;
            CurrentVersionLabel.Text = L10nService.Instance.Format("update.current_version", UpdateService.GetCurrentVersion());

            HideNotificationDetailsCheck.IsChecked = _settings.Current.HideNotificationDetails;
            PauseAllWatchAlertsCheck.IsChecked = _settings.Current.WatchAlertsPaused;
            AgentAutoInstallCheck.IsChecked = _settings.Current.AgentHooks.AutoInstallDetectedAgents;
            NotifyOnCompletionCheck.IsChecked = _settings.Current.AgentHooks.NotifyOnCompletion;
            AlwaysExternalPushCheck.IsChecked = _settings.Current.AgentHooks.AlwaysDispatchExternalPush;
            SelectComboTag(PresenceAwayCombo, _settings.Current.AgentHooks.PresenceAwaySeconds.ToString());
            SelectComboTag(WebhookProviderCombo, _settings.Current.WebhookProvider switch
            {
                WebhookProviderKind.Feishu => "feishu",
                WebhookProviderKind.WeCom => "wecom",
                WebhookProviderKind.Bark => "bark",
                WebhookProviderKind.Telegram => "telegram",
                WebhookProviderKind.Ntfy => "ntfy",
                WebhookProviderKind.GenericJson => "generic",
                _ => "disabled"
            });
            SelectComboTag(ExternalLinkModeCombo, _settings.Current.AgentHooks.ExternalPushLinkMode switch
            {
                ExternalPushLinkMode.Disabled => "disabled",
                _ => "appScheme"
            });
            WebhookUrlBox.Text = _settings.Current.WebhookUrl;
            WebhookChatIdBox.Text = _settings.Current.WebhookTelegramChatId;
            UpdateWebhookVisibility();

            LaunchAtLoginCheck.IsChecked = _settings.Current.LaunchAtLogin;
            OpenHomeOnLaunchCheck.IsChecked = _settings.Current.OpenHomeOnLaunch;
            AutoStartRemoteHostCheck.IsChecked = _settings.Current.AutoStartRemoteHost;
            CapsuleVisibleCheck.IsChecked = _settings.Current.CapsuleVisible;
            CapsuleAlertPeekCheck.IsChecked = _settings.Current.CapsuleAlertPeekEnabled;
            AutoDismissOnFocusCheck.IsChecked = _settings.Current.AutoDismissAlertsOnFocus;
            CapsuleAutoTuckCheck.IsChecked = _settings.Current.CapsuleAutoTuck;
            HideInScreenShareCheck.IsChecked = _settings.Current.HideInScreenShare;
            AllowRemoteControlCheck.IsChecked = _settings.Current.AllowRemoteControl;
            AllowRemoteTerminalCheck.IsChecked = _settings.Current.AllowRemoteTerminal;
            AllowRemoteFilesCheck.IsChecked = _settings.Current.AllowRemoteFiles;
            AllowUnlimitedDirectQualityCheck.IsChecked = _settings.Current.AllowUnlimitedDirectQuality;
            DingPinNetworkCheck.IsChecked = _settings.Current.AllowDingPinNetwork;
            TailscaleCheck.IsChecked = _settings.Current.AllowTailscale;
            KeepAwakeCheck.IsChecked = _settings.Current.KeepAwake;
            HeaderCapsuleToggleBtn.Content = _settings.Current.CapsuleVisible ? "胶囊开" : "胶囊关";
        }
        finally
        {
            _initializingControls = false;
        }
    }

    private static void SelectComboTag(System.Windows.Controls.ComboBox combo, string tag)
    {
        foreach (ComboBoxItem item in combo.Items)
        {
            if (string.Equals(item.Tag?.ToString(), tag, StringComparison.OrdinalIgnoreCase))
            {
                combo.SelectedItem = item;
                return;
            }
        }
        if (combo.Items.Count > 0) combo.SelectedIndex = 0;
    }

    private void RefreshLocalizedLabels()
    {
        CurrentVersionLabel.Text = L10nService.Instance.Format("update.current_version", UpdateService.GetCurrentVersion());
        LinkDiagnosticsPanel.RefreshLocalizedText();
        if (SettingsPanel.IsVisible && NetworkDiagExpander.IsExpanded) RefreshServiceStatusUi();
        RefreshRemoteView();
    }

    private void RefreshAgentSessionsView()
    {
        if (AgentSessionsPanel == null) return;
        var sessions = _agentHooks.GetSessionsSnapshot();
        var pending = sessions.Count(s => s.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed);
        var running = sessions.Count(s => s.Phase == AgentHookPhase.Working);
        var muted = _settings.Current.IsAlertsMutedNow;

        AgentSummaryBadgeText.Text = muted
            ? "提醒已静音"
            : pending > 0 ? $"{pending} 条待处理 · 共 {sessions.Count} 个会话"
            : running > 0 ? $"{running} 个运行中 · 共 {sessions.Count} 个会话"
            : sessions.Count == 0 ? "等待 Agent 会话" : $"{sessions.Count} 个活跃会话";
        MuteAlertsBtn.Content = muted ? "恢复提醒" : "静音 30m";
        MarkAllHandledBtn.Visibility = pending > 0 ? Visibility.Visible : Visibility.Collapsed;
        AgentEmptyHint.Visibility = sessions.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

        AgentSessionsPanel.Children.Clear();
        foreach (var session in sessions.Take(20))
        {
            var isUrgent = session.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed;
            var border = new Border
            {
                Background = (Brush)FindResource("DpElevatedBrush"),
                BorderBrush = (Brush)FindResource(isUrgent ? "DpLiveVermilionBrush" : "DpBorderBrush"),
                BorderThickness = isUrgent ? new Thickness(3, 1, 1, 1) : new Thickness(1),
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(11, 9, 11, 9),
                Margin = new Thickness(0, 4, 0, 4)
            };

            var stack = new StackPanel();
            var phaseTag = session.Phase switch
            {
                AgentHookPhase.NeedsAttention => "待确认",
                AgentHookPhase.Failed => "异常",
                AgentHookPhase.Completed => "已完成",
                AgentHookPhase.Working => "运行中",
                _ => "空闲"
            };
            stack.Children.Add(new TextBlock
            {
                Text = $"{session.Agent.DisplayName()}  ·  {session.ProjectName}  ·  {phaseTag}  ·  {session.UpdatedAtUtc.ToLocalTime():HH:mm:ss}",
                FontSize = 11,
                Foreground = (Brush)FindResource(isUrgent ? "DpLiveVermilionBrush" : "DpMutedBrush"),
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            stack.Children.Add(new TextBlock
            {
                Text = session.Headline,
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 3, 0, 2),
                TextWrapping = TextWrapping.Wrap
            });
            if (!string.IsNullOrWhiteSpace(session.Detail))
            {
                stack.Children.Add(new TextBlock
                {
                    Text = session.Detail,
                    FontSize = 11.5,
                    Foreground = (Brush)FindResource("DpMutedBrush"),
                    TextWrapping = TextWrapping.Wrap,
                    MaxHeight = 56,
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
            }

            var actions = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Margin = new Thickness(0, 7, 0, 0)
            };
            var captured = session;
            var jumpBtn = new Button
            {
                Content = "定位会话",
                Style = (Style)FindResource(isUrgent ? "FluidPrimaryButtonStyle" : "FluidGhostButtonStyle"),
                Padding = new Thickness(10, 4, 10, 4),
                Margin = new Thickness(0, 0, 6, 0),
                FontSize = 11.5
            };
            jumpBtn.Click += (_, _) =>
            {
                _agentHooks.ActivateSessionWindow(captured);
                _agentHooks.MarkSessionHandled(captured.SessionId);
            };
            actions.Children.Add(jumpBtn);

            if (isUrgent)
            {
                var doneBtn = new Button
                {
                    Content = "已处理",
                    Style = (Style)FindResource("FluidGhostButtonStyle"),
                    Padding = new Thickness(10, 4, 10, 4),
                    FontSize = 11.5
                };
                doneBtn.Click += (_, _) => _agentHooks.MarkSessionHandled(captured.SessionId);
                actions.Children.Add(doneBtn);
            }

            stack.Children.Add(actions);
            border.Child = stack;
            AgentSessionsPanel.Children.Add(border);
        }
    }

    private DingPinServiceStatus _cachedServiceStatus = DingPinServiceStatus.NotInstalled;

    private void SyncPairingRefresh()
    {
        var needPoll = IsVisible &&
            (RemotePanel.IsVisible || (SettingsPanel.IsVisible && NetworkDiagExpander.IsExpanded)) &&
            WindowState != WindowState.Minimized;
        if (!needPoll && _cachedServiceStatus == DingPinServiceStatus.NotInstalled)
        {
            _pairingRefreshTimer.Stop();
            return;
        }
        if (_pairingRefreshTimer.IsEnabled) return;
        _pairingRefreshTimer.Start();
        _ = RefreshPairingDetailsAsync();
    }

    private bool _bindingCodeRequestInFlight;
    private string _cachedTailscaleAddress = string.Empty;
    private int _hookRowsScanVersion;

    private async Task RefreshPairingDetailsAsync()
    {
        if (_servicePairingLoading || _connectionModesSaving || _accessChangePending) return;
        _servicePairingLoading = true;
        var revision = _accessRevision;
        try
        {
            var tailscale = await Task.Run(DingPinTransportBridge.GetTailscaleAddress);
            var status = await Task.Run(WindowsServiceManager.QueryStatus);
            if (revision != _accessRevision) return;
            _cachedTailscaleAddress = tailscale;
            _cachedServiceStatus = status;
            if (status == DingPinServiceStatus.Running)
            {
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                var reply = await WindowsServiceManager.SendPipeCommandAsync("""{"cmd":"status"}""", ct: timeout.Token);
                if (revision != _accessRevision) return;
                if (!string.IsNullOrEmpty(reply))
                {
                    using var doc = JsonDocument.Parse(reply);
                    var state = doc.RootElement;
                    _serviceAccess = ReadAccess(state);
                    if (state.GetProperty("isRunning").GetBoolean())
                    {
                        _servicePairing = new ServicePairingState(
                            state.TryGetProperty("deviceId", out var id) ? id.GetString() ?? "" : "",
                            state.TryGetProperty("fingerprint", out var fp) ? fp.GetString() ?? "" : "",
                            state.GetProperty("deviceCode").GetString() ?? "",
                            state.GetProperty("formattedCode").GetString() ?? "—",
                            state.GetProperty("boundPort").GetUInt16(),
                            state.TryGetProperty("lanIp", out var lan) ? lan.GetString() ?? "" : "");
                        if (RemotePanel.IsVisible)
                        {
                            var sharedPin = await Task.Run(_settings.ReadStoredAccessPin);
                            if (!string.IsNullOrEmpty(sharedPin)) _settings.Current.SavedAccessPin = sharedPin;
                        }
                    }
                    else
                    {
                        _servicePairing = null;
                    }
                }
                else
                {
                    _servicePairing = null;
                }
            }
            else
            {
                _servicePairing = null;
                _serviceAccess = null;
            }
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or KeyNotFoundException)
        {
            _servicePairing = null;
        }
        finally
        {
            _servicePairingLoading = false;
            if (RemotePanel.IsVisible || (SettingsPanel.IsVisible && NetworkDiagExpander.IsExpanded))
                RefreshRemoteView();
            else
                RefreshAccessNotice();
        }
    }

    private static RemoteAccessState? ReadAccess(JsonElement state)
    {
        if (state.TryGetProperty("access", out var access)) return access.Deserialize<RemoteAccessState>();
        return state.TryGetProperty("isClientConnected", out var connected)
            ? new RemoteAccessState(connected.GetBoolean(), "", null, false, false, false) : null;
    }

    private RemoteAccessState RefreshAccessNotice()
    {
        var state = _serviceAccess ?? _remoteHost.AccessState;
        AccessPausedPanel.Visibility = state.Paused ? Visibility.Visible : Visibility.Collapsed;
        if (state.Connected)
        {
            if (_accessWindow == null)
            {
                _accessWindow = new RemoteAccessWindow();
                _accessWindow.StopRequested += () => _ = SetRemoteAccessAsync(false);
            }
            _accessWindow.Present(state);
        }
        else _accessWindow?.Hide();
        return state;
    }

    private async Task SetRemoteAccessAsync(bool enabled)
    {
        if (_accessChangePending) return;
        ++_accessRevision;
        if (_serviceAccess != null)
        {
            _accessChangePending = true;
            try
            {
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(4));
                var reply = await WindowsServiceManager.SendPipeCommandAsync(enabled ? """{"cmd":"start_host"}""" : """{"cmd":"stop_host"}""", ct: timeout.Token);
                using var doc = JsonDocument.Parse(reply ?? "{}");
                if (ReadAccess(doc.RootElement) is not { } access || (!enabled && access.Connected) || (enabled && access.Paused))
                {
                    ShowAccessError();
                    return;
                }
                _serviceAccess = access;
                _servicePairing = null;
            }
            catch (Exception e) when (e is JsonException or InvalidOperationException) { ShowAccessError(); return; }
            finally { _accessChangePending = false; }
        }
        else if (enabled) _remoteHost.ResumeAccess();
        else _remoteHost.PauseAccess();
        RefreshRemoteView();
    }

    private static void ShowAccessError() => MessageBox.Show(L10nService.Instance["remote.access.change_failed"],
        "Tally Agent", MessageBoxButton.OK, MessageBoxImage.Warning);

    private async void OnResumeRemoteAccess(object sender, RoutedEventArgs e) => await SetRemoteAccessAsync(true);

    private void RefreshRemoteView()
    {
        var access = RefreshAccessNotice();
        if (!IsVisible || WindowState == WindowState.Minimized) return;
        var allowDingPin = _settings.Current.AllowDingPinNetwork;
        var allowTailscale = _settings.Current.AllowTailscale;
        var tailscale = _cachedTailscaleAddress;
        var port = _servicePairing?.Port ?? _remoteHost.BoundPort;
        var code = _servicePairing?.Code ?? _remoteHost.DeviceCode;
        var pin = _servicePairing is not null ? _settings.Current.SavedAccessPin : _remoteHost.AccessPin;
        var formattedCode = _servicePairing?.FormattedCode ?? _remoteHost.FormattedCode;
        var address = tailscale.Contains(':') ? $"[{tailscale}]" : tailscale;
        var l10n = L10nService.Instance;

        RemoteHostStatusText.Text = access.Paused ? l10n["remote.access.paused"] :
            _servicePairing is not null ? l10n.Format("settings.remote.service_started", port) : _remoteHost.StatusText;
        TailscaleAddressText.Text = tailscale.Length == 0 ? l10n["connection.tailscale_missing"] : $"{address}:{(port > 0 ? port : 39481)}";
        DingPinNetworkCheck.IsEnabled = !_connectionModesSaving;
        TailscaleCheck.IsEnabled = !_connectionModesSaving && (allowTailscale || tailscale.Length > 0);
        DeviceCodeText.Text = allowDingPin ? formattedCode : "—";
        AccessPinText.Text = port != 0 && pin.Length > 0 ? pin : "------";
        QrHintLabel.Text = l10n.Format("settings.remote.qr_hint", port > 0 ? port : 39481);
        LinkDiagnosticsPanel.UpdateConnectionState();
        PrivacyCurtainBtn.Content = _remoteHost.IsPrivacyCurtainActive
            ? l10n["settings.remote.privacy_exit"]
            : l10n["settings.remote.privacy_btn"];
        var hostRunning = _servicePairing is not null || _remoteHost.IsRunning;
        RemoteHostPowerBtn.Content = hostRunning ? "暂停远控" : "开启远控";

        if (!_bindingCodeRequestInFlight &&
            _cloudAccount.IsAuthenticated &&
            string.IsNullOrEmpty(_cloudAccount.LatestBindingCode) &&
            _remoteHost.EndpointId.Length == 64)
        {
            _bindingCodeRequestInFlight = true;
            _ = _cloudAccount.CreateHostBindingCodeAsync().ContinueWith(
                _ => Dispatcher.BeginInvoke(() => _bindingCodeRequestInFlight = false));
        }
        var payload = RemoteHostController.BuildPairingUri(
                _servicePairing?.DeviceId ?? _remoteHost.DeviceId, _servicePairing?.Fingerprint ?? _remoteHost.PairingFingerprint, code, pin,
                _servicePairing?.Lan ?? _remoteHost.LanIp, tailscale, port, allowDingPin, allowTailscale,
                _cloudAccount.LatestBindingCode);
        PairingQrFrame.Visibility = payload.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (payload.Length == 0)
        {
            QrHintLabel.Text = access.Paused ? l10n["remote.access.paused"] : !allowDingPin && (!allowTailscale || tailscale.Length == 0)
                ? l10n["connection.no_modes"] : l10n["connection.qr_waiting"];
            PairingQrImage.Source = null;
            _lastQrPayloadRendered = null;
        }
        else if (_lastQrPayloadRendered != payload || PairingQrImage.Source is null)
        {
            PairingQrImage.Source = _remoteHost.GenerateQrBitmap(payload);
            _lastQrPayloadRendered = payload;
        }
        if (payload.Length > 0 && allowDingPin && allowTailscale && tailscale.Length > 0)
            QrHintLabel.Text = l10n["connection.qr_both"];
    }

    private void OnOpenNetworkSettingsClicked(object sender, RoutedEventArgs e)
    {
        var dialog = new NetworkOperationsWindow(BuildDiagnosticLogAsync) { Owner = this };
        if (dialog.ShowDialog() == true) SwitchSection("remote");
    }

    private void OnVersionClicked(object sender, RoutedEventArgs e)
    {
        var now = Environment.TickCount64;
        if (now - _lastVersionClick >= 2000) _versionClicks = 0;
        _lastVersionClick = now;
        if (++_versionClicks != 10) return;
        _versionClicks = 0;
        var dialog = new NetworkOperationsWindow(BuildDiagnosticLogAsync) { Owner = this };
        if (dialog.ShowDialog() == true) SwitchSection("remote");
    }

    private async Task<string> BuildDiagnosticLogAsync()
    {
        var serviceStatus = WindowsServiceManager.QueryStatus();
        var lines = new List<string>
        {
            $"Tally Agent {UpdateService.GetCurrentVersion()} · Windows {Environment.OSVersion.Version}",
            DateTimeOffset.UtcNow.ToString("O"),
            $"host_running={(_servicePairing is { Port: > 0 } || _remoteHost.IsRunning)}",
            $"service={serviceStatus}",
            LinkDiagnosticsPanel.ExportMetrics()
        };
        lines.AddRange(_remoteHost.ConnectionLogSnapshot());
        if (serviceStatus == DingPinServiceStatus.Running)
        {
            var reply = await WindowsServiceManager.SendPipeCommandAsync("""{"cmd":"diagnostic_log"}""");
            if (reply is not null)
            {
                try { lines.AddRange(JsonSerializer.Deserialize<string[]>(reply) ?? Array.Empty<string>()); }
                catch (JsonException) { lines.Add("background_service_log=unavailable"); }
            }
            else
            {
                lines.Add("background_service_log=unavailable");
            }
        }
        return string.Join(Environment.NewLine, lines) + Environment.NewLine;
    }

    private void SwitchSection(string section)
    {
        AgentPanel.Visibility = section == "agent" ? Visibility.Visible : Visibility.Collapsed;
        RemotePanel.Visibility = section == "remote" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanel.Visibility = section == "settings" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "agent") RefreshAgentSessionsView();
        if (section == "settings")
        {
            RefreshCloudUi();
            if (AgentHooksExpander.IsExpanded) RefreshAgentHookRows();
            if (NetworkDiagExpander.IsExpanded)
            {
                RefreshServiceStatusUi();
                SyncPairingRefresh();
            }
        }
        if (section == "remote")
        {
            SyncPairingRefresh();
            RefreshRemoteView();
        }

        var btns = new[] { TopNavAgentBtn, TopNavRemoteBtn, TopNavSettingsBtn };
        foreach (var btn in btns)
        {
            var active = string.Equals(btn.Tag?.ToString(), section, StringComparison.OrdinalIgnoreCase);
            FluidAttachedProps.SetIsActive(btn, active);
        }
    }

    private void OnNavClicked(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button btn && btn.Tag is string tag)
        {
            SwitchSection(tag);
        }
    }

    private void OnAutoInstallAgentsClicked(object sender, RoutedEventArgs e)
    {
        if (Application.Current is App app) _ = app.ConfigureDetectedAgentsAsync();
    }

    private void OnMuteAlertsClicked(object sender, RoutedEventArgs e)
    {
        if (_settings.Current.IsAlertsMutedNow)
            _settings.Current.AlertsMutedUntilUtc = null;
        else
            _settings.Current.AlertsMutedUntilUtc = DateTimeOffset.UtcNow.AddMinutes(30);
        _settings.Save();
        RefreshAgentSessionsView();
    }

    private void OnMarkAllHandledClicked(object sender, RoutedEventArgs e)
    {
        _agentHooks.MarkAllSessionsHandled();
        RefreshAgentSessionsView();
    }

    private void OnHeaderCapsuleToggleClicked(object sender, RoutedEventArgs e)
    {
        var next = !_settings.Current.CapsuleVisible;
        _settings.Current.CapsuleVisible = next;
        _settings.Save();
        SyncCapsuleVisible(next);
        CapsuleVisibilityChanged?.Invoke(next);
    }

    private async void OnToggleRemoteHostPowerClicked(object sender, RoutedEventArgs e)
    {
        var running = _servicePairing is not null || _remoteHost.IsRunning;
        await SetRemoteAccessAsync(!running);
    }

    private void OnCapsuleBehaviorChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.CapsuleAlertPeekEnabled = CapsuleAlertPeekCheck.IsChecked == true;
        _settings.Current.AutoDismissAlertsOnFocus = AutoDismissOnFocusCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnRemoteToolsPolicyChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.AllowRemoteTerminal = AllowRemoteTerminalCheck.IsChecked == true;
        _settings.Current.AllowRemoteFiles = AllowRemoteFilesCheck.IsChecked == true;
        _settings.Current.AllowUnlimitedDirectQuality = AllowUnlimitedDirectQualityCheck.IsChecked == true;
        _settings.Save();
        _remoteHost.OnRemoteControlChanged();
    }

    private void OnJumpToNetworkSettingsClicked(object sender, RoutedEventArgs e)
    {
        SwitchSection("settings");
        NetworkDiagExpander.IsExpanded = true;
        NetworkDiagExpander.BringIntoView();
    }

    private void OnAgentHooksExpanded(object sender, RoutedEventArgs e)
    {
        RefreshAgentHookRows();
    }

    private void OnNetworkDiagExpanded(object sender, RoutedEventArgs e)
    {
        RefreshServiceStatusUi();
        SyncPairingRefresh();
    }

    private void OnCopyDeviceCodeClicked(object sender, RoutedEventArgs e)
    {
        var code = _servicePairing?.Code ?? _remoteHost.DeviceCode;
        if (_settings.Current.AllowDingPinNetwork && !string.IsNullOrEmpty(code))
            System.Windows.Clipboard.SetText(code);
    }

    private async void OnRotatePinClicked(object sender, RoutedEventArgs e)
    {
        if (WindowsServiceManager.QueryStatus() == DingPinServiceStatus.Running)
        {
            await WindowsServiceManager.SendPipeCommandAsync("""{"cmd":"rotate_pin"}""");
            await RefreshPairingDetailsAsync();
        }
        else
        {
            _remoteHost.RotatePin();
        }
    }

    private async void OnConnectionModesChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls || _connectionModesSaving || !CanRunBackground) return;
        var previousDingPin = _settings.Current.AllowDingPinNetwork;
        var previousTailscale = _settings.Current.AllowTailscale;
        _settings.Current.AllowDingPinNetwork = DingPinNetworkCheck.IsChecked == true;
        _settings.Current.AllowTailscale = TailscaleCheck.IsChecked == true;
        _settings.Save();
        _settings.Flush();

        if (WindowsServiceManager.QueryStatus() != DingPinServiceStatus.Running)
        {
            _remoteHost.StopHost();
            _remoteHost.StartHost();
            RefreshRemoteView();
            return;
        }

        _connectionModesSaving = true;
        RefreshRemoteView();
        var reply = await WindowsServiceManager.SendPipeCommandAsync("""{"cmd":"connection_modes_changed"}""");
        var applied = false;
        if (!string.IsNullOrEmpty(reply))
        {
            try
            {
                using var doc = JsonDocument.Parse(reply);
                var state = doc.RootElement;
                applied = state.TryGetProperty("allowDingPinNetwork", out var dingPin) &&
                    state.TryGetProperty("allowTailscale", out var tailscale) &&
                    dingPin.GetBoolean() == _settings.Current.AllowDingPinNetwork &&
                    tailscale.GetBoolean() == _settings.Current.AllowTailscale;
            }
            catch (Exception ex) when (ex is JsonException or InvalidOperationException) { }
        }
        if (!applied)
        {
            _settings.Current.AllowDingPinNetwork = previousDingPin;
            _settings.Current.AllowTailscale = previousTailscale;
            _settings.Save();
            _settings.Flush();
            _initializingControls = true;
            DingPinNetworkCheck.IsChecked = previousDingPin;
            TailscaleCheck.IsChecked = previousTailscale;
            _initializingControls = false;
            await WindowsServiceManager.SendPipeCommandAsync("""{"cmd":"connection_modes_changed"}""");
        }
        _connectionModesSaving = false;
        await RefreshPairingDetailsAsync();
        if (!applied)
            System.Windows.MessageBox.Show(L10nService.Instance["connection.apply_failed"], Title,
                MessageBoxButton.OK, MessageBoxImage.Warning);
    }

    private void OnRemoteToggleChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.AllowRemoteControl = AllowRemoteControlCheck.IsChecked == true;
        _remoteHost.OnRemoteControlChanged();
        _settings.Save();
    }

    private void OnKeepAwakeChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _remoteHost.SetKeepAwake(KeepAwakeCheck.IsChecked == true);
    }

    private void OnTogglePrivacyClicked(object sender, RoutedEventArgs e)
    {
        _remoteHost.SetPrivacyCurtain(!_remoteHost.IsPrivacyCurtainActive);
    }

    private void OnAppearanceSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || AppearanceCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.AppearanceMode = item.Tag?.ToString() switch
        {
            "light" => AppAppearanceMode.Light,
            "dark" => AppAppearanceMode.Dark,
            _ => AppAppearanceMode.System
        };
        _settings.Save();
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, ThemePalettePreset.CloudAzure);
    }

    private void OnLanguageSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || LanguageCombo.SelectedItem is not ComboBoxItem item) return;
        var code = item.Tag?.ToString() ?? "system";
        _settings.Current.LanguageCode = code;
        _settings.Save();
        L10nService.Instance.SetLanguageCode(code);
    }

    private void OnLaunchLoginChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.SetLaunchAtLogin(LaunchAtLoginCheck.IsChecked == true);
    }

    private void OnOpenHomeOnLaunchChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.OpenHomeOnLaunch = OpenHomeOnLaunchCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnAutoStartRemoteHostChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.AutoStartRemoteHost = AutoStartRemoteHostCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnCapsuleVisibleChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        var visible = CapsuleVisibleCheck.IsChecked == true;
        _settings.Current.CapsuleVisible = visible;
        _settings.Save();
        CapsuleVisibilityChanged?.Invoke(visible);
    }

    public void SyncCapsuleVisible(bool visible)
    {
        _initializingControls = true;
        try
        {
            CapsuleVisibleCheck.IsChecked = visible;
            HeaderCapsuleToggleBtn.Content = visible ? "胶囊开" : "胶囊关";
        }
        finally { _initializingControls = false; }
    }

    private void OnCapsuleAutoTuckChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        var enabled = CapsuleAutoTuckCheck.IsChecked == true;
        _settings.Current.CapsuleAutoTuck = enabled;
        _settings.Save();
        CapsuleAutoTuckChanged?.Invoke(enabled);
    }

    private void OnHideInScreenShareChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        var enabled = HideInScreenShareCheck.IsChecked == true;
        _settings.Current.HideInScreenShare = enabled;
        _settings.Save();
        DwmThemeHelper.SetExcludeFromCapture(this, enabled);
        CapsuleStealthChanged?.Invoke(enabled);
    }

    private void RefreshServiceStatusUi()
    {
        _ = Task.Run(WindowsServiceManager.QueryStatus).ContinueWith(t =>
        {
            if (t.IsFaulted || t.IsCanceled) return;
            Dispatcher.BeginInvoke(() =>
            {
                var st = t.Result;
                _cachedServiceStatus = st;
                SyncPairingRefresh();
                ServiceStatusBadgeText.Text = st == DingPinServiceStatus.Running
                    ? L10nService.Instance.Get("settings.service.badge_active", "Running (SYSTEM)")
                    : L10nService.Instance.Get("settings.service.badge_stopped", st == DingPinServiceStatus.NotInstalled ? "Not Installed" : "Stopped");
                InstallServiceBtn.IsEnabled = true;
                RestartServiceBtn.IsEnabled = st != DingPinServiceStatus.NotInstalled;
                UninstallServiceBtn.IsEnabled = st != DingPinServiceStatus.NotInstalled;
            });
        });
    }

    private async void OnInstallServiceClicked(object sender, RoutedEventArgs e)
    {
        ServiceLogLabel.Text = L10nService.Instance.Get("svc.log_installing", "Installing Tally background service...");
        _remoteHost.StopHost();
        var (ok, msg) = await WindowsServiceManager.InstallAsync();
        ServiceLogLabel.Text = ok
            ? L10nService.Instance.Get("svc.log_installed", "Background service installed and started")
            : L10nService.Instance.Format("svc.log_install_fail", msg);
        if (!ok && _settings.Current.AutoStartRemoteHost)
        {
            _remoteHost.StartHost();
        }
        RefreshServiceStatusUi();
    }

    private async void OnRestartServiceClicked(object sender, RoutedEventArgs e)
    {
        ServiceLogLabel.Text = L10nService.Instance.Get("svc.log_restarting", "Restarting Tally background service...");
        var (ok, msg) = await WindowsServiceManager.RestartAsync();
        ServiceLogLabel.Text = ok
            ? L10nService.Instance.Get("svc.log_restarted", "Background service restarted")
            : L10nService.Instance.Format("svc.log_start_fail", msg);
        RefreshServiceStatusUi();
    }

    private async void OnUninstallServiceClicked(object sender, RoutedEventArgs e)
    {
        ServiceLogLabel.Text = L10nService.Instance.Get("svc.log_uninstalling", "Uninstalling Tally background service...");
        var (ok, msg) = await WindowsServiceManager.UninstallAsync();
        ServiceLogLabel.Text = ok
            ? L10nService.Instance.Get("svc.log_uninstalled", "Background service uninstalled")
            : L10nService.Instance.Format("svc.log_uninstall_fail", msg);
        RefreshServiceStatusUi();
        if (ok && !_remoteHost.IsRunning)
        {
            _remoteHost.StartHost();
        }
    }

    private void OnUpdateChannelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || _isUpdating || _requiredUpdate is not null ||
            UpdateChannelCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.UpdateChannel = item.Tag?.ToString() == "beta" ? "beta" : "stable";
        _settings.Save();
        _pendingUpdate = null;
        DownloadInstallBtn.Visibility = Visibility.Collapsed;
        UpdateStatusLabel.Text = string.Empty;
    }

    public Task CheckForUpdatesOnLaunchAsync() => CheckForUpdatesAsync(onLaunch: true);

    private async void OnCheckUpdatesClicked(object sender, RoutedEventArgs e)
    {
        await CheckForUpdatesAsync(onLaunch: false);
    }

    private async Task CheckForUpdatesAsync(bool onLaunch)
    {
        if (_isUpdating) return;
        _isUpdating = true;
        var l10n = L10nService.Instance;
        _gateStatus = l10n.Get("update.checking", "Checking for updates…");
        UpdateStatusLabel.Text = _gateStatus;
        RefreshUpdateGate();
        try
        {
            var result = await UpdateService.CheckForUpdatesAsync(_settings.Current.UpdateChannel, forceRefresh: !onLaunch);
            if (result.IsSuccess)
            {
                var wasRequired = _requiredUpdate is not null;
                _pendingUpdate = result.Release;
                _requiredUpdate = result.Release?.MinimumVersion is not null ? result.Release : null;
                UpdateService.SaveRequiredUpdate(_requiredUpdate);
                if ((wasRequired || _requiredUpdate is not null) && WindowsServiceManager.QueryStatus() == DingPinServiceStatus.Running)
                {
                    _ = WindowsServiceManager.SendPipeCommandAsync("{\"cmd\":\"update_gate_changed\"}");
                }

                if (_requiredUpdate is not null)
                {
                    _remoteHost.StopHost();
                }
                _showLaunchUpdate = onLaunch && _pendingUpdate is not null && _requiredUpdate is null;
                _gateStatus = null;
                UpdateStatusLabel.Text = _pendingUpdate is not null
                    ? l10n.Format("update.available", $"v{_pendingUpdate.Version}")
                    : l10n.Format("update.up_to_date", result.CurrentVersion);
            }
            else
            {
                _pendingUpdate = _requiredUpdate;
                _gateStatus = result.ErrorMessage;
                UpdateStatusLabel.Text = onLaunch && _requiredUpdate is null ? string.Empty : _gateStatus;
            }
        }
        finally
        {
            if (onLaunch) _startupUpdateCheckComplete = true;
            _isUpdating = false;
            RefreshUpdateGate();
            UpdateCheckCompleted?.Invoke();
        }
    }

    private void RefreshUpdateGate()
    {
        var l10n = L10nService.Instance;
        var release = _requiredUpdate ?? (_showLaunchUpdate ? _pendingUpdate : null);
        bool required = _requiredUpdate is not null;
        var showingIntro = LaunchIntro.Visibility == Visibility.Visible;
        var access = CanUseApp && !showingIntro && !_cloudAccount.RequiresLoginGate;
        TopNavigationBar.IsEnabled = access;
        MainContent.IsEnabled = access;
        var wasVisible = UpdateGate.Visibility == Visibility.Visible;
        UpdateGate.Visibility = CanUseApp || showingIntro ? Visibility.Collapsed : Visibility.Visible;
        CloudLoginGate.Visibility = CanUseApp && !showingIntro && _cloudAccount.RequiresLoginGate
            ? Visibility.Visible : Visibility.Collapsed;
        UpdateGateActions.Visibility = _startupUpdateCheckComplete && release is not null
            ? Visibility.Visible : Visibility.Collapsed;
        UpdateGateTitle.Text = l10n.Get(
            required ? "update.required_title" : release is not null ? "update.available_title" : "update.checking",
            required ? "Update required" : release is not null ? "Update available" : "Checking for updates…");
        UpdateGateMessage.Text = _gateStatus ?? (release is null ? string.Empty :
            l10n.Format(required ? "update.required_message" : "update.available", $"v{release.Version}"));
        UpdateGateMessage.Visibility = string.IsNullOrEmpty(UpdateGateMessage.Text)
            ? Visibility.Collapsed : Visibility.Visible;
        UpdateGateProgress.Visibility = _isUpdating ? Visibility.Visible : Visibility.Collapsed;
        UpdateGateLater.Visibility = required ? Visibility.Collapsed : Visibility.Visible;
        UpdateGateQuit.Visibility = UpdateGateRetry.Visibility = required ? Visibility.Visible : Visibility.Collapsed;
        UpdateGateInstall.IsEnabled = UpdateGateRetry.IsEnabled = CheckUpdatesBtn.IsEnabled =
            UpdateChannelCombo.IsEnabled = DownloadInstallBtn.IsEnabled = !_isUpdating;
        DownloadInstallBtn.Visibility = _pendingUpdate is not null && !required ? Visibility.Visible : Visibility.Collapsed;
        if (!access && !showingIntro && release is not null && !wasVisible) UpdateGateInstall.Focus();
        AccessGateChanged?.Invoke();
    }

    private void OnUpdateGateLater(object sender, RoutedEventArgs e)
    {
        if (_requiredUpdate is not null) return;
        _showLaunchUpdate = false;
        RefreshUpdateGate();
    }

    private void OnUpdateGateQuit(object sender, RoutedEventArgs e) =>
        (System.Windows.Application.Current as App)?.ShutdownApp();

    private async void OnDownloadInstallUpdateClicked(object sender, RoutedEventArgs e)
    {
        var release = _requiredUpdate ?? _pendingUpdate;
        if (_isUpdating || release is null) return;
        _isUpdating = true;
        var l10n = L10nService.Instance;
        _gateStatus = l10n.Format("update.downloading", "0%");
        UpdateGateProgress.IsIndeterminate = false;
        UpdateGateProgress.Value = 0;
        RefreshUpdateGate();
        try
        {
            var progressMsg = new Progress<string>(message =>
            {
                if (!_isUpdating) return;
                UpdateStatusLabel.Text = message;
                UpdateGateMessage.Text = message;
            });
            var progressPct = new Progress<double>(percent =>
            {
                if (_isUpdating) UpdateGateProgress.Value = percent;
            });
            using var downloadTimeout = new CancellationTokenSource(TimeSpan.FromMinutes(15));
            var localPath = await UpdateService.DownloadAndVerifyAsync(release, progressMsg, downloadTimeout.Token, progressPct);
            UpdateService.LaunchInstaller(localPath);
            (System.Windows.Application.Current as App)?.ShutdownApp();
        }
        catch (Exception)
        {
            _gateStatus = l10n.Get("update.install_failed", "Could not open the installer.");
            UpdateStatusLabel.Text = _gateStatus;
        }
        finally
        {
            _isUpdating = false;
            UpdateGateProgress.IsIndeterminate = true;
            RefreshUpdateGate();
        }
    }

    private void OnOpenReleasesClicked(object sender, RoutedEventArgs e)
    {
        UpdateService.OpenReleasesPage(_pendingUpdate?.HtmlUrl);
    }

    private string SyncedHookBinaryPath => (Application.Current as App)?.SyncedHookBinaryPath ?? AgentHookInstaller.DefaultHookBinaryPath();

    internal void RefreshAgentHookRows()
    {
        if (AgentHookRowsPanel == null) return;
        var scanVersion = ++_hookRowsScanVersion;
        var binaryPath = SyncedHookBinaryPath;
        _ = Task.Run(() =>
        {
            var installer = new AgentHookInstaller(hookBinaryPath: binaryPath);
            return AgentKindExtensions.InstallableCases
                .Select(kind => (Kind: kind, Status: installer.DetectStatus(kind)))
                .ToList();
        }).ContinueWith(t =>
        {
            if (t.IsFaulted || t.IsCanceled) return;
            Dispatcher.BeginInvoke(() =>
            {
                if (scanVersion != _hookRowsScanVersion || AgentHookRowsPanel == null) return;
                AgentHookRowsPanel.Children.Clear();
                var installer = new AgentHookInstaller(hookBinaryPath: binaryPath);
                var detected = t.Result.Where(x => x.Status != AgentInstallStatus.NotDetected).ToList();
                var undetected = t.Result.Where(x => x.Status == AgentInstallStatus.NotDetected).ToList();

                UIElement BuildRow(AgentKind kind, AgentInstallStatus status)
                {
                    var row = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
                    var label = status.Label();
                    if (status == AgentInstallStatus.Installed && _agentHooks.LastAgentSession(kind) is { } last)
                    {
                        label += $" · {last.UpdatedAtUtc.ToLocalTime():HH:mm:ss}";
                    }
                    var btn = new Button
                    {
                        Content = status == AgentInstallStatus.Installed ? "停用" : (status == AgentInstallStatus.NeedsUpdate ? "更新" : "启用"),
                        Style = (Style)FindResource("FluidGhostButtonStyle"),
                        Padding = new Thickness(9, 2, 9, 2),
                        FontSize = 11
                    };
                    DockPanel.SetDock(btn, Dock.Right);
                    btn.Click += (_, _) =>
                    {
                        try
                        {
                            if (status == AgentInstallStatus.Installed)
                            {
                                installer.Uninstall(kind);
                                var cliId = kind.CliIdentifier();
                                if (!_settings.Current.AgentHooks.DisabledAgents.Any(x => string.Equals(x, cliId, StringComparison.OrdinalIgnoreCase)))
                                {
                                    _settings.Current.AgentHooks.DisabledAgents.Add(cliId);
                                    _settings.Save();
                                }
                                AgentHookStatusLabel.Text = $"已从 {kind.DisplayName()} 移除 Tally Hook。";
                            }
                            else
                            {
                                _settings.Current.AgentHooks.DisabledAgents.RemoveAll(x => string.Equals(x, kind.CliIdentifier(), StringComparison.OrdinalIgnoreCase));
                                _settings.Save();
                                installer.Install(kind);
                                AgentHookStatusLabel.Text = $"已配置 {kind.DisplayName()}，请新开会话。";
                            }
                        }
                        catch (Exception ex)
                        {
                            AgentHookStatusLabel.Text = $"操作失败：{ex.Message}";
                        }
                        RefreshAgentHookRows();
                    };
                    if (status is not (AgentInstallStatus.Disabled or AgentInstallStatus.Unreadable)) row.Children.Add(btn);
                    row.Children.Add(new TextBlock
                    {
                        Text = $"{kind.DisplayName()} · {label}",
                        FontSize = 12,
                        Foreground = (System.Windows.Media.Brush)FindResource("DpInkBrush"),
                        VerticalAlignment = VerticalAlignment.Center,
                        TextTrimming = TextTrimming.CharacterEllipsis
                    });
                    return row;
                }

                foreach (var (kind, status) in detected)
                    AgentHookRowsPanel.Children.Add(BuildRow(kind, status));

                if (undetected.Count > 0)
                {
                    var undetectedStack = new StackPanel { Margin = new Thickness(0, 4, 0, 0) };
                    foreach (var (kind, status) in undetected)
                        undetectedStack.Children.Add(BuildRow(kind, status));
                    AgentHookRowsPanel.Children.Add(new Expander
                    {
                        Header = $"未检测到（{undetected.Count}）",
                        IsExpanded = false,
                        Margin = new Thickness(0, 6, 0, 0),
                        Content = undetectedStack
                    });
                }
            });
        });
    }

    private void OnCopyCustomHookCommand(object sender, RoutedEventArgs e)
    {
        var cmd = AgentHookInstaller.SampleEmitCommand(SyncedHookBinaryPath);
        Clipboard.SetText(cmd);
        AgentHookStatusLabel.Text = "已复制通用上报命令。";
    }

    private void OnWatchPrivacySettingsChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.HideNotificationDetails = HideNotificationDetailsCheck.IsChecked == true;
        _settings.Current.WatchAlertsPaused = PauseAllWatchAlertsCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnAgentHookSettingChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        var hooks = _settings.Current.AgentHooks;
        var prevAutoInstall = hooks.AutoInstallDetectedAgents;
        hooks.AutoInstallDetectedAgents = AgentAutoInstallCheck.IsChecked == true;
        hooks.NotifyOnCompletion = NotifyOnCompletionCheck.IsChecked == true;
        hooks.AlwaysDispatchExternalPush = AlwaysExternalPushCheck.IsChecked == true;
        if (PresenceAwayCombo.SelectedItem is ComboBoxItem awayItem && int.TryParse(awayItem.Tag?.ToString(), out var secs))
            hooks.PresenceAwaySeconds = Math.Clamp(secs, 10, 600);
        if (ExternalLinkModeCombo.SelectedItem is ComboBoxItem linkItem)
        {
            hooks.ExternalPushLinkMode = linkItem.Tag?.ToString() switch
            {
                "disabled" => ExternalPushLinkMode.Disabled,
                _ => ExternalPushLinkMode.AppScheme
            };
        }
        _settings.Save();
        if (!prevAutoInstall && hooks.AutoInstallDetectedAgents)
        {
            if (Application.Current is App app) _ = app.ConfigureDetectedAgentsAsync();
        }
    }

    private void OnWebhookConfigChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || WebhookProviderCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.WebhookProvider = item.Tag?.ToString() switch
        {
            "feishu" => WebhookProviderKind.Feishu,
            "wecom" => WebhookProviderKind.WeCom,
            "bark" => WebhookProviderKind.Bark,
            "telegram" => WebhookProviderKind.Telegram,
            "ntfy" => WebhookProviderKind.Ntfy,
            "generic" => WebhookProviderKind.GenericJson,
            _ => WebhookProviderKind.Disabled
        };
        if (_settings.Current.WebhookProvider == WebhookProviderKind.Bark)
        {
            _settings.Current.AgentHooks.ExternalPushLinkMode = ExternalPushLinkMode.AppScheme;
            _initializingControls = true;
            SelectComboTag(ExternalLinkModeCombo, "appScheme");
            _initializingControls = false;
        }
        UpdateWebhookVisibility();
        _settings.Save();
    }

    private void UpdateWebhookVisibility()
    {
        var provider = _settings.Current.WebhookProvider;
        WebhookDetailsPanel.Visibility = provider != WebhookProviderKind.Disabled ? Visibility.Visible : Visibility.Collapsed;
        WebhookChatIdRow.Visibility = provider == WebhookProviderKind.Telegram ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnWebhookTextChanged(object sender, TextChangedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.WebhookUrl = WebhookUrlBox.Text.Trim();
        _settings.Current.WebhookTelegramChatId = WebhookChatIdBox.Text.Trim();
        _settings.Save();
    }

    private async void OnTestWebhookClicked(object sender, RoutedEventArgs e)
    {
        WebhookTestStatusLabel.Text = "正在发送…";
        var link = _agentHooks.MakeExternalRemoteUrl();
        var req = WebhookDispatcher.BuildRequest(
            _settings.Current.WebhookProvider,
            _settings.Current.WebhookUrl,
            _settings.Current.WebhookTelegramChatId,
            "Tally Agent Test",
            "Tally Agent 本地 Webhook 连接测试",
            "由 Windows 客户端直接推送（0 服务端中转）",
            "info",
            link,
            _settings.Current.HideNotificationDetails);
        if (req == null)
        {
            WebhookTestStatusLabel.Text = "请先选择推送渠道并填写有效 URL";
            return;
        }
        try
        {
            var res = await WebhookDispatcher.SendAsync(req);
            WebhookTestStatusLabel.Text = $"成功：{res}";
        }
        catch (Exception ex)
        {
            WebhookTestStatusLabel.Text = $"失败：{ex.Message}";
        }
    }

    private void OnWindowPreviewKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (LaunchIntro.Visibility == Visibility.Visible)
        {
            LaunchIntro.DismissIfEsc(e.Key);
        }
    }

    private void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        e.Cancel = true;
        Hide();
    }
}
