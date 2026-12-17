using System;
using System.IO;
using System.Linq;
using System.Windows.Controls;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using DingPin.Windows.Models;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Windows;

public partial class FloatingPinWindow : Window
{
    public string PinId { get; }
    internal event Action<CandidateWindowInfo, bool>? WindowSelected;
    internal event Action? FollowRequested, OriginalRequested;
    private readonly PinSession _session;
    private readonly WatchEngine _engine;
    private void OnOriginal(object sender, RoutedEventArgs e) => OriginalRequested?.Invoke();
    private void OnFollow(object sender, RoutedEventArgs e)
    {
        if (_engine.BotControl(_session).Label == "标记画面") _engine.MarkBotFrame(_session);
        else FollowRequested?.Invoke();
    }
    public event Action<string>? ClosePinRequested;
    public event Action<string>? HangToClotheslineRequested;
    public event Action<string, Point, Rect, bool>? DragPositionChanged;
    private Action<bool>? _themeHandler;
    private WriteableBitmap? _frameBitmap;
    private bool _isDragging;
    private Point _dragStartOrigin;
    private bool _didMove;

    public FloatingPinWindow(PinSession session, WatchEngine engine)
    {
        InitializeComponent();
        _session = session; _engine = engine;
        PinId = session.Id;
        UpdateSession(session);
        PreviewImage.MouseLeftButtonDown += (_,e) =>
        {
            if (e.ClickCount == 2) { e.Handled = true; OriginalRequested?.Invoke(); }
        };

        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyWindowTheme(this, ThemeService.Instance.IsCurrentlyDark);
            DwmThemeHelper.ApplyFloatingOverlayAttributes(this, excludeFromCapture: true);
        };
        LocationChanged += (_, _) =>
        {
            if (_isDragging)
            {
                _didMove |= Math.Abs(Left - _dragStartOrigin.X) + Math.Abs(Top - _dragStartOrigin.Y) > 5;
                if (_didMove) PublishDragPosition(true);
            }
        };
        _themeHandler = isDark => Dispatcher.BeginInvoke(() => DwmThemeHelper.ApplyWindowTheme(this, isDark));
        ThemeService.Instance.ThemeApplied += _themeHandler;
        Closed += (_, _) =>
        {
            if (_themeHandler is not null)
            {
                ThemeService.Instance.ThemeApplied -= _themeHandler;
                _themeHandler = null;
            }
            ClearFrame();
        };
    }

    private void OnMore(object sender, RoutedEventArgs e)
    {
        var session = _session;
        var menu = new ContextMenu { PlacementTarget = More };
        More.ContextMenu = menu;
        void Add(string title, Action action)
        {
            var item = new MenuItem { Header = title };
            item.Click += (_,_) => action(); menu.Items.Add(item);
        }
        var state = _engine.BotControl(session);
        if (state.Id is { } id)
        {
            Add("查看或修改要求", () => FollowRequested?.Invoke());
            if (state.Mark) Add("标记画面", () => _engine.MarkBotFrame(session));
            Add($"{(state.Paused ? "继续" : "暂停")} · {state.Count} 窗", () => _engine.BotAction(id,state.Paused ? "botResume" : "botPause"));
            Add($"结束关注 · {state.Count} 窗", () => _engine.BotAction(id,"botFinish"));
        }
        else
        {
            Add("选择 Bot 与关注范围…", () => FollowRequested?.Invoke());
        }
        var windows = WatchEngine.EnumerateCandidateWindows(Array.Empty<ulong>())
            .Where(w => w.BundleId.Equals(session.BundleId, StringComparison.OrdinalIgnoreCase)).ToList();
        if (windows.Count <= 1) { menu.IsOpen = true; return; }
        menu.Items.Add(new Separator());
        var offset = menu.Items.Count;
        var separate = new MenuItem { Header = L10nService.Instance.Get("workspace.detach", "单独在桌面预览") };
        foreach (var window in windows)
        {
            var current = window.WindowId == session.WindowHandle;
            var select = new MenuItem { Header = window.Title, IsChecked = current };
            menu.Items.Add(select);
            if (current) continue;
            select.Click += (_, _) => WindowSelected?.Invoke(window, false);
            var detach = new MenuItem { Header = window.Title };
            detach.Click += (_, _) => WindowSelected?.Invoke(window, true);
            separate.Items.Add(detach);
        }
        menu.Items.Add(new Separator());
        menu.Items.Add(separate);
        menu.Opened += async (_, _) =>
        {
            var buffer = Array.Empty<byte>();
            for (var i = 0; i < Math.Min(windows.Count, 12) && menu.IsOpen; i++)
            {
                var id = unchecked((uint)windows[i].WindowId);
                var image = await Task.Run(() => WatchEngine.WindowPreview(id, 0, session.BundleId, ref buffer));
                if (!menu.IsOpen || More.ContextMenu != menu) return;
                if (image == null) continue;
                using var input = new MemoryStream(Convert.FromBase64String(image));
                var bitmap = BitmapFrame.Create(input, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                var header = new StackPanel { Orientation = Orientation.Horizontal };
                header.Children.Add(new Image { Source = bitmap, Width = 72, Height = 46, Stretch = Stretch.Uniform });
                header.Children.Add(new TextBlock { Text = windows[i].Title, Margin = new Thickness(8, 0, 0, 0),
                    MaxWidth = 300, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
                ((MenuItem)menu.Items[offset+i]).Header = header;
            }
        };
        menu.IsOpen = true;
    }

    public void ClearFrame()
    {
        _frameBitmap = null;
        PreviewImage.Source = null;
    }

    public void UpdateSession(PinSession session)
    {
        var state = _engine.BotControl(session);
        Follow.Content = state.Label;
        Follow.Tag = state.Label.StartsWith("提醒") || state.Label == "看不到" ? "attention" : null;
        Original.IsEnabled = state.CanOpen;
        LiveDot.Visibility = session.IsWatching || session.IsListening || state.Id != null && !state.Paused ? Visibility.Visible : Visibility.Hidden;
        TitleLabel.Text = $"{session.AppName} — {session.Title}";
        if (_frameBitmap == null && !string.IsNullOrEmpty(session.LastThumbnailBase64))
        {
            try
            {
                var bytes = Convert.FromBase64String(session.LastThumbnailBase64);
                using var ms = new MemoryStream(bytes);
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = ms;
                bmp.EndInit();
                bmp.Freeze();
                PreviewImage.Source = bmp;
            }
            catch
            {
                // Ignore transient frame decode failure.
            }
        }
    }

    public void UpdateRawFrame(byte[] bgra, int width, int height)
    {
        if (width <= 0 || height <= 0 || bgra.Length < width * height * 4) return;
        if (_frameBitmap == null || _frameBitmap.PixelWidth != width || _frameBitmap.PixelHeight != height)
        {
            _frameBitmap = new WriteableBitmap(width, height, 96, 96, PixelFormats.Bgr32, null);
            PreviewImage.Source = _frameBitmap;
        }
        _frameBitmap.WritePixels(new Int32Rect(0, 0, width, height), bgra, width * 4, 0);
    }

    private void OnHeaderDrag(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left && e.LeftButton == MouseButtonState.Pressed)
        {
            _isDragging = true;
            _didMove = false;
            _dragStartOrigin = new Point(Left, Top);
            try
            {
                DragMove();
            }
            catch
            {
                // Ignore transient drag state outside pointer press.
            }
            finally
            {
                _isDragging = false;
                if (_didMove) PublishDragPosition(false);
            }
        }
    }

    private void OnMinimizeToClotheslineClicked(object sender, RoutedEventArgs e)
    {
        HangToClotheslineRequested?.Invoke(PinId);
    }

    private void PublishDragPosition(bool active)
    {
        var screen = PointToScreen(Mouse.GetPosition(this));
        var transform = PresentationSource.FromVisual(this)?.CompositionTarget?.TransformFromDevice ?? Matrix.Identity;
        DragPositionChanged?.Invoke(PinId, transform.Transform(screen), new Rect(Left, Top, Width, Height), active);
    }

    public static Window CreateTransferWindow(ImageSource image, Rect from)
    {
        var flight = new Window
        {
            Left = from.Left, Top = from.Top, Width = from.Width, Height = from.Height,
            WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize,
            AllowsTransparency = true, Background = Brushes.Transparent,
            ShowInTaskbar = false, ShowActivated = false, Topmost = true,
            IsHitTestVisible = false,
            Content = new System.Windows.Controls.Image { Source = image, Stretch = Stretch.Fill }
        };
        flight.SourceInitialized += (_, _) => DwmThemeHelper.ApplyFloatingOverlayAttributes(
            flight, excludeFromCapture: true, clickThrough: true);
        return flight;
    }

    public static void AnimateTransfer(Window flight, Rect destination, Action completed)
    {
        flight.Show();
        var duration = TimeSpan.FromMilliseconds(250);
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        flight.BeginAnimation(LeftProperty, new DoubleAnimation(destination.Left, duration) { EasingFunction = ease });
        flight.BeginAnimation(TopProperty, new DoubleAnimation(destination.Top, duration) { EasingFunction = ease });
        flight.BeginAnimation(WidthProperty, new DoubleAnimation(destination.Width, duration) { EasingFunction = ease });
        flight.BeginAnimation(HeightProperty, new DoubleAnimation(destination.Height, duration) { EasingFunction = ease });
        var opacity = new DoubleAnimation(destination.Width <= 20 ? 0.15 : 1, duration);
        opacity.Completed += (_, _) => completed();
        flight.BeginAnimation(OpacityProperty, opacity);
    }

    public ImageSource? TransferImage => PreviewImage.Source;

    private void OnCloseClicked(object sender, RoutedEventArgs e)
    {
        ClosePinRequested?.Invoke(PinId);
        Close();
    }
}
