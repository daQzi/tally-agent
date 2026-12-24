using System.IO;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace DingPin.Windows.Services.Viewport;

public enum ZoomAppCategory
{
    IdeOrTerminal,
    BrowserOrWebApp,
    Unsupported
}

public static class MobileZoomBook
{
    public static ZoomAppCategory ClassifyCategory(string processOrBundle)
    {
        if (string.IsNullOrWhiteSpace(processOrBundle)) return ZoomAppCategory.Unsupported;
        var low = processOrBundle.Trim().ToLowerInvariant();
        if (low.Contains("antigravity")
            || low.Contains("code")
            || low.Contains("cursor")
            || low.Contains("windsurf")
            || low.Contains("trae")
            || low.Contains("zed")
            || low.Contains("windowsterminal")
            || low.Contains("cmd")
            || low.Contains("powershell")
            || low.Contains("pwsh")
            || low.Contains("wezterm")
            || low.Contains("alacritty")
            || low.Contains("mintty")
            || low.Contains("idea")
            || low.Contains("pycharm")
            || low.Contains("webstorm")
            || low.Contains("goland")
            || low.Contains("clion")
            || low.Contains("rider")
            || low.Contains("devenv")
            || low.Contains("obsidian"))
        {
            return ZoomAppCategory.IdeOrTerminal;
        }
        if (low.Contains("chrome")
            || low.Contains("msedge")
            || low.Contains("firefox")
            || low.Contains("brave")
            || low.Contains("arc")
            || low.Contains("opera")
            || low.Contains("vivaldi")
            || low.Contains("notion")
            || low.Contains("feishu")
            || low.Contains("lark")
            || low.Contains("slack")
            || low.Contains("discord")
            || low.Contains("dingtalk")
            || low.Contains("wechat")
            || low.Contains("weixin")
            || low.Contains("telegram")
            || low.Contains("figma"))
        {
            return ZoomAppCategory.BrowserOrWebApp;
        }
        return ZoomAppCategory.Unsupported;
    }

    public static bool IsZoomable(string processOrBundle)
    {
        return ClassifyCategory(processOrBundle) != ZoomAppCategory.Unsupported;
    }
}

// Called only by the host's ordered layout worker. WINDOWPLACEMENT uses workspace
// coordinates: never pass rcNormalPosition to SetWindowPos as screen coordinates.
internal sealed class MobileViewportCoordinator
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Placement
    {
        public uint Length, Flags, Show;
        public int MinX, MinY, MaxX, MaxY, Left, Top, Right, Bottom;
    }
    [StructLayout(LayoutKind.Sequential)]
    public record struct Bounds(int Left, int Top, int Right, int Bottom);
    private sealed record Entry(uint Window, uint Pid, long Started, string Marker, Placement Original, Bounds? Applied);
    private static readonly JsonSerializerOptions Options = new() { IncludeFields = true };
    private readonly string _path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "DingPin", "window-layout-v1.json");
    private Entry? _entry;
    public bool OwnsPlacement => _entry != null;
    public bool RestorePending { get; private set; }
    public bool Maximized { get; private set; }
    private Bounds? _observed;
    private const uint MaximizedShow = 3;

    [DllImport("user32.dll")] private static extern bool GetWindowPlacement(nint hwnd, ref Placement value);
    [DllImport("user32.dll")] private static extern bool SetWindowPlacement(nint hwnd, ref Placement value);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint hwnd, out Bounds value);
    [DllImport("user32.dll")] private static extern bool IsWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern nint MonitorFromWindow(nint hwnd, uint flags);
    [DllImport("user32.dll")] private static extern bool IsIconic(nint hwnd);
    [DllImport("user32.dll")] private static extern bool IsHungAppWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool SetProp(nint hwnd, string key, nint data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint GetProp(nint hwnd, string key);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint RemoveProp(nint hwnd, string key);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static extern nint GetStyle(nint hwnd, int index);

    public static bool CanMaximize(uint id)
    {
        nint hwnd = (nint)id;
        return Read(hwnd, out var p) && !IsIconic(hwnd) && !IsHungAppWindow(hwnd) &&
            (p.Show == MaximizedShow || ((long)GetStyle(hwnd, -16) & 0x10000) != 0);
    }

    private static bool Read(nint hwnd, out Placement p)
    {
        p = new Placement { Length = (uint)Marshal.SizeOf<Placement>() };
        return GetWindowPlacement(hwnd, ref p);
    }

    private static long? Start(uint pid)
    {
        try { using var process = Process.GetProcessById((int)pid); return process.StartTime.ToUniversalTime().Ticks; }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { return null; }
    }

    private bool Save(Entry entry)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
            using (var file = new FileStream(_path + ".tmp", FileMode.Create, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, entry, Options);
                file.Flush(true);
            }
            File.Move(_path + ".tmp", _path, true);
            _entry = entry;
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    public string Maximize(uint id, Func<bool> current)
    {
        if (RestorePending) return "restore_pending";
        if (Maximized && !Overridden(id)) return "applied";
        if (_entry != null && !Restore()) return "restore_pending";
        nint hwnd = (nint)id;
        if (!Read(hwnd, out var p) || IsIconic(hwnd) || IsHungAppWindow(hwnd) ||
            !GetWindowRect(hwnd, out var frame)) return "window_not_resizable";
        if (p.Show == MaximizedShow)
        {
            _observed = frame;
            Maximized = true;
            return "applied";
        }
        if (((long)GetStyle(hwnd, -16) & 0x10000) == 0 || GetWindowThreadProcessId(hwnd, out var pid) == 0 ||
            Start(pid) is not long started) return "window_not_resizable";
        var entry = new Entry(id, pid, started, "Tally.Layout." + Guid.NewGuid().ToString("N"), p, null);
        if (!current() || !SetProp(hwnd, entry.Marker, 1)) return "permission_denied";
        if (!Save(entry)) { RemoveProp(hwnd, entry.Marker); return "ledger_unavailable"; }
        p.Show = MaximizedShow;
        if (!current() || GetProp(hwnd, entry.Marker) != 1 || !SetWindowPlacement(hwnd, ref p) ||
            !Read(hwnd, out var actual) || actual.Show != MaximizedShow || !GetWindowRect(hwnd, out frame)) return "apply_failed";
        if (!Save(entry with { Applied = frame })) return "ledger_unavailable";
        Maximized = true;
        _observed = frame;
        return "applied";
    }

    public bool Overridden(uint id)
    {
        if (!Maximized || !Read((nint)id, out var p) || !GetWindowRect((nint)id, out var frame)) return false;
        if (p.Show == MaximizedShow && _observed == frame) return false;
        Maximized = false;
        return true;
    }

    public bool Restore(bool force = false)
    {
        RestorePending = true;
        Maximized = false;
        try
        {
            if (_entry == null && File.Exists(_path))
                _entry = JsonSerializer.Deserialize<Entry>(File.ReadAllText(_path), Options) ?? throw new JsonException();
            if (_entry is { } e)
            {
                nint hwnd = (nint)e.Window;
                if (string.IsNullOrEmpty(e.Marker) || e.Original.Length != Marshal.SizeOf<Placement>()) return false;
                if (IsWindow(hwnd) && GetWindowThreadProcessId(hwnd, out _) == 0) return false;
                if (IsWindow(hwnd) && GetWindowThreadProcessId(hwnd, out var pid) != 0 && pid == e.Pid)
                {
                    if (Start(pid) is not long started) return false;
                    if (started == e.Started && GetProp(hwnd, e.Marker) == 1)
                    {
                        if (!Read(hwnd, out var live) || !GetWindowRect(hwnd, out var frame) || IsHungAppWindow(hwnd)) return false;
                        if (force || (live.Show == MaximizedShow && (e.Applied == null || e.Applied == frame)))
                        {
                            var original = e.Original;
                            if (!SetWindowPlacement(hwnd, ref original) || !Read(hwnd, out live) || live.Show != original.Show ||
                                !GetWindowRect(hwnd, out frame) || frame.Right <= frame.Left || frame.Bottom <= frame.Top ||
                                MonitorFromWindow(hwnd, 0) == 0) return false;
                        }
                        RemoveProp(hwnd, e.Marker);
                    }
                }
                File.Delete(_path);
                _entry = null;
            }
            RestorePending = false;
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { return false; }
    }
}
