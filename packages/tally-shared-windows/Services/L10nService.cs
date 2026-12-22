using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

/// <summary>
/// Live 10-language localization engine backed by <c>Resources\Strings\{locale}.json</c>.
/// Implements <see cref="INotifyPropertyChanged"/> with an <c>Item[]</c> indexer so WPF bindings update live.
/// </summary>
public sealed class L10nService : INotifyPropertyChanged
{
    public static L10nService Instance { get; } = new();

    private static readonly string[] SupportedCodes = { "en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "es", "fr", "pt-BR", "ru" };
    private readonly Dictionary<string, Dictionary<string, string>> _catalogs = new();

    private AppLanguage _language = AppLanguage.System;
    private string _resolvedCode = "en";

    public event PropertyChangedEventHandler? PropertyChanged;

    private L10nService()
    {
        LoadCatalogs();
        ApplyLanguage(AppLanguage.System);
    }

    public AppLanguage CurrentLanguage => _language;
    public string ResolvedLocaleCode => _resolvedCode;

    public string this[string key] => Get(key);

    public string Get(string key, string? fallback = null)
    {
        if (_catalogs.TryGetValue(_resolvedCode, out var primary) &&
            primary.TryGetValue(key, out var val) &&
            !string.IsNullOrEmpty(val))
        {
            return val;
        }
        if (_catalogs.TryGetValue("en", out var en) &&
            en.TryGetValue(key, out var enVal) &&
            !string.IsNullOrEmpty(enVal))
        {
            return enVal;
        }
        return fallback ?? key;
    }

    public string Format(string key, params object?[] args)
    {
        var template = Get(key);
        if (args.Length == 0) return template;

        var idx = 0;
        var result = Regex.Replace(template, @"%(?:\.\d+f|[sdf])", match =>
        {
            if (idx >= args.Length) return match.Value;
            var arg = args[idx++];
            return match.Value switch
            {
                "%d" => Convert.ToInt64(arg ?? 0, CultureInfo.InvariantCulture).ToString(CultureInfo.InvariantCulture),
                "%.1f" => Convert.ToDouble(arg ?? 0.0, CultureInfo.InvariantCulture).ToString("0.0", CultureInfo.InvariantCulture),
                "%.2f" => Convert.ToDouble(arg ?? 0.0, CultureInfo.InvariantCulture).ToString("0.00", CultureInfo.InvariantCulture),
                "%f" => Convert.ToDouble(arg ?? 0.0, CultureInfo.InvariantCulture).ToString(CultureInfo.InvariantCulture),
                _ => arg?.ToString() ?? string.Empty
            };
        });
        return result;
    }

    public void SetLanguageCode(string? rawCode)
    {
        var parsed = ParseLanguageCode(rawCode);
        ApplyLanguage(parsed);
    }

    public void ApplyLanguage(AppLanguage lang)
    {
        _language = lang;
        _resolvedCode = ResolveLocaleCode(lang);
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs("Item[]"));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(CurrentLanguage)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(ResolvedLocaleCode)));
    }

    public static AppLanguage ParseLanguageCode(string? raw)
    {
        return raw?.Trim().ToLowerInvariant() switch
        {
            "zh-hans" or "zh_cn" or "zh-cn" => AppLanguage.ZhHans,
            "en" or "en-us" or "en-gb" => AppLanguage.En,
            "zh-hant" or "zh_tw" or "zh-tw" => AppLanguage.ZhHant,
            "ja" or "ja-jp" => AppLanguage.Ja,
            "ko" or "ko-kr" => AppLanguage.Ko,
            "de" or "de-de" or "de-at" or "de-ch" => AppLanguage.De,
            "es" or "es-es" or "es-419" or "es-mx" => AppLanguage.Es,
            "fr" or "fr-fr" or "fr-ca" => AppLanguage.Fr,
            "pt-br" or "pt_br" or "pt" or "pt-pt" => AppLanguage.PtBR,
            "ru" or "ru-ru" => AppLanguage.Ru,
            _ => AppLanguage.System
        };
    }

    public static string ToLanguageCode(AppLanguage lang) => lang switch
    {
        AppLanguage.ZhHans => "zh-Hans",
        AppLanguage.En => "en",
        AppLanguage.ZhHant => "zh-Hant",
        AppLanguage.Ja => "ja",
        AppLanguage.Ko => "ko",
        AppLanguage.De => "de",
        AppLanguage.Es => "es",
        AppLanguage.Fr => "fr",
        AppLanguage.PtBR => "pt-BR",
        AppLanguage.Ru => "ru",
        _ => "system"
    };

    private static string ResolveLocaleCode(AppLanguage lang)
    {
        if (lang != AppLanguage.System)
        {
            return ToLanguageCode(lang);
        }

        var culture = CultureInfo.CurrentUICulture;
        var iso = culture.TwoLetterISOLanguageName.ToLowerInvariant();
        var name = culture.Name.ToLowerInvariant();
        return iso switch
        {
            "zh" => (name.Contains("hant") || name.Contains("-tw") || name.Contains("-hk") || name.Contains("-mo"))
                ? "zh-Hant"
                : "zh-Hans",
            "ja" => "ja",
            "ko" => "ko",
            "de" => "de",
            "es" => "es",
            "fr" => "fr",
            "pt" => "pt-BR",
            "ru" => "ru",
            _ => "en"
        };
    }

    private void LoadCatalogs()
    {
        var baseDir = AppContext.BaseDirectory;
        var stringsDir = Path.Combine(baseDir, "Resources", "Strings");
        if (!Directory.Exists(stringsDir)) return;

        foreach (var code in SupportedCodes)
        {
            var path = Path.Combine(stringsDir, $"{code}.json");
            if (!File.Exists(path)) continue;
            try
            {
                var json = File.ReadAllText(path);
                var map = JsonSerializer.Deserialize<Dictionary<string, string>>(json);
                if (map is { Count: > 0 })
                {
                    _catalogs[code] = map;
                }
            }
            catch
            {
                // Ignore malformed catalog and rely on English fallback.
            }
        }
    }
}
