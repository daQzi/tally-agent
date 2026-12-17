using System;
using System.Windows;
using System.Windows.Media;
using DingPin.Windows.Models;
using Microsoft.Win32;
using Application = System.Windows.Application;
using Color = System.Windows.Media.Color;

namespace DingPin.Windows.Services;

/// <summary>
/// Applies the shared Brushed Reel default and existing optional presets to WPF resources.
/// </summary>
public sealed class ThemeService
{
    public static ThemeService Instance { get; } = new();

    public bool IsCurrentlyDark { get; private set; }
    public event Action<bool>? ThemeApplied;

    private AppAppearanceMode _lastMode = AppAppearanceMode.System;
    private ThemePalettePreset _lastPreset = ThemePalettePreset.CloudAzure;
    private bool _listeningSystemEvents;

    private ThemeService() {}

    public void Apply(AppAppearanceMode mode, ThemePalettePreset preset)
    {
        _lastMode = mode;
        _lastPreset = preset;
        EnsureSystemEventsHook();

        var dark = mode switch
        {
            AppAppearanceMode.Light => false,
            AppAppearanceMode.Dark => true,
            _ => IsWindowsDarkModePreferred()
        };
        IsCurrentlyDark = dark;

        var res = Application.Current?.Resources;
        if (res is null)
        {
            ThemeApplied?.Invoke(dark);
            return;
        }

        SetReelResources(res, dark);

        if (dark)
        {
            var accent = preset switch
            {
                ThemePalettePreset.EmeraldSlate => Rgb(0x34, 0xD3, 0x99),
                ThemePalettePreset.WarmPaper => Rgb(0xE0, 0x7A, 0x5F),
                ThemePalettePreset.GraphiteIvory => Rgb(0xC8, 0xCE, 0xD8),
                _ => Rgb(0x3B, 0x82, 0xF6)
            };
            SetBrush(res, "DpCanvasBrush", Rgb(0x0D, 0x11, 0x17));
            SetBrush(res, "DpSidebarBrush", Rgb(0x12, 0x17, 0x22));
            SetBrush(res, "DpTopbarBrush", Rgb(0x14, 0x19, 0x24));
            SetBrush(res, "DpSurfaceBrush", Rgb(0x16, 0x1B, 0x26));
            SetBrush(res, "DpElevatedBrush", Rgb(0x1F, 0x26, 0x36));
            SetBrush(res, "DpRecessedBrush", Rgb(0x11, 0x16, 0x20));
            SetBrush(res, "DpCapsuleBgBrush", Rgb(0x0B, 0x0F, 0x17));
            SetBrush(res, "DpCapsuleInkBrush", Rgb(0xF8, 0xFA, 0xFC));
            SetBrush(res, "DpCapsuleMutedBrush", Rgb(0x8B, 0x97, 0xAD));
            SetBrush(res, "DpCapsuleBorderBrush", Argb(0x26, 0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpHomeCapsuleBgBrush", Argb(0xE0, 0x16, 0x1B, 0x26));
            SetBrush(res, "DpHomeCapsuleInkBrush", Rgb(0xF1, 0xF5, 0xF9));
            SetBrush(res, "DpHomeCapsuleMutedBrush", Rgb(0x94, 0xA3, 0xB8));
            SetBrush(res, "DpHomeCapsuleBorderBrush", Argb(0x2E, 0x60, 0xA5, 0xFA));
            SetBrush(res, "DpHomeCapsuleTabHoverBrush", Argb(0x16, 0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpHomeCapsuleTabActiveBrush", Argb(0x2E, 0x60, 0xA5, 0xFA));
            SetBrush(res, "DpHomeCapsuleTabActiveBorderBrush", Argb(0x52, 0x60, 0xA5, 0xFA));
            SetBrush(res, "DpHomeCapsuleDividerBrush", Argb(0x22, 0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpBorderBrush", Rgb(0x26, 0x30, 0x42));
            SetBrush(res, "DpBorderStrongBrush", Rgb(0x36, 0x43, 0x59));
            SetBrush(res, "DpInkBrush", Rgb(0xF1, 0xF5, 0xF9));
            SetBrush(res, "DpMutedBrush", Rgb(0x94, 0xA3, 0xB8));
            SetBrush(res, "DpAccentBrush", accent);
            SetBrush(res, "DpAccentInkBrush", Rgb(0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpAccentSoftBrush", Argb(0x29, 0x3B, 0x82, 0xF6));
            SetBrush(res, "DpSuccessBrush", Rgb(0x22, 0xC5, 0x5E));
            SetBrush(res, "DpSuccessSoftBrush", Argb(0x24, 0x22, 0xC5, 0x5E));
            SetBrush(res, "DpAlertBrush", Rgb(0xF8, 0x71, 0x71));
            SetBrush(res, "DpAlertSoftBrush", Argb(0x26, 0xEF, 0x44, 0x44));
            SetBrush(res, "DpLiveVermilionBrush", Rgb(0xF8, 0x71, 0x71));
            SetBrush(res, "DpUpdateAmberBrush", Rgb(0xF5, 0x9E, 0x0B));
            SetBrush(res, "DpUpdateAmberSoftBrush", Argb(0x26, 0xF5, 0x9E, 0x0B));
        }
        else
        {
            var accent = preset switch
            {
                ThemePalettePreset.EmeraldSlate => Rgb(0x0F, 0x76, 0x6E),
                ThemePalettePreset.WarmPaper => Rgb(0xB4, 0x53, 0x39),
                ThemePalettePreset.GraphiteIvory => Rgb(0x27, 0x27, 0x2A),
                _ => Rgb(0x25, 0x63, 0xEB)
            };
            SetBrush(res, "DpCanvasBrush", Rgb(0xF4, 0xF6, 0xF9));
            SetBrush(res, "DpSidebarBrush", Rgb(0xED, 0xF1, 0xF7));
            SetBrush(res, "DpTopbarBrush", Rgb(0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpSurfaceBrush", Rgb(0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpElevatedBrush", Rgb(0xED, 0xF1, 0xF7));
            SetBrush(res, "DpRecessedBrush", Rgb(0xED, 0xF1, 0xF7));
            SetBrush(res, "DpCapsuleBgBrush", Rgb(0x11, 0x18, 0x27));
            SetBrush(res, "DpCapsuleInkBrush", Rgb(0xF8, 0xFA, 0xFC));
            SetBrush(res, "DpCapsuleMutedBrush", Rgb(0x94, 0xA3, 0xB8));
            SetBrush(res, "DpCapsuleBorderBrush", Argb(0x24, 0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpHomeCapsuleBgBrush", Argb(0xEB, 0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpHomeCapsuleInkBrush", Rgb(0x0F, 0x17, 0x2A));
            SetBrush(res, "DpHomeCapsuleMutedBrush", Rgb(0x64, 0x74, 0x8B));
            SetBrush(res, "DpHomeCapsuleBorderBrush", Rgb(0xE2, 0xE8, 0xF0));
            SetBrush(res, "DpHomeCapsuleTabHoverBrush", Argb(0x0F, 0x0F, 0x17, 0x2A));
            SetBrush(res, "DpHomeCapsuleTabActiveBrush", Argb(0x1C, 0x25, 0x63, 0xEB));
            SetBrush(res, "DpHomeCapsuleTabActiveBorderBrush", Argb(0x38, 0x25, 0x63, 0xEB));
            SetBrush(res, "DpHomeCapsuleDividerBrush", Rgb(0xE2, 0xE8, 0xF0));
            SetBrush(res, "DpBorderBrush", Rgb(0xE2, 0xE8, 0xF0));
            SetBrush(res, "DpBorderStrongBrush", Rgb(0xCB, 0xD5, 0xE1));
            SetBrush(res, "DpInkBrush", Rgb(0x0F, 0x17, 0x2A));
            SetBrush(res, "DpMutedBrush", Rgb(0x64, 0x74, 0x8B));
            SetBrush(res, "DpAccentBrush", accent);
            SetBrush(res, "DpAccentInkBrush", Rgb(0xFF, 0xFF, 0xFF));
            SetBrush(res, "DpAccentSoftBrush", Color.FromArgb(0x1A, accent.R, accent.G, accent.B));
            SetBrush(res, "DpSuccessBrush", Rgb(0x16, 0xA3, 0x4A));
            SetBrush(res, "DpSuccessSoftBrush", Argb(0x1F, 0x16, 0xA3, 0x4A));
            SetBrush(res, "DpAlertBrush", Rgb(0xDC, 0x26, 0x26));
            SetBrush(res, "DpAlertSoftBrush", Argb(0x1A, 0xDC, 0x26, 0x26));
            SetBrush(res, "DpLiveVermilionBrush", Rgb(0xDC, 0x26, 0x26));
            SetBrush(res, "DpUpdateAmberBrush", Rgb(0xD9, 0x77, 0x06));
            SetBrush(res, "DpUpdateAmberSoftBrush", Argb(0x1F, 0xD9, 0x77, 0x06));
        }

        ThemeApplied?.Invoke(dark);
    }

    private static void SetReelResources(ResourceDictionary resources, bool dark)
    {
        var paper = dark ? BrushedReelTokens.Dark : BrushedReelTokens.Light;
        var soft = WithOpacity(paper.Ink, dark ? 0.18 : 0.08);
        var brushes = new (string Name, Color Color)[]
        {
            ("Canvas", paper.PlateMid), ("Sidebar", paper.PlateMid), ("Topbar", paper.PlateMid),
            ("Surface", paper.PlateMid), ("Elevated", paper.PlateMid), ("Recessed", paper.PlateBottom),
            ("CapsuleBg", paper.Strip), ("CapsuleInk", paper.Readout),
            ("CapsuleMuted", paper.Sleeve), ("CapsuleBorder", paper.StripDim),
            ("IslandBg", paper.Strip), ("IslandInk", paper.Readout),
            ("IslandMuted", paper.Sleeve), ("IslandBorder", paper.StripDim),
            ("HomeCapsuleBg", paper.PlateMid), ("HomeCapsuleInk", paper.Ink),
            ("HomeCapsuleMuted", paper.Label), ("HomeCapsuleBorder", paper.EngraveDark),
            ("HomeCapsuleTabHover", soft), ("HomeCapsuleTabActive", soft), ("HomeCapsuleTabActiveBorder", paper.Ink),
            ("HomeCapsuleDivider", paper.EngraveDark), ("Border", paper.EngraveDark),
            ("BorderStrong", WithOpacity(paper.Label, 0.40)), ("Ink", paper.Ink), ("Muted", paper.Label),
            ("Accent", paper.Ink), ("AccentInk", paper.PlateTop), ("AccentSoft", soft),
            ("Success", paper.Ink), ("SuccessSoft", soft), ("Alert", paper.Ink),
            ("AlertSoft", soft), ("LiveVermilion", paper.Signal),
            ("UpdateAmber", paper.Ink), ("UpdateAmberSoft", soft), ("EngraveLight", paper.EngraveLight)
        };
        foreach (var (name, color) in brushes) SetBrush(resources, $"Dp{name}Brush", color);
        var sky = new LinearGradientBrush { StartPoint = new Point(0.5, 0), EndPoint = new Point(0.5, 1) };
        sky.GradientStops.Add(new GradientStop(paper.PlateTop, 0));
        sky.GradientStops.Add(new GradientStop(paper.PlateMid, 0.5));
        sky.GradientStops.Add(new GradientStop(paper.PlateBottom, 1));
        sky.Freeze();
        resources["DpSkyBrush"] = sky;
        var face = new RadialGradientBrush(paper.EngraveLight, paper.KnobLow)
        {
            Center = new Point(0.15, 0.12), GradientOrigin = new Point(0.15, 0.12), RadiusX = 1, RadiusY = 1
        };
        face.Freeze();
        resources["DpKnobBrush"] = face;
        var cut = new LinearGradientBrush(paper.EngraveDark, paper.EngraveLight, 90);
        cut.Freeze();
        resources["DpGrooveBrush"] = cut;
    }

    private static Color WithOpacity(Color color, double opacity) =>
        Color.FromArgb((byte)Math.Round(color.A * opacity), color.R, color.G, color.B);

    private void EnsureSystemEventsHook()
    {
        if (_listeningSystemEvents) return;
        _listeningSystemEvents = true;
        try
        {
            SystemEvents.UserPreferenceChanged += (_, e) =>
            {
                if (_lastMode != AppAppearanceMode.System) return;
                if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color)
                {
                    Application.Current?.Dispatcher?.BeginInvoke(() => Apply(_lastMode, _lastPreset));
                }
            };
        }
        catch
        {
            // Ignore in restricted environments.
        }
    }

    public static bool IsWindowsDarkModePreferred()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            var val = key?.GetValue("AppsUseLightTheme");
            if (val is int intVal) return intVal == 0;
        }
        catch
        {
            // Ignore registry lookup errors in restricted environments.
        }
        return false;
    }

    private static Color Rgb(byte r, byte g, byte b) => Color.FromRgb(r, g, b);
    private static Color Argb(byte a, byte r, byte g, byte b) => Color.FromArgb(a, r, g, b);

    private static void SetBrush(ResourceDictionary res, string key, Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        res[key] = brush;
    }
}
