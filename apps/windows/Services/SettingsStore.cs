using System;
using System.IO;
using System.Text.Json;
using System.Threading;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

/// <summary>
/// Persists <see cref="AppSettings"/> in <c>%LocalAppData%\DingPin\settings.json</c>
/// with coalesced atomic writes and manages the Windows Startup Registry run entry.
/// </summary>
public sealed class SettingsStore : IDisposable
{
    private readonly string _settingsPath;
    private readonly object _writeLock = new();
    private readonly Timer _debounceTimer;
    private bool _dirty;
    private bool _disposed;
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };

    public AppSettings Current { get; private set; }

    public SettingsStore()
    {
        var dir = Service.ServicePathsAndConfig.ResolveSettingsDirectory();
        Directory.CreateDirectory(dir);
        _settingsPath = Path.Combine(dir, "settings.json");
        Current = Load();
        _debounceTimer = new Timer(_ => Flush(), null, Timeout.Infinite, Timeout.Infinite);
        if (!Current.MigratedDefaultClotheslineTarget)
        {
            Current.DefaultNewPinTarget = NewPinTarget.Clothesline;
            Current.MigratedDefaultClotheslineTarget = true;
            Save();
        }
        AppDomain.CurrentDomain.ProcessExit += OnProcessExit;
    }

    private AppSettings Load()
    {
        if (!File.Exists(_settingsPath)) return new AppSettings();
        try
        {
            var json = File.ReadAllText(_settingsPath);
            return JsonSerializer.Deserialize<AppSettings>(json) ?? new AppSettings();
        }
        catch
        {
            return new AppSettings();
        }
    }

    public void Save()
    {
        lock (_writeLock)
        {
            if (_disposed) return;
            _dirty = true;
            _debounceTimer.Change(500, Timeout.Infinite);
        }
    }

    internal void ReloadConnectionModes()
    {
        var stored = Load();
        Current.AllowDingPinNetwork = stored.AllowDingPinNetwork;
        Current.AllowTailscale = stored.AllowTailscale;
    }

    internal string ReadStoredAccessPin() => Load().SavedAccessPin;

    public void Flush()
    {
        string json;
        lock (_writeLock)
        {
            if (!_dirty) return;
            _dirty = false;
            _debounceTimer.Change(Timeout.Infinite, Timeout.Infinite);
            try
            {
                json = JsonSerializer.Serialize(Current, JsonOpts);
            }
            catch
            {
                return;
            }
        }

        try
        {
            var tmpPath = _settingsPath + ".tmp";
            File.WriteAllText(tmpPath, json);
            File.Move(tmpPath, _settingsPath, overwrite: true);
        }
        catch
        {
            // Ignore IO errors in constrained sandboxes.
        }
    }

    public void SetLaunchAtLogin(bool enabled)
    {
        Current.LaunchAtLogin = enabled;
        Save();
        Flush();
        Startup.LaunchAtStartupManager.SetEnabled(enabled);
    }

    private void OnProcessExit(object? sender, EventArgs e) => Flush();

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        AppDomain.CurrentDomain.ProcessExit -= OnProcessExit;
        Flush();
        _debounceTimer.Dispose();
    }
}
