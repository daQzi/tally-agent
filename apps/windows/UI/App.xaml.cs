using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.Services.Service;
using DingPin.Windows.UI.Windows;

namespace DingPin.Windows;

public partial class App : System.Windows.Application
{
    private SettingsStore? _settings;
    private DpapiSecretStore? _secrets;
    private AgentHookService? _agentHooks;
    private RemoteHostController? _remoteHost;
    private CloudAccountService? _cloudAccount;
    private TrayIconService? _trayIcon;
    private GlobalHotkeyService? _hotkeys;
    private AgentHookPipeServer? _hookPipeServer;
    private MainWindow? _mainWindow;
    private PrivacyCurtainWindow? _curtainWindow;
    private AgentCapsuleWindow? _capsuleWindow;

    internal string SyncedHookBinaryPath => _hookPipeServer?.SyncedBinaryPath ?? AgentHookInstaller.DefaultHookBinaryPath();

    internal async Task ConfigureDetectedAgentsAsync()
    {
        if (_settings == null || !File.Exists(SyncedHookBinaryPath)) return;
        var installer = new AgentHookInstaller(hookBinaryPath: SyncedHookBinaryPath);
        var disabled = _settings.Current.AgentHooks.DisabledAgents.ToArray();
        await Task.Run(() => installer.AutoInstallDetected(disabled));
        _mainWindow?.RefreshAgentHookRows();
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        ShutdownMode = ShutdownMode.OnExplicitShutdown;

        _settings = new SettingsStore();
        _secrets = new DpapiSecretStore("DingPin");

        L10nService.Instance.SetLanguageCode(_settings.Current.LanguageCode);
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, ThemePalettePreset.CloudAzure);

        _agentHooks = new AgentHookService(_settings);
        _remoteHost = new RemoteHostController(_settings, _agentHooks);
        if (_settings.Current.KeepAwake)
        {
            _remoteHost.SetKeepAwake(true);
        }
        _cloudAccount = new CloudAccountService(
            _secrets,
            overrideConfig: DingPinTransportBridge.GetCloudConfig(),
            enableHostSync: true,
            httpHandler: (method, url, headers, body, timeoutMs, ct) =>
                Task.Run(() => DingPinTransportBridge.CloudHttpRequest(method, url, headers, body, timeoutMs), ct));

        _cloudAccount.DeviceRegistrationProvider = () => new CloudDeviceRegistration(
            DeviceId: string.IsNullOrEmpty(_remoteHost.DeviceId) ? $"win-{Environment.MachineName}" : _remoteHost.DeviceId,
            EndpointId: _remoteHost.EndpointId,
            DeviceCode: _remoteHost.DeviceCode,
            DeviceName: Environment.MachineName,
            Platform: "windows",
            DeviceRole: "host",
            AppVersion: UpdateService.GetCurrentVersion(),
            LanHint: _remoteHost.LanIp,
            TailscaleIp: DingPinTransportBridge.GetTailscaleAddress());
        _cloudAccount.IsHostRunningProvider = () => _remoteHost?.IsRunning == true;
        _remoteHost.RunningStateChanged += _ => _cloudAccount.NotifyHostRunningStateChanged();
        _cloudAccount.CloudAuthContextUpdated += (cloudUrl, accessToken) =>
            _remoteHost?.ApplyCloudAuthContext(cloudUrl, accessToken);
        _cloudAccount.CloudNetworkConfigUpdated += net => _remoteHost?.ApplyCloudNetworkConfig(net);
        _cloudAccount.CloudSessionCleared += () => _remoteHost?.ClearAllCloudRuntimeAuth();
        _cloudAccount.RelayTokenUpdated += token => _remoteHost?.ApplyCloudRelayAuth(token);
        _cloudAccount.StateChanged += () =>
        {
            var allowHighFps = !_cloudAccount.IsFeatureEnabled || !_cloudAccount.IsAuthenticated ||
                               (_cloudAccount.Entitlement.Features?.HighFps ?? true);
            _remoteHost?.SetHighFpsAllowed(allowHighFps);
        };
        if (_cloudAccount.IsAuthenticated)
        {
            _remoteHost?.ApplyCloudAuthContext(_cloudAccount.Config.NormalizedCloudUrl, _cloudAccount.CurrentAccessToken);
            _remoteHost?.SetHighFpsAllowed(_cloudAccount.Entitlement.Features?.HighFps ?? true);
            if (_cloudAccount.LatestNetworkConfig is { } cachedNet)
                _remoteHost?.ApplyCloudNetworkConfig(cachedNet);
        }
        _cloudAccount.StartBackgroundLifecycle();

        _agentHooks.RemotePresenceProvider = () => (_remoteHost?.IsClientConnected == true, _remoteHost?.DeviceCode ?? "");
        _hookPipeServer = new AgentHookPipeServer(raw => _agentHooks?.ReceiveAgentHookEvent(raw));
        if (_settings.Current.AgentHooks.Enabled && _settings.Current.AgentHooks.AutoInstallDetectedAgents)
            _ = ConfigureDetectedAgentsAsync();

        _remoteHost!.PrivacyCurtainChanged += active => Dispatcher.BeginInvoke(() => UpdatePrivacyCurtain(active));
        _trayIcon = new TrayIconService();
        _agentHooks.DesktopNotice += message => Dispatcher.BeginInvoke(() =>
        {
            if (_capsuleWindow is { IsVisible: true })
                _capsuleWindow.ShowInlineToast(message);
            else
                _trayIcon?.AgentNotice(message);
        });
        _agentHooks.MobileAlertTriggered += ev =>
        {
            var mobileForegroundConnected = _remoteHost?.IsClientConnected == true && !_remoteHost.IsMobileClientBackgrounded;
            if (mobileForegroundConnected) return;
            if (_cloudAccount == null || !_cloudAccount.IsFeatureEnabled || !_cloudAccount.IsAuthenticated) return;
            var hide = _settings.Current.HideNotificationDetails;
            var phase = ev.Phase == AgentHookPhase.Failed
                ? "failed"
                : (ev.Phase == AgentHookPhase.NeedsAttention ? "needs_attention" : "completed");
            var title = hide ? "有新的 Agent 提醒" : ev.Headline;
            var body = hide ? "打开 Tally Agent 查看并接管会话" : (string.IsNullOrWhiteSpace(ev.Detail) ? ev.MarkdownText : ev.Detail);
            _ = _cloudAccount.SubmitOfflineInboxAlertAsync(
                eventRef: $"win-{ev.SessionId}-{ev.TimestampMs}",
                sessionId: ev.SessionId,
                hostName: Environment.MachineName,
                agentName: ev.Agent.DisplayName(),
                projectName: ev.ProjectName,
                phase: phase,
                title: title,
                body: body,
                occurredAtMs: ev.TimestampMs);
        };
        _trayIcon.OpenHomeRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToAgent();
        });
        _trayIcon.RemindersRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToAgent();
        });
        _trayIcon.SetCapsuleVisible(_settings.Current.CapsuleVisible);
        _trayIcon.ToggleCapsuleRequested += () => Dispatcher.BeginInvoke(() =>
            SetCapsuleVisible(!(_settings?.Current.CapsuleVisible ?? true)));
        _trayIcon.TogglePrivacyCurtainRequested += () => Dispatcher.BeginInvoke(() =>
        {
            if (EnsureAppAccess()) _remoteHost.SetPrivacyCurtain(!_remoteHost.IsPrivacyCurtainActive);
        });
        _trayIcon.OpenSettingsRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            if (_mainWindow?.CanUseApp == true) _mainWindow.NavigateToSettings();
        });
        _trayIcon.QuitRequested += () => Dispatcher.BeginInvoke(ShutdownApp);

        _mainWindow = new MainWindow(_settings, _secrets, _agentHooks, _remoteHost, _cloudAccount);
        _mainWindow.UpdateCheckCompleted += () =>
        {
            StartRemoteHostIfAllowed();
            SyncCapsuleVisibility();
        };
        _mainWindow.AccessGateChanged += SyncCapsuleVisibility;
        _mainWindow.CapsuleVisibilityChanged += visible =>
            Dispatcher.BeginInvoke(() => SetCapsuleVisible(visible));
        _mainWindow.CapsuleAutoTuckChanged += enabled =>
            Dispatcher.BeginInvoke(() => _capsuleWindow?.SetAutoTuckEnabled(enabled));
        _mainWindow.CapsuleStealthChanged += enabled =>
            Dispatcher.BeginInvoke(() => _capsuleWindow?.ApplyStealth(enabled));

        _capsuleWindow = new AgentCapsuleWindow(_settings);
        _capsuleWindow.OpenRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToAgent();
        });
        _capsuleWindow.OpenSettingsRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            if (_mainWindow?.CanUseApp == true) _mainWindow.NavigateToSettings();
        });
        _capsuleWindow.JumpLatestRequested += () => Dispatcher.BeginInvoke(() =>
        {
            if (_agentHooks?.JumpToLatestPendingSession() != true)
            {
                ShowMainWindow();
                _mainWindow?.NavigateToAgent();
            }
        });
        _capsuleWindow.MarkAllReadRequested += () => Dispatcher.BeginInvoke(() => _agentHooks?.MarkAllSessionsHandled());
        _capsuleWindow.ToggleMuteRequested += () => Dispatcher.BeginInvoke(() =>
        {
            if (_agentHooks is null) return;
            if (_agentHooks.IsAlertsMutedEffective) _agentHooks.ResumeAlerts();
            else _agentHooks.MuteAlertsFor(30);
        });
        _capsuleWindow.HideRequested += () => Dispatcher.BeginInvoke(() => SetCapsuleVisible(false));
        _agentHooks.SessionsChanged += () => Dispatcher.BeginInvoke(UpdateCapsuleState);
        _cloudAccount.StateChanged += () => Dispatcher.BeginInvoke(SyncCapsuleVisibility);

        _hotkeys = new GlobalHotkeyService();
        _hotkeys.OpenWorkspaceRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToAgent();
        });
        _hotkeys.CapsuleToggled += () => Dispatcher.BeginInvoke(() =>
            SetCapsuleVisible(!(_settings?.Current.CapsuleVisible ?? true)));
        _hotkeys.PrivacyCurtainToggled += () => Dispatcher.BeginInvoke(() =>
        {
            if (EnsureAppAccess()) _remoteHost.SetPrivacyCurtain(!_remoteHost.IsPrivacyCurtainActive);
        });

        _mainWindow.SourceInitialized += (_, _) =>
        {
            var hwnd = new WindowInteropHelper(_mainWindow).Handle;
            _hotkeys.Attach(hwnd);
        };

        var startHidden = e.Args.Any(a => a.Equals("--tray", StringComparison.OrdinalIgnoreCase));
        var shouldShowHome = !startHidden ||
            !_settings.Current.HasCompletedInitialSetup ||
            _settings.Current.OpenHomeOnLaunch ||
            _cloudAccount.RequiresLoginGate;
        if (shouldShowHome)
        {
            _mainWindow.Show();
        }
        _ = _mainWindow.CheckForUpdatesOnLaunchAsync();
    }

    private void StartRemoteHostIfAllowed()
    {
        if (_mainWindow?.CanRunBackground == true && _settings?.Current.AutoStartRemoteHost == true &&
            WindowsServiceManager.QueryStatus() != DingPinServiceStatus.Running)
        {
            _remoteHost?.StartHost();
        }
    }

    private bool CanShowCapsule =>
        _settings?.Current.CapsuleVisible == true &&
        _mainWindow?.CanUseApp == true &&
        _cloudAccount?.RequiresLoginGate != true;

    private void SyncCapsuleVisibility()
    {
        if (_settings is null || _mainWindow is null) return;
        if (_mainWindow.CanUseApp && _cloudAccount?.RequiresLoginGate != true && !_settings.Current.HasCompletedInitialSetup)
        {
            _settings.Current.HasCompletedInitialSetup = true;
            _settings.Save();
        }
        if (_capsuleWindow is null) return;
        if (CanShowCapsule)
        {
            if (!_capsuleWindow.IsVisible) _capsuleWindow.Show();
            UpdateCapsuleState();
        }
        else if (_capsuleWindow.IsVisible)
        {
            _capsuleWindow.Hide();
        }
    }

    private void SetCapsuleVisible(bool visible)
    {
        if (_settings == null) return;
        _settings.Current.CapsuleVisible = visible;
        _settings.Save();
        _mainWindow?.SyncCapsuleVisible(visible);
        _trayIcon?.SetCapsuleVisible(visible);
        SyncCapsuleVisibility();
    }

    private void UpdateCapsuleState()
    {
        if (_capsuleWindow == null || _agentHooks == null) return;
        var sessions = _agentHooks.GetSessionsSnapshot();
        var unread = sessions.Count(s => s.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed);
        var running = sessions.Count(s => s.Phase == AgentHookPhase.Working);
        _capsuleWindow.UpdateState(unread, running);
    }

    private bool EnsureAppAccess()
    {
        if (_mainWindow?.CanUseApp == true) return true;
        ShowMainWindow();
        return false;
    }

    private void ShowMainWindow()
    {
        if (_mainWindow == null) return;
        if (!_mainWindow.IsVisible) _mainWindow.Show();
        if (_mainWindow.WindowState == WindowState.Minimized) _mainWindow.WindowState = WindowState.Normal;
        _mainWindow.Activate();
    }

    private void UpdatePrivacyCurtain(bool active)
    {
        if (active)
        {
            if (_curtainWindow == null)
            {
                _curtainWindow = new PrivacyCurtainWindow();
                _curtainWindow.ExitRequested += () => _remoteHost?.SetPrivacyCurtain(false);
            }
            _curtainWindow.ShowAcrossVirtualScreen();
        }
        else
        {
            _curtainWindow?.Hide();
        }
    }

    public void ShutdownApp()
    {
        _capsuleWindow?.Close();
        _curtainWindow?.Close();
        _hotkeys?.Dispose();
        _trayIcon?.Dispose();
        _hookPipeServer?.Dispose();
        _remoteHost?.Dispose();
        _agentHooks?.Dispose();
        _cloudAccount?.Dispose();
        Shutdown();
    }
}
