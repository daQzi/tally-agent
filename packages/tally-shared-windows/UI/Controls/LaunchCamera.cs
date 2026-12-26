using System;
using System.Windows;
using System.Windows.Media;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Controls;

/// Animated "Tally Window" (哨灯视窗) brand mark used by the Windows launch overlay.
public sealed class LaunchCamera : FrameworkElement
{
    // Centre of the 23-unit bezel. Start and finish directly above the LED.
    private static readonly PathGeometry Track = MakeTrack();
    private const double Perimeter = 4 * 264 + 2 * Math.PI * 58.5;

    private static PathGeometry MakeTrack()
    {
        var path = PathGeometry.CreateFromGeometry(Geometry.Parse(
            "M377 65.5 H124 C91.7 65.5 65.5 91.7 65.5 124 V388 " +
            "C65.5 420.3 91.7 446.5 124 446.5 H388 C420.3 446.5 446.5 420.3 446.5 388 " +
            "V124 C446.5 91.7 420.3 65.5 388 65.5 H377"));
        path.Freeze();
        return path;
    }

    public static readonly DependencyProperty ProgressProperty = DependencyProperty.Register(
        nameof(Progress), typeof(double), typeof(LaunchCamera), new FrameworkPropertyMetadata(0d, FrameworkPropertyMetadataOptions.AffectsRender));

    public double Progress
    {
        get => (double)GetValue(ProgressProperty);
        set => SetValue(ProgressProperty, value);
    }

    protected override void OnRender(DrawingContext dc)
    {
        const double motionMs = BrushedReelTokens.LaunchMs - BrushedReelTokens.LaunchFadeMs;
        const double traceEnd = BrushedReelTokens.LaunchTraceMs;
        const double ignition = BrushedReelTokens.LaunchIgniteMs;
        var time = Progress * motionMs;
        double Phase(double start, double end)
        {
            var t = Math.Clamp((time - start) / (end - start), 0, 1);
            return t * t * (3 - 2 * t);
        }

        var bodyReveal = Phase(0, traceEnd * 0.55);
        var grooveSweep = Phase(traceEnd * 0.42, traceEnd);
        var trace = 0.32 * Math.Clamp(time / traceEnd, 0, 1) + 0.68 * Phase(0, traceEnd);
        var drop = Phase(traceEnd, ignition);
        var lamp = Phase(ignition, BrushedReelTokens.LaunchLitMs);
        var ring = Phase(ignition, motionMs);

        void StrokeTrack(Brush brush, double thickness, double from = 0)
        {
            if (trace <= from) return;
            var pen = new Pen(brush, thickness) { DashCap = PenLineCap.Round, StartLineCap = PenLineCap.Round };
            if (trace < 1 || from > 0)
            {
                var units = Perimeter / thickness;
                pen.DashStyle = new DashStyle(new[] { units * (trace - from), units + 1 }, -from * units);
            }
            dc.DrawGeometry(null, pen, Track);
        }

        var width = ActualWidth > 0 ? ActualWidth : 320;
        var height = ActualHeight > 0 ? ActualHeight : 205;
        var side = Math.Min(width, height);
        var scale = (side / 512.0) * (0.966 + 0.034 * bodyReveal);
        var offsetX = (width - 512.0 * scale) / 2.0;
        var offsetY = (height - 512.0 * scale) / 2.0;

        dc.PushOpacity(0.58 + 0.42 * bodyReveal);
        dc.PushTransform(new TranslateTransform(offsetX, offsetY));
        dc.PushTransform(new ScaleTransform(scale, scale));

        // 1. Deep anodized Flight Deck midnight-slate chassis
        var chassisBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(45, 53, 74), 0.0),
                new(Color.FromRgb(26, 30, 45), 0.48),
                new(Color.FromRgb(14, 17, 26), 1.0)
            }
        };
        var rimPen = new Pen(new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromArgb(66, 255, 255, 255), 0.0),
                new(Color.FromArgb(12, 255, 255, 255), 0.5),
                new(Color.FromArgb(122, 0, 0, 0), 1.0)
            }
        }, 3.5);
        dc.DrawRoundedRectangle(chassisBrush, rimPen, new Rect(2, 2, 508, 508), 112, 112);

        // 2. Machined brushed-silver inner bezel
        dc.DrawGeometry(null, new Pen(new SolidColorBrush(Color.FromArgb(158, 0, 0, 0)), 28), Track);
        var silverBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0),
            EndPoint = new Point(1, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(245, 247, 252), 0.00),
                new(Color.FromRgb(209, 217, 227), 0.24),
                new(Color.FromRgb(158, 168, 184), 0.52),
                new(Color.FromRgb(224, 232, 240), 0.80),
                new(Color.FromRgb(176, 186, 201), 1.00)
            }
        };
        StrokeTrack(silverBrush, 23);

        // 3. Recessed Flight Deck workbench window interior
        var innerRect = new Rect(77, 77, 358, 358);
        var innerBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(38, 36, 54), 0.0),
                new(Color.FromRgb(27, 29, 40), 0.45),
                new(Color.FromRgb(20, 22, 31), 1.0)
            }
        };
        dc.DrawRoundedRectangle(innerBrush, null, innerRect, 47, 47);

        var innerClip = new RectangleGeometry(innerRect, 47, 47);
        dc.PushClip(innerClip);

        var topBarY = innerRect.Top + innerRect.Height * 0.285;
        var sidebarX = innerRect.Left + innerRect.Width * 0.245;

        // Animated engraved workbench split grooves
        var hWidth = innerRect.Width * grooveSweep;
        var vHeight = (innerRect.Bottom - topBarY) * grooveSweep;
        var grooveBrush = new SolidColorBrush(Color.FromRgb(8, 10, 18));
        var hiBrush = new SolidColorBrush(Color.FromArgb(28, 255, 255, 255));
        if (hWidth > 0.5)
        {
            dc.DrawRectangle(grooveBrush, null, new Rect(innerRect.Left, topBarY - 2, hWidth, 4));
            dc.DrawRectangle(hiBrush, null, new Rect(innerRect.Left, topBarY + 2, hWidth, 1.5));
        }
        if (vHeight > 0.5)
        {
            dc.DrawRectangle(grooveBrush, null, new Rect(sidebarX - 2, topBarY, 4, vHeight));
            dc.DrawRectangle(hiBrush, null, new Rect(sidebarX + 2, topBarY + 1.5, 1.5, vHeight));
        }
        if (grooveSweep > 0.02)
        {
            var paneCx = (sidebarX + innerRect.Right) / 2.0 - 4.0;
            var paneCy = (topBarY + innerRect.Bottom) / 2.0;
            var chevron = new StreamGeometry();
            using (var g = chevron.Open())
            {
                g.BeginFigure(new Point(paneCx - 65, paneCy - 40), false, false);
                g.LineTo(new Point(paneCx - 17, paneCy), true, true);
                g.LineTo(new Point(paneCx - 65, paneCy + 40), true, true);
            }
            chevron.Freeze();
            var chevronBrush = new LinearGradientBrush(Color.FromRgb(245, 247, 252), Color.FromRgb(182, 192, 212), new Point(0.5, 0), new Point(0.5, 1));
            var violetBrush = new LinearGradientBrush(Color.FromRgb(168, 155, 255), Color.FromRgb(133, 113, 245), new Point(0.5, 0), new Point(0.5, 1));
            var shadowPen = new Pen(new SolidColorBrush(Color.FromArgb(115, 0, 0, 0)), 21) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
            var chevronPen = new Pen(chevronBrush, 21) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
            var cursorPen = new Pen(violetBrush, 21) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
            dc.PushOpacity(grooveSweep);
            dc.PushTransform(new TranslateTransform(0, 3));
            dc.DrawGeometry(null, shadowPen, chevron);
            dc.DrawLine(shadowPen, new Point(paneCx + 1, paneCy + 40), new Point(paneCx + 65, paneCy + 40));
            dc.Pop();
            dc.DrawGeometry(null, chevronPen, chevron);
            dc.DrawLine(cursorPen, new Point(paneCx + 1, paneCy + 40), new Point(paneCx + 65, paneCy + 40));
            dc.Pop();
        }
        dc.DrawRoundedRectangle(null, new Pen(new SolidColorBrush(Color.FromArgb(190, 0, 0, 0)), 5), innerRect, 47, 47);
        dc.Pop();

        // 4. Signal-Red Tally Lamp ignition
        var lampCenter = new Point(innerRect.Right - 58, (innerRect.Top + topBarY) / 2.0);
        if (lamp > 0.01)
        {
            var spillRadius = 88.0 * (0.65 + 0.35 * lamp);
            var spillBrush = new RadialGradientBrush
            {
                GradientStops = new GradientStopCollection
                {
                    new(Color.FromArgb((byte)(122 * lamp), 239, 68, 68), 0.0),
                    new(Color.FromArgb((byte)(40 * lamp), 239, 68, 68), 0.45),
                    new(Colors.Transparent, 1.0)
                }
            };
            dc.DrawEllipse(spillBrush, null, lampCenter, spillRadius, spillRadius);
        }

        // Machined metallic socket ring
        dc.DrawEllipse(new SolidColorBrush(Color.FromArgb(166, 0, 0, 0)), null, lampCenter, 28, 28);
        var ringBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0),
            EndPoint = new Point(1, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(235, 240, 247), 0.0),
                new(Color.FromRgb(115, 125, 140), 0.5),
                new(Color.FromRgb(204, 212, 224), 1.0)
            }
        };
        dc.DrawEllipse(ringBrush, null, lampCenter, 26, 26);

        // Unlit LED base + lit crimson dome
        dc.DrawEllipse(new SolidColorBrush(BrushedReelTokens.Dark.LedOff), null, lampCenter, 20.5, 20.5);
        dc.PushOpacity(lamp);
        var ledBrush = new RadialGradientBrush
        {
            GradientOrigin = new Point(0.38, 0.38),
            Center = new Point(0.42, 0.42),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(255, 209, 199), 0.00),
                new(Color.FromRgb(255, 87, 71), 0.34),
                new(Color.FromRgb(237, 41, 41), 0.76),
                new(Color.FromRgb(158, 15, 20), 1.00)
            }
        };
        dc.DrawEllipse(ledBrush, null, lampCenter, 20.5, 20.5);
        dc.Pop();

        // Specular catchlight
        dc.DrawEllipse(
            new SolidColorBrush(Color.FromArgb((byte)(158 * (0.35 + 0.65 * lamp)), 255, 255, 255)),
            null,
            new Point(lampCenter.X - 4.2, lampCenter.Y - 6.8),
            5.7,
            3.9
        );

        void Glow(Point point, double radius, Color color, double strength)
        {
            color.A = (byte)(255 * strength);
            var edge = Color.FromArgb(0, color.R, color.G, color.B);
            dc.DrawEllipse(new RadialGradientBrush(color, edge), null, point, radius, radius);
        }

        if (lamp < 1)
        {
            var ice = Color.FromRgb(107, 196, 255);
            dc.PushOpacity(1 - drop);
            StrokeTrack(new SolidColorBrush(Color.FromArgb(163, ice.R, ice.G, ice.B)), 26, Math.Max(0, trace - 0.19));
            StrokeTrack(new SolidColorBrush(Color.FromArgb(184, 255, 255, 255)), 11, Math.Max(0, trace - 0.10));
            StrokeTrack(Brushes.White, 4, Math.Max(0, trace - 0.04));
            dc.Pop();

            Track.GetPointAtFractionLength(trace, out var tip, out _);
            var point = new Point(tip.X + 6 * Math.Sin(Math.PI * drop), tip.Y + (lampCenter.Y - tip.Y) * drop);
            var light = drop > 0.55 ? Color.FromRgb(255, 138, 71) : ice;
            dc.PushOpacity(1 - lamp);
            Glow(point, 82, light, 0.66);
            Glow(point, 36, light, 1);
            dc.DrawEllipse(null, new Pen(Brushes.White, 2.5), point, 15 - 5 * drop, 15 - 5 * drop);
            dc.DrawEllipse(Brushes.White, null, point, 5, 5);
            dc.Pop();
        }
        if (lamp > 0 && ring < 1)
        {
            var strength = lamp * (1 - ring);
            var red = BrushedReelTokens.Light.Signal;
            Glow(lampCenter, 134, red, 0.44 * strength);
            Glow(lampCenter, 35, Color.FromRgb(255, 149, 0), 0.62 * strength);
            var radius = 23 + 105 * Math.Sqrt(ring);
            dc.PushOpacity(0.8 * strength);
            dc.DrawEllipse(null, new Pen(new SolidColorBrush(red), 2.8), lampCenter, radius, radius);
            dc.DrawEllipse(Brushes.White, null, lampCenter, 7, 7);
            dc.Pop();
        }

        dc.Pop();
        dc.Pop();
        dc.Pop();
    }
}
