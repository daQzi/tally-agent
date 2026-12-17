using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using ScreenPoint = System.Drawing.Point;

namespace DingPin.Windows.UI.Windows;

public partial class ClotheslineRackWindow : Window
{
    private sealed class CardSlotVisual
    {
        public PinSession Session = null!;
        public Border Root = null!;
        public Border Card = null!;
        public TextBlock Title = null!;
        public TextBlock Alert = null!;
        public Border AlertBadge = null!;
        public System.Windows.Controls.Image Preview = null!;
        public string? DisplayedThumbnail;
        public ScaleTransform Scale = new();
        public TranslateTransform Pull = new();
        public RotateTransform Rotate = new();
        public Border GhostSlot = null!;
        public ImageSource? IconSource;
        public Grid Face = null!;
        public double AnchorX;
        public double AnchorY;
        public double Width;
        public double Height;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CursorPoint
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out CursorPoint point);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int key);

    private readonly Dictionary<string, CardSlotVisual> _cards = new(StringComparer.Ordinal);
    private readonly List<PinSession> _sessions = new();
    private readonly DispatcherTimer _pointerTimer;
    private int _page;
    private double IslandTop => _workArea.Top + (_workArea.Height - IslandCanvas.Height) / 2;
    private double IslandLeft => _workArea.Right - IslandCanvas.Width;
    private string? _hoveredCard;
    private Rect _workArea;
    private Point _offset;
    private Point _dragStartMouse;
    private Point _dragStartOffset;
    private Point _cardDragStart;
    private string? _draggingCard;
    private bool _draggingCapsule;
    private bool _capsuleMoved;
    private bool _alwaysVisible = true;
    private bool _revealed;
    private bool? _manualReveal;
    private bool _dropHighlighted;
    private bool _closed;
    private Window? _workspace;
    private DateTime? _pointerOutsideSince;
    private DateTime _alertPeekUntil;
    private string _layoutKey = string.Empty;
    private CapsuleWormOverlayWindow? _wormOverlay;
    private CapsuleWormConfig _wormConfig = new();
    private bool _excludeFromCapture;

    public event Action<string, ScreenPoint?>? TearOffRequested;
    public event Action<string>? LocateRequested;
    public event Action<string>? SelectWindowRequested;
    public event Action? SidebarChanged;
    public event Action<string>? CloseRequested;
    public event Action? WorkspaceRequested;
    public event Action? AlertsRequested;
    public event Action<CapsuleWormConfig>? WormConfigStatsUpdated;

    internal (int Active, int Missing, bool Paused) BotCounts { get; set; }
    public int TotalUnreadCount { private get; set; }

    public (Rect Frame, ImageSource? Image)? CardSnapshot(string id)
    {
        if (!_cards.TryGetValue(id, out var card)) return null;
        var frame = new Rect(IslandLeft + Canvas.GetLeft(card.Root), IslandTop + Canvas.GetTop(card.Root), card.Width, card.Height);
        return (frame, card.Preview.Source ?? Thumbnail(card.Session));
    }

    public void SetCardTransferring(string id, bool transferring)
    {
        if (!_cards.TryGetValue(id, out var card)) return;
        card.Root.Opacity = transferring ? 0 : 1;
        card.Root.IsHitTestVisible = !transferring;
    }

    private bool IslandIsPinned => _cards.Count > 0 && (_manualReveal ?? _alwaysVisible);
    public bool HasItems => _sessions.Count > 0;
    public string ToggleTitle => L10nService.Instance[_revealed ? "clothesline.hide" : "clothesline.show"];

    public ClotheslineRackWindow()
    {
        InitializeComponent();
        CapsuleControl.Width = BrushedReelTokens.IdleWidth;
        CapsuleControl.Height = BrushedReelTokens.CapsuleHeight;
        ShowActivated = false;
        _workArea = SystemParameters.WorkArea;
        WindowIsland.Opened += (_, _) =>
        {
            if (PresentationSource.FromVisual(IslandCanvas) is System.Windows.Interop.HwndSource source)
                DwmThemeHelper.ApplyFloatingOverlayAttributes(source.Handle, excludeFromCapture: true);
        };

        CapsuleControl.Focusable = true;
        CapsuleControl.KeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter && e.Key != Key.Space) return;
            if (TotalUnreadCount > 0) AlertsRequested?.Invoke(); else WorkspaceRequested?.Invoke();
            e.Handled = true;
        };

        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyWindowTheme(this, true);
            DwmThemeHelper.ApplyFloatingOverlayAttributes(this, excludeFromCapture: true);
            if (GetCursorPos(out var cursor))
            {
                var monitor = System.Windows.Forms.Screen.FromPoint(new ScreenPoint(cursor.X, cursor.Y));
                var transform = PresentationSource.FromVisual(this)?.CompositionTarget?.TransformFromDevice ?? Matrix.Identity;
                var start = transform.Transform(new Point(monitor.WorkingArea.Left, monitor.WorkingArea.Top));
                var end = transform.Transform(new Point(monitor.WorkingArea.Right, monitor.WorkingArea.Bottom));
                _workArea = new Rect(start, end);
            }
            RebuildLayout();
        };

        _pointerTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(60) };
        _pointerTimer.Tick += OnPointerTick;
        CapsuleControl.MouseLeftButtonDown += OnCapsuleMouseDown;
        CapsuleControl.MouseMove += OnCapsuleMouseMove;
        CapsuleControl.MouseMove += (_, e) =>
        {
            if (!SystemParameters.ClientAreaAnimation) return;
            var p = new Point(e.GetPosition(CapsuleControl).X / CapsuleControl.ActualWidth, 0.5);
            EdgeLight.GradientOrigin = EdgeLight.Center = p;
        };
        CapsuleControl.MouseLeave += (_, _) => EdgeLight.GradientOrigin = EdgeLight.Center = new Point(-1, 0.5);
        CapsuleControl.MouseLeftButtonUp += OnCapsuleMouseUp;
        CapsuleControl.MouseRightButtonUp += OnCapsuleMouseRightUp;
        CapsuleControl.LostMouseCapture += (_, _) =>
        {
            if (_draggingCapsule) FinishCapsuleDrag();
        };
        RebuildLayout();
        EnsureWormOverlay();
    }

    public void Configure(bool alwaysVisible, bool excludeFromCapture = false)
    {
        _alwaysVisible = alwaysVisible;
        _excludeFromCapture = excludeFromCapture;
        _manualReveal = null;
        _wormOverlay?.SetStealthEnabled(excludeFromCapture);
        SetRevealed(IslandIsPinned || _dropHighlighted);
        if (!IsVisible && !_closed) Show();
    }

    public void ApplyWormConfig(CapsuleWormConfig config)
    {
        _wormConfig = config;
        EnsureWormOverlay();
        _wormOverlay?.ApplyConfig(config);
    }

    public void TriggerWormEatRound()
    {
        EnsureWormOverlay();
        _wormOverlay?.TriggerEatRoundNow();
    }

    public void ToggleSnakeGame()
    {
        EnsureWormOverlay();
        _wormOverlay?.ToggleSnakeGame();
    }

    public bool IsSnakeGameActive => _wormOverlay?.IsSnakeGameActive == true;

    public void HandleWatchAlertForWorm(string? pinId)
    {
        EnsureWormOverlay();
        _wormOverlay?.HandleNewAlert(pinId);
    }

    private string? _lastAlert;
    internal void SetActivity(string? unread)
    {
        var sweep = unread != null && _lastAlert != unread;
        _lastAlert = unread;
        if (!sweep || !SystemParameters.ClientAreaAnimation) return;
        var light = new PointAnimation(new Point(-0.5, 0.5), new Point(1.5, 0.5), TimeSpan.FromMilliseconds(850)) { FillBehavior = FillBehavior.Stop };
        EdgeLight.BeginAnimation(RadialGradientBrush.CenterProperty, light);
        EdgeLight.BeginAnimation(RadialGradientBrush.GradientOriginProperty, light);
    }

    public void UpdateSessions(IReadOnlyList<PinSession> sessions)
    {
        var previous = _sessions.Select(session => session.Id).ToHashSet(StringComparer.Ordinal);
        _sessions.Clear();
        _sessions.AddRange(sessions);
        if (!HasItems || sessions.Any(session => !previous.Contains(session.Id))) _manualReveal = null;
        var key = string.Join("|", sessions.Select(session => $"{session.Id}/{session.ClotheslinePositionT}"));
        if (key != _layoutKey && _draggingCard == null && !_draggingCapsule)
        {
            _layoutKey = key;
            RebuildLayout();
        }
        foreach (var card in _cards.Values)
        {
            if (card.Root.ToolTip is ToolTip { IsOpen: true }) RefreshPreview(card);
            var state = card.Session.Analyzing ? "正在分析" : card.Session.IsListening ? "转写中" : card.Session.IsWatching ? "关注中" : "待机";
            card.Title.Text = card.Session.UnreadAlertCount > 0
                ? $"{DisplayTitle(card.Session)} · 有 {card.Session.UnreadAlertCount} 条新提醒（单击直达处理）\n{card.Session.LastConclusion.Split('\n')[0]}"
                : $"{DisplayTitle(card.Session)} · {state}\n{card.Session.LastConclusion.Split('\n')[0]}";
            card.Title.FontSize = 12;
            Glow(card);
            RefreshCardAlert(card);
        }
        RefreshCapsuleStatus();
        if (IslandIsPinned || _dropHighlighted || (_manualReveal != false && _alertPeekUntil > DateTime.UtcNow))
            SetRevealed(true);
        if (HasItems != (previous.Count > 0)) RefreshSidebarControls();
    }

    public void SetDropHighlight(bool active)
    {
        _dropHighlighted = active;
        DropHintBanner.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        if (active) SetRevealed(true);
        else if (_cards.Count == 0 || _manualReveal == false) SetRevealed(false);
    }

    public void BindWorkspace(Window? workspace)
    {
        if (_workspace == workspace) return;
        if (_workspace != null)
        {
            _workspace.StateChanged -= OnWorkspaceStateChanged;
            _workspace.IsVisibleChanged -= OnWorkspaceVisibilityChanged;
        }
        _workspace = workspace;
        if (workspace == null) return;
        workspace.StateChanged += OnWorkspaceStateChanged;
        workspace.IsVisibleChanged += OnWorkspaceVisibilityChanged;
        SyncWorkspace();
    }

    private void OnWorkspaceStateChanged(object? sender, EventArgs e) => SyncWorkspace();
    private void OnWorkspaceVisibilityChanged(object sender, DependencyPropertyChangedEventArgs e) => SyncWorkspace();

    private void SyncWorkspace()
    {
        var expanded = _workspace is { IsVisible: true, WindowState: not WindowState.Minimized };
        if (expanded) _wormOverlay?.HandleExternalInterrupt();
        CapsuleControl.Visibility = expanded ? Visibility.Collapsed : Visibility.Visible;
        SyncPointerTimer();
        if (!expanded && SystemParameters.ClientAreaAnimation)
        {
            CapsuleControl.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(170)));
        }
        if (!expanded) _wormOverlay?.ApplyConfig(_wormConfig);
    }

    public double HangPosition(double y) => Math.Clamp((y - IslandTop) / IslandCanvas.Height, 0.06, 0.94);

    public bool IsHangDropTarget(Point pointer, Rect windowFrame) =>
        pointer.X >= _workArea.Right - 66 && pointer.X <= _workArea.Right &&
        pointer.Y >= IslandTop && pointer.Y <= IslandTop + IslandCanvas.Height;

    public void ToggleManualReveal()
    {
        if (!HasItems) return;
        _manualReveal = !_revealed;
        SetRevealed(!_revealed);
    }

    public void PeekForWatchAlert()
    {
        if (_manualReveal == false) return;
        _alertPeekUntil = DateTime.UtcNow.AddSeconds(4.5);
        SetRevealed(true);
    }

    private static void RefreshPreview(CardSlotVisual card)
    {
        if (ReferenceEquals(card.DisplayedThumbnail, card.Session.LastThumbnailBase64)) return;
        card.DisplayedThumbnail = card.Session.LastThumbnailBase64;
        card.Preview.Source = Thumbnail(card.Session);
    }

    private void RebuildLayout()
    {
        Width = Math.Max(320, _workArea.Width - 16);
        Left = _workArea.Left + 8;
        MoveRack(_offset);
        RecenterCapsule();
        Canvas.SetTop(CapsuleControl, 10);
        var sorted = _sessions.Select((session, i) => (Session: session, Order: session.ClotheslinePositionT ?? (i + 0.5) / _sessions.Count))
            .OrderBy(entry => entry.Order).ToList();
        var capacity = Math.Clamp((int)((_workArea.Height - 176) / 52), 1, 5);
        var pages = Math.Max(1, (_sessions.Count + capacity - 1) / capacity);
        _page = Math.Min(_page, pages - 1);
        var page = sorted.Skip(_page * capacity).Take(capacity).ToList();
        var rows = page.Count + (pages > 1 ? 1 : 0);
        IslandCanvas.Height = CardsCanvas.Height = Math.Max(204, rows * 52 + 124);
        WindowIsland.HorizontalOffset = IslandLeft;
        WindowIsland.VerticalOffset = IslandTop;
        Canvas.SetTop(DropHintBanner, IslandCanvas.Height / 2 - 16);
        var oldCards = _cards.ToDictionary(pair => pair.Key, pair => pair.Value);
        _cards.Clear();
        CardsCanvas.Children.Clear();
        for (var index = 0; index < page.Count; index++)
        {
            var session = page[index].Session;
            var card = oldCards.GetValueOrDefault(session.Id) ?? CreateCard(session, 42, 42);
            card.AnchorX = IslandCanvas.Width - 54;
            card.AnchorY = 67 + index * 52;
            Canvas.SetTop(card.GhostSlot, card.AnchorY + 2);
            Canvas.SetLeft(card.GhostSlot, card.AnchorX + 2);
            CardsCanvas.Children.Add(card.GhostSlot);
            Canvas.SetTop(card.Root, card.AnchorY);
            Canvas.SetLeft(card.Root, card.AnchorX);
            CardsCanvas.Children.Add(card.Root);
            _cards[session.Id] = card;
        }
        SyncWormAnchorPoint();
        if (pages > 1)
        {
            var next = ActionButton($"{_page + 1}/{pages} ›", () => { _page = (_page + 1) % pages; RebuildLayout(); });
            next.ToolTip = "下一组窗口";
            Canvas.SetLeft(next, IslandCanvas.Width - 60);
            Canvas.SetTop(next, 68 + page.Count * 52);
            CardsCanvas.Children.Add(next);
        }
        if (rows == 0 && !_dropHighlighted) SetRevealed(false);
        LayoutWindowRail();
        RefreshCapsuleStatus();
        SyncPointerTimer();
    }

    private void LayoutWindowRail()
    {
        var depth = BrushedReelTokens.IslandDepth;
        IslandBody.Data = new RectangleGeometry(new Rect(IslandCanvas.Width - depth, 1, depth + 10, IslandCanvas.Height - 2), 10, 10);
        WindowIsland.IsOpen = _revealed;
    }

    private CardSlotVisual CreateCard(PinSession session, double width, double height)
    {
        var card = new CardSlotVisual { Session = session, Width = width, Height = height };
        card.Preview = new System.Windows.Controls.Image { Stretch = Stretch.UniformToFill };
        RenderOptions.SetBitmapScalingMode(card.Preview, BitmapScalingMode.Linear);
        var content = new Grid();
        content.Children.Add(card.Preview);
        card.Title = new TextBlock
        {
            Text = DisplayTitle(session), FontSize = 10,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        card.Title.SetResourceReference(TextBlock.ForegroundProperty, "DpInkBrush");
        var titleStrip = new Border
        {
            VerticalAlignment = VerticalAlignment.Bottom, Padding = new Thickness(6, 4, 6, 4),
            Child = card.Title
        };
        titleStrip.SetResourceReference(Border.BackgroundProperty, "DpSurfaceBrush");
        content.Children.Add(titleStrip);
        card.Alert = new TextBlock
        {
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
            FontWeight = FontWeights.Bold
        };
        card.Alert.SetResourceReference(TextBlock.ForegroundProperty, "DpInkBrush");
        card.AlertBadge = new Border
        {
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
            CornerRadius = new CornerRadius(7), Padding = new Thickness(5, 0, 5, 0), Margin = new Thickness(4), Child = card.Alert
        };
        card.AlertBadge.SetResourceReference(Border.BackgroundProperty, "DpSurfaceBrush");
        RefreshCardAlert(card);
        content.Children.Add(card.AlertBadge);
        card.Card = new Border
        {
            Height = height, CornerRadius = new CornerRadius(10), ClipToBounds = true,
            BorderThickness = new Thickness(1),
            Child = content, Effect = new DropShadowEffect { BlurRadius = 3, ShadowDepth = 1, Opacity = 0.19 }
        };
        card.Card.SetResourceReference(Border.BackgroundProperty, "DpSurfaceBrush");
        card.Card.SetResourceReference(Border.BorderBrushProperty, "DpBorderBrush");
        var appIcon = ApplicationIcon(session);
        card.IconSource = appIcon;
        var icon = new System.Windows.Controls.Image { Source = appIcon, Width = 36, Height = 36 };
        card.Card.Height = 112;
        card.Card.Width = 176;
        var tip = new ToolTip { Content = card.Card, Placement = PlacementMode.Left, Padding = new Thickness(0), BorderThickness = new Thickness(0) };
        tip.Opened += (_, _) => RefreshPreview(card);
        tip.Closed += (_, _) =>
        {
            card.Preview.Source = null;
            card.DisplayedThumbnail = null;
        };
        var islandItem = card.Face = new Grid { RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = new TransformGroup { Children = { card.Scale, card.Pull, card.Rotate } }, IsHitTestVisible = false };

        var dashedStroke = new SolidColorBrush(Color.FromArgb(95, 255, 255, 255));
        dashedStroke.Freeze();
        card.GhostSlot = new Border
        {
            Width = width - 4,
            Height = height - 4,
            CornerRadius = new CornerRadius((width - 4) / 2),
            BorderBrush = dashedStroke,
            BorderThickness = new Thickness(1.2),
            Background = new SolidColorBrush(Color.FromArgb(36, 0, 0, 0)),
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false
        };

        islandItem.Children.Add(icon);
        content.Children.Remove(card.AlertBadge);
        islandItem.Children.Add(card.AlertBadge);
        card.Root = new Border
        {
            Width = width, Height = height, Child = islandItem, Background = Brushes.Transparent, Cursor = Cursors.Hand,
            RenderTransformOrigin = new Point(0.5, 0.5), ToolTip = tip
        };
        card.Root.CornerRadius = new CornerRadius(width / 2);
        card.Root.BorderThickness = new Thickness(1.5);
        card.Root.SetResourceReference(Border.BackgroundProperty, "DpKnobBrush");
        card.Root.SetResourceReference(Border.BorderBrushProperty, "DpGrooveBrush");
        ToolTipService.SetInitialShowDelay(card.Root, 90);
        card.Root.Focusable = true;
        System.Windows.Automation.AutomationProperties.SetName(card.Root, DisplayTitle(session));
        card.Root.MouseEnter += (_, _) => { if (_draggingCard == null) SetHoveredCard(session.Id); };
        card.Root.MouseLeave += (_, _) => { if (_draggingCard == null && _hoveredCard == session.Id) SetHoveredCard(null); };
        card.Root.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape && _draggingCard == session.Id)
            {
                CancelCardDrag();
                e.Handled = true;
            }
            else if (e.Key == Key.Enter && card.Root.IsKeyboardFocused)
            {
                _wormOverlay?.HandleUserInteractedWithRack();
                LocateRequested?.Invoke(session.Id);
                e.Handled = true;
            }
        };
        card.Root.MouseLeftButtonDown += (_, e) =>
        {
            if (e.ClickCount >= 2)
            {
                RequestTearOff(session.Id);
                e.Handled = true;
                return;
            }
            _draggingCard = session.Id;
            SyncPointerTimer();
            SetHoveredCard(session.Id);
            _cardDragStart = Pointer();
            card.Root.CaptureMouse();
            e.Handled = true;
        };
        card.Root.MouseMove += (_, e) =>
        {
            if (_draggingCard != session.Id || e.LeftButton != MouseButtonState.Pressed) return;
            var delta = Pointer() - _cardDragStart;
            Canvas.SetLeft(card.Root, card.AnchorX + Math.Clamp(delta.X, -180, 24));
            Canvas.SetTop(card.Root, card.AnchorY + delta.Y);
            e.Handled = true;
        };
        card.Root.MouseLeftButtonUp += (_, e) =>
        {
            if (_draggingCard != session.Id) return;
            _draggingCard = null;
            SyncPointerTimer();
            card.Root.ReleaseMouseCapture();
            var delta = Pointer() - _cardDragStart;
            if (delta.X > 22 && delta.X > Math.Abs(delta.Y))
            {
                RebuildLayout();
                ToggleManualReveal();
            }
            else if (delta.X < -44) RequestTearOff(session.Id);
            else
            {
                if (Math.Abs(delta.Y) > 5)
                {
                    var order = _cards.Values.OrderBy(slot => slot.AnchorY).ToList();
                    var positions = order.Select(slot => slot.Session.ClotheslinePositionT ??
                        (_sessions.IndexOf(slot.Session) + 0.5) / _sessions.Count).Order().ToList();
                    var to = Math.Clamp(order.IndexOf(card) + (int)Math.Round(delta.Y / 52), 0, order.Count - 1);
                    order.Remove(card);
                    order.Insert(to, card);
                    for (var i = 0; i < order.Count; i++) order[i].Session.ClotheslinePositionT = positions[i];
                }
                else
                {
                    _wormOverlay?.HandleUserInteractedWithRack();
                    LocateRequested?.Invoke(session.Id);
                }
                RebuildLayout();
            }
            e.Handled = true;
        };
        card.Root.LostMouseCapture += (_, _) =>
        {
            if (_draggingCard != session.Id) return;
            _draggingCard = null;
            SyncPointerTimer();
            RebuildLayout();
        };
        var menu = new ContextMenu();
        AddMenuItem(menu, "直达原窗口", () => LocateRequested?.Invoke(session.Id));
        AddMenuItem(menu, "在工作台查看对话", () => SelectWindowRequested?.Invoke(session.Id));
        menu.Items.Add(new Separator());
        AddMenuItem(menu, L10nService.Instance["clothesline.hide"], ToggleManualReveal);
        AddMenuItem(menu, "在桌面预览", () => RequestTearOff(session.Id));
        AddMenuItem(menu, "停止监控", () => CloseRequested?.Invoke(session.Id));
        card.Root.ContextMenu = menu;
        return card;
    }

    private static void RefreshCardAlert(CardSlotVisual card)
    {
        var unread = card.Session.UnreadAlertCount;
        var live = card.Session.IsWatching || card.Session.IsListening;
        if (unread > 0)
        {
            card.Alert.Text = unread > 99 ? "99+" : unread.ToString();
            card.Alert.FontSize = 9.5;
            card.Alert.Foreground = Brushes.White;
            card.AlertBadge.Background = new SolidColorBrush(Color.FromRgb(239, 68, 68));
            card.AlertBadge.CornerRadius = new CornerRadius(8);
            card.AlertBadge.Padding = new Thickness(5, 0, 5, 0);
            card.AlertBadge.Margin = new Thickness(2);
            card.AlertBadge.Visibility = Visibility.Visible;
        }
        else if (live)
        {
            card.Alert.Text = "●";
            card.Alert.FontSize = 8;
            card.Alert.Foreground = Brushes.White;
            card.AlertBadge.Background = new SolidColorBrush(Color.FromRgb(22, 163, 74));
            card.AlertBadge.CornerRadius = new CornerRadius(7);
            card.AlertBadge.Padding = new Thickness(3.5, 0, 3.5, 0);
            card.AlertBadge.Margin = new Thickness(2);
            card.AlertBadge.Visibility = Visibility.Visible;
        }
        else
        {
            card.Alert.Text = string.Empty;
            card.AlertBadge.Visibility = Visibility.Collapsed;
        }
    }

    private void RecenterCapsule() => Canvas.SetLeft(CapsuleControl, (Width - CapsuleControl.Width) * 0.5);

    private void RefreshCapsuleStatus()
    {
        var status = TotalUnreadCount > 0 ? $"{TotalUnreadCount} 条新提醒" + (BotCounts.Missing > 0 ? " ⚠" : "") :
            BotCounts.Missing > 0 ? $"{BotCounts.Missing} 窗看不到" :
            BotCounts.Active > 0 ? $"正在看 {BotCounts.Active} 件" : BotCounts.Paused ? "已暂停" : "Tally";
        if (CapsuleStatusText.Text == status) return;
        var active = status != "Tally";
        CapsuleStatusText.Text = status;
        CapsuleControl.ToolTip = TotalUnreadCount switch { 0 => "打开工作台", 1 => "返回原窗或查看记录", _ => "选择一条提醒" };
        System.Windows.Automation.AutomationProperties.SetName(CapsuleControl, status);
        CapsuleControl.Width = active ? BrushedReelTokens.ActiveWidth : BrushedReelTokens.IdleWidth;
        RecenterCapsule();
        UpdateCapsuleLight();
    }

    private void UpdateCapsuleLight()
    {
        var live = TotalUnreadCount + BotCounts.Active + BotCounts.Missing > 0;
        CapsuleLamp.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, live ? "DpLiveVermilionBrush" : "DpIslandMutedBrush");
    }

    private void Glow(CardSlotVisual card)
    {
        var lit = card.Session.Id == _hoveredCard || card.Session.Analyzing || card.Session.UnreadAlertCount > 0;
        if (lit == (card.Face.Effect != null)) return;
        card.Face.Effect = lit ? new DropShadowEffect { ShadowDepth = 0, Color = Colors.White, BlurRadius = 12, Opacity = 0.75 } : null;
    }

    private void SetHoveredCard(string? id)
    {
        if (_hoveredCard == id) return;
        _hoveredCard = id;
        if (id != null)
        {
            _wormOverlay?.HandleUserInteractedWithRack();
        }
        var y = id != null && _cards.TryGetValue(id, out var target) ? target.AnchorY : -200;
        foreach (var card in _cards.Values)
        {
            var delta = card.AnchorY - y;
            var scale = delta == 0 ? 1.26 : 1;
            var duration = TimeSpan.FromMilliseconds(SystemParameters.ClientAreaAnimation ? 170 : 0);
            card.Scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(scale, duration));
            card.Scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(scale, duration));
            card.Pull.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(delta == 0 ? -12 : 0, duration));
            card.Pull.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(Math.Abs(delta) <= 52 ? Math.Sign(delta) * 6 : 0, duration));
            Glow(card);
        }
    }

    private static Button ActionButton(string title, Action action)
    {
        var button = new Button { Content = title, Padding = new Thickness(8, 5, 8, 5), Margin = new Thickness(2), FontSize = 11 };
        button.SetResourceReference(StyleProperty, "FluidGhostButtonStyle");
        button.Click += (_, _) => action();
        return button;
    }

    private static void AddMenuItem(ContextMenu menu, string title, Action action)
    {
        var item = new MenuItem { Header = title };
        item.Click += (_, _) => action();
        menu.Items.Add(item);
    }

    private void SetRevealed(bool revealed)
    {
        revealed = revealed && (_cards.Count > 0 || _dropHighlighted);
        SyncPointerTimer();
        if (_revealed == revealed) return;
        _revealed = revealed;
        RefreshSidebarControls();
        if (!revealed) SetHoveredCard(null);
        CardsCanvas.IsHitTestVisible = revealed;
        if (revealed) WindowIsland.IsOpen = true;
        LayoutWindowRail();
    }

    private void RefreshSidebarControls() => SidebarChanged?.Invoke();

    private bool NeedsEdgeTracking => _cards.Count > 0 && _manualReveal == null && !_alwaysVisible;

    private void SyncPointerTimer()
    {
        var interval = _draggingCard != null ? 16 : NeedsEdgeTracking ? 100 : 0;
        if (_closed || interval == 0)
        {
            _pointerTimer.Stop();
            return;
        }
        if (_pointerTimer.Interval.TotalMilliseconds != interval)
            _pointerTimer.Interval = TimeSpan.FromMilliseconds(interval);
        if (!_pointerTimer.IsEnabled) _pointerTimer.Start();
    }

    private void OnPointerTick(object? sender, EventArgs e)
    {
        if (_closed) return;
        var now = DateTime.UtcNow;
        if (_draggingCapsule || (_draggingCard == null && !NeedsEdgeTracking)) return;
        if (_draggingCard != null)
        {
            if (GetAsyncKeyState(0x1B) < 0) CancelCardDrag();
            return;
        }
        var pointer = Pointer();
        var capsuleWidth = CapsuleControl.Width + 10;
        var overCapsule = CapsuleControl.IsVisible && new Rect(Left + (Width - capsuleWidth) * 0.5 + _offset.X, Top + 5, capsuleWidth, 42).Contains(pointer);
        var hovered = _revealed ? _cards.Values.FirstOrDefault(card =>
            card.Root.IsHitTestVisible && card.Root.IsMouseOver) : null;
        SetHoveredCard(hovered?.Session.Id);
        var overCards = hovered != null;
        var overEdge = pointer.X >= _workArea.Right - 8 && pointer.X <= _workArea.Right &&
            pointer.Y >= IslandTop && pointer.Y <= IslandTop + IslandCanvas.Height;
        if (overCapsule || overCards || IslandCanvas.IsMouseOver || overEdge || CapsuleControl.ContextMenu?.IsOpen == true)
        {
            _pointerOutsideSince = null;
            if (overEdge) SetRevealed(true);
            return;
        }
        _pointerOutsideSince ??= now;
        if ((now - _pointerOutsideSince.Value).TotalMilliseconds < BrushedReelTokens.RackCollapseDelayMs) return;
        if (!IslandIsPinned && !_dropHighlighted && now >= _alertPeekUntil) SetRevealed(false);
    }

    private void CancelCardDrag()
    {
        if (_draggingCard is not { } id) return;
        _draggingCard = null;
        SyncPointerTimer();
        if (_cards.TryGetValue(id, out var card)) card.Root.ReleaseMouseCapture();
        RebuildLayout();
    }

    private void OnCapsuleMouseDown(object sender, MouseButtonEventArgs e)
    {
        _wormOverlay?.HandleExternalInterrupt();
        var currentX = RackCanvas.RenderTransform.Value.OffsetX;
        var currentY = Top - _workArea.Top;
        BeginAnimation(TopProperty, null);
        _offset = new Point(currentX, currentY);
        RackCanvas.RenderTransform = new TranslateTransform(currentX, 0);
        Top = _workArea.Top + currentY;
        _draggingCapsule = true;
        _capsuleMoved = false;
        _dragStartMouse = Pointer();
        _dragStartOffset = _offset;
        CapsuleControl.CaptureMouse();
        e.Handled = true;
    }

    private void OnCapsuleMouseMove(object sender, MouseEventArgs e)
    {
        if (!_draggingCapsule || e.LeftButton != MouseButtonState.Pressed) return;
        var delta = Pointer() - _dragStartMouse;
        if (!_capsuleMoved && delta.Length < 5) return;
        _capsuleMoved = true;
        MoveRack(_dragStartOffset + delta);
        e.Handled = true;
    }

    private void MoveRack(Point proposed)
    {
        var minX = _workArea.Left + 8 - Left - Width * 0.5 + CapsuleControl.Width * 0.5;
        var maxX = _workArea.Right - 8 - Left - Width * 0.5 - CapsuleControl.Width * 0.5;
        _offset = new Point(
            Math.Clamp(proposed.X, minX, Math.Max(minX, maxX)),
            Math.Clamp(proposed.Y, 0, Math.Max(0, _workArea.Height - Height)));
        RackCanvas.RenderTransform = new TranslateTransform(_offset.X, 0);
        Top = _workArea.Top + _offset.Y;
        SyncWormAnchorPoint();
    }

    private void OnCapsuleMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (!_draggingCapsule) return;
        _draggingCapsule = false;
        CapsuleControl.ReleaseMouseCapture();
        if (_capsuleMoved) FinishCapsuleDrag();
        else if (TotalUnreadCount > 0) AlertsRequested?.Invoke();
        else WorkspaceRequested?.Invoke();
        e.Handled = true;
    }

    private void FinishCapsuleDrag()
    {
        _draggingCapsule = false;
        var beforeSnap = _offset;
        var shouldSnap = Math.Abs(_offset.X) <= 44 && Math.Abs(_offset.Y) <= 21;
        if (shouldSnap)
        {
            _offset = new Point();
        }
        RebuildLayout();
        if (shouldSnap && SystemParameters.ClientAreaAnimation)
        {
            var duration = TimeSpan.FromMilliseconds(165);
            var easing = new CubicEase { EasingMode = EasingMode.EaseOut };
            var transform = new TranslateTransform();
            RackCanvas.RenderTransform = transform;
            transform.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(beforeSnap.X, 0, duration) { EasingFunction = easing });
            BeginAnimation(TopProperty, new DoubleAnimation(_workArea.Top + beforeSnap.Y, _workArea.Top, duration) { EasingFunction = easing });
        }
        SyncWormAnchorPoint();
    }

    private void OnCapsuleMouseRightUp(object sender, MouseButtonEventArgs e)
    {
        var menu = new ContextMenu();
        PopulateWormContextMenu(menu);
        CapsuleControl.ContextMenu = menu;
        menu.Closed += (_, _) => CapsuleControl.ContextMenu = null;
        menu.IsOpen = true;
        e.Handled = true;
    }

    private void PopulateWormContextMenu(ContextMenu menu)
    {
        var patrolOn = _wormConfig.PatrolPace != CapsuleWormPatrolPace.Off;
        var patrolItem = new MenuItem { Header = "猫猫虫边缘巡游", IsCheckable = true, IsChecked = patrolOn };
        patrolItem.Click += (_, _) => _wormOverlay?.TogglePatrolEnabled(_wormConfig);
        menu.Items.Add(patrolItem);

        AddMenuItem(menu, "立刻去吃一圈", () => TriggerWormEatRound());
        AddMenuItem(menu, IsSnakeGameActive ? "结束边缘贪吃蛇" : "开始边缘贪吃蛇", () => ToggleSnakeGame());
        menu.Items.Add(new Separator());
        AddMenuItem(menu, "打开工作台", () => WorkspaceRequested?.Invoke());
    }

    private void EnsureWormOverlay()
    {
        if (_wormOverlay != null || _closed) return;
        var overlay = new CapsuleWormOverlayWindow
        {
            TargetsProvider = GetWormTargets,
            IsRackHoveredProvider = () => _revealed && (_hoveredCard != null || IslandCanvas.IsMouseOver || _draggingCard != null),
            IsWorkspaceExpandedProvider = () => _workspace is { IsVisible: true, WindowState: not WindowState.Minimized },
            IconResolver = id => _cards.TryGetValue(id, out var card) ? card.IconSource : null
        };
        overlay.UpdateWorkArea(_workArea);
        overlay.SetStealthEnabled(_excludeFromCapture);
        overlay.WormActiveChanged += active =>
        {
            CapsuleControl.Opacity = active ? 0 : 1;
            CapsuleControl.IsHitTestVisible = !active;
        };
        overlay.AppReactionsUpdated += ApplyWormReactions;
        overlay.SettledAtPoint += pt =>
        {
            var proposed = new Point(pt.X - (Left + Width * 0.5), pt.Y - (_workArea.Top + 10 + CapsuleControl.Height * 0.5));
            MoveRack(proposed);
        };
        overlay.WormClicked += () =>
        {
            if (TotalUnreadCount > 0) AlertsRequested?.Invoke();
            else WorkspaceRequested?.Invoke();
        };
        overlay.WormDragStarted += pt =>
        {
            var proposed = new Point(pt.X - (Left + Width * 0.5), pt.Y - (_workArea.Top + 10 + CapsuleControl.Height * 0.5));
            MoveRack(proposed);
        };
        overlay.ConfigStatsUpdated += cfg =>
        {
            _wormConfig = cfg;
            WormConfigStatsUpdated?.Invoke(cfg);
        };
        overlay.ContextMenuRequested += PopulateWormContextMenu;
        _wormOverlay = overlay;
        SyncWormAnchorPoint();
        overlay.ApplyConfig(_wormConfig);
    }

    private void SyncWormAnchorPoint()
    {
        if (_wormOverlay == null) return;
        _wormOverlay.UpdateWorkArea(_workArea);
        var centerX = Left + Width * 0.5 + _offset.X;
        var centerY = _workArea.Top + _offset.Y + 10 + CapsuleControl.Height * 0.5;
        _wormOverlay.UpdateRestAnchorPoint(new WormPoint(centerX, centerY));
    }

    private IReadOnlyList<WormAppTarget> GetWormTargets()
    {
        if (!_revealed || _cards.Count == 0) return Array.Empty<WormAppTarget>();
        var list = new List<WormAppTarget>(_cards.Count);
        foreach (var card in _cards.Values)
        {
            var rect = new WormRect(IslandLeft + card.AnchorX, IslandTop + card.AnchorY, card.Width, card.Height);
            list.Add(new WormAppTarget(
                card.Session.Id,
                DisplayTitle(card.Session),
                rect,
                card.Session.UnreadAlertCount > 0,
                card.Session.Analyzing));
        }
        return list;
    }

    private void ApplyWormReactions(IReadOnlyDictionary<string, WormAppReaction> reactions, string? superFruitPinId)
    {
        foreach (var card in _cards.Values)
        {
            if (card.Session.Id == _draggingCard) continue;
            var isSuper = card.Session.Id == superFruitPinId;

            if (!reactions.TryGetValue(card.Session.Id, out var reaction) || reaction.Kind == WormAppReactionKind.None)
            {
                card.GhostSlot.Visibility = Visibility.Collapsed;
                card.Root.Opacity = 1;
                card.Rotate.Angle = 0;
                if (card.Session.Id != _hoveredCard)
                {
                    card.Scale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
                    card.Scale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
                    card.Pull.BeginAnimation(TranslateTransform.XProperty, null);
                    card.Pull.BeginAnimation(TranslateTransform.YProperty, null);
                    card.Scale.ScaleX = 1;
                    card.Scale.ScaleY = 1;
                    card.Pull.X = 0;
                    card.Pull.Y = 0;
                }
                if (isSuper)
                {
                    card.Root.BorderBrush = new SolidColorBrush(Color.FromRgb(250, 194, 56));
                }
                else
                {
                    card.Root.SetResourceReference(Border.BorderBrushProperty, "DpGrooveBrush");
                }
                continue;
            }

            card.Scale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
            card.Scale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
            card.Pull.BeginAnimation(TranslateTransform.XProperty, null);
            card.Pull.BeginAnimation(TranslateTransform.YProperty, null);

            switch (reaction.Kind)
            {
                case WormAppReactionKind.Approaching:
                    var intensity = reaction.IntensityOrProgress;
                    card.GhostSlot.Visibility = Visibility.Collapsed;
                    card.Root.Opacity = 1;
                    card.Rotate.Angle = Math.Sin(intensity * Math.PI * 4) * 4.2 * intensity;
                    card.Pull.X = -3.5 * intensity;
                    card.Pull.Y = 0;
                    card.Scale.ScaleX = 1 + 0.04 * intensity;
                    card.Scale.ScaleY = 1 + 0.04 * intensity;
                    break;

                case WormAppReactionKind.BeingEaten:
                    var p = reaction.IntensityOrProgress;
                    var dx = reaction.MouthOrFromPoint.X - (IslandLeft + card.AnchorX + card.Width * 0.5);
                    var dy = reaction.MouthOrFromPoint.Y - (IslandTop + card.AnchorY + card.Height * 0.5);
                    card.Pull.X = dx * p * 0.88;
                    card.Pull.Y = dy * p * 0.88;
                    var sc = Math.Max(0.18, 1.0 - p * 0.78);
                    card.Scale.ScaleX = sc;
                    card.Scale.ScaleY = sc;
                    card.Rotate.Angle = p * 16.0;
                    card.Root.Opacity = Math.Max(0, 1.0 - p * 0.92);
                    card.GhostSlot.Visibility = p > 0.25 ? Visibility.Visible : Visibility.Collapsed;
                    break;

                case WormAppReactionKind.InsideBelly:
                    card.Root.Opacity = 0;
                    card.GhostSlot.Visibility = Visibility.Visible;
                    break;

                case WormAppReactionKind.PoppingOut:
                    var prog = reaction.IntensityOrProgress;
                    if (prog < 0.72)
                    {
                        card.Root.Opacity = 0;
                        card.GhostSlot.Visibility = Visibility.Visible;
                    }
                    else
                    {
                        var u = (prog - 0.72) / 0.28;
                        var bounce = 1.0 + 0.22 * Math.Sin(u * Math.PI);
                        card.GhostSlot.Visibility = Visibility.Collapsed;
                        card.Root.Opacity = 1;
                        card.Pull.X = 0;
                        card.Pull.Y = 0;
                        card.Rotate.Angle = 0;
                        card.Scale.ScaleX = bounce;
                        card.Scale.ScaleY = bounce;
                        card.Root.BorderBrush = new SolidColorBrush(Color.FromRgb(52, 199, 89));
                    }
                    break;
            }
        }
    }

    private Point Pointer()
    {
        if (!GetCursorPos(out var point)) return new Point();
        var transform = PresentationSource.FromVisual(this)?.CompositionTarget?.TransformFromDevice ?? Matrix.Identity;
        return transform.Transform(new Point(point.X, point.Y));
    }

    private void RequestTearOff(string pinId)
    {
        ScreenPoint? pointer = GetCursorPos(out var point) ? new ScreenPoint(point.X, point.Y) : null;
        TearOffRequested?.Invoke(pinId, pointer);
    }

    private static string DisplayTitle(PinSession session) => string.IsNullOrWhiteSpace(session.Title) ? session.AppName : session.Title;

    private static ImageSource ApplicationIcon(PinSession session)
    {
        try
        {
            GetWindowThreadProcessId(new IntPtr(unchecked((long)session.WindowHandle)), out var processId);
            using var process = Process.GetProcessById((int)processId);
            if (process.MainModule?.FileName is { } path)
            {
                using var icon = System.Drawing.Icon.ExtractAssociatedIcon(path);
                if (icon != null)
                {
                    var image = System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(
                        icon.Handle, Int32Rect.Empty, BitmapSizeOptions.FromWidthAndHeight(22, 22));
                    image.Freeze();
                    return image;
                }
            }
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
        return System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(
            System.Drawing.SystemIcons.Application.Handle, Int32Rect.Empty, BitmapSizeOptions.FromWidthAndHeight(22, 22));
    }

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    private static ImageSource? Thumbnail(PinSession session)
    {
        if (string.IsNullOrEmpty(session.LastThumbnailBase64)) return null;
        try
        {
            using var stream = new MemoryStream(Convert.FromBase64String(session.LastThumbnailBase64));
            var bitmap = new BitmapImage();
            bitmap.BeginInit();
            bitmap.CacheOption = BitmapCacheOption.OnLoad;
            bitmap.StreamSource = stream;
            bitmap.EndInit();
            bitmap.Freeze();
            return bitmap;
        }
        catch (FormatException) { return null; }
        catch (NotSupportedException) { return null; }
        catch (IOException) { return null; }
    }


    internal void ShowAlertList(WatchEngine.BotAlert[] alerts, Action<WatchEngine.BotAlert> visit, Action showAll)
    {
        var menu = new ContextMenu { PlacementTarget = CapsuleControl, Placement = PlacementMode.Bottom, MaxWidth = 420 };
        foreach (var alert in alerts)
        {
            var label = new TextBlock
            {
                Text = alert.Title + " · " + alert.Item.Line, TextWrapping = TextWrapping.Wrap,
                TextTrimming = TextTrimming.CharacterEllipsis, MaxHeight = 56, MaxWidth = 352
            };
            var entry = new MenuItem { Header = label };
            entry.Click += (_, _) => visit(alert);
            menu.Items.Add(entry);
        }
        menu.Items.Add(new Separator());
        AddMenuItem(menu, "在工作台查看全部提醒", showAll);
        CapsuleControl.ContextMenu = menu;
        menu.Closed += (_, _) => CapsuleControl.ContextMenu = null;
        menu.IsOpen = true;
    }

    public void Shutdown()
    {
        _closed = true;
        _wormOverlay?.Shutdown();
        _wormOverlay = null;
        BindWorkspace(null);
        _pointerTimer.Stop();
        WindowIsland.IsOpen = false;
        Close();
    }
}
