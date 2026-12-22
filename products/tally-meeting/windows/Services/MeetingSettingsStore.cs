using System;
using System.IO;
using System.Text.Json;
using System.Threading;
using DingPin.Windows.Meeting.Models;

namespace DingPin.Windows.Meeting.Services;

/// <summary>
/// Persists Tally Meeting preferences cleanly isolated under <c>%LocalAppData%\TallyMeeting\settings.json</c>.
/// </summary>
public sealed class MeetingSettingsStore : IDisposable
{
    private readonly string _settingsPath;
    private readonly object _writeLock = new();
    private readonly Timer _debounceTimer;
    private bool _dirty;
    private bool _disposed;
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };

    public MeetingSettings Current { get; }

    public MeetingSettingsStore()
    {
        var dir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "TallyMeeting");
        Directory.CreateDirectory(dir);
        _settingsPath = Path.Combine(dir, "settings.json");
        Current = Load();
        _debounceTimer = new Timer(_ => Flush(), null, Timeout.Infinite, Timeout.Infinite);
        AppDomain.CurrentDomain.ProcessExit += OnProcessExit;
    }

    private MeetingSettings Load()
    {
        if (!File.Exists(_settingsPath)) return new MeetingSettings();
        try
        {
            var json = File.ReadAllText(_settingsPath);
            return JsonSerializer.Deserialize<MeetingSettings>(json) ?? new MeetingSettings();
        }
        catch
        {
            return new MeetingSettings();
        }
    }

    public void Save()
    {
        lock (_writeLock)
        {
            if (_disposed) return;
            _dirty = true;
            _debounceTimer.Change(400, Timeout.Infinite);
        }
    }

    public void Flush()
    {
        string json;
        lock (_writeLock)
        {
            if (!_dirty) return;
            _dirty = false;
            _debounceTimer.Change(Timeout.Infinite, Timeout.Infinite);
            try { json = JsonSerializer.Serialize(Current, JsonOpts); }
            catch { return; }
        }
        try
        {
            var tmpPath = _settingsPath + ".tmp";
            File.WriteAllText(tmpPath, json);
            File.Move(tmpPath, _settingsPath, overwrite: true);
        }
        catch { }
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
