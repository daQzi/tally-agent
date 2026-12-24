using System;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Windows;

/// <summary>
/// Compact always-on-top Agent capsule for Windows. Mirrors the macOS capsule sizes:
/// idle 52×22, running 64×22, unread 74×24. Position and visibility persist in settings.
/// </summary>
public partial class AgentCapsuleWindow : Window
{
    private readonly SettingsStore _settings;
    private bool _hasRestoredPosition;

    public event Action? OpenRequested;
    public event Action? HideRequested;

    public AgentCapsuleWindow(SettingsStore settings)
    {
        _settings = settings;
        InitializeComponent();
        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyFloatingOverlayAttributes(this, excludeFromCapture: _settings.Current.HideInScreenShare);
            if (!_hasRestoredPosition)
            {
                RestorePosition();
                _hasRestoredPosition = true;
            }
        };
    }

    public void ApplyStealth(bool excludeFromCapture)
    {
        if (!IsLoaded) return;
        DwmThemeHelper.ApplyFloatingOverlayAttributes(this, excludeFromCapture: excludeFromCapture);
    }

    public void UpdateState(int unread, int running)
    {
        if (unread > 0)
        {
            StatusDot.Fill = Brush(0xD9, 0x71, 0x4E);
            CountText.Text = unread > 99 ? "99+" : unread.ToString();
            Width = unread > 9 ? 84 : 74;
            Height = 24;
            CapsuleBorder.CornerRadius = new CornerRadius(12);
        }
        else if (running > 0)
        {
            StatusDot.Fill = Brush(0x8F, 0xAE, 0x83);
            CountText.Text = running > 99 ? "99+" : running.ToString();
            Width = 64;
            Height = 22;
            CapsuleBorder.CornerRadius = new CornerRadius(11);
        }
        else
        {
            StatusDot.Fill = Brush(0x9D, 0x99, 0x92);
            CountText.Text = "T";
            Width = 52;
            Height = 22;
            CapsuleBorder.CornerRadius = new CornerRadius(11);
        }
    }

    private static SolidColorBrush Brush(byte red, byte green, byte blue) =>
        new(Color.FromRgb(red, green, blue));

    private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2)
        {
            OpenRequested?.Invoke();
            return;
        }

        var start = System.Windows.Forms.Cursor.Position;
        try { DragMove(); } catch { /* DragMove throws if the button was already released. */ }
        var end = System.Windows.Forms.Cursor.Position;
        var moved = Math.Abs(end.X - start.X) + Math.Abs(end.Y - start.Y) > 4;
        if (!moved)
        {
            OpenRequested?.Invoke();
            return;
        }
        SnapAndSave();
    }

    private void OnMouseRightButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (ContextMenu == null) return;
        ContextMenu.PlacementTarget = this;
        ContextMenu.IsOpen = true;
        e.Handled = true;
    }

    private void OnOpenMenuClicked(object sender, RoutedEventArgs e) => OpenRequested?.Invoke();

    private void OnHideMenuClicked(object sender, RoutedEventArgs e) => HideRequested?.Invoke();

    private void SnapAndSave()
    {
        var work = SystemParameters.WorkArea;
        const double threshold = 36;
        var left = Left;
        var top = Top;

        if (top <= work.Top + threshold)
        {
            Left = work.Left + Math.Max(0, (work.Width - ActualWidth) / 2);
            Top = work.Top;
            SaveAnchor("top", 0.5, null, null);
        }
        else if (left <= work.Left + threshold)
        {
            Left = work.Left;
            Top = Clamp(top, work.Top, work.Bottom - ActualHeight);
            SaveAnchor("left", Ratio(top, work.Top, work.Bottom - ActualHeight), null, null);
        }
        else if (left + ActualWidth >= work.Right - threshold)
        {
            Left = work.Right - ActualWidth;
            Top = Clamp(top, work.Top, work.Bottom - ActualHeight);
            SaveAnchor("right", Ratio(top, work.Top, work.Bottom - ActualHeight), null, null);
        }
        else
        {
            Left = Clamp(left, work.Left, work.Right - ActualWidth);
            Top = Clamp(top, work.Top, work.Bottom - ActualHeight);
            SaveAnchor("floating", 0.5, Left, Top);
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
        var work = SystemParameters.WorkArea;
        var edge = _settings.Current.CapsuleDockEdge;
        var ratio = Math.Clamp(_settings.Current.CapsuleDockRatio, 0.0, 1.0);

        switch (edge)
        {
            case "left":
                Left = work.Left;
                Top = work.Top + ratio * Math.Max(0, work.Height - ActualHeight);
                break;
            case "right":
                Left = work.Right - ActualWidth;
                Top = work.Top + ratio * Math.Max(0, work.Height - ActualHeight);
                break;
            case "floating" when _settings.Current.CapsuleFreeX is { } x && _settings.Current.CapsuleFreeY is { } y:
                Left = Clamp(x, work.Left, work.Right - ActualWidth);
                Top = Clamp(y, work.Top, work.Bottom - ActualHeight);
                break;
            default:
                Left = work.Left + Math.Max(0, (work.Width - ActualWidth) / 2);
                Top = work.Top;
                break;
        }
    }

    private static double Ratio(double value, double min, double max) =>
        max <= min ? 0.5 : Math.Clamp((value - min) / (max - min), 0.0, 1.0);

    private static double Clamp(double value, double min, double max) =>
        max < min ? min : Math.Clamp(value, min, max);
}
