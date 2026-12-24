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
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, _settings.Current.ThemePreset);

        _agentHooks = new AgentHookService(_settings);
        _remoteHost = new RemoteHostController(_settings, _agentHooks);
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
        if (_cloudAccount.IsAuthenticated)
        {
            _remoteHost?.ApplyCloudAuthContext(_cloudAccount.Config.NormalizedCloudUrl, _cloudAccount.CurrentAccessToken);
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
        _agentHooks.DesktopNotice += message => Dispatcher.BeginInvoke(() => _trayIcon?.AgentNotice(message));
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
        _mainWindow.UpdateCheckCompleted += StartRemoteHostIfAllowed;
        _mainWindow.CapsuleVisibilityChanged += visible =>
            Dispatcher.BeginInvoke(() => SetCapsuleVisible(visible));
        _mainWindow.CapsuleStealthChanged += enabled =>
            Dispatcher.BeginInvoke(() => _capsuleWindow?.ApplyStealth(enabled));

        _capsuleWindow = new AgentCapsuleWindow(_settings);
        _capsuleWindow.OpenRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToAgent();
        });
        _capsuleWindow.HideRequested += () => Dispatcher.BeginInvoke(() => SetCapsuleVisible(false));
        _agentHooks.SessionsChanged += () => Dispatcher.BeginInvoke(UpdateCapsuleState);
        if (_settings.Current.CapsuleVisible)
        {
            _capsuleWindow.Show();
            UpdateCapsuleState();
        }

        _hotkeys = new GlobalHotkeyService();
        _hotkeys.OpenWorkspaceRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToAgent();
        });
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
        if (!startHidden)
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

    private void SetCapsuleVisible(bool visible)
    {
        if (_settings == null) return;
        _settings.Current.CapsuleVisible = visible;
        _settings.Save();
        _mainWindow?.SyncCapsuleVisible(visible);
        if (_capsuleWindow == null) return;
        if (visible)
        {
            _capsuleWindow.Show();
            UpdateCapsuleState();
        }
        else
        {
            _capsuleWindow.Hide();
        }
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
