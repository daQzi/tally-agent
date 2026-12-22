using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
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
    private readonly WatchEngine _watchEngine;
    private readonly ListenEngine _listenEngine;
    private readonly RemoteHostController _remoteHost;
    private readonly PinWindowManager _pinManager;
    private readonly CloudAccountService _cloudAccount;
    private VisualWindowPickerWindow? _visualPicker;
    private readonly ObservableCollection<PinSession> _activePins = new();
    private readonly ObservableCollection<CandidateWindowInfo> _candidateWindows = new();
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
    private int _candidateRefreshRunning;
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
    private Action? _sessionsChangedHandler;
    private Action? _listenChangedHandler;
    private Action? _remoteChangedHandler;
    private Action? _wormStatsHandler;
    private PropertyChangedEventHandler? _l10nChangedHandler;

    public MainWindow(
        SettingsStore settings,
        DpapiSecretStore secrets,
        WatchEngine watchEngine,
        ListenEngine listenEngine,
        RemoteHostController remoteHost,
        PinWindowManager pinManager,
        CloudAccountService? cloudAccount = null)
    {
        InitializeComponent();
        _settings = settings;
        _secrets = secrets;
        _watchEngine = watchEngine;
        _listenEngine = listenEngine;
        _remoteHost = remoteHost;
        _pinManager = pinManager;
        _cloudAccount = cloudAccount ?? new CloudAccountService(secrets);

        ActivePinsList.ItemsSource = _activePins;
        CandidateWindowsList.ItemsSource = _candidateWindows;

        _sessionsChangedHandler = () => Dispatcher.BeginInvoke(() =>
        {
            RefreshAssistanceWindow();
            RefreshRunningApps();
            if (IsVisible && WindowState != WindowState.Minimized) RefreshPinsView();
        });
        _listenChangedHandler = () => Dispatcher.BeginInvoke(() =>
        {
            if (IsVisible && WindowState != WindowState.Minimized) RefreshListenView();
        });
        _remoteChangedHandler = () => Dispatcher.BeginInvoke(RefreshRemoteView);
        _wormStatsHandler = () => Dispatcher.BeginInvoke(RefreshWormStatsUi);
        _l10nChangedHandler = (_, _) => Dispatcher.BeginInvoke(RefreshLocalizedLabels);

        _watchEngine.SessionsChanged += _sessionsChangedHandler;
        _watchEngine.PinClosed += OnPinClosed;
        _listenEngine.StateChanged += _listenChangedHandler;
        _remoteHost.StateChanged += _remoteChangedHandler;
        _pinManager.WormStatsChanged += _wormStatsHandler;
        L10nService.Instance.PropertyChanged += _l10nChangedHandler;

        _pairingRefreshTimer.Tick += async (_, _) => await RefreshPairingDetailsAsync();
        RemotePanel.IsVisibleChanged += (_, _) => SyncPairingRefresh();
        PopulateInitialControls();
        SyncPairingRefresh();
        ListenTerms.Text = _settings.Current.ListenHotwords;
        ListenModel.SelectedIndex = _settings.Current.ListenModel == LocalSpeechModel.SenseVoice.Id ? 1 : 0;
        RefreshPinsView();
        InitializeBots();
        InitializeCloudUi();
        SwitchSection("bots");
        LinkDiagnosticsPanel.Bind(_remoteHost);
        RefreshRemoteView();
        RefreshListenView();

        SourceInitialized += (_, _) => DwmThemeHelper.ApplyWindowTheme(this, ThemeService.Instance.IsCurrentlyDark);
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
                RefreshPinsView();
                RefreshListenView();
                RefreshRemoteView();
            }
        };
        _requiredUpdate = UpdateService.LoadRequiredUpdate();
        RefreshUpdateGate();
        IsVisibleChanged += (_, _) =>
        {
            RefreshLaunchIntro();
            if (IsVisible)
            {
                RefreshPinsView();
                RefreshListenView();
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
            _watchEngine.PinClosed -= OnPinClosed;
            if (_sessionsChangedHandler is not null) _watchEngine.SessionsChanged -= _sessionsChangedHandler;
            if (_listenChangedHandler is not null) _listenEngine.StateChanged -= _listenChangedHandler;
            if (_remoteChangedHandler is not null) _remoteHost.StateChanged -= _remoteChangedHandler;
            if (_wormStatsHandler is not null) _pinManager.WormStatsChanged -= _wormStatsHandler;
            if (_l10nChangedHandler is not null) L10nService.Instance.PropertyChanged -= _l10nChangedHandler;
            if (_themeHandler is not null)
            {
                ThemeService.Instance.ThemeApplied -= _themeHandler;
                _themeHandler = null;
            }
            _visualPicker?.Close();
            _visualPicker = null;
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

    public void TriggerQuickPinPicker()
    {
        if (!CanUseApp) return;
        NewBotConversation(this, new());
        PickBotWindow(BotPickButton, new());
    }

    public void OpenVisualPicker()
    {
        if (!CanUseApp) return;
        if (_visualPicker == null)
        {
            _visualPicker = new VisualWindowPickerWindow(_watchEngine, _pinManager);
        }
        if (_visualPicker.IsActive) _visualPicker.RefreshCandidates();
        _visualPicker.Show();
        _visualPicker.Activate();
    }

    public void NavigateToSettings()
    {
        SwitchSection("settings");
    }

    public void PinForegroundWindowQuick()
    {
        try
        {
            var hwnd = WinMediaBridge.dp_win_get_foreground_hwnd();
            if (hwnd == 0) return;
            var cand = WatchEngine.EnumerateCandidateWindows(Array.Empty<ulong>())
                .FirstOrDefault(w => w.WindowId == hwnd);
            var pin = _watchEngine.PinWindow(
                hwnd,
                cand?.AppName ?? "Window",
                cand?.Title ?? "Active Window",
                cand?.BundleId ?? "app");
            OpenFloatingWindowFor(pin);
        }
        catch { }
    }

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
            SidebarVersionText.Text = $"v{UpdateService.GetCurrentVersion()}";
            CurrentVersionLabel.Text = L10nService.Instance.Format("update.current_version", UpdateService.GetCurrentVersion());
            SelectComboTag(WatchPaceCombo, _settings.Current.WatchPace switch
            {
                WatchPacePreset.Realtime => "realtime",
                WatchPacePreset.PowerSaver => "powerSaver",
                _ => "balanced"
            });

            HideNotificationDetailsCheck.IsChecked = _settings.Current.HideNotificationDetails;
            PauseAllWatchAlertsCheck.IsChecked = _settings.Current.WatchAlertsPaused;
            AgentAutoInstallCheck.IsChecked = _settings.Current.AgentHooks.AutoInstallDetectedAgents;
            NotifyOnCompletionCheck.IsChecked = _settings.Current.AgentHooks.NotifyOnCompletion;
            AutoWatchUnpinnedCheck.IsChecked = _settings.Current.AgentHooks.AutoWatchUnpinnedSessions;
            BotExternalPushCheck.IsChecked = _settings.Current.AgentHooks.BotExternalPushEnabled;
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
            RefreshAgentHookRows();

            LaunchAtLoginCheck.IsChecked = _settings.Current.LaunchAtLogin;
            AutoStartRemoteHostCheck.IsChecked = _settings.Current.AutoStartRemoteHost;
            ClotheslineAlwaysVisibleCheck.IsChecked = _settings.Current.ClotheslineAlwaysVisible;
            SelectComboTag(WormPatrolPaceCombo, _settings.Current.CapsuleWormPatrolPace switch
            {
                CapsuleWormPatrolPace.Off => "off",
                CapsuleWormPatrolPace.Playful => "playful",
                CapsuleWormPatrolPace.Continuous => "continuous",
                _ => "calm"
            });
            SelectComboTag(WormTrackModeCombo, _settings.Current.CapsuleWormTrackMode == CapsuleWormTrackMode.FourEdgeLoop
                ? "fourEdge"
                : "threeEdge");
            WormEatAppsCheck.IsChecked = _settings.Current.CapsuleWormEatApps;
            RefreshWormStatsUi();
            RefreshServiceStatusUi();
            AllowRemoteControlCheck.IsChecked = _settings.Current.AllowRemoteControl;
            DingPinNetworkCheck.IsChecked = _settings.Current.AllowDingPinNetwork;
            TailscaleCheck.IsChecked = _settings.Current.AllowTailscale;
            KeepAwakeCheck.IsChecked = _settings.Current.KeepAwake;


            AiProvider.SelectedIndex = _settings.Current.Ai.ChannelName switch { "Ollama" => 2, "Anthropic" => 1, _ => 0 };
            AiBaseUrlBox.Text = _settings.Current.Ai.BaseUrl;
            AiModelNameBox.Text = _settings.Current.Ai.ModelName;
            AiApiKeyBox.Password = _secrets.GetSecret("ai_api_key");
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
        SidebarVersionText.Text = $"v{UpdateService.GetCurrentVersion()}";
        CurrentVersionLabel.Text = L10nService.Instance.Format("update.current_version", UpdateService.GetCurrentVersion());
        LinkDiagnosticsPanel.RefreshLocalizedText();
        RefreshServiceStatusUi();
    }

    private void OnPinClosed(string id) => Dispatcher.BeginInvoke(() =>
    {
        if (IsVisible && WindowState != WindowState.Minimized) return;
        if (_activePins.FirstOrDefault(s => s.Id == id) is { } closed) _activePins.Remove(closed);
    });

    private void RefreshPinsView()
    {
        var sessions = _watchEngine.GetSessionsSnapshot();
        PinsEmptyHint.Visibility = sessions.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        var sessionIds = new HashSet<string>(sessions.Select(s => s.Id), StringComparer.Ordinal);
        for (var i = _activePins.Count - 1; i >= 0; i--)
        {
            if (!sessionIds.Contains(_activePins[i].Id))
            {
                _activePins.RemoveAt(i);
            }
        }
        foreach (var s in sessions)
        {
            if (!_activePins.Any(existing => existing.Id == s.Id))
            {
                _activePins.Add(s);
            }
        }
        if (_target != null && !_activePins.Contains(_target)) _target = null;
        if (BotsPanel.IsVisible) RefreshBots();
    }

    private Task RefreshCandidateWindowsAsync()
    {
        if (Interlocked.CompareExchange(ref _candidateRefreshRunning, 1, 0) != 0)
        {
            return Task.CompletedTask;
        }
        return Task.Run(() =>
        {
            try
            {
                var pinned = _watchEngine.GetSessionsSnapshot().Select(s => s.WindowHandle).ToList();
                var candidates = WatchEngine.EnumerateCandidateWindows(pinned);
                Dispatcher.BeginInvoke(() =>
                {
                    _candidateWindows.Clear();
                    foreach (var item in candidates)
                    {
                        _candidateWindows.Add(item);
                    }
                });
            }
            catch { }
            finally
            {
                Interlocked.Exchange(ref _candidateRefreshRunning, 0);
            }
        });
    }

    private void SyncPairingRefresh()
    {
        // A Session 0 host cannot present UI. Keep its status visible even when the app is in the tray.
        if ((!RemotePanel.IsVisible || WindowState == WindowState.Minimized) &&
            WindowsServiceManager.QueryStatus() == DingPinServiceStatus.NotInstalled)
        {
            _pairingRefreshTimer.Stop();
            return;
        }
        if (_pairingRefreshTimer.IsEnabled) return;
        _pairingRefreshTimer.Start();
        _ = RefreshPairingDetailsAsync();
    }

    private async Task RefreshPairingDetailsAsync()
    {
        if (_servicePairingLoading || _connectionModesSaving || _accessChangePending) return;
        _servicePairingLoading = true;
        var revision = _accessRevision;
        try
        {
            _servicePairing = null;
            if (WindowsServiceManager.QueryStatus() == DingPinServiceStatus.Running)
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
                            var sharedPin = _settings.ReadStoredAccessPin();
                            if (!string.IsNullOrEmpty(sharedPin)) _settings.Current.SavedAccessPin = sharedPin;
                        }
                    }
                }
            }
            else _serviceAccess = null;
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or KeyNotFoundException)
        {
            _servicePairing = null;
        }
        finally
        {
            _servicePairingLoading = false;
            if (RemotePanel.IsVisible) RefreshRemoteView();
            else RefreshAccessNotice();
        }
    }

    private static RemoteAccessState? ReadAccess(JsonElement state)
    {
        if (state.TryGetProperty("access", out var access)) return access.Deserialize<RemoteAccessState>();
        // A service awaiting upgrade only reports whether a device is connected.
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
        "Tally", MessageBoxButton.OK, MessageBoxImage.Warning);

    private async void OnResumeRemoteAccess(object sender, RoutedEventArgs e) => await SetRemoteAccessAsync(true);

    private void RefreshRemoteView()
    {
        var access = RefreshAccessNotice();
        if (!IsVisible || WindowState == WindowState.Minimized) return;
        var allowDingPin = _settings.Current.AllowDingPinNetwork;
        var allowTailscale = _settings.Current.AllowTailscale;
        var tailscale = DingPinTransportBridge.GetTailscaleAddress();
        var port = _servicePairing?.Port ?? _remoteHost.BoundPort;
        var code = _servicePairing?.Code ?? _remoteHost.DeviceCode;
        var pin = _servicePairing is not null ? _settings.Current.SavedAccessPin : _remoteHost.AccessPin;
        var formattedCode = _servicePairing?.FormattedCode ?? _remoteHost.FormattedCode;
        var address = tailscale.Contains(':') ? $"[{tailscale}]" : tailscale;
        var l10n = L10nService.Instance;

        SidebarHostStatusText.Text = access.Paused ? l10n["remote.access.paused"] :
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

        if (_cloudAccount.IsAuthenticated && string.IsNullOrEmpty(_cloudAccount.LatestBindingCode) && _remoteHost.EndpointId.Length == 64)
            _ = _cloudAccount.CreateHostBindingCodeAsync();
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
            $"Tally {UpdateService.GetCurrentVersion()} · Windows {Environment.OSVersion.Version}",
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
        BotsPanel.Visibility = section == "bots" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "bots") { RefreshBots(); RefreshShortcutRail(); }
        ListenWorkspacePanel.Visibility = section == "listen" ? Visibility.Visible : Visibility.Collapsed;
        PinsPanel.Visibility = section == "pins" ? Visibility.Visible : Visibility.Collapsed;
        RemotePanel.Visibility = section == "remote" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanel.Visibility = section == "settings" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "settings") { RefreshListenView(); RefreshAgentHookRows(); RefreshCloudUi(); }
        if (section == "pins")
        {
            _ = RefreshCandidateWindowsAsync();
        }
        else if (section == "remote" && !_remoteHost.IsRunning && WindowsServiceManager.QueryStatus() != DingPinServiceStatus.Running)
        {
            _remoteHost.StartHost();
        }

        var btns = new[] { NavBotsBtn, NavListenBtn, NavRemoteBtn, NavSettingsBtn };
        foreach (var btn in btns)
        {
            var active = string.Equals(btn.Tag?.ToString(), section, StringComparison.OrdinalIgnoreCase);
            FluidAttachedProps.SetIsActive(btn, active);
        }
    }

    private void OpenFloatingWindowFor(PinSession session)
    {
        _pinManager.ShowSession(session);
    }

    private void OnNavClicked(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button btn && btn.Tag is string tag)
        {
            SwitchSection(tag);
        }
    }

    private void OnRefreshWindowsClicked(object sender, RoutedEventArgs e) => _ = RefreshCandidateWindowsAsync();

    private void OnOpenVisualPickerClicked(object sender, RoutedEventArgs e) => OpenVisualPicker();

    private void OnToggleClotheslineClicked(object sender, RoutedEventArgs e) => _pinManager.ToggleClothesline();

    private void OnShowAllPinsClicked(object sender, RoutedEventArgs e) => _pinManager.ShowAllFloating();

    private void OnHideAllPinsClicked(object sender, RoutedEventArgs e) => _pinManager.HideAllFloating();

    private void OnPinCandidateClicked(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button { DataContext: CandidateWindowInfo cand })
        {
            var pin = _watchEngine.PinWindow(cand.WindowId, cand.AppName, cand.Title, cand.BundleId);
            _pinManager.ShowSession(pin);
        }
    }

    private void OnPopoutPinClicked(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button { Tag: string pinId })
        {
            var pin = _watchEngine.FindSession(pinId);
            if (pin != null) _pinManager.ShowSession(pin, PinDisplayMode.Floating);
        }
    }

    private void OnClosePinClicked(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button { Tag: string pinId })
        {
            _pinManager.ClosePin(pinId);
        }
    }

    private void OnMarkAllReadClicked(object sender, RoutedEventArgs e) => _watchEngine.MarkAllAlertsRead();


    private void OnCopyDeviceCodeClicked(object sender, RoutedEventArgs e)
    {
        var code = _servicePairing?.Code ?? _remoteHost.DeviceCode;
        if (_settings.Current.AllowDingPinNetwork && !string.IsNullOrEmpty(code))
            System.Windows.Clipboard.SetText(code);
    }

    private void OnRevokePhones(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show(this, "撤销所有手机的工作台授权并取消待批准联动？", Title, MessageBoxButton.YesNo,
            MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try { _remoteHost.RevokePhones(); } catch { ShowAccessError(); }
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
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, _settings.Current.ThemePreset);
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

    private void OnAutoStartRemoteHostChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.AutoStartRemoteHost = AutoStartRemoteHostCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnClotheslineAlwaysVisibleChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.ClotheslineAlwaysVisible = ClotheslineAlwaysVisibleCheck.IsChecked == true;
        _settings.Save();
        _pinManager.ApplyClotheslineSettings();
    }

    private void OnWormPatrolPaceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || WormPatrolPaceCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.CapsuleWormPatrolPace = item.Tag?.ToString() switch
        {
            "off" => CapsuleWormPatrolPace.Off,
            "playful" => CapsuleWormPatrolPace.Playful,
            "continuous" => CapsuleWormPatrolPace.Continuous,
            _ => CapsuleWormPatrolPace.Calm
        };
        _settings.Save();
        _pinManager.ApplyClotheslineSettings();
    }

    private void OnWormTrackModeChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || WormTrackModeCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.CapsuleWormTrackMode = item.Tag?.ToString() == "fourEdge"
            ? CapsuleWormTrackMode.FourEdgeLoop
            : CapsuleWormTrackMode.ThreeEdgeArch;
        _settings.Save();
        _pinManager.ApplyClotheslineSettings();
    }

    private void OnWormEatAppsChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        _settings.Current.CapsuleWormEatApps = WormEatAppsCheck.IsChecked == true;
        _settings.Save();
        _pinManager.ApplyClotheslineSettings();
    }

    private void OnWormEatNowClicked(object sender, RoutedEventArgs e)
    {
        _pinManager.TriggerWormEatRound();
    }

    private void OnWormSnakeGameClicked(object sender, RoutedEventArgs e)
    {
        _pinManager.ToggleSnakeGame();
        RefreshWormStatsUi();
    }

    private void RefreshWormStatsUi()
    {
        WormStatsLabel.Text = $"已吞吐 {_settings.Current.CapsuleWormLifetimeEaten} 次 · 贪吃蛇最高分 {_settings.Current.CapsuleWormHighScore}";
        WormSnakeGameBtn.Content = _pinManager.IsSnakeGameActive ? "结束贪吃蛇" : "开始贪吃蛇";
    }

    private void RefreshServiceStatusUi()
    {
        SyncPairingRefresh();
        var st = WindowsServiceManager.QueryStatus();
        ServiceStatusBadgeText.Text = st == DingPinServiceStatus.Running
            ? L10nService.Instance.Get("settings.service.badge_active", "Running (SYSTEM)")
            : L10nService.Instance.Get("settings.service.badge_stopped", st == DingPinServiceStatus.NotInstalled ? "Not Installed" : "Stopped");
        InstallServiceBtn.IsEnabled = true;
        RestartServiceBtn.IsEnabled = st != DingPinServiceStatus.NotInstalled;
        UninstallServiceBtn.IsEnabled = st != DingPinServiceStatus.NotInstalled;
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
                    _visualPicker?.Close();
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
            if (CanUseApp) _ = RefreshCandidateWindowsAsync();
        }
    }

    private void RefreshUpdateGate()
    {
        var l10n = L10nService.Instance;
        var release = _requiredUpdate ?? (_showLaunchUpdate ? _pendingUpdate : null);
        bool required = _requiredUpdate is not null;
        var showingIntro = LaunchIntro.Visibility == Visibility.Visible;
        var access = CanUseApp && !showingIntro && !_cloudAccount.RequiresLoginGate;
        MainNavigation.IsEnabled = access;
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
    }

    private void OnUpdateGateLater(object sender, RoutedEventArgs e)
    {
        if (_requiredUpdate is not null) return;
        _showLaunchUpdate = false;
        RefreshUpdateGate();
        _ = RefreshCandidateWindowsAsync();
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

    private void OnWatchPaceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || WatchPaceCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.WatchPace = item.Tag?.ToString() switch
        {
            "realtime" => WatchPacePreset.Realtime,
            "powerSaver" => WatchPacePreset.PowerSaver,
            _ => WatchPacePreset.Balanced
        };
        _watchEngine.RefreshSchedule();
        _settings.Save();
    }

    private string SyncedHookBinaryPath => (Application.Current as App)?.SyncedHookBinaryPath ?? AgentHookInstaller.DefaultHookBinaryPath();

    internal void RefreshAgentHookRows()
    {
        if (AgentHookRowsPanel == null) return;
        AgentHookRowsPanel.Children.Clear();
        var installer = new AgentHookInstaller(hookBinaryPath: SyncedHookBinaryPath);
        foreach (var kind in AgentKindExtensions.InstallableCases)
        {
            var status = installer.DetectStatus(kind);
            var row = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
            var label = status.Label();
            var app = Application.Current as App;
            if (status == AgentInstallStatus.Installed && kind == AgentKind.Codex && app != null)
            {
                if (app.CodexStatus.Length > 0) label = app.CodexStatus;
                var review = new Button
                {
                    Content = label == "待授权" ? "授权" : "检查授权",
                    Style = (Style)FindResource("FluidGhostButtonStyle"),
                    Padding = new Thickness(10, 3, 10, 3)
                };
                review.Click += async (_, _) => await app.ReviewCodexAsync();
                DockPanel.SetDock(review, Dock.Right);
                row.Children.Add(review);
            }
            if (status == AgentInstallStatus.Installed && _watchEngine.LastAgentSession(kind) is { } last)
            {
                label += $" · 最近收到事件：{last.UpdatedAtUtc.ToLocalTime():HH:mm:ss}";
                if (last.MatchedPinId == null && !_settings.Current.AgentHooks.AutoWatchUnpinnedSessions)
                    label += " · 未匹配关注，不提醒";
            }
            var btn = new Button
            {
                Content = status == AgentInstallStatus.Installed ? "卸载" : (status == AgentInstallStatus.NeedsUpdate ? "更新" : "一键启用"),
                Style = (Style)FindResource("FluidGhostButtonStyle"),
                Padding = new Thickness(10, 3, 10, 3)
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
                        if (kind == AgentKind.Codex && app != null) _ = app.ReviewCodexAsync();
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
                Text = $"{kind.DisplayName()}  [{label}]  ·  {kind.ConfigSummary()}",
                FontSize = 12,
                Foreground = (System.Windows.Media.Brush)FindResource("DpInkBrush"),
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            AgentHookRowsPanel.Children.Add(row);
        }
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
        _watchEngine.RefreshSchedule();
        _settings.Save();
    }

    private void OnAgentHookSettingChanged(object sender, RoutedEventArgs e)
    {
        if (_initializingControls) return;
        var hooks = _settings.Current.AgentHooks;
        var prevAutoInstall = hooks.AutoInstallDetectedAgents;
        hooks.AutoInstallDetectedAgents = AgentAutoInstallCheck.IsChecked == true;
        hooks.NotifyOnCompletion = NotifyOnCompletionCheck.IsChecked == true;
        hooks.AutoWatchUnpinnedSessions = AutoWatchUnpinnedCheck.IsChecked == true;
        hooks.BotExternalPushEnabled = BotExternalPushCheck.IsChecked == true;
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
        _settings.Save();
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
        var link = _watchEngine.MakeExternalRemoteUrl(null);
        var req = WebhookDispatcher.BuildRequest(
            _settings.Current.WebhookProvider,
            _settings.Current.WebhookUrl,
            _settings.Current.WebhookTelegramChatId,
            "Tally Test",
            "Tally 本地 Webhook 连接测试",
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

    private void AiProviderChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializingControls || AiApiKeyBox == null) return;
        AiApiKeyBox.Clear();
        (AiBaseUrlBox.Text, AiModelNameBox.Text) = AiProvider.SelectedIndex switch
        {
            2 => ("http://localhost:11434", ""),
            1 => ("https://api.anthropic.com", ""),
            _ => (AiProviderConfig.DefaultBaseUrl, "gpt-4o-mini")
        };
    }

    private void OnSaveAiClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.Ai.ChannelName = (AiProvider.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "OpenAI-Compatible";
        _settings.Current.Ai.BaseUrl = AiBaseUrlBox.Text.Trim();
        _settings.Current.Ai.ModelName = AiModelNameBox.Text.Trim();
        _settings.Save();
        _secrets.SetSecret("ai_api_key", AiApiKeyBox.Password);
    }

    private void OnWindowPreviewKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (LaunchIntro.Visibility == Visibility.Visible)
        {
            LaunchIntro.DismissIfEsc(e.Key);
        }
    }

    public void RevealWorkspace()
    {
        BeginAnimation(OpacityProperty, null);
        if (SystemParameters.ClientAreaAnimation)
            BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(210)));
    }

    private void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        // Hide to system tray instead of exiting the desktop host process.
        e.Cancel = true;
        Hide();
    }
}
