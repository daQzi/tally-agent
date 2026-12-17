using System;
using System.Windows;
using System.Windows.Media;

namespace DingPin.Windows.UI.Controls;

/// Animated "Tally Window" (哨灯视窗) brand mark used by the Windows launch overlay.
public sealed class LaunchCamera : FrameworkElement
{
    public static readonly DependencyProperty ProgressProperty = DependencyProperty.Register(
        nameof(Progress), typeof(double), typeof(LaunchCamera), new FrameworkPropertyMetadata(0d, FrameworkPropertyMetadataOptions.AffectsRender));

    public double Progress
    {
        get => (double)GetValue(ProgressProperty);
        set => SetValue(ProgressProperty, value);
    }

    protected override void OnRender(DrawingContext dc)
    {
        double Phase(double start, double end)
        {
            var t = Math.Clamp((Progress - start) / (end - start), 0, 1);
            return t * t * (3 - 2 * t);
        }

        var bodyReveal = Phase(0.0, 0.36);
        var grooveSweep = Phase(0.22, 0.62);
        var lamp = Phase(0.55, 1.0);

        var width = ActualWidth > 0 ? ActualWidth : 320;
        var height = ActualHeight > 0 ? ActualHeight : 205;
        var side = Math.Min(width, height);
        var scale = (side / 512.0) * (0.93 + 0.07 * bodyReveal);
        var offsetX = (width - 512.0 * scale) / 2.0;
        var offsetY = (height - 512.0 * scale) / 2.0;

        dc.PushOpacity(0.15 + 0.85 * bodyReveal);
        dc.PushTransform(new TranslateTransform(offsetX, offsetY));
        dc.PushTransform(new ScaleTransform(scale, scale));

        // 1. Deep anodized midnight-slate chassis
        var chassisBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(45, 56, 73), 0.0),
                new(Color.FromRgb(24, 32, 45), 0.52),
                new(Color.FromRgb(14, 19, 28), 1.0)
            }
        };
        var rimPen = new Pen(new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromArgb(62, 255, 255, 255), 0.0),
                new(Color.FromArgb(12, 255, 255, 255), 0.5),
                new(Color.FromArgb(115, 0, 0, 0), 1.0)
            }
        }, 3.5);
        dc.DrawRoundedRectangle(chassisBrush, rimPen, new Rect(2, 2, 508, 508), 112, 112);

        // 2. Machined brushed-silver inner bezel
        var bezelRect = new Rect(54, 54, 404, 404);
        dc.DrawRoundedRectangle(null, new Pen(new SolidColorBrush(Color.FromArgb(174, 0, 0, 0)), 4),
            new Rect(52, 52, 408, 408), 72, 72);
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
        dc.DrawRoundedRectangle(silverBrush, null, bezelRect, 70, 70);

        // 3. Recessed workbench window interior
        var innerRect = new Rect(77, 77, 358, 358);
        var innerBrush = new LinearGradientBrush
        {
            StartPoint = new Point(0.5, 0),
            EndPoint = new Point(0.5, 1),
            GradientStops = new GradientStopCollection
            {
                new(Color.FromRgb(37, 46, 60), 0.0),
                new(Color.FromRgb(27, 34, 45), 0.5),
                new(Color.FromRgb(21, 27, 37), 1.0)
            }
        };
        dc.DrawRoundedRectangle(innerBrush, null, innerRect, 47, 47);

        var innerClip = new RectangleGeometry(innerRect, 47, 47);
        dc.PushClip(innerClip);

        var topBarY = innerRect.Top + innerRect.Height * 0.285;
        var sidebarX = innerRect.Left + innerRect.Width * 0.255;

        // Animated engraved workbench split grooves
        var hWidth = innerRect.Width * grooveSweep;
        var vHeight = (innerRect.Bottom - topBarY) * grooveSweep;
        var grooveBrush = new SolidColorBrush(Color.FromRgb(8, 11, 18));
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
        dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(61, 18, 20)), null, lampCenter, 20.5, 20.5);
        dc.PushOpacity(0.18 + 0.82 * lamp);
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

        dc.Pop();
        dc.Pop();
        dc.Pop();
    }
}
