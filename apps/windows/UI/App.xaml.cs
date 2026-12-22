using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.Services.Service;
using DingPin.Windows.UI.Windows;

namespace DingPin.Windows;

public partial class App : System.Windows.Application
{
    private SettingsStore? _settings;
    private DpapiSecretStore? _secrets;
    private WatchEngine? _watchEngine;
    private ListenEngine? _listenEngine;
    private RemoteHostController? _remoteHost;
    private PinWindowManager? _pinManager;
    private CloudAccountService? _cloudAccount;
    private TrayIconService? _trayIcon;
    private GlobalHotkeyService? _hotkeys;
    private AgentHookPipeServer? _hookPipeServer;
    private MainWindow? _mainWindow;
    private PrivacyCurtainWindow? _curtainWindow;

    internal string SyncedHookBinaryPath => _hookPipeServer?.SyncedBinaryPath ?? AgentHookInstaller.DefaultHookBinaryPath();

    internal string CodexStatus { get; private set; } = "";
    private bool _checkingCodex;

    internal async Task ConfigureDetectedAgentsAsync()
    {
        if (_settings == null || !File.Exists(SyncedHookBinaryPath)) return;
        var installer = new AgentHookInstaller(hookBinaryPath: SyncedHookBinaryPath);
        var disabled = _settings.Current.AgentHooks.DisabledAgents.ToArray();
        await Task.Run(() => installer.AutoInstallDetected(disabled));
        _mainWindow?.RefreshAgentHookRows();
        if (_settings.Current.AgentHooks.AutoInstallDetectedAgents) await ReviewCodexAsync(automatic: true);
    }

    internal async Task ReviewCodexAsync(bool automatic = false)
    {
        if (_settings == null || _checkingCodex) return;
        var hooks = _settings.Current.AgentHooks;
        var installer = new AgentHookInstaller(hookBinaryPath: SyncedHookBinaryPath);
        bool Configured() => hooks.Enabled && !hooks.DisabledAgents.Contains("codex", StringComparer.OrdinalIgnoreCase) &&
            installer.DetectStatus(AgentKind.Codex) == AgentInstallStatus.Installed;
        if (!Configured()) return;
        _checkingCodex = true;
        try
        {
            CodexStatus = "正在检查授权";
            _mainWindow?.RefreshAgentHookRows();
            var result = await CodexInventoryAsync();
            if (!Configured() || Dispatcher.HasShutdownStarted) return;
            if (result.StartsWith("review:", StringComparison.Ordinal) && (!automatic || hooks.LastCodexReview != result))
            {
                hooks.LastCodexReview = result;
                _settings.Save();
                var choice = MessageBox.Show(
                    $"Codex 将运行以下本机助手，向 Tally 发送会话开始、提交提示、工具调用、权限请求、完成和中断事件。事件可能包含项目路径和任务内容。只授权这 6 类 Tally Hook，不批准任何工具操作。\n\n{SyncedHookBinaryPath}",
                    "允许 Tally 接收 Codex 事件？", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No);
                if (choice == MessageBoxResult.Yes) result = await CodexInventoryAsync(result);
            }
            CodexStatus = result switch
            {
                "trusted" => "已授权",
                "disabled" => "Codex 中已停用",
                _ when result.StartsWith("review:", StringComparison.Ordinal) => "待授权",
                _ => "请在 Codex 中检查信任"
            };
        }
        finally
        {
            _checkingCodex = false;
            _mainWindow?.RefreshAgentHookRows();
        }
    }

    private static async Task<string> CodexInventoryAsync(string? confirmed = null)
    {
        var dir = Path.Combine(AppContext.BaseDirectory, "Pi");
        var start = new ProcessStartInfo(Path.Combine(dir, "node.exe"))
        {
            UseShellExecute = false, RedirectStandardOutput = true, CreateNoWindow = true
        };
        start.ArgumentList.Add(Path.Combine(dir, "codex-hooks.mjs"));
        if (confirmed != null) start.ArgumentList.Add(confirmed);
        try
        {
            using var process = Process.Start(start);
            if (process == null) return "manual";
            var output = await process.StandardOutput.ReadToEndAsync();
            await process.WaitForExitAsync();
            return process.ExitCode == 0 ? output.Trim() : "manual";
        }
        catch (Exception) { return "manual"; }
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        ShutdownMode = ShutdownMode.OnExplicitShutdown;

        _settings = new SettingsStore();
        _secrets = new DpapiSecretStore();

        L10nService.Instance.SetLanguageCode(_settings.Current.LanguageCode);
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, _settings.Current.ThemePreset);

        _watchEngine = new WatchEngine(_settings, _secrets);
        _listenEngine = new ListenEngine(_settings, _secrets);
        _watchEngine.BindListen(_listenEngine);
        _watchEngine.PinClosed += _listenEngine.ForgetClosedPin;
        _remoteHost = new RemoteHostController(_settings, _watchEngine, _listenEngine);
        _cloudAccount = new CloudAccountService(_secrets);
        _cloudAccount.DeviceRegistrationProvider = () => new CloudDeviceRegistration(
            DeviceId: string.IsNullOrEmpty(_remoteHost.DeviceId) ? $"win-{Environment.MachineName}" : _remoteHost.DeviceId,
            EndpointId: _remoteHost.EndpointId,
            DeviceCode: _remoteHost.DeviceCode,
            DeviceName: Environment.MachineName,
            Platform: "windows",
            DeviceRole: "host",
            AppVersion: UpdateService.CurrentVersion,
            LanHint: _remoteHost.LanIp,
            TailscaleIp: DingPinTransportBridge.GetTailscaleAddress());
        _cloudAccount.CloudAuthContextUpdated += (cloudUrl, accessToken) =>
            _remoteHost?.ApplyCloudAuthContext(cloudUrl, accessToken);
        _cloudAccount.RelayTokenUpdated += token => _remoteHost?.ApplyCloudRelayAuth(token);
        if (_cloudAccount.IsAuthenticated)
            _remoteHost?.ApplyCloudAuthContext(_cloudAccount.Config.NormalizedCloudUrl, _cloudAccount.CurrentAccessToken);
        _cloudAccount.StartBackgroundLifecycle();
        _watchEngine.RemotePresenceProvider = () => (_remoteHost?.IsClientConnected == true, _remoteHost?.DeviceCode ?? "");
        _hookPipeServer = new AgentHookPipeServer(raw => _watchEngine?.ReceiveAgentHookEvent(raw));
        if (_settings.Current.AgentHooks.Enabled && _settings.Current.AgentHooks.AutoInstallDetectedAgents)
            _ = ConfigureDetectedAgentsAsync();
        _pinManager = new PinWindowManager(_settings, _watchEngine, Dispatcher);
        _remoteHost.PrivacyCurtainChanged += active => Dispatcher.BeginInvoke(() => UpdatePrivacyCurtain(active));
        _trayIcon = new TrayIconService();
        _watchEngine.BotNotice += message => Dispatcher.BeginInvoke(() => _trayIcon?.BotNotice(message));
        _trayIcon.OpenHomeRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToBots();
        });
        _trayIcon.NewPinRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.TriggerQuickPinPicker();
        });
        _trayIcon.RemindersRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.OpenReminders();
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

        _mainWindow = new MainWindow(_settings, _secrets, _watchEngine, _listenEngine, _remoteHost, _pinManager, _cloudAccount);
        _pinManager.BindWorkspace(_mainWindow);
        _mainWindow.UpdateCheckCompleted += StartRemoteHostIfAllowed;
        _pinManager.BotRequested += id => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToBots(id);
        });
        _pinManager.WorkspaceRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToBots();
        });
        _pinManager.SelectWindowRequested += id => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToBots(id);
        });
        _pinManager.AlertsRequested += () => Dispatcher.BeginInvoke(() =>
        {
            void ShowAll()
            {
                ShowMainWindow();
                _mainWindow?.OpenReminders();
            }
            void Visit(WatchEngine.BotAlert alert)
            {
                if (alert.Item.PinId is { } id && _watchEngine.FindSession(id) is { } pin &&
                    _pinManager.OpenBotSource(pin, alert.Record.ToString(), alert.Item.Id)) return;
                ShowAll();
            }
            var alerts = _watchEngine.BotAlerts();
            if (alerts.Length == 1) Visit(alerts[0]);
            else if (alerts.Length == 0 || !_pinManager.ShowAlertList(alerts, Visit, ShowAll)) ShowAll();
        });
        _hotkeys = new GlobalHotkeyService();
        _hotkeys.PinRequested += () => Dispatcher.BeginInvoke(() =>
        {
            ShowMainWindow();
            _mainWindow?.NavigateToBots();
        });
        _hotkeys.ClotheslineToggled += () => Dispatcher.BeginInvoke(() =>
        {
            if (EnsureAppAccess()) _pinManager?.ToggleClothesline();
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
        _curtainWindow?.Close();
        _hotkeys?.Dispose();
        _trayIcon?.Dispose();
        _pinManager?.Dispose();
        _hookPipeServer?.Dispose();
        _remoteHost?.Dispose();
        _listenEngine?.Dispose();
        _watchEngine?.Dispose();
        Shutdown();
    }
}
