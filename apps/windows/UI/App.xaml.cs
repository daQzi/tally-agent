using System;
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
    private TrayIconService? _trayIcon;
    private GlobalHotkeyService? _hotkeys;
    private AgentHookPipeServer? _hookPipeServer;
    private MainWindow? _mainWindow;
    private PrivacyCurtainWindow? _curtainWindow;

    internal string SyncedHookBinaryPath => _hookPipeServer?.SyncedBinaryPath ?? AgentHookInstaller.DefaultHookBinaryPath();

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
        _watchEngine.RemotePresenceProvider = () => (_remoteHost?.IsClientConnected == true, _remoteHost?.DeviceCode ?? "");
        _hookPipeServer = new AgentHookPipeServer(raw => _watchEngine?.ReceiveAgentHookEvent(raw));
        if (_settings.Current.AgentHooks.Enabled && _settings.Current.AgentHooks.AutoInstallDetectedAgents)
        {
            var hookBin = SyncedHookBinaryPath;
            var disabled = _settings.Current.AgentHooks.DisabledAgents.ToArray();
            _ = Task.Run(() =>
            {
                var installedNow = new AgentHookInstaller(hookBinaryPath: hookBin).AutoInstallDetected(disabled);
                if (installedNow.Contains(AgentKind.Codex))
                {
                    Dispatcher.BeginInvoke(() => _trayIcon?.BotNotice("已自动接入 Codex Hook，首次使用请在终端确认一次信任。"));
                }
            });
        }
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

        _mainWindow = new MainWindow(_settings, _secrets, _watchEngine, _listenEngine, _remoteHost, _pinManager);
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
            _mainWindow?.TriggerQuickPinPicker();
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
