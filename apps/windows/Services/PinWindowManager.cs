using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using DingPin.Windows.Models;
using DingPin.Windows.UI.Windows;
using ScreenPoint = System.Drawing.Point;

namespace DingPin.Windows.Services;

/// <summary>
/// Unified coordinator for Windows floating pin windows, the Tendedero clothesline rack,
/// and Watch alert auto-peek.
/// </summary>
public sealed class PinWindowManager : IDisposable
{
    private readonly SettingsStore _settings;
    private readonly WatchEngine _watchEngine;
    private readonly Dispatcher _dispatcher;
    private readonly Dictionary<string, FloatingPinWindow> _floatingWindows = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Rect> _floatingFrames = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Window> _transferWindows = new(StringComparer.Ordinal);
    private ClotheslineRackWindow? _clothesline;
    private Window? _workspace;
    private readonly object _frameLock = new();
    private readonly Dictionary<string, (int Width, int Height)> _visiblePins = new();
    private readonly Dictionary<string, (byte[] Pixels, int Width, int Height)> _pendingFrames = new();

    public PinDisplayMode DefaultDisplayMode => _settings.Current.DefaultNewPinTarget == NewPinTarget.Clothesline
        ? PinDisplayMode.Clothesline : PinDisplayMode.Floating;

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr window, int command);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr window);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr window);

    public PinWindowManager(SettingsStore settings, WatchEngine watchEngine, Dispatcher dispatcher)
    {
        _settings = settings;
        _watchEngine = watchEngine;
        _dispatcher = dispatcher;

        _watchEngine.SessionsChanged += OnSessionsChanged;
        _watchEngine.PinClosed += OnPinClosed;
        _watchEngine.RawFrameAvailable += OnRawFrameAvailable;
        _watchEngine.AlertTriggered += OnAlertTriggered;
        EnsureClothesline();
        _clothesline?.Configure(_settings.Current.ClotheslineAlwaysVisible, excludeFromCapture: true);
        _clothesline?.ApplyWormConfig(BuildWormConfig());
    }

    public void ShowSession(PinSession session, PinDisplayMode? modeOverride = null)
    {
        var mode = modeOverride ?? (_settings.Current.DefaultNewPinTarget == NewPinTarget.Clothesline
            ? PinDisplayMode.Clothesline
            : session.DisplayMode);
        session.DisplayMode = mode;

        if (mode == PinDisplayMode.Clothesline)
        {
            if (_floatingWindows.Remove(session.Id, out var win))
            {
                _floatingFrames[session.Id] = new Rect(win.Left, win.Top, win.Width, win.Height);
                win.Close();
            }
            SyncClothesline();
            _clothesline?.PeekForWatchAlert();
        }
        else
        {
            OpenFloatingWindow(session, spawnPoint: null);
            SyncClothesline();
        }
    }

    public void ShowAllFloating()
    {
        foreach (var s in _watchEngine.GetSessionsSnapshot().Where(s => s.DisplayMode == PinDisplayMode.Floating))
        {
            OpenFloatingWindow(s, spawnPoint: null);
        }
    }

    public void HideAllFloating()
    {
        foreach (var win in _floatingWindows.Values)
        {
            win.Hide();
        }
    }

    public void ClosePin(string pinId)
    {
        CancelTransfer(pinId);
        _floatingFrames.Remove(pinId);
        if (_floatingWindows.Remove(pinId, out var win))
        {
            win.Close();
        }
        _watchEngine.ClosePin(pinId);
        SyncClothesline();
    }

    public void ToggleClothesline()
    {
        EnsureClothesline();
        SyncClothesline();
        _clothesline?.ToggleManualReveal();
    }

    public void ApplyClotheslineSettings()
    {
        EnsureClothesline();
        _clothesline?.Configure(_settings.Current.ClotheslineAlwaysVisible, excludeFromCapture: true);
        _clothesline?.ApplyWormConfig(BuildWormConfig());
        SyncClothesline();
    }

    public event Action? WormStatsChanged;

    public bool IsSnakeGameActive => _clothesline?.IsSnakeGameActive == true;

    public void TriggerWormEatRound()
    {
        EnsureClothesline();
        SyncClothesline();
        _clothesline?.TriggerWormEatRound();
    }

    public void ToggleSnakeGame()
    {
        EnsureClothesline();
        SyncClothesline();
        _clothesline?.ToggleSnakeGame();
    }

    private CapsuleWormConfig BuildWormConfig() => new()
    {
        PatrolPace = _settings.Current.CapsuleWormPatrolPace,
        TrackMode = _settings.Current.CapsuleWormTrackMode,
        EatWatchedAppsEnabled = _settings.Current.CapsuleWormEatApps,
        AlertDashEnabled = _settings.Current.CapsuleWormAlertDash,
        MiniGameHighScore = _settings.Current.CapsuleWormHighScore,
        LifetimeEatenCount = _settings.Current.CapsuleWormLifetimeEaten
    };

    private void OpenFloatingWindow(PinSession session, ScreenPoint? spawnPoint, bool fromClothesline = false)
    {
        var from = fromClothesline ? _clothesline?.CardSnapshot(session.Id) : null;
        var origin = from?.Frame;
        session.DisplayMode = PinDisplayMode.Floating;
        if (!_floatingWindows.TryGetValue(session.Id, out var win))
        {
            win = new FloatingPinWindow(session,_watchEngine);
            win.FollowRequested += () => BotRequested?.Invoke(session.Id);
            win.OriginalRequested += () => OpenBotSource(session, _watchEngine.BotControl(session).Id);
            win.WindowSelected += (candidate, separate) =>
            {
                if (!session.BundleId.Equals(candidate.BundleId, StringComparison.OrdinalIgnoreCase)) return;
                var next = _watchEngine.PinWindow(candidate.WindowId, candidate.AppName, candidate.Title, candidate.BundleId);
                if (next.Id == session.Id) return;
                var frame = new Rect(win.Left, win.Top, win.ActualWidth, win.ActualHeight);
                if (!separate)
                {
                    session.DisplayMode = PinDisplayMode.Background;
                    win.Hide();
                }
                else frame.Offset(28, 28);
                _floatingFrames[next.Id] = frame;
                if (_floatingWindows.TryGetValue(next.Id, out var existing))
                {
                    existing.Left = frame.X;
                    existing.Top = frame.Y;
                    existing.Width = frame.Width;
                    existing.Height = frame.Height;
                }
                ShowSession(next, PinDisplayMode.Floating);
            };
            win.Closed += (_, _) => _watchEngine.SetPreview(session.Id, false);
            void SyncFrameTarget()
            {
                var visible = win.IsVisible && win.WindowState != WindowState.Minimized;
                var dpi = VisualTreeHelper.GetDpi(win);
                // Round up in blocks so live resizing does not invalidate every captured frame.
                var target = ((int)Math.Ceiling(win.ActualWidth * dpi.DpiScaleX / 128) * 128,
                              (int)Math.Ceiling(win.ActualHeight * dpi.DpiScaleY / 128) * 128);
                lock (_frameLock)
                {
                    if (visible)
                    {
                        if (_visiblePins.TryGetValue(session.Id, out var previous) && previous == target) return;
                        _visiblePins[session.Id] = target;
                    }
                    else
                    {
                        _visiblePins.Remove(session.Id);
                        _pendingFrames.Remove(session.Id);
                    }
                }
                _watchEngine.SetPreview(session.Id, visible);
                if (visible) _watchEngine.RequestFullFrame(session.Id);
                else win.ClearFrame();
            }
            win.IsVisibleChanged += (_, _) => SyncFrameTarget();
            win.SizeChanged += (_, _) => SyncFrameTarget();
            win.DpiChanged += (_, _) => SyncFrameTarget();
            win.StateChanged += (_, _) => SyncFrameTarget();
            win.ClosePinRequested += id =>
            {
                _floatingWindows.Remove(id);
                _floatingFrames.Remove(id);
                if (_watchEngine.BotControl(session).Id != null) session.DisplayMode = PinDisplayMode.Clothesline;
                else _watchEngine.ClosePin(id);
                SyncClothesline();
            };
            win.HangToClotheslineRequested += id => HangPinOnClothesline(id);
            win.DragPositionChanged += (_, pointer, windowFrame, active) =>
            {
                var inIsland = _clothesline?.IsHangDropTarget(pointer, windowFrame) == true;
                if (active)
                {
                    if (inIsland) EnsureClothesline();
                    _clothesline?.SetDropHighlight(inIsland);
                }
                else
                {
                    _clothesline?.SetDropHighlight(false);
                    if (inIsland)
                    {
                        HangPinOnClothesline(session.Id, dropY: pointer.Y);
                    }
                }
            };
            _floatingWindows[session.Id] = win;
            if (_floatingFrames.TryGetValue(session.Id, out var previousFrame))
            {
                win.Width = previousFrame.Width;
                win.Height = previousFrame.Height;
                win.Left = previousFrame.Left;
                win.Top = previousFrame.Top;
            }
        }
        else
        {
            win.UpdateSession(session);
        }

        if (spawnPoint is { } pointer) PositionFloatingWindow(win, pointer);

        void Reveal()
        {
            if (!_floatingWindows.TryGetValue(session.Id, out var current) || current != win
                || session.DisplayMode != PinDisplayMode.Floating) return;
            win.Show();
            win.Activate();
        }

        if (fromClothesline && origin is { } start && (from?.Image ?? win.TransferImage) is { } image)
        {
            if (double.IsNaN(win.Left) || double.IsNaN(win.Top))
            {
                win.Left = start.Left;
                win.Top = start.Bottom + 8;
            }
            Transfer(session.Id, image, start, new Rect(win.Left, win.Top, win.Width, win.Height), Reveal);
        }
        else Reveal();
    }

    private static void PositionFloatingWindow(FloatingPinWindow window, ScreenPoint pointer)
    {
        var work = System.Windows.Forms.Screen.FromPoint(pointer).WorkingArea;
        var handle = new WindowInteropHelper(window).EnsureHandle();
        const uint moveOnly = 0x0001 | 0x0004 | 0x0010; // SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE

        // Move the HWND onto the target monitor before converting its WPF size to screen pixels.
        SetWindowPos(handle, IntPtr.Zero, work.Left, work.Top, 0, 0, moveOnly);
        var dpi = GetDpiForWindow(handle);
        var scale = dpi == 0 ? 1.0 : dpi / 96.0;
        var width = (int)Math.Ceiling(window.Width * scale);
        var height = (int)Math.Ceiling(window.Height * scale);
        var margin = (int)Math.Ceiling(8 * scale);
        var left = Math.Max(work.Left + margin, Math.Min(work.Right - width - margin, pointer.X - width / 2));
        var top = Math.Max(work.Top + margin, Math.Min(work.Bottom - height - margin, pointer.Y - (int)Math.Round(24 * scale)));
        SetWindowPos(handle, IntPtr.Zero, left, top, 0, 0, moveOnly);
    }

    public void HangPinOnClothesline(string pinId, double? dropY = null)
    {
        var session = _watchEngine.FindSession(pinId);
        if (session == null) return;
        Rect? origin = null;
        ImageSource? image = null;
        if (_floatingWindows.Remove(pinId, out var win))
        {
            origin = new Rect(win.Left, win.Top, win.Width, win.Height);
            _floatingFrames[pinId] = origin.Value;
            image = win.TransferImage;
            win.Close();
        }
        EnsureClothesline();
        session.DisplayMode = PinDisplayMode.Clothesline;
        if (dropY is { } y && _clothesline != null) session.ClotheslinePositionT = _clothesline.HangPosition(y);
        SyncClothesline();
        _clothesline?.PeekForWatchAlert();

        var target = _clothesline?.CardSnapshot(pinId)?.Frame;
        if (origin is { } start && target is { } destination && image != null && SystemParameters.ClientAreaAnimation)
        {
            _clothesline?.SetCardTransferring(pinId, true);
            Transfer(pinId, image, start, destination, () => _clothesline?.SetCardTransferring(pinId, false));
        }
        else CancelTransfer(pinId);
    }

    private void Transfer(string id, ImageSource image, Rect from, Rect to, Action completed)
    {
        if (_transferWindows.TryGetValue(id, out var existing))
            from = new Rect(existing.Left, existing.Top, existing.Width, existing.Height);
        CancelTransfer(id);
        if (!SystemParameters.ClientAreaAnimation)
        {
            completed();
            return;
        }
        var flight = FloatingPinWindow.CreateTransferWindow(image, from);
        _transferWindows[id] = flight;
        FloatingPinWindow.AnimateTransfer(flight, to, () =>
        {
            if (!_transferWindows.TryGetValue(id, out var current) || current != flight) return;
            completed();
            CancelTransfer(id);
        });
    }

    private void CancelTransfer(string id)
    {
        if (_transferWindows.Remove(id, out var flight)) flight.Close();
    }

    private void EnsureClothesline()
    {
        if (_clothesline != null) return;
        _clothesline = new ClotheslineRackWindow();
        _clothesline.BindWorkspace(_workspace);
        _clothesline.Configure(_settings.Current.ClotheslineAlwaysVisible, excludeFromCapture: true);
        _clothesline.ApplyWormConfig(BuildWormConfig());
        _clothesline.WormConfigStatsUpdated += cfg =>
        {
            _settings.Current.CapsuleWormPatrolPace = cfg.PatrolPace;
            _settings.Current.CapsuleWormTrackMode = cfg.TrackMode;
            _settings.Current.CapsuleWormEatApps = cfg.EatWatchedAppsEnabled;
            _settings.Current.CapsuleWormAlertDash = cfg.AlertDashEnabled;
            _settings.Current.CapsuleWormHighScore = Math.Max(_settings.Current.CapsuleWormHighScore, cfg.MiniGameHighScore);
            _settings.Current.CapsuleWormLifetimeEaten = Math.Max(_settings.Current.CapsuleWormLifetimeEaten, cfg.LifetimeEatenCount);
            _settings.Save();
            WormStatsChanged?.Invoke();
        };
        _clothesline.WorkspaceRequested += () => WorkspaceRequested?.Invoke();
        _clothesline.SelectWindowRequested += id => SelectWindowRequested?.Invoke(id);
        _clothesline.SidebarChanged += () => SidebarChanged?.Invoke();
        _clothesline.AlertsRequested += () => AlertsRequested?.Invoke();
        _clothesline.TearOffRequested += (id, pt) =>
        {
            var session = _watchEngine.FindSession(id);
            if (session == null) return;
            OpenFloatingWindow(session, pt, fromClothesline: true);
            SyncClothesline();
        };
        _clothesline.LocateRequested += id =>
        {
            var session = _watchEngine.FindSession(id);
            if (session == null) return;
            var alerts = _watchEngine.BotAlerts().Where(a => a.Item.PinId == id).ToList();
            if (alerts.Count > 0 && OpenBotSource(session, alerts[0].Record.ToString(), alerts[0].Item.Id))
            {
                foreach (var alert in alerts.Skip(1))
                {
                    _watchEngine.HandleBotAlert(alert.Record, alert.Item.Id, true);
                }
                _watchEngine.MarkRead(id);
                SyncClothesline();
            }
            else if (session.WindowHandle != 0)
            {
                LocateSource(session);
                _watchEngine.MarkRead(id);
                SyncClothesline();
            }
            else
            {
                SelectWindowRequested?.Invoke(id);
            }
        };
        _clothesline.CloseRequested += ClosePin;
    }

    public void BindWorkspace(Window workspace)
    {
        _workspace = workspace;
        _clothesline?.BindWorkspace(workspace);
    }

    public event Action? SidebarChanged;
    public bool HasSidebarPins => _clothesline?.HasItems == true;
    public string? SidebarToggleTitle => _clothesline?.ToggleTitle;

    internal bool ShowAlertList(WatchEngine.BotAlert[] alerts, Action<WatchEngine.BotAlert> visit, Action showAll)
    {
        if (_clothesline?.IsVisible != true) return false;
        _clothesline.ShowAlertList(alerts, visit, showAll);
        return true;
    }

    private void SyncClothesline(IReadOnlyList<PinSession>? sessions = null)
    {
        sessions ??= _watchEngine.GetSessionsSnapshot();
        var items = sessions
            .Where(s => s.DisplayMode == PinDisplayMode.Clothesline)
            .ToList();
        if (items.Count > 0) EnsureClothesline();
        if (_clothesline != null)
        {
            var alerts = _watchEngine.BotAlerts();
            _clothesline.TotalUnreadCount = alerts.Length;
            _clothesline.BotCounts = _watchEngine.BotCounts();
            _clothesline.SetActivity(alerts.FirstOrDefault()?.Item.Id);
            _clothesline.UpdateSessions(items);
        }
    }

    private void OnPinClosed(string id) => _dispatcher.BeginInvoke(() =>
    {
        CancelTransfer(id);
        _floatingFrames.Remove(id);
        if (_floatingWindows.Remove(id, out var closed)) closed.Close();
    });

    private void OnSessionsChanged() => _dispatcher.BeginInvoke(() =>
    {
        var sessions = _watchEngine.GetSessionsSnapshot();
        foreach (var s in sessions)
        {
            if (_floatingWindows.TryGetValue(s.Id, out var win) && win.IsVisible) win.UpdateSession(s);
        }
        SyncClothesline(sessions);
    });

    private void OnRawFrameAvailable(string pinId, byte[] bgra, int width, int height)
    {
        // The capture buffer is borrowed. Only retain enough pixels for the visible canvas.
        (int Width, int Height) target;
        lock (_frameLock)
        {
            if (!_visiblePins.TryGetValue(pinId, out target)) return;
        }
        var scale = Math.Min((double)target.Width / width, (double)target.Height / height);
        byte[] pixels;
        if (scale is > 0 and < 0.85)
        {
            var w = Math.Max(1, (int)Math.Round(width * scale));
            var h = Math.Max(1, (int)Math.Round(height * scale));
            pixels = WatchEngine.ScaleCanvasPixels(bgra, width, height, w, h);
            (width, height) = (w, h);
        }
        else
        {
            pixels = bgra.AsSpan(0, checked(width * height * 4)).ToArray();
        }
        lock (_frameLock)
        {
            if (!_visiblePins.ContainsKey(pinId)) return;
            var queued = _pendingFrames.ContainsKey(pinId);
            _pendingFrames[pinId] = (pixels, width, height);
            if (queued) return;
        }
        _dispatcher.BeginInvoke(() =>
        {
            (byte[] Pixels, int Width, int Height) frame;
            lock (_frameLock)
            {
                if (!_pendingFrames.Remove(pinId, out frame)) return;
            }
            if (_floatingWindows.TryGetValue(pinId, out var win) && win.IsVisible)
                win.UpdateRawFrame(frame.Pixels, frame.Width, frame.Height);
        });
    }

    private void OnAlertTriggered(PinSession session, WatchAlertPushExt alert) => _dispatcher.BeginInvoke(() =>
    {
        if (session.DisplayMode == PinDisplayMode.Clothesline)
        {
            EnsureClothesline();
            SyncClothesline();
            _clothesline?.PeekForWatchAlert();
            _clothesline?.HandleWatchAlertForWorm(session.Id);
        }
    });

    public void Dispose()
    {
        _watchEngine.SessionsChanged -= OnSessionsChanged;
        _watchEngine.PinClosed -= OnPinClosed;
        _watchEngine.RawFrameAvailable -= OnRawFrameAvailable;
        _watchEngine.AlertTriggered -= OnAlertTriggered;
        foreach (var id in _transferWindows.Keys.ToList()) CancelTransfer(id);
        foreach (var win in _floatingWindows.Values.ToList())
        {
            win.Close();
        }
        _floatingWindows.Clear();
        _clothesline?.Shutdown();
    }

    public event Action<string>? BotRequested;
    internal bool OpenBotSource(PinSession pin, string? id, string? eventId = null)
    {
        var state = _watchEngine.BotControl(pin,id);
        if (!state.CanOpen || state.Id != id) return false;
        var alert = _watchEngine.BotAlerts().FirstOrDefault(a => a.Record.ToString() == id && a.Item.PinId == pin.Id &&
            (eventId == null || a.Item.Id == eventId));
        if (eventId != null && alert == null) return false;
        var handle = pin.WindowHandle;
        LocateSource(pin);
        var after = _watchEngine.BotControl(pin,id);
        if (handle == 0 || handle != pin.WindowHandle || !after.CanOpen || after.Id != id ||
            GetForegroundWindow() != new IntPtr(unchecked((long)handle))) return false;
        if (alert != null) _watchEngine.HandleBotAlert(alert.Record,alert.Item.Id,true);
        return true;
    }
    public event Action? WorkspaceRequested;
    public event Action<string>? SelectWindowRequested;
    public event Action? AlertsRequested;

    private static void LocateSource(PinSession session)
    {
        var window = new IntPtr(unchecked((long)session.WindowHandle));
        if (IsIconic(window)) ShowWindow(window, 9);
        SetForegroundWindow(window);
    }
}
