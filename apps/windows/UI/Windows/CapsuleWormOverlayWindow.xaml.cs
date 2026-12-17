using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Windows;

public sealed class WormVisualHost : FrameworkElement
{
    private CapsuleWormRenderFrame? _frame;
    private Func<string, ImageSource?>? _iconResolver;

    public void UpdateFrame(CapsuleWormRenderFrame? frame, Func<string, ImageSource?>? iconResolver)
    {
        _frame = frame;
        _iconResolver = iconResolver;
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        var frame = _frame;
        if (frame == null || !frame.IsActive || frame.Segments.Count == 0) return;

        var originX = frame.PanelScreenFrame.Left;
        var originY = frame.PanelScreenFrame.Top;

        Point ToLocal(WormPoint p) => new(p.X - originX, p.Y - originY);

        var hitLocal = new Rect(
            frame.WormHitRect.Left - originX,
            frame.WormHitRect.Top - originY,
            Math.Max(1, frame.WormHitRect.Width),
            Math.Max(1, frame.WormHitRect.Height));
        var hitFill = new SolidColorBrush(Color.FromArgb(1, 0, 0, 0));
        hitFill.Freeze();
        dc.DrawRectangle(hitFill, null, hitLocal);

        var bodyColor = Color.FromArgb(242, 19, 25, 36);
        var bodyBrush = new SolidColorBrush(bodyColor);
        bodyBrush.Freeze();

        var rimColor = frame.Mood == WormMood.AlertDash
            ? Color.FromArgb(240, 239, 68, 68)
            : (frame.IsSnakeGame ? Color.FromArgb(220, 52, 199, 89) : Color.FromArgb(65, 255, 255, 255));
        var rimBrush = new SolidColorBrush(rimColor);
        rimBrush.Freeze();

        var eyeGreen = frame.Mood == WormMood.AlertDash
            ? Color.FromRgb(239, 68, 68)
            : Color.FromRgb(52, 199, 89);
        var eyeGreenBrush = new SolidColorBrush(eyeGreen);
        eyeGreenBrush.Freeze();

        var whiteBrush = Brushes.White;
        var shadowBrush = new SolidColorBrush(Color.FromArgb(46, 0, 0, 0));
        shadowBrush.Freeze();

        var segs = frame.Segments;

        // 1. Soft drop shadow
        for (var i = segs.Count - 1; i >= 0; i--)
        {
            var pose = segs[i];
            var c = ToLocal(pose.Center);
            dc.DrawEllipse(shadowBrush, null, new Point(c.X + 1, c.Y + 2.5), pose.Radius, pose.Radius);
        }

        // 2. Cute stepping caterpillar feet on the screen-edge side
        var footPen = new Pen(rimBrush, 0.7);
        footPen.Freeze();
        for (var i = 1; i < segs.Count; i++)
        {
            var pose = segs[i];
            var c = ToLocal(pose.Center);
            var stride = Math.Sin(pose.LegPhase) * 2.4;
            var lift = Math.Max(0, Math.Cos(pose.LegPhase)) * 1.4;
            var legDist = pose.Radius * 0.76 - lift;
            var outDx = -pose.InwardNormal.Dx;
            var outDy = -pose.InwardNormal.Dy;
            var footPt = new Point(
                c.X + outDx * legDist + pose.Tangent.Dx * stride,
                c.Y + outDy * legDist + pose.Tangent.Dy * stride);
            dc.DrawEllipse(bodyBrush, footPen, footPt, 2.3, 2.3);
        }

        // 3. Outer border halo (tail -> head)
        for (var i = segs.Count - 1; i >= 0; i--)
        {
            var pose = segs[i];
            var c = ToLocal(pose.Center);
            var r = pose.Radius + 1.0;
            dc.DrawEllipse(rimBrush, null, c, r, r);
            if (i > 0)
            {
                var prev = ToLocal(segs[i - 1].Center);
                var bw = Math.Min(segs[i - 1].Radius, pose.Radius) * 1.86 + 2.0;
                var bridgePen = new Pen(rimBrush, bw) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
                bridgePen.Freeze();
                dc.DrawLine(bridgePen, prev, c);
            }
        }

        // 4. Inner unified soft body (tail -> head)
        for (var i = segs.Count - 1; i >= 0; i--)
        {
            var pose = segs[i];
            var c = ToLocal(pose.Center);
            dc.DrawEllipse(bodyBrush, null, c, pose.Radius, pose.Radius);
            if (i > 0)
            {
                var prev = ToLocal(segs[i - 1].Center);
                var bw = Math.Min(segs[i - 1].Radius, pose.Radius) * 1.86;
                var bridgePen = new Pen(bodyBrush, bw) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
                bridgePen.Freeze();
                dc.DrawLine(bridgePen, prev, c);
            }
        }

        // 5. Belly bulges showing swallowed App icons sliding toward the tail
        foreach (var pose in segs)
        {
            if (pose.BellyBulge <= 0.05) continue;
            var c = ToLocal(pose.Center);
            var ringR = pose.Radius * 0.72;
            var fillAlpha = (byte)Math.Clamp((int)(46 * pose.BellyBulge), 0, 255);
            var ringAlpha = (byte)Math.Clamp((int)(120 * pose.BellyBulge), 0, 255);
            var bulgeFill = new SolidColorBrush(Color.FromArgb(fillAlpha, eyeGreen.R, eyeGreen.G, eyeGreen.B));
            var bulgeStroke = new Pen(new SolidColorBrush(Color.FromArgb(ringAlpha, eyeGreen.R, eyeGreen.G, eyeGreen.B)), 1.0);
            bulgeFill.Freeze();
            bulgeStroke.Freeze();
            dc.DrawEllipse(bulgeFill, bulgeStroke, c, ringR, ringR);

            if (pose.BellyPinId != null && _iconResolver?.Invoke(pose.BellyPinId) is { } img)
            {
                var side = Math.Min(15.5, pose.Radius * 1.15);
                var rect = new Rect(c.X - side * 0.5, c.Y - side * 0.5, side, side);
                dc.PushOpacity(Math.Min(1.0, 0.45 + 0.55 * pose.BellyBulge));
                dc.PushClip(new RectangleGeometry(rect, 3.8, 3.8));
                dc.DrawImage(img, rect);
                dc.Pop();
                dc.Pop();
            }
        }

        // 6. Head face (Sentry Eyes + mood expressions + chomp mouth)
        var head = segs[0];
        var hc = ToLocal(head.Center);
        var faceCenter = new Point(hc.X + head.Tangent.Dx * 1.4, hc.Y + head.Tangent.Dy * 1.4);
        var eyePen = new Pen(whiteBrush, 1.6) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
        eyePen.Freeze();

        if (frame.Mood == WormMood.Stunned)
        {
            dc.DrawLine(eyePen, new Point(faceCenter.X - 5.5, faceCenter.Y - 2.5), new Point(faceCenter.X - 2.2, faceCenter.Y));
            dc.DrawLine(eyePen, new Point(faceCenter.X - 2.2, faceCenter.Y), new Point(faceCenter.X - 5.5, faceCenter.Y + 2.5));
            dc.DrawLine(eyePen, new Point(faceCenter.X + 5.5, faceCenter.Y - 2.5), new Point(faceCenter.X + 2.2, faceCenter.Y));
            dc.DrawLine(eyePen, new Point(faceCenter.X + 2.2, faceCenter.Y), new Point(faceCenter.X + 5.5, faceCenter.Y + 2.5));
        }
        else if (frame.Mood is WormMood.Happy or WormMood.PausedHover)
        {
            var leftArc = new PathGeometry(new[]
            {
                new PathFigure(new Point(faceCenter.X - 6.0, faceCenter.Y + 1.0), new[]
                {
                    new QuadraticBezierSegment(new Point(faceCenter.X - 3.75, faceCenter.Y - 3.2), new Point(faceCenter.X - 1.5, faceCenter.Y + 1.0), true)
                }, false)
            });
            var rightArc = new PathGeometry(new[]
            {
                new PathFigure(new Point(faceCenter.X + 1.5, faceCenter.Y + 1.0), new[]
                {
                    new QuadraticBezierSegment(new Point(faceCenter.X + 3.75, faceCenter.Y - 3.2), new Point(faceCenter.X + 6.0, faceCenter.Y + 1.0), true)
                }, false)
            });
            dc.DrawGeometry(null, eyePen, leftArc);
            dc.DrawGeometry(null, eyePen, rightArc);
        }
        else
        {
            var eyeW = Math.Max(4.2, head.Radius * 0.42);
            var eyeH = Math.Max(6.8, head.Radius * 0.68);
            var sep = Math.Max(3.6, head.Radius * 0.34);
            var leftRect = new Rect(faceCenter.X - sep - eyeW * 0.5, faceCenter.Y - eyeH * 0.5, eyeW, eyeH);
            var rightRect = new Rect(faceCenter.X + sep - eyeW * 0.5, faceCenter.Y - eyeH * 0.5, eyeW, eyeH);
            dc.DrawRoundedRectangle(whiteBrush, null, leftRect, eyeW * 0.5, eyeW * 0.5);
            dc.DrawRoundedRectangle(whiteBrush, null, rightRect, eyeW * 0.5, eyeW * 0.5);

            var pRadius = frame.Mood is WormMood.Chomping or WormMood.AlertDash ? 1.7 : 1.4;
            var dx = Math.Clamp(frame.GazeVector.Dx * 1.4, -eyeW * 0.25, eyeW * 0.25);
            var dy = Math.Clamp(frame.GazeVector.Dy * 1.4, -eyeH * 0.22, eyeH * 0.22);
            dc.DrawEllipse(eyeGreenBrush, null, new Point(leftRect.X + leftRect.Width * 0.5 + dx, leftRect.Y + leftRect.Height * 0.5 + dy), pRadius, pRadius);
            dc.DrawEllipse(eyeGreenBrush, null, new Point(rightRect.X + rightRect.Width * 0.5 + dx, rightRect.Y + rightRect.Height * 0.5 + dy), pRadius, pRadius);
        }

        if (frame.MouthOpen > 0.08)
        {
            var mouthPt = new Point(
                hc.X + head.Tangent.Dx * (head.Radius * 0.72),
                hc.Y + head.Tangent.Dy * (head.Radius * 0.72));
            var rx = Math.Max(2.2, 4.4 * frame.MouthOpen);
            var ry = Math.Max(2.2, 5.0 * frame.MouthOpen);
            var mouthBrush = new SolidColorBrush(Color.FromRgb(245, 107, 117));
            var mouthPen = new Pen(whiteBrush, 0.8);
            mouthBrush.Freeze();
            mouthPen.Freeze();
            dc.DrawEllipse(mouthBrush, mouthPen, mouthPt, rx, ry);
        }

        // 7. Popping-out App icons arcing back to their slots
        foreach (var pop in frame.PoppingIcons)
        {
            var c = ToLocal(pop.CurrentPoint);
            var side = 24.0 * pop.Scale;
            var rect = new Rect(c.X - side * 0.5, c.Y - side * 0.5, side, side);
            var bgRect = new Rect(rect.X - 2, rect.Y - 2, rect.Width + 4, rect.Height + 4);
            var popPen = new Pen(eyeGreenBrush, 1.0);
            popPen.Freeze();

            dc.PushTransform(new RotateTransform(pop.RotationDegrees, c.X, c.Y));
            dc.DrawRoundedRectangle(bodyBrush, popPen, bgRect, 7, 7);
            if (_iconResolver?.Invoke(pop.Id) is { } img)
            {
                dc.PushClip(new RectangleGeometry(rect, 5.5, 5.5));
                dc.DrawImage(img, rect);
                dc.Pop();
            }
            else
            {
                dc.DrawEllipse(eyeGreenBrush, null, c, 5, 5);
            }
            dc.Pop();
        }

        // 8. Sparkle / puff / heart / crumb particles
        foreach (var pt in frame.Particles)
        {
            var c = ToLocal(pt.Position);
            var alpha = (byte)Math.Clamp((int)(pt.Opacity * 255), 0, 255);
            if (alpha < 5) continue;

            switch (pt.Kind)
            {
                case WormParticleKind.Sparkle:
                {
                    var brush = new SolidColorBrush(Color.FromArgb(alpha, 250, 204, 76));
                    brush.Freeze();
                    dc.DrawEllipse(brush, null, c, pt.Size * 0.65, pt.Size * 0.65);
                    break;
                }
                case WormParticleKind.Puff:
                {
                    var brush = new SolidColorBrush(Color.FromArgb((byte)(alpha * 0.45), 241, 245, 249));
                    brush.Freeze();
                    dc.DrawEllipse(brush, null, c, pt.Size * 0.75, pt.Size * 0.75);
                    break;
                }
                case WormParticleKind.Heart:
                {
                    var brush = new SolidColorBrush(Color.FromArgb(alpha, 245, 115, 143));
                    brush.Freeze();
                    dc.DrawEllipse(brush, null, c, pt.Size * 0.6, pt.Size * 0.6);
                    break;
                }
                case WormParticleKind.Crumb:
                {
                    var brush = new SolidColorBrush(Color.FromArgb(alpha, eyeGreen.R, eyeGreen.G, eyeGreen.B));
                    brush.Freeze();
                    dc.DrawEllipse(brush, null, c, pt.Size * 0.45, pt.Size * 0.45);
                    break;
                }
                case WormParticleKind.AlertRing:
                {
                    var pen = new Pen(new SolidColorBrush(Color.FromArgb(alpha, 239, 68, 68)), 1.5);
                    pen.Freeze();
                    dc.DrawEllipse(null, pen, c, pt.Size, pt.Size);
                    break;
                }
            }
        }
    }
}

public partial class CapsuleWormOverlayWindow : Window
{
    private const int WmNcHitTest = 0x0084;
    private static readonly IntPtr HtTransparent = new(-1);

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

    private readonly CapsuleWormEngine _engine = new();
    private readonly DispatcherTimer _idleWakeTimer = new();
    private readonly Dictionary<ulong, Popup> _foodPopups = new();
    private readonly Stopwatch _frameClock = new();
    private bool _renderingSubscribed;
    private double _lastFrameSeconds;
    private bool _needsHighFps;
    private bool _excludeFromCapture;
    private bool _closed;
    private bool _isDraggingWorm;
    private Point _dragStartMouse;
    private CapsuleWormRenderFrame? _lastFrame;
    private HwndSource? _hwndSource;
    private Rect _workArea;
    private WormPoint? _restAnchorPoint;

    public Func<IReadOnlyList<WormAppTarget>>? TargetsProvider { get; set; }
    public Func<bool>? IsRackHoveredProvider { get; set; }
    public Func<bool>? IsWorkspaceExpandedProvider { get; set; }
    public Func<string, ImageSource?>? IconResolver { get; set; }

    public event Action<bool>? WormActiveChanged;
    public event Action<IReadOnlyDictionary<string, WormAppReaction>, string?>? AppReactionsUpdated;
    public event Action<WormPoint>? SettledAtPoint;
    public event Action? WormClicked;
    public event Action<Point>? WormDragStarted;
    public event Action<CapsuleWormConfig>? ConfigStatsUpdated;
    public event Action<ContextMenu>? ContextMenuRequested;

    public bool IsWormActive => _lastFrame?.IsActive == true;
    public bool IsSnakeGameActive => _engine.IsSnakeGameActive;

    public CapsuleWormOverlayWindow()
    {
        InitializeComponent();
        _workArea = SystemParameters.WorkArea;
        _idleWakeTimer.Tick += OnIdleWakeTick;

        SourceInitialized += (_, _) =>
        {
            var helper = new WindowInteropHelper(this);
            _hwndSource = HwndSource.FromHwnd(helper.Handle);
            _hwndSource?.AddHook(WndProc);
            DwmThemeHelper.ApplyFloatingOverlayAttributes(helper.Handle, _excludeFromCapture);
        };

        VisualHost.MouseLeftButtonDown += OnVisualHostMouseDown;
        VisualHost.MouseMove += OnVisualHostMouseMove;
        VisualHost.MouseLeftButtonUp += OnVisualHostMouseUp;
        VisualHost.MouseRightButtonUp += OnVisualHostRightUp;
    }

    public void UpdateWorkArea(Rect workArea)
    {
        _workArea = workArea;
    }

    public void UpdateRestAnchorPoint(WormPoint? anchor)
    {
        _restAnchorPoint = anchor;
        _engine.SyncRestAnchorPoint(anchor, BuildTrack());
    }

    public void SetStealthEnabled(bool stealth)
    {
        _excludeFromCapture = stealth;
        var handle = new WindowInteropHelper(this).Handle;
        if (handle != IntPtr.Zero)
        {
            DwmThemeHelper.ApplyFloatingOverlayAttributes(handle, stealth);
        }
        foreach (var popup in _foodPopups.Values)
        {
            if (PresentationSource.FromVisual(popup.Child) is HwndSource src)
            {
                DwmThemeHelper.ApplyFloatingOverlayAttributes(src.Handle, stealth, clickThrough: true);
            }
        }
    }

    public void ApplyConfig(CapsuleWormConfig config)
    {
        _engine.UpdateConfig(config);
        if (!CanAnimateNow())
        {
            HaltActiveLoop();
            return;
        }
        if (_engine.Phase == WormPhase.Resting && !IsWormActive)
        {
            ScheduleIdleWakeIfNeeded();
        }
        else
        {
            EnsureRenderLoopRunning();
        }
    }

    public void TriggerEatRoundNow()
    {
        if (!CanTriggerInteractive()) return;
        var track = BuildTrack();
        _engine.SyncRestAnchorPoint(_restAnchorPoint, track);
        var targets = TargetsProvider?.Invoke() ?? Array.Empty<WormAppTarget>();
        _engine.TriggerPatrolOrEatRound(track, targets, preferEating: targets.Count > 0);
        _idleWakeTimer.Stop();
        EnsureRenderLoopRunning();
    }

    public void TogglePatrolEnabled(CapsuleWormConfig config)
    {
        config.PatrolPace = config.PatrolPace == CapsuleWormPatrolPace.Off
            ? CapsuleWormPatrolPace.Calm
            : CapsuleWormPatrolPace.Off;
        ApplyConfig(config);
        ConfigStatsUpdated?.Invoke(config);
        if (config.PatrolPace != CapsuleWormPatrolPace.Off)
        {
            TriggerEatRoundNow();
        }
    }

    public void ToggleSnakeGame()
    {
        if (_engine.IsSnakeGameActive)
        {
            StopSnakeGame();
        }
        else
        {
            StartSnakeGame();
        }
    }

    public void StartSnakeGame()
    {
        if (!CanTriggerInteractive()) return;
        var track = BuildTrack();
        _engine.SyncRestAnchorPoint(_restAnchorPoint, track);
        var targets = TargetsProvider?.Invoke() ?? Array.Empty<WormAppTarget>();
        _engine.StartSnakeGame(track, targets);
        _idleWakeTimer.Stop();
        EnsureRenderLoopRunning();
    }

    public void StopSnakeGame()
    {
        if (!_engine.IsSnakeGameActive) return;
        ClearFoodPopups();
        var track = BuildTrack();
        _engine.StopSnakeGame(track);
        StepAndPublish(0.016);
        HaltActiveLoop();
        ScheduleIdleWakeIfNeeded();
    }

    public void HandleNewAlert(string? targetPinId)
    {
        ClearFoodPopups();
        if (!CanAnimateNow() || !_engine.Config.AlertDashEnabled)
        {
            _engine.EjectAllSwallowedAppsImmediately();
            HaltActiveLoop();
            return;
        }
        var track = BuildTrack();
        _engine.SyncRestAnchorPoint(_restAnchorPoint, track);
        var targets = TargetsProvider?.Invoke() ?? Array.Empty<WormAppTarget>();
        _engine.TriggerAlertDash(targetPinId, track, targets);
        _idleWakeTimer.Stop();
        EnsureRenderLoopRunning();
    }

    public void HandleUserInteractedWithRack()
    {
        if (_engine.SwallowedAppCount == 0 && _engine.ActivePoppingCount == 0
            && _engine.Phase != WormPhase.Chomping && _engine.Phase != WormPhase.Stalking)
        {
            return;
        }
        _engine.EjectAllSwallowedAppsImmediately();
        AppReactionsUpdated?.Invoke(new Dictionary<string, WormAppReaction>(), null);
        if (!_engine.IsSnakeGameActive)
        {
            HaltActiveLoop();
            ScheduleIdleWakeIfNeeded();
        }
        else
        {
            StepAndPublish(0.016);
        }
    }

    public void HandleExternalInterrupt()
    {
        if (_engine.IsSnakeGameActive) StopSnakeGame();
        else if (_engine.Phase != WormPhase.Resting || IsWormActive)
        {
            _engine.EjectAllSwallowedAppsImmediately();
            HaltActiveLoop();
            ScheduleIdleWakeIfNeeded();
        }
    }

    public void Shutdown()
    {
        _closed = true;
        _idleWakeTimer.Stop();
        UnsubscribeRendering();
        ClearFoodPopups();
        _hwndSource?.RemoveHook(WndProc);
        Close();
    }

    private bool CanAnimateNow() =>
        !_closed &&
        SystemParameters.ClientAreaAnimation &&
        IsWorkspaceExpandedProvider?.Invoke() != true &&
        (_engine.Config.PatrolPace != CapsuleWormPatrolPace.Off || _engine.Phase != WormPhase.Resting || IsWormActive);

    private bool CanTriggerInteractive() =>
        !_closed &&
        SystemParameters.ClientAreaAnimation &&
        IsWorkspaceExpandedProvider?.Invoke() != true;

    private CapsulePerimeterTrack BuildTrack() =>
        new(new WormRect(_workArea.Left, _workArea.Top, _workArea.Width, _workArea.Height), _engine.Config.TrackMode);

    private void ScheduleIdleWakeIfNeeded()
    {
        _idleWakeTimer.Stop();
        if (!CanAnimateNow() || _engine.IsSnakeGameActive || _engine.Phase != WormPhase.Resting) return;
        var delay = _engine.NextRandomIdleWakeDelay();
        if (delay is not { } sec) return;
        _idleWakeTimer.Interval = TimeSpan.FromSeconds(sec);
        _idleWakeTimer.Start();
    }

    private void OnIdleWakeTick(object? sender, EventArgs e)
    {
        _idleWakeTimer.Stop();
        if (!CanAnimateNow() || _engine.Phase != WormPhase.Resting)
        {
            ScheduleIdleWakeIfNeeded();
            return;
        }
        var track = BuildTrack();
        _engine.SyncRestAnchorPoint(_restAnchorPoint, track);
        var targets = TargetsProvider?.Invoke() ?? Array.Empty<WormAppTarget>();
        _engine.TriggerPatrolOrEatRound(track, targets, preferEating: targets.Count > 0);
        EnsureRenderLoopRunning();
    }

    private void EnsureRenderLoopRunning()
    {
        if (_renderingSubscribed || _closed) return;
        _frameClock.Restart();
        _lastFrameSeconds = 0;
        CompositionTarget.Rendering += OnCompositionRendering;
        _renderingSubscribed = true;
    }

    private void UnsubscribeRendering()
    {
        if (!_renderingSubscribed) return;
        CompositionTarget.Rendering -= OnCompositionRendering;
        _renderingSubscribed = false;
        _frameClock.Stop();
    }

    private void HaltActiveLoop()
    {
        UnsubscribeRendering();
        ClearFoodPopups();
        var wasActive = _lastFrame?.IsActive == true;
        _lastFrame = null;
        MiniGameHud.Visibility = Visibility.Collapsed;
        VisualHost.UpdateFrame(null, null);
        AppReactionsUpdated?.Invoke(new Dictionary<string, WormAppReaction>(), null);
        if (IsVisible) Hide();
        if (wasActive) WormActiveChanged?.Invoke(false);
    }

    private void OnCompositionRendering(object? sender, EventArgs e)
    {
        if (_closed) return;
        var nowSec = _frameClock.Elapsed.TotalSeconds;
        var minInterval = _needsHighFps ? 0.015 : 0.032;
        var dt = nowSec - _lastFrameSeconds;
        if (dt < minInterval) return;
        _lastFrameSeconds = nowSec;

        if (_engine.IsSnakeGameActive && GetAsyncKeyState(0x1B) < 0)
        {
            StopSnakeGame();
            return;
        }

        if (!StepAndPublish(dt))
        {
            HaltActiveLoop();
            ScheduleIdleWakeIfNeeded();
        }
    }

    private bool StepAndPublish(double dt)
    {
        if (!CanAnimateNow())
        {
            _engine.EjectAllSwallowedAppsImmediately();
            return false;
        }

        var track = BuildTrack();
        var pointer = PointerDip();
        var hoveringWorm = _lastFrame != null && _lastFrame.WormHitRect.Inflate(6, 6).Contains(pointer);
        var hoveringRack = IsRackHoveredProvider?.Invoke() == true;
        var turbo = _engine.IsSnakeGameActive && Mouse.LeftButton == MouseButtonState.Pressed;

        var targets = TargetsProvider?.Invoke() ?? Array.Empty<WormAppTarget>();
        var prevHigh = _engine.Config.MiniGameHighScore;
        var prevEaten = _engine.Config.LifetimeEatenCount;

        var frame = _engine.Step(dt, track, targets, new WormStepInput(pointer, hoveringWorm, hoveringRack, turbo));
        _needsHighFps = frame.NeedsHighFrameRate;

        if (_engine.Config.MiniGameHighScore > prevHigh || _engine.Config.LifetimeEatenCount > prevEaten)
        {
            ConfigStatsUpdated?.Invoke(_engine.Config);
        }

        if (frame.SettledAnchorPoint is { } settled)
        {
            _restAnchorPoint = settled;
            SettledAtPoint?.Invoke(settled);
        }

        if (!frame.IsActive)
        {
            return false;
        }

        var wasActive = _lastFrame?.IsActive == true;
        _lastFrame = frame;

        Left = frame.PanelScreenFrame.Left;
        Top = frame.PanelScreenFrame.Top;
        Width = Math.Max(24, frame.PanelScreenFrame.Width);
        Height = Math.Max(24, frame.PanelScreenFrame.Height);
        VisualHost.Width = Width;
        VisualHost.Height = Height;

        if (!IsVisible)
        {
            Show();
            if (new WindowInteropHelper(this).Handle is var h && h != IntPtr.Zero)
            {
                DwmThemeHelper.ApplyFloatingOverlayAttributes(h, _excludeFromCapture);
            }
        }

        VisualHost.UpdateFrame(frame, IconResolver);
        SyncMiniGameHud(frame);
        SyncFoodPopups(frame.MiniGame);
        AppReactionsUpdated?.Invoke(frame.AppReactions, frame.MiniGame?.SuperFruitPinId);

        if (!wasActive) WormActiveChanged?.Invoke(true);
        return true;
    }

    private void SyncMiniGameHud(CapsuleWormRenderFrame frame)
    {
        if (frame.MiniGame is not { } game)
        {
            MiniGameHud.Visibility = Visibility.Collapsed;
            return;
        }
        HudScoreText.Text = game.Score.ToString();
        HudComboText.Text = game.Combo > 1 ? $"×{game.Combo}" : "";
        Canvas.SetLeft(MiniGameHud, game.HudScreenFrame.Left - frame.PanelScreenFrame.Left);
        Canvas.SetTop(MiniGameHud, game.HudScreenFrame.Top - frame.PanelScreenFrame.Top);
        MiniGameHud.Visibility = Visibility.Visible;
    }

    private void SyncFoodPopups(WormMiniGameSnapshot? game)
    {
        if (game == null)
        {
            ClearFoodPopups();
            return;
        }

        var activeIds = new HashSet<ulong>();
        foreach (var item in game.Foods) activeIds.Add(item.Id);

        var stale = new List<ulong>();
        foreach (var key in _foodPopups.Keys)
        {
            if (!activeIds.Contains(key)) stale.Add(key);
        }
        foreach (var key in stale)
        {
            _foodPopups[key].IsOpen = false;
            _foodPopups.Remove(key);
        }

        foreach (var food in game.Foods)
        {
            if (!_foodPopups.TryGetValue(food.Id, out var popup))
            {
                popup = CreateFoodPopup(food);
                _foodPopups[food.Id] = popup;
                popup.IsOpen = true;
            }
            popup.HorizontalOffset = Math.Round(food.ScreenPoint.X - 16);
            popup.VerticalOffset = Math.Round(food.ScreenPoint.Y - 16);
            if (popup.Child is FrameworkElement root && root.RenderTransform is ScaleTransform scale)
            {
                var pulse = 1.0 + 0.14 * Math.Sin(food.PulsePhase);
                scale.ScaleX = pulse;
                scale.ScaleY = pulse;
            }
        }
    }

    private Popup CreateFoodPopup(WormFoodItem food)
    {
        var fill = food.Kind switch
        {
            WormFoodKind.Star => Color.FromRgb(250, 204, 54),
            WormFoodKind.Treat => Color.FromRgb(245, 115, 143),
            _ => Color.FromRgb(239, 68, 68)
        };
        var badge = new Grid
        {
            Width = 32,
            Height = 32,
            IsHitTestVisible = false,
            RenderTransformOrigin = new Point(0.5, 0.5),
            RenderTransform = new ScaleTransform(1, 1)
        };
        badge.Children.Add(new Ellipse
        {
            Width = 22,
            Height = 22,
            Fill = new SolidColorBrush(Color.FromArgb(65, fill.R, fill.G, fill.B))
        });
        badge.Children.Add(new TextBlock
        {
            Text = food.Kind == WormFoodKind.Hazard ? "▲" : (food.Kind == WormFoodKind.Treat ? "♥" : "★"),
            FontSize = 14,
            FontWeight = FontWeights.Bold,
            Foreground = new SolidColorBrush(fill),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        });
        var popup = new Popup
        {
            AllowsTransparency = true,
            StaysOpen = true,
            Placement = PlacementMode.AbsolutePoint,
            Child = badge
        };
        popup.Opened += (_, _) =>
        {
            if (PresentationSource.FromVisual(badge) is HwndSource src)
            {
                DwmThemeHelper.ApplyFloatingOverlayAttributes(src.Handle, _excludeFromCapture, clickThrough: true);
            }
        };
        return popup;
    }

    private void ClearFoodPopups()
    {
        foreach (var popup in _foodPopups.Values) popup.IsOpen = false;
        _foodPopups.Clear();
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmNcHitTest && _lastFrame != null)
        {
            var raw = lParam.ToInt64();
            var screenPxX = (short)(raw & 0xFFFF);
            var screenPxY = (short)((raw >> 16) & 0xFFFF);
            var transform = PresentationSource.FromVisual(this)?.CompositionTarget?.TransformFromDevice ?? Matrix.Identity;
            var dipPt = transform.Transform(new Point(screenPxX, screenPxY));
            var wormPt = new WormPoint(dipPt.X, dipPt.Y);

            var insideWorm = _lastFrame.WormHitRect.Inflate(6, 6).Contains(wormPt);
            var insideHud = _lastFrame.MiniGame?.HudScreenFrame.Inflate(4, 4).Contains(wormPt) == true;
            if (!insideWorm && !insideHud)
            {
                handled = true;
                return HtTransparent;
            }
        }
        return IntPtr.Zero;
    }

    private WormPoint PointerDip()
    {
        if (!GetCursorPos(out var pt)) return new WormPoint(0, 0);
        var transform = PresentationSource.FromVisual(this)?.CompositionTarget?.TransformFromDevice ?? Matrix.Identity;
        var p = transform.Transform(new Point(pt.X, pt.Y));
        return new WormPoint(p.X, p.Y);
    }

    private void OnHudStopClicked(object sender, RoutedEventArgs e)
    {
        StopSnakeGame();
    }

    private void OnVisualHostMouseDown(object sender, MouseButtonEventArgs e)
    {
        _isDraggingWorm = true;
        var pt = PointerDip();
        _dragStartMouse = new Point(pt.X, pt.Y);
        VisualHost.CaptureMouse();
        e.Handled = true;
    }

    private void OnVisualHostMouseMove(object sender, MouseEventArgs e)
    {
        if (!_isDraggingWorm || e.LeftButton != MouseButtonState.Pressed) return;
        var pt = PointerDip();
        var delta = new Point(pt.X, pt.Y) - _dragStartMouse;
        if (delta.Length < 5) return;
        _isDraggingWorm = false;
        VisualHost.ReleaseMouseCapture();
        HaltActiveLoop();
        WormDragStarted?.Invoke(new Point(pt.X, pt.Y));
        e.Handled = true;
    }

    private void OnVisualHostMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (!_isDraggingWorm) return;
        _isDraggingWorm = false;
        VisualHost.ReleaseMouseCapture();
        if (_engine.IsSnakeGameActive)
        {
            _engine.ReverseDirection();
        }
        else
        {
            HaltActiveLoop();
            ScheduleIdleWakeIfNeeded();
            WormClicked?.Invoke();
        }
        e.Handled = true;
    }

    private void OnVisualHostRightUp(object sender, MouseButtonEventArgs e)
    {
        var menu = new ContextMenu();
        ContextMenuRequested?.Invoke(menu);
        if (menu.Items.Count == 0) return;
        VisualHost.ContextMenu = menu;
        menu.Closed += (_, _) => VisualHost.ContextMenu = null;
        menu.IsOpen = true;
        e.Handled = true;
    }
}
