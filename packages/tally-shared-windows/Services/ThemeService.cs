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

        ThemeApplied?.Invoke(dark);
    }

    private static void SetReelResources(ResourceDictionary resources, bool dark)
    {
        var paper = dark ? BrushedReelTokens.Dark : BrushedReelTokens.Light;
        var accentInk = dark ? paper.PlateTop : Color.FromRgb(0xFF, 0xFF, 0xFF);
        var soft = WithOpacity(paper.Ink, dark ? 0.14 : 0.06);
        var brushes = new (string Name, Color Color)[]
        {
            ("Canvas", paper.PlateTop),
            ("Sidebar", paper.Well),
            ("Topbar", paper.PlateTop),
            ("Surface", paper.Surface),
            ("Elevated", paper.Surface),
            ("Recessed", paper.Bubble),
            ("CapsuleBg", paper.Strip),
            ("CapsuleInk", paper.Readout),
            ("CapsuleMuted", paper.ReadoutDim),
            ("CapsuleBorder", Argb(0x24, 0xFF, 0xFF, 0xFF)),
            ("IslandBg", paper.Strip),
            ("IslandInk", paper.Readout),
            ("IslandMuted", paper.ReadoutDim),
            ("IslandBorder", paper.StripDim),
            ("HomeCapsuleBg", paper.Surface),
            ("HomeCapsuleInk", paper.Ink),
            ("HomeCapsuleMuted", paper.Secondary),
            ("HomeCapsuleBorder", paper.EngraveDark),
            ("HomeCapsuleTabHover", paper.Well),
            ("HomeCapsuleTabActive", paper.Well),
            ("HomeCapsuleTabActiveBorder", paper.Sleeve),
            ("HomeCapsuleDivider", paper.HairlineSoft),
            ("Border", paper.EngraveDark),
            ("BorderStrong", paper.Sleeve),
            ("Ink", paper.Ink),
            ("Muted", paper.Secondary),
            ("Accent", paper.Ink),
            ("AccentInk", accentInk),
            ("AccentSoft", paper.Well),
            ("InteractiveAccent", paper.Accent),
            ("InteractiveAccentSoft", paper.ChipMist),
            ("Success", paper.ChipSageInk),
            ("SuccessSoft", paper.ChipSage),
            ("Alert", paper.Signal),
            ("AlertSoft", WithOpacity(paper.Signal, dark ? 0.18 : 0.12)),
            ("LiveVermilion", paper.Signal),
            ("UpdateAmber", paper.ChipButterInk),
            ("UpdateAmberSoft", paper.ChipButter),
            ("EngraveLight", paper.EngraveLight)
        };
        foreach (var (name, color) in brushes) SetBrush(resources, $"Dp{name}Brush", color);
        var sky = new SolidColorBrush(paper.PlateTop);
        sky.Freeze();
        resources["DpSkyBrush"] = sky;
        var face = new SolidColorBrush(paper.Surface);
        face.Freeze();
        resources["DpKnobBrush"] = face;
        var cut = new SolidColorBrush(paper.EngraveDark);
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
