using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Windows;

public partial class VisualWindowPickerWindow : Window
{
    private readonly WatchEngine _watchEngine;
    private readonly PinWindowManager _pinManager;
    private readonly HostAppLibraryCatalog _catalog = new();
    private readonly Dictionary<string, BitmapSource> _icons = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _multiSelected = new(StringComparer.OrdinalIgnoreCase);
    private List<RemoteAppSummaryDto> _apps = new();
    private List<CandidateWindowInfo> _allCandidates = new();
    private List<CandidateWindowInfo> _filtered = new();
    private int _generation;
    private int _selection;
    private const int Columns = 5;
    internal Action<PinSession>? OnPicked { get; set; }

    public VisualWindowPickerWindow(WatchEngine watchEngine, PinWindowManager pinManager)
    {
        _watchEngine = watchEngine;
        _pinManager = pinManager;
        InitializeComponent();
        Installed.Header = L10nService.Instance.Get("workspace.installed", "其他已安装应用");
        SourceInitialized += (_, _) => DwmThemeHelper.ApplyWindowTheme(this, true);
        Activated += (_, _) => { RefreshCandidates(); SearchBox.Focus(); };
        IsVisibleChanged += (_, _) =>
        {
            if (IsVisible) return;
            ++_generation;
            _multiSelected.Clear();
            _apps.Clear();
            _allCandidates.Clear();
            _icons.Clear();
            SearchBox.Clear();
            CardsWrap.Children.Clear();
            InstalledWrap.Children.Clear();
            ClosePreview();
            OnPicked = null;
        };
    }

    public async void RefreshCandidates()
    {
        var generation = ++_generation;
        var pinned = _watchEngine.GetSessionsSnapshot().Select(s => s.WindowHandle).ToList();
        var items = await Task.Run(() => WatchEngine.EnumerateCandidateWindows(pinned));
        if (!IsVisible || generation != _generation) return;
        _allCandidates = items;
        _multiSelected.IntersectWith(items.Select(w => w.BundleId));
        try { var apps = await Task.Run(() => _catalog.BuildAppList(true));
            if (!IsVisible || generation != _generation) return;
            _apps = apps;
        }
        catch (Exception error) { System.Diagnostics.Trace.TraceWarning("App catalog: {0}", error.Message); }
        if (IsVisible && generation == _generation) ApplyFilterAndBuildGrid();
    }

    private void ApplyFilterAndBuildGrid()
    {
        var q = SearchBox.Text.Trim();
        _filtered = _allCandidates.GroupBy(w => w.BundleId, StringComparer.OrdinalIgnoreCase)
            .Where(g => g.Any(w => w.AppName.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                                    w.Title.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                                    w.BundleId.Contains(q, StringComparison.OrdinalIgnoreCase)))
            .Select(g => g.FirstOrDefault(w => w.AlreadyPinned) ?? g.First()).ToList();
        _selection = Math.Clamp(_selection, 0, Math.Max(0, _filtered.Count - 1));
        CardsWrap.Children.Clear();
        foreach (var item in _filtered)
        {
            var count = _allCandidates.Count(w => w.BundleId.Equals(item.BundleId, StringComparison.OrdinalIgnoreCase));
            var detail = item.AlreadyPinned ? L10nService.Instance.Get("workspace.pinned", "已监控") : "";
            if (count > 1) detail = (detail.Length > 0 ? detail + " · " : "") + $"{count} 个窗口";
            var tile = AppTile(item.BundleId, item.AppName, detail, item == _filtered[_selection]);
            tile.Click += (_, _) =>
            {
                if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control))
                {
                    if (!_multiSelected.Add(item.BundleId)) _multiSelected.Remove(item.BundleId);
                    ApplyFilterAndBuildGrid();
                }
                else PinCandidate(item, Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? PinDisplayMode.Clothesline : _pinManager.DefaultDisplayMode);
            };
            CardsWrap.Children.Add(tile);
        }
        InstalledWrap.Children.Clear();
        foreach (var app in _apps.Where(a => a.IsInstalledOnly && a.Name.Contains(q, StringComparison.OrdinalIgnoreCase)))
        {
            var tile = AppTile(app.BundleId, app.Name, L10nService.Instance.Get("workspace.launch", "打开并监控"), false);
            tile.Click += async (_, _) => await LaunchAndPin(app);
            InstalledWrap.Children.Add(tile);
        }
        Installed.Visibility = InstalledWrap.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Installed.IsExpanded = q.Length > 0;
        AppCount.Text = $"{_filtered.Count} 个应用";
        var n = _multiSelected.Count;
        BatchBar.Visibility = n > 0 ? Visibility.Visible : Visibility.Collapsed;
        ShortcutsHintBar.Visibility = n > 0 ? Visibility.Collapsed : Visibility.Visible;
        BatchCountLabel.Text = $"已选中 {n} 个应用";
    }

    private Button AppTile(string key, string name, string detail, bool selected)
    {
        if (!_icons.TryGetValue(key, out var icon))
        {
            var data = _apps.FirstOrDefault(a => a.BundleId.Equals(key, StringComparison.OrdinalIgnoreCase))?.IconPngB64;
            if (!string.IsNullOrEmpty(data))
            {
                using var stream = new MemoryStream(Convert.FromBase64String(data));
                icon = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                icon.Freeze();
                _icons[key] = icon;
            }
        }
        var stack = new StackPanel { Width = 124 };
        if (icon != null) stack.Children.Add(new System.Windows.Controls.Image { Source = icon, Height = 44, Width = 44 });
        else stack.Children.Add(new TextBlock { Text = "\uECAA", FontFamily = new FontFamily("Segoe MDL2 Assets"),
            FontSize = 32, Height = 44, TextAlignment = TextAlignment.Center });
        stack.Children.Add(new TextBlock { Text = name, TextAlignment = TextAlignment.Center, FontSize = 14,
            Margin = new Thickness(0, 7, 0, 2), TextTrimming = TextTrimming.CharacterEllipsis });
        stack.Children.Add(new TextBlock { Text = detail, TextAlignment = TextAlignment.Center, FontSize = 11, Opacity = .78 });
        return new Button { Content = stack, Width = 148, Height = 114, Margin = new Thickness(4), ToolTip = name,
            Style = (Style)FindResource(selected || _multiSelected.Contains(key) ? "FluidPrimaryButtonStyle" : "FluidGhostButtonStyle") };
    }

    private async Task LaunchAndPin(RemoteAppSummaryDto app)
    {
        var generation = ++_generation;
        var launched = await Task.Run(() => _catalog.PerformActionAsync(0, app.BundleId, 0, 0));
        for (var attempt = 0; launched && generation == _generation && attempt < 20; attempt++)
        {
            await Task.Delay(350);
            var items = await Task.Run(() => WatchEngine.EnumerateCandidateWindows(Array.Empty<ulong>()));
            if (generation != _generation) return;
            var match = items.FirstOrDefault(w => w.BundleId.Equals(app.BundleId, StringComparison.OrdinalIgnoreCase));
            if (match == null) continue;
            PinCandidate(match, _pinManager.DefaultDisplayMode);
            return;
        }
        if (generation == _generation) AppCount.Text = L10nService.Instance.Get("remote.window_unavailable", "暂无可用窗口");
    }

    private void PinCandidate(CandidateWindowInfo item, PinDisplayMode mode, bool batch = false)
    {
        var session = _watchEngine.GetSessionsSnapshot().FirstOrDefault(s => s.DisplayMode != PinDisplayMode.Background &&
            s.BundleId.Equals(item.BundleId, StringComparison.OrdinalIgnoreCase) && s.WorkspaceStatus != "窗口已关闭")
            ?? _watchEngine.PinWindow(item.WindowId, item.AppName, item.Title, item.BundleId);
        _pinManager.ShowSession(session, mode);
        if (batch) return;
        OnPicked?.Invoke(session);
        Hide();
    }

    private void RunBatch(PinDisplayMode mode)
    {
        foreach (var item in _allCandidates.Where(w => _multiSelected.Contains(w.BundleId)).DistinctBy(w => w.BundleId, StringComparer.OrdinalIgnoreCase))
            PinCandidate(item, mode, batch: true);
        Hide();
    }

    private void OnSearchTextChanged(object sender, TextChangedEventArgs e) { _selection = 0; ApplyFilterAndBuildGrid(); }
    private void OnRefreshClicked(object sender, RoutedEventArgs e) => RefreshCandidates();
    private void OnClearSelectionClicked(object sender, RoutedEventArgs e) { _multiSelected.Clear(); ApplyFilterAndBuildGrid(); }
    private void OnBatchPinClicked(object sender, RoutedEventArgs e) => RunBatch(PinDisplayMode.Floating);
    private void OnBatchHangClicked(object sender, RoutedEventArgs e) => RunBatch(PinDisplayMode.Clothesline);
    private void ClosePreview() { QuickLookImage.Source = null; QuickLookOverlay.Visibility = Visibility.Collapsed; }
    private void OnDismissQuickLook(object sender, MouseButtonEventArgs e) => ClosePreview();
    private void OnQuickLookPinClicked(object sender, RoutedEventArgs e) => PinCandidate(_filtered[_selection], PinDisplayMode.Floating);
    private void OnQuickLookHangClicked(object sender, RoutedEventArgs e) => PinCandidate(_filtered[_selection], PinDisplayMode.Clothesline);

    private async void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            if (QuickLookOverlay.IsVisible) ClosePreview(); else Hide();
            e.Handled = true;
            return;
        }
        if (_filtered.Count == 0) return;
        var step = e.Key switch { Key.Left => -1, Key.Right => 1, Key.Up => -Columns, Key.Down => Columns, _ => 0 };
        if (step != 0)
        {
            ClosePreview();
            _selection = (_selection + step % _filtered.Count + _filtered.Count) % _filtered.Count;
            ApplyFilterAndBuildGrid();
            ((FrameworkElement)CardsWrap.Children[_selection]).BringIntoView();
        }
        else if (e.Key == Key.Enter) PinCandidate(_filtered[_selection], Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? PinDisplayMode.Clothesline : _pinManager.DefaultDisplayMode);
        else if (e.Key == Key.Space && SearchBox.Text.Length == 0)
        {
            e.Handled = true;
            if (QuickLookOverlay.IsVisible) { ClosePreview(); return; }
            var item = _filtered[_selection];
            QuickLookTitle.Text = $"{item.AppName} · {item.Title}";
            QuickLookOverlay.Visibility = Visibility.Visible;
            var image = await Task.Run(() => CapturePreview(item.WindowId));
            if (QuickLookOverlay.IsVisible && _filtered.ElementAtOrDefault(_selection) == item) QuickLookImage.Source = image;
        }
        else return;
        e.Handled = true;
    }

    private static BitmapSource? CapturePreview(ulong hwnd)
    {
        try
        {
            var scratch = GC.AllocateUninitializedArray<byte>(1920 * 1080 * 4);
            ulong hash = 0;
            if (WinMediaBridge.CaptureWindow(hwnd, ref scratch, out var w, out var h, ref hash) != 0) return null;
            var bitmap = BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgr32, null, scratch, w * 4);
            bitmap.Freeze();
            return bitmap;
        }
        catch { return null; }
    }
}
