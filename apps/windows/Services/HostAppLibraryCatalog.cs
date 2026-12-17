using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Automation;
using DingPin.Windows.Models;
using DingPin.Windows.Services.Viewport;

namespace DingPin.Windows.Services;

/// <summary>
/// Enumerates running Windows desktop applications (and their visible/minimized windows),
/// discovers Start Menu shortcuts for mobile cold-launch, and dispatches lifecycle actions.
/// </summary>
public sealed class HostAppLibraryCatalog
{
    private const uint WmClose = 0x0010;
    private const int SwShow = 5;
    private const int SwRestore = 9;
    private const int GwOwner = 4;
    private const int GwlExStyle = -20;
    private const long WsExToolWindow = 0x00000080L;

    private sealed class InstalledShortcutEntry
    {
        public string Key { get; init; } = string.Empty;
        public string Name { get; init; } = string.Empty;
        public string ShortcutPath { get; init; } = string.Empty;
        public string TargetPath { get; init; } = string.Empty;
    }

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsZoomed(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr GetWindow(IntPtr hWnd, int uCmd);

    [DllImport("user32.dll")]
    private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    private static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out RectNative lpRect);

    private const uint ProcessQueryLimitedInformation = 0x1000;

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool QueryFullProcessImageName(IntPtr hProcess, uint dwFlags, StringBuilder lpExeName, ref int lpdwSize);

    [StructLayout(LayoutKind.Sequential)]
    private struct RectNative
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    private readonly object _lock = new();
    private List<InstalledShortcutEntry> _installedCache = new();
    private DateTime _lastInstalledScanUtc = DateTime.MinValue;
    private readonly Dictionary<string, string> _iconBase64Cache = new(StringComparer.OrdinalIgnoreCase);
    private readonly Queue<string> _iconCacheOrder = new();
    private const int MaxIconCacheEntries = 128;

    public List<RemoteAppSummaryDto> BuildAppList(
        bool includeInstalled,
        IEnumerable<(string BundleId, string AppName, uint Pid, ulong Hwnd, string Title)>? watchedFallback = null)
    {
        var selfPid = (uint)Environment.ProcessId;
        var foregroundHwnd = GetForegroundWindow();
        GetWindowThreadProcessId(foregroundHwnd, out var fgPid);

        var grouped = new Dictionary<uint, (string BundleId, string AppName, string? ExePath, List<AppWindowBriefDto> Windows, int Rank)>();
        var rawWindows = new List<(uint Pid, IntPtr Hwnd, string Title, bool Minimized, bool Maximized)>();

        EnumWindows((hWnd, _) =>
        {
            if (!IsWindowVisible(hWnd)) return true;
            if (GetWindow(hWnd, GwOwner) != IntPtr.Zero) return true;
            var exStyle = GetWindowLongPtr(hWnd, GwlExStyle).ToInt64();
            if ((exStyle & WsExToolWindow) != 0) return true;

            var len = GetWindowTextLength(hWnd);
            if (len <= 0) return true;

            var isMin = IsIconic(hWnd);
            if (!isMin && GetWindowRect(hWnd, out var rc))
            {
                if ((rc.Right - rc.Left) < 180 || (rc.Bottom - rc.Top) < 140)
                {
                    return true;
                }
            }

            GetWindowThreadProcessId(hWnd, out var pid);
            if (pid == 0 || pid == selfPid) return true;

            var sb = new StringBuilder(Math.Min(512, len + 1));
            GetWindowText(hWnd, sb, sb.Capacity);
            var title = sb.ToString().Trim();
            if (string.IsNullOrEmpty(title)) return true;

            rawWindows.Add((pid, hWnd, title, isMin, IsZoomed(hWnd)));
            return true;
        }, IntPtr.Zero);

        var processNames = new Dictionary<uint, (string BundleId, string AppName, string? ExePath)>();
        foreach (var win in rawWindows)
        {
            if (!processNames.ContainsKey(win.Pid))
            {
                var exe = TryQueryProcessImagePath(win.Pid);
                var pname = string.Empty;
                if (!string.IsNullOrEmpty(exe))
                {
                    pname = Path.GetFileNameWithoutExtension(exe);
                }
                else
                {
                    try
                    {
                        using var p = Process.GetProcessById((int)win.Pid);
                        pname = p.ProcessName;
                    }
                    catch
                    {
                        continue;
                    }
                }
                var bundle = !string.IsNullOrEmpty(exe)
                    ? Path.GetFileName(exe).ToLowerInvariant()
                    : $"{pname.ToLowerInvariant()}.exe";
                var display = !string.IsNullOrEmpty(exe)
                    ? (FileVersionInfo.GetVersionInfo(exe).FileDescription?.Trim() is { Length: > 0 } desc ? desc : pname)
                    : pname;
                processNames[win.Pid] = (bundle, display, exe);
            }

            var meta = processNames[win.Pid];
            if (!grouped.TryGetValue(win.Pid, out var bucket))
            {
                var rank = win.Pid == fgPid ? 0 : grouped.Count + 1;
                bucket = (meta.BundleId, meta.AppName, meta.ExePath, new List<AppWindowBriefDto>(), rank);
                grouped[win.Pid] = bucket;
            }

            var wireId = unchecked((uint)win.Hwnd.ToInt64());
            bucket.Windows.Add(new AppWindowBriefDto
            {
                WindowId = wireId,
                Title = win.Title,
                IsMinimized = win.Minimized,
                IsFullscreen = win.Maximized,
                LocationHint = win.Minimized ? "minimized" : (win.Maximized ? "fullscreen" : string.Empty)
            });
        }

        var results = new List<RemoteAppSummaryDto>();
        var seenBundles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var kv in grouped.OrderBy(x => x.Value.Rank).ThenBy(x => x.Value.AppName, StringComparer.OrdinalIgnoreCase))
        {
            var pid = kv.Key;
            var entry = kv.Value;
            seenBundles.Add(entry.BundleId);
            var isExplorer = entry.BundleId.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase);
            results.Add(new RemoteAppSummaryDto
            {
                BundleId = entry.BundleId,
                Name = entry.AppName,
                Pid = pid,
                WindowCount = (uint)entry.Windows.Count,
                IconPngB64 = GetCachedIconBase64(entry.BundleId, entry.ExePath),
                IsInstalledOnly = false,
                MruRank = (uint)entry.Rank,
                Windows = entry.Windows,
                EnglishName = entry.AppName,
                CannotQuit = isExplorer,
                ZoomSteps = 0,
                IsZoomable = MobileZoomBook.IsZoomable(entry.BundleId)
            });
        }

        if (watchedFallback != null)
        {
            foreach (var fb in watchedFallback)
            {
                if (string.IsNullOrWhiteSpace(fb.BundleId) || !seenBundles.Add(fb.BundleId)) continue;
                results.Add(new RemoteAppSummaryDto
                {
                    BundleId = fb.BundleId,
                    Name = string.IsNullOrWhiteSpace(fb.AppName) ? fb.BundleId : fb.AppName,
                    Pid = fb.Pid,
                    WindowCount = 1,
                    IsInstalledOnly = false,
                    MruRank = (uint)results.Count,
                    Windows = new List<AppWindowBriefDto>
                    {
                        new() { WindowId = unchecked((uint)fb.Hwnd), Title = fb.Title }
                    },
                    EnglishName = fb.AppName,
                    CannotQuit = fb.BundleId.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase),
                    ZoomSteps = 0,
                    IsZoomable = MobileZoomBook.IsZoomable(fb.BundleId)
                });
            }
        }

        if (includeInstalled)
        {
            RefreshInstalledShortcutsIfNeeded();
            List<InstalledShortcutEntry> installed;
            lock (_lock) { installed = _installedCache.ToList(); }
            foreach (var item in installed)
            {
                if (!seenBundles.Add(item.Key)) continue;
                var iconPath = !string.IsNullOrEmpty(item.TargetPath) ? item.TargetPath : item.ShortcutPath;
                results.Add(new RemoteAppSummaryDto
                {
                    BundleId = item.Key,
                    Name = item.Name,
                    Pid = 0,
                    WindowCount = 0,
                    IconPngB64 = GetCachedIconBase64(item.Key, iconPath),
                    IsInstalledOnly = true,
                    MruRank = (uint)(results.Count + 1000),
                    Windows = new(),
                    EnglishName = item.Name,
                    CannotQuit = false,
                    ZoomSteps = 0,
                    IsZoomable = MobileZoomBook.IsZoomable(item.Key)
                });
            }
        }

        return results;
    }

    internal static bool StudioAction(ulong handle, string title, string action, Func<bool> authorize)
    {
        var hwnd = unchecked((IntPtr)(long)handle);
        if (action == "raise") return CurrentTitle(handle) == title && authorize() && SetForegroundWindow(hwnd);
        if (action != "refresh") return false;
        // Never search the desktop, a web document, or another window for a substitute.
        var root = AutomationElement.FromHandle(hwnd);
        var condition = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ToolBar);
        var bars = root.FindAll(TreeScope.Descendants, condition);
        string[] labels = ["refresh", "reload", "reload this page", "刷新", "重新加载此页", "重新加载"];
        InvokePattern? found = null;
        foreach (AutomationElement bar in bars)
        {
            var node = bar;
            while (node != null && !Automation.Compare(node, root) && node.Current.ControlType != ControlType.Document)
                node = TreeWalker.ControlViewWalker.GetParent(node);
            if (node == null || !Automation.Compare(node, root)) continue;
            foreach (AutomationElement button in bar.FindAll(TreeScope.Children,
                         new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                if (!labels.Contains(button.Current.Name, StringComparer.OrdinalIgnoreCase)) continue;
                if (found != null || !button.Current.IsEnabled || !button.TryGetCurrentPattern(InvokePattern.Pattern, out var pattern)) return false;
                found = (InvokePattern)pattern;
            }
        }
        if (found == null || CurrentTitle(handle) != title || !authorize()) return false;
        found.Invoke(); return true;
    }

    internal static string CurrentTitle(ulong handle)
    {
        var title = new StringBuilder(512);
        return GetWindowText(unchecked((IntPtr)(long)handle),title,title.Capacity) > 0 ? title.ToString().Trim() : "";
    }

    internal static bool MatchesWindow(uint windowId, uint pid, string bundleId)
    {
        var hwnd = new IntPtr(unchecked((int)windowId));
        if (windowId == 0 || !IsWindowVisible(hwnd) || GetWindow(hwnd, GwOwner) != IntPtr.Zero ||
            (GetWindowLongPtr(hwnd, GwlExStyle).ToInt64() & WsExToolWindow) != 0 ||
            GetWindowThreadProcessId(hwnd, out var owner) == 0 || owner == Environment.ProcessId ||
            (pid != 0 && pid != owner)) return false;
        return string.Equals(Path.GetFileName(TryQueryProcessImagePath(owner)), bundleId, StringComparison.OrdinalIgnoreCase);
    }

    public async Task<bool> PerformActionAsync(int action, string bundleId, uint pid, uint windowId)
    {
        var cleanBundle = (bundleId ?? string.Empty).Trim();
        switch (action)
        {
            case 0: // LAUNCH_OR_ACTIVATE
                if (windowId != 0)
                {
                    var hwnd = new IntPtr(unchecked((int)windowId));
                    if (IsWindow(hwnd))
                    {
                        ShowWindow(hwnd, IsIconic(hwnd) ? SwRestore : SwShow);
                        SetForegroundWindow(hwnd);
                        return true;
                    }
                }
                if (pid != 0)
                {
                    try
                    {
                        using var proc = Process.GetProcessById((int)pid);
                        if (proc.MainWindowHandle != IntPtr.Zero)
                        {
                            ShowWindow(proc.MainWindowHandle, IsIconic(proc.MainWindowHandle) ? SwRestore : SwShow);
                            SetForegroundWindow(proc.MainWindowHandle);
                            return true;
                        }
                    }
                    catch { }
                }
                return LaunchInstalledByKey(cleanBundle);

            case 1: // NEW_WINDOW
                return await Task.Run(() => LaunchInstalledByKey(cleanBundle)).ConfigureAwait(false);

            case 2: // CLOSE_WINDOW
                if (windowId == 0 || pid == 0 || pid == Environment.ProcessId) return false;
                var closeHwnd = new IntPtr(unchecked((int)windowId));
                if (!IsWindow(closeHwnd) || !IsWindowVisible(closeHwnd) || GetWindow(closeHwnd, GwOwner) != IntPtr.Zero ||
                    (GetWindowLongPtr(closeHwnd, GwlExStyle).ToInt64() & WsExToolWindow) != 0) return false;
                var image = TryQueryProcessImagePath(pid);
                if (string.IsNullOrEmpty(image) || !Path.GetFileName(image).Equals(cleanBundle, StringComparison.OrdinalIgnoreCase)) return false;
                if (GetWindowThreadProcessId(closeHwnd, out var owner) == 0 || owner != pid) return false;
                return PostMessage(closeHwnd, WmClose, IntPtr.Zero, IntPtr.Zero);

            case 3: // QUIT_APP
                if (cleanBundle.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase)) return false;
                return WithTargetProcess(pid, cleanBundle, p => p.CloseMainWindow());

            case 4: // FORCE_QUIT_APP
                if (cleanBundle.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase)) return false;
                return WithTargetProcess(pid, cleanBundle, p =>
                {
                    p.Kill();
                    return true;
                });

            default:
                return false;
        }
    }

    private static bool WithTargetProcess(uint pid, string bundleId, Func<Process, bool> op)
    {
        if (pid != 0)
        {
            try
            {
                using var p = Process.GetProcessById((int)pid);
                return op(p);
            }
            catch { }
        }
        var procName = Path.GetFileNameWithoutExtension(bundleId);
        if (string.IsNullOrWhiteSpace(procName)) return false;
        var any = false;
        foreach (var p in Process.GetProcessesByName(procName))
        {
            try { if (op(p)) any = true; } catch { }
            finally { p.Dispose(); }
        }
        return any;
    }

    private bool LaunchInstalledByKey(string key)
    {
        if (string.IsNullOrWhiteSpace(key)) return false;
        RefreshInstalledShortcutsIfNeeded();
        InstalledShortcutEntry? match;
        lock (_lock)
        {
            match = _installedCache.FirstOrDefault(x =>
                x.Key.Equals(key, StringComparison.OrdinalIgnoreCase) ||
                x.TargetPath.Equals(key, StringComparison.OrdinalIgnoreCase) ||
                x.ShortcutPath.Equals(key, StringComparison.OrdinalIgnoreCase));
        }

        var launchTarget = match?.ShortcutPath ?? (File.Exists(key) ? key : null);
        if (string.IsNullOrEmpty(launchTarget)) return false;

        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = launchTarget,
                UseShellExecute = true
            });
            return true;
        }
        catch
        {
            return false;
        }
    }

    private void RefreshInstalledShortcutsIfNeeded()
    {
        lock (_lock)
        {
            if (_installedCache.Count > 0 && (DateTime.UtcNow - _lastInstalledScanUtc).TotalSeconds < 60)
            {
                return;
            }
        }

        var dirs = new[]
        {
            Environment.GetFolderPath(Environment.SpecialFolder.CommonPrograms),
            Environment.GetFolderPath(Environment.SpecialFolder.Programs)
        };

        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var entries = new List<InstalledShortcutEntry>();
        object? shell = null;
        try
        {
            var shellType = Type.GetTypeFromProgID("WScript.Shell");
            if (shellType != null) shell = Activator.CreateInstance(shellType);
        }
        catch { }

        try
        {
            foreach (var dir in dirs)
            {
                if (string.IsNullOrWhiteSpace(dir) || !Directory.Exists(dir)) continue;
                IEnumerable<string> lnks;
                try { lnks = Directory.EnumerateFiles(dir, "*.lnk", SearchOption.AllDirectories); }
                catch { continue; }

                foreach (var lnk in lnks)
                {
                    var name = Path.GetFileNameWithoutExtension(lnk).Trim();
                    if (string.IsNullOrEmpty(name)) continue;
                    var lowerName = name.ToLowerInvariant();
                    if (lowerName.Contains("uninstall") || lowerName.Contains("卸载") || lowerName.Contains("help") || lowerName.Contains("readme"))
                    {
                        continue;
                    }

                    var target = string.Empty;
                    if (shell != null)
                    {
                        object? sc = null;
                        try
                        {
                            sc = shell.GetType().InvokeMember(
                                "CreateShortcut",
                                System.Reflection.BindingFlags.InvokeMethod,
                                null,
                                shell,
                                new object[] { lnk });
                            if (sc != null)
                            {
                                target = sc.GetType().InvokeMember(
                                    "TargetPath",
                                    System.Reflection.BindingFlags.GetProperty,
                                    null,
                                    sc,
                                    null) as string ?? string.Empty;
                            }
                        }
                        catch { }
                        finally
                        {
                            if (sc != null && Marshal.IsComObject(sc))
                            {
                                try { Marshal.FinalReleaseComObject(sc); } catch { }
                            }
                        }
                    }

                    var key = !string.IsNullOrWhiteSpace(target)
                        ? Path.GetFileName(target).ToLowerInvariant()
                        : $"{name.ToLowerInvariant()}.lnk";
                    if (key.Equals("Tally.exe", StringComparison.OrdinalIgnoreCase) ||
                        key.Equals("DingPin.exe", StringComparison.OrdinalIgnoreCase)) continue;
                    if (!seen.Add(key)) continue;

                    entries.Add(new InstalledShortcutEntry
                    {
                        Key = key,
                        Name = name,
                        ShortcutPath = lnk,
                        TargetPath = target
                    });
                    if (entries.Count >= 160) break;
                }
            }
        }
        finally
        {
            if (shell != null && Marshal.IsComObject(shell))
            {
                try { Marshal.FinalReleaseComObject(shell); } catch { }
            }
        }

        entries.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase));
        lock (_lock)
        {
            _installedCache = entries;
            _lastInstalledScanUtc = DateTime.UtcNow;
        }
    }

    private static string? TryQueryProcessImagePath(uint pid)
    {
        var handle = OpenProcess(ProcessQueryLimitedInformation, false, pid);
        if (handle == IntPtr.Zero) return null;
        try
        {
            var sb = new StringBuilder(512);
            var size = sb.Capacity;
            return QueryFullProcessImageName(handle, 0, sb, ref size) && size > 0
                ? sb.ToString(0, size)
                : null;
        }
        catch
        {
            return null;
        }
        finally
        {
            CloseHandle(handle);
        }
    }

    private string? GetCachedIconBase64(string key, string? filePath)
    {
        if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath)) return null;
        lock (_lock)
        {
            if (_iconBase64Cache.TryGetValue(key, out var existing))
            {
                return existing;
            }
        }
        try
        {
            using var icon = System.Drawing.Icon.ExtractAssociatedIcon(filePath);
            if (icon == null) return null;
            using var bmp = icon.ToBitmap();
            using var resized = new System.Drawing.Bitmap(bmp, new System.Drawing.Size(48, 48));
            using var ms = new MemoryStream();
            resized.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
            var b64 = Convert.ToBase64String(ms.ToArray());
            lock (_lock)
            {
                if (!_iconBase64Cache.ContainsKey(key))
                {
                    while (_iconBase64Cache.Count >= MaxIconCacheEntries && _iconCacheOrder.Count > 0)
                    {
                        var oldest = _iconCacheOrder.Dequeue();
                        _iconBase64Cache.Remove(oldest);
                    }
                    _iconCacheOrder.Enqueue(key);
                }
                _iconBase64Cache[key] = b64;
            }
            return b64;
        }
        catch
        {
            return null;
        }
    }
}
