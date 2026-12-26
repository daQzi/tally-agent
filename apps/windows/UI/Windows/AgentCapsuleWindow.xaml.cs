using System;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Windows;

/// <summary>
/// Compact always-on-top Agent capsule for Windows. Mirrors the macOS capsule sizes:
/// idle 52×22, running 64×22, unread 74×24 (84×24 for 10+). Supports multi-monitor DPI-aware
/// edge docking and optional idle auto-tuck into a slim edge handle.
/// </summary>
public partial class AgentCapsuleWindow : Window
{
    private static readonly SolidColorBrush UnreadDotBrush = CreateFrozenBrush(0xE0, 0x4F, 0x33);
    private static readonly SolidColorBrush RunningDotBrush = CreateFrozenBrush(0x86, 0xEF, 0xAC);
    private static readonly SolidColorBrush IdleDotBrush = CreateFrozenBrush(0x9A, 0x9A, 0xA3);
    private static readonly SolidColorBrush AlertBorderBrush = CreateFrozenBrush(0xE0, 0x4F, 0x33);
    private static readonly SolidColorBrush NormalBorderBrush = new(Color.FromArgb(0x26, 0xFF, 0xFF, 0xFF));

    private readonly SettingsStore _settings;
    private readonly DispatcherTimer _idleTuckTimer = new() { Interval = TimeSpan.FromSeconds(4) };
    private readonly DispatcherTimer _toastDismissTimer = new() { Interval = TimeSpan.FromSeconds(3) };

    private bool _hasRestoredPosition;
    private bool _isTucked;
    private bool _isPointerOver;
    private bool _isDragging;
    private bool _isShowingToast;
    private int _lastUnread = -1;
    private int _lastRunning = -1;
    private double _normalWidth = 44;
    private double _normalHeight = 18;
    private CornerRadius _normalCornerRadius = new(9);

    public event Action? OpenRequested;
    public event Action? OpenSettingsRequested;
    public event Action? JumpLatestRequested;
    public event Action? MarkAllReadRequested;
    public event Action? ToggleMuteRequested;
    public event Action? HideRequested;

    public AgentCapsuleWindow(SettingsStore settings)
    {
        _settings = settings;
        InitializeComponent();

        _idleTuckTimer.Tick += (_, _) =>
        {
            _idleTuckTimer.Stop();
            if (CanAutoTuckNow()) SetTucked(true);
        };
        _toastDismissTimer.Tick += (_, _) =>
        {
            _toastDismissTimer.Stop();
            if (!_isPointerOver) DismissToast();
        };

        SourceInitialized += (_, _) =>
            DwmThemeHelper.ApplyFloatingOverlayAttributes(this, excludeFromCapture: _settings.Current.HideInScreenShare);

        Loaded += (_, _) =>
        {
            if (!_hasRestoredPosition)
            {
                RestorePosition();
                _hasRestoredPosition = true;
            }
            ScheduleIdleTuckIfEligible();
        };

        IsVisibleChanged += (_, _) =>
        {
            if (!IsVisible)
            {
                _idleTuckTimer.Stop();
                if (_isTucked) SetTucked(false);
            }
            else if (_hasRestoredPosition)
            {
                ScheduleIdleTuckIfEligible();
            }
        };

        Closed += (_, _) =>
        {
            _idleTuckTimer.Stop();
            _toastDismissTimer.Stop();
        };
    }

    public void ShowInlineToast(string summary)
    {
        if (!_settings.Current.CapsuleAlertPeekEnabled || string.IsNullOrWhiteSpace(summary)) return;
        _isShowingToast = true;
        _idleTuckTimer.Stop();
        if (_isTucked) SetTucked(false);
        StatusDot.Fill = UnreadDotBrush;
        CapsuleBorder.BorderBrush = AlertBorderBrush;
        CountText.Text = summary.Length > 34 ? summary[..34] + "…" : summary;
        Width = 228;
        Height = 32;
        CapsuleBorder.CornerRadius = new CornerRadius(16);
        if (_hasRestoredPosition) ReanchorCurrentEdge();
        var secs = Math.Clamp(_settings.Current.CapsuleAlertPeekSeconds, 2, 10);
        _toastDismissTimer.Interval = TimeSpan.FromSeconds(secs);
        _toastDismissTimer.Stop();
        _toastDismissTimer.Start();
    }

    private void DismissToast()
    {
        if (!_isShowingToast) return;
        _isShowingToast = false;
        _toastDismissTimer.Stop();
        var unread = Math.Max(0, _lastUnread);
        var running = Math.Max(0, _lastRunning);
        _lastUnread = -1;
        UpdateState(unread, running);
    }

    public void ApplyStealth(bool excludeFromCapture)
    {
        if (!IsLoaded) return;
        DwmThemeHelper.ApplyFloatingOverlayAttributes(this, excludeFromCapture: excludeFromCapture);
    }

    public void SetAutoTuckEnabled(bool enabled)
    {
        if (!enabled)
        {
            _idleTuckTimer.Stop();
            if (_isTucked) SetTucked(false);
        }
        else
        {
            ScheduleIdleTuckIfEligible();
        }
    }

    public void UpdateState(int unread, int running)
    {
        if (unread == _lastUnread && running == _lastRunning && !_isShowingToast) return;
        _lastUnread = unread;
        _lastRunning = running;
        if (unread == 0 && _isShowingToast)
        {
            _isShowingToast = false;
            _toastDismissTimer.Stop();
        }
        if (_isShowingToast) return;

        if (unread > 0)
        {
            StatusDot.Fill = UnreadDotBrush;
            CapsuleBorder.BorderBrush = AlertBorderBrush;
            CountText.Text = unread > 99 ? "99+" : unread.ToString();
            _normalWidth = unread > 9 ? 72 : 64;
            _normalHeight = 20;
            _normalCornerRadius = new CornerRadius(10);
        }
        else if (running > 0)
        {
            StatusDot.Fill = RunningDotBrush;
            CapsuleBorder.BorderBrush = NormalBorderBrush;
            CountText.Text = running > 99 ? "99+" : running.ToString();
            _normalWidth = 56;
            _normalHeight = 18;
            _normalCornerRadius = new CornerRadius(9);
        }
        else
        {
            StatusDot.Fill = IdleDotBrush;
            CapsuleBorder.BorderBrush = NormalBorderBrush;
            CountText.Text = "T";
            _normalWidth = 44;
            _normalHeight = 18;
            _normalCornerRadius = new CornerRadius(9);
        }

        if (unread > 0 && _isTucked)
        {
            SetTucked(false);
        }
        else if (!_isTucked)
        {
            Width = _normalWidth;
            Height = _normalHeight;
            CapsuleBorder.CornerRadius = _normalCornerRadius;
            if (_hasRestoredPosition) ReanchorCurrentEdge();
        }

        ScheduleIdleTuckIfEligible();
    }

    private static SolidColorBrush CreateFrozenBrush(byte red, byte green, byte blue)
    {
        var brush = new SolidColorBrush(Color.FromRgb(red, green, blue));
        brush.Freeze();
        return brush;
    }

    private double EffectiveWidth => ActualWidth > 0 ? ActualWidth : Width;
    private double EffectiveHeight => ActualHeight > 0 ? ActualHeight : Height;

    private bool CanAutoTuckNow() =>
        _settings.Current.CapsuleAutoTuck &&
        IsVisible &&
        IsLoaded &&
        !_isPointerOver &&
        !_isDragging &&
        _lastUnread <= 0 &&
        _settings.Current.CapsuleDockEdge is "top" or "left" or "right";

    private void ScheduleIdleTuckIfEligible()
    {
        _idleTuckTimer.Stop();
        if (CanAutoTuckNow() && !_isTucked)
        {
            _idleTuckTimer.Start();
        }
    }

    private void SetTucked(bool tucked)
    {
        if (_isTucked == tucked) return;
        _isTucked = tucked;
        var edge = _settings.Current.CapsuleDockEdge;

        if (tucked && edge is "top" or "left" or "right")
        {
            CapsuleContentPanel.Visibility = Visibility.Collapsed;
            CapsuleBorder.Opacity = 0.72;
            CapsuleBorder.CornerRadius = new CornerRadius(3);
            if (edge == "top")
            {
                Width = 32;
                Height = 5;
            }
            else
            {
                Width = 5;
                Height = 32;
            }
        }
        else
        {
            _isTucked = false;
            CapsuleContentPanel.Visibility = Visibility.Visible;
            CapsuleBorder.Opacity = 1.0;
            Width = _normalWidth;
            Height = _normalHeight;
            CapsuleBorder.CornerRadius = _normalCornerRadius;
        }

        if (_hasRestoredPosition) ReanchorCurrentEdge();
    }

    private void OnCapsuleMouseEnter(object sender, MouseEventArgs e)
    {
        _isPointerOver = true;
        _idleTuckTimer.Stop();
        if (_isTucked) SetTucked(false);
    }

    private void OnCapsuleMouseLeave(object sender, MouseEventArgs e)
    {
        _isPointerOver = false;
        ScheduleIdleTuckIfEligible();
    }

    private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        // Single-click already opens the companion window; ignore double-click to avoid firing twice.
        if (e.ClickCount > 1) return;

        _idleTuckTimer.Stop();
        if (_isTucked)
        {
            SetTucked(false);
            return;
        }

        var start = System.Windows.Forms.Cursor.Position;
        _isDragging = true;
        try { DragMove(); } catch { /* DragMove throws if the button was already released. */ }
        finally { _isDragging = false; }

        var end = System.Windows.Forms.Cursor.Position;
        var moved = Math.Abs(end.X - start.X) + Math.Abs(end.Y - start.Y) > 4;
        if (!moved)
        {
            if (_isShowingToast || _lastUnread > 0)
            {
                DismissToast();
                JumpLatestRequested?.Invoke();
            }
            else
            {
                OpenRequested?.Invoke();
            }
            ScheduleIdleTuckIfEligible();
            return;
        }
        SnapAndSave();
        ScheduleIdleTuckIfEligible();
    }

    private void OnMouseRightButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (ContextMenu == null) return;
        _idleTuckTimer.Stop();
        if (_isTucked) SetTucked(false);
        JumpLatestMenuItem.Visibility = _lastUnread > 0 ? Visibility.Visible : Visibility.Collapsed;
        MarkAllReadMenuItem.Visibility = _lastUnread > 0 ? Visibility.Visible : Visibility.Collapsed;
        ContextMenu.PlacementTarget = this;
        ContextMenu.IsOpen = true;
        e.Handled = true;
    }

    private void OnJumpLatestMenuClicked(object sender, RoutedEventArgs e)
    {
        DismissToast();
        JumpLatestRequested?.Invoke();
    }

    private void OnMarkAllReadMenuClicked(object sender, RoutedEventArgs e)
    {
        DismissToast();
        MarkAllReadRequested?.Invoke();
    }

    private void OnToggleMuteMenuClicked(object sender, RoutedEventArgs e) => ToggleMuteRequested?.Invoke();

    private void OnOpenMenuClicked(object sender, RoutedEventArgs e) => OpenRequested?.Invoke();

    private void OnOpenSettingsMenuClicked(object sender, RoutedEventArgs e) => OpenSettingsRequested?.Invoke();

    private void OnHideMenuClicked(object sender, RoutedEventArgs e) => HideRequested?.Invoke();

    private void SnapAndSave()
    {
        var work = GetMonitorWorkAreaDip(System.Windows.Forms.Cursor.Position);
        const double threshold = 36;
        var w = EffectiveWidth;
        var h = EffectiveHeight;
        var left = Left;
        var top = Top;
        var monitorCenterX = work.Left + work.Width / 2;
        var monitorCenterY = work.Top + work.Height / 2;

        if (top <= work.Top + threshold)
        {
            Left = work.Left + Math.Max(0, (work.Width - w) / 2);
            Top = work.Top;
            SaveAnchor("top", 0.5, monitorCenterX, monitorCenterY);
        }
        else if (left <= work.Left + threshold)
        {
            Left = work.Left;
            Top = Clamp(top, work.Top, work.Bottom - h);
            SaveAnchor("left", Ratio(Top, work.Top, work.Bottom - h), monitorCenterX, monitorCenterY);
        }
        else if (left + w >= work.Right - threshold)
        {
            Left = work.Right - w;
            Top = Clamp(top, work.Top, work.Bottom - h);
            SaveAnchor("right", Ratio(Top, work.Top, work.Bottom - h), monitorCenterX, monitorCenterY);
        }
        else
        {
            Left = Clamp(left, work.Left, work.Right - w);
            Top = Clamp(top, work.Top, work.Bottom - h);
            SaveAnchor("floating", 0.5, Left, Top);
        }
    }

    private void ReanchorCurrentEdge()
    {
        var edge = _settings.Current.CapsuleDockEdge;
        if (edge is not ("top" or "left" or "right")) return;

        var work = GetWorkAreaForDipPoint(Left + Width / 2, Top + Height / 2);
        var w = Width;
        var h = Height;
        var ratio = Math.Clamp(_settings.Current.CapsuleDockRatio, 0.0, 1.0);

        switch (edge)
        {
            case "top":
                Left = work.Left + Math.Max(0, (work.Width - w) / 2);
                Top = work.Top;
                break;
            case "left":
                Left = work.Left;
                Top = work.Top + ratio * Math.Max(0, work.Height - h);
                break;
            case "right":
                Left = work.Right - w;
                Top = work.Top + ratio * Math.Max(0, work.Height - h);
                break;
        }
    }

    private void SaveAnchor(string edge, double ratio, double? freeX, double? freeY)
    {
        _settings.Current.CapsuleDockEdge = edge;
        _settings.Current.CapsuleDockRatio = Math.Clamp(ratio, 0.0, 1.0);
        _settings.Current.CapsuleFreeX = freeX;
        _settings.Current.CapsuleFreeY = freeY;
        _settings.Save();
    }

    private void RestorePosition()
    {
        var edge = _settings.Current.CapsuleDockEdge;
        var ratio = Math.Clamp(_settings.Current.CapsuleDockRatio, 0.0, 1.0);
        var w = EffectiveWidth;
        var h = EffectiveHeight;

        var work = _settings.Current.CapsuleFreeX is { } refX && _settings.Current.CapsuleFreeY is { } refY
            ? GetWorkAreaForDipPoint(refX, refY)
            : SystemParameters.WorkArea;

        switch (edge)
        {
            case "left":
                Left = work.Left;
                Top = work.Top + ratio * Math.Max(0, work.Height - h);
                break;
            case "right":
                Left = work.Right - w;
                Top = work.Top + ratio * Math.Max(0, work.Height - h);
                break;
            case "floating" when _settings.Current.CapsuleFreeX is { } x && _settings.Current.CapsuleFreeY is { } y:
                Left = Clamp(x, work.Left, work.Right - w);
                Top = Clamp(y, work.Top, work.Bottom - h);
                break;
            default:
                Left = work.Left + Math.Max(0, (work.Width - w) / 2);
                Top = work.Top;
                break;
        }
    }

    private Rect GetWorkAreaForDipPoint(double dipX, double dipY)
    {
        var source = PresentationSource.FromVisual(this);
        if (source?.CompositionTarget is { } target)
        {
            var px = target.TransformToDevice.Transform(new Point(dipX, dipY));
            return GetMonitorWorkAreaDip(new System.Drawing.Point((int)Math.Round(px.X), (int)Math.Round(px.Y)));
        }
        return SystemParameters.WorkArea;
    }

    private Rect GetMonitorWorkAreaDip(System.Drawing.Point physicalPoint)
    {
        var screen = System.Windows.Forms.Screen.FromPoint(physicalPoint);
        var bounds = screen.WorkingArea;
        var source = PresentationSource.FromVisual(this);
        if (source?.CompositionTarget is { } target)
        {
            var toDip = target.TransformFromDevice;
            var topLeft = toDip.Transform(new Point(bounds.Left, bounds.Top));
            var bottomRight = toDip.Transform(new Point(bounds.Right, bounds.Bottom));
            return new Rect(topLeft, bottomRight);
        }
        return SystemParameters.WorkArea;
    }

    private static double Ratio(double value, double min, double max) =>
        max <= min ? 0.5 : Math.Clamp((value - min) / (max - min), 0.0, 1.0);

    private static double Clamp(double value, double min, double max) =>
        max < min ? min : Math.Clamp(value, min, max);
}
