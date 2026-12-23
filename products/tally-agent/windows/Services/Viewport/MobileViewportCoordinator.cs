using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Bridge;

namespace DingPin.Windows.Services.Viewport;

public sealed class PlacedMobileWindowRecord
{
    [JsonPropertyName("windowId")] public uint WindowId { get; set; }
    [JsonPropertyName("hwnd")] public ulong Hwnd { get; set; }
    [JsonPropertyName("processName")] public string ProcessName { get; set; } = string.Empty;
    [JsonPropertyName("originalX")] public int OriginalX { get; set; }
    [JsonPropertyName("originalY")] public int OriginalY { get; set; }
    [JsonPropertyName("originalW")] public int OriginalW { get; set; }
    [JsonPropertyName("originalH")] public int OriginalH { get; set; }
    [JsonPropertyName("wasMinimized")] public bool WasMinimized { get; set; }
    [JsonPropertyName("wasMaximized")] public bool WasMaximized { get; set; }
    [JsonPropertyName("appliedZoomSteps")] public int AppliedZoomSteps { get; set; }
    [JsonPropertyName("placedWidth")] public int PlacedWidth { get; set; }
    [JsonPropertyName("placedHeight")] public int PlacedHeight { get; set; }
    [JsonPropertyName("hasPlacedGeometry")] public bool HasPlacedGeometry { get; set; }
    [JsonPropertyName("userOverridden")] public bool UserOverridden { get; set; }
    [JsonPropertyName("updatedAtEpochSec")] public long UpdatedAtEpochSec { get; set; }
}

public enum ZoomAppCategory
{
    IdeOrTerminal,
    BrowserOrWebApp,
    Unsupported
}

public sealed class ViewportAdaptTelemetry
{
    public string Status { get; set; } = "snug_exact";
    public double RequestedWidth { get; set; }
    public double ActualWidth { get; set; }
    public double ActualHeight { get; set; }
    public bool ZoomSupported { get; set; }
    public ZoomAppCategory ZoomCategory { get; set; } = ZoomAppCategory.Unsupported;
    public string? RecommendedSplitFocus { get; set; }
    public string ReasonText { get; set; } = string.Empty;
}

public sealed class MobileZoomBook
{
    public const int MinStep = -4;
    public const int MaxStep = 8;

    [JsonPropertyName("phoneByApp")] public Dictionary<string, int> PhoneByApp { get; set; } = new();
    [JsonPropertyName("tabletByApp")] public Dictionary<string, int> TabletByApp { get; set; } = new();
    [JsonPropertyName("defaultStepsOverride")] public int? DefaultStepsOverride { get; set; }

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

    public int DefaultSteps(string deviceKind, string appKey = "")
    {
        if (DefaultStepsOverride.HasValue)
        {
            return Math.Clamp(DefaultStepsOverride.Value, MinStep, MaxStep);
        }
        if (!string.IsNullOrWhiteSpace(appKey) && ClassifyCategory(appKey) == ZoomAppCategory.BrowserOrWebApp)
        {
            return 0;
        }
        return deviceKind.Trim().ToLowerInvariant() switch
        {
            "phone" => 2,
            "tablet" => 1,
            _ => 0
        };
    }

    public int TargetSteps(string appKey, string deviceKind)
    {
        var low = appKey.Trim().ToLowerInvariant();
        var dict = string.Equals(deviceKind, "tablet", StringComparison.OrdinalIgnoreCase)
            ? TabletByApp
            : PhoneByApp;
        if (dict.TryGetValue(low, out var v))
        {
            return Math.Clamp(v, MinStep, MaxStep);
        }
        return DefaultSteps(deviceKind, appKey);
    }

    public void RecordSteps(int steps, string appKey, string deviceKind)
    {
        var low = appKey.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(low)) return;
        var clamped = Math.Clamp(steps, MinStep, MaxStep);
        if (string.Equals(deviceKind, "tablet", StringComparison.OrdinalIgnoreCase))
        {
            TabletByApp[low] = clamped;
        }
        else
        {
            PhoneByApp[low] = clamped;
        }
    }
}

/// <summary>
/// Snug-style in-place physical monitor work-area window fitter &amp; Ctrl++ / Ctrl+- font zoom coordinator on Windows.
/// </summary>
public sealed class MobileViewportCoordinator
{
    [DllImport("user32.dll")]
    private static extern IntPtr GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    private const int SwMaximize = 3;
    private const int ManualOverrideThresholdPx = 28;
    private readonly string _storageDir;
    private readonly string _ledgerPath;
    private readonly string _zoomPath;
    private readonly object _sync = new();

    private readonly Dictionary<uint, PlacedMobileWindowRecord> _placedRecords = new();
    private readonly Dictionary<uint, CancellationTokenSource> _switchRestoreCts = new();
    private readonly Dictionary<uint, ViewportAdaptTelemetry> _lastTelemetryByWindow = new();
    private CancellationTokenSource? _disconnectRestoreCts;
    private MobileZoomBook _zoomBook = new();

    private bool _activeEnabled;
    private uint _activeTargetWindowId;
    private float _activeCanvasW;
    private float _activeCanvasH;
    private uint _activePreferredBaseW;
    private uint _activeHeightPolicy;
    private uint _disconnectGraceSecs;

    public uint ActiveTargetWindowId => _activeEnabled ? _activeTargetWindowId : 0;

    public ViewportAdaptTelemetry? GetLastTelemetry(uint winId)
    {
        lock (_sync)
        {
            return _lastTelemetryByWindow.TryGetValue(winId, out var t) ? t : null;
        }
    }

    public MobileViewportCoordinator()
    {
        _storageDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "DingPin");
        _ledgerPath = Path.Combine(_storageDir, "placed-mobile-windows.json");
        _zoomPath = Path.Combine(_storageDir, "mobile-zoom.json");
        LoadZoomBook();
    }

    public void RestoreCrashLeftoversOnStartup()
    {
        try
        {
            if (!File.Exists(_ledgerPath)) return;
            var json = File.ReadAllText(_ledgerPath);
            var list = JsonSerializer.Deserialize<List<PlacedMobileWindowRecord>>(json);
            if (list is { Count: > 0 })
            {
                foreach (var rec in list)
                {
                    RestoreSingleRecord(rec, forceRestore: true);
                }
            }
            File.Delete(_ledgerPath);
        }
        catch
        {
        }
    }

    public void ApplyViewport(
        bool enabled,
        float canvasWidthPt,
        float canvasHeightPt,
        uint preferredBaseWidth,
        string deviceKind,
        uint targetWindowId,
        ulong resolvedHwnd,
        string appProcessOrBundle,
        int fontZoomDelta,
        bool hasDefaultZoomOverride,
        int defaultZoomSteps,
        uint heightOverflowPolicy,
        bool deferRestoreUntilDisconnect,
        bool hasDisconnectGraceOverride,
        uint disconnectGraceSecs,
        bool forceRestoreAll)
    {
        lock (_sync)
        {
            CancelDisconnectRestoreLocked();

            if (hasDefaultZoomOverride)
            {
                _zoomBook.DefaultStepsOverride = Math.Clamp(defaultZoomSteps, MobileZoomBook.MinStep, MobileZoomBook.MaxStep);
                SaveZoomBookLocked();
            }

            if (forceRestoreAll)
            {
                RestoreAllNowLocked();
                return;
            }

            if (!enabled)
            {
                if (!deferRestoreUntilDisconnect)
                {
                    RestoreAllNowLocked();
                }
                else
                {
                    _activeEnabled = false;
                }
                return;
            }

            if (canvasWidthPt < 180 || canvasHeightPt < 180) return;

            var prevUnchanged = _activeEnabled
                && _activeTargetWindowId == targetWindowId
                && Math.Abs(_activeCanvasW - canvasWidthPt) < 2f
                && Math.Abs(_activeCanvasH - canvasHeightPt) < 2f
                && _activePreferredBaseW == preferredBaseWidth
                && _activeHeightPolicy == heightOverflowPolicy;

            _activeEnabled = true;
            _activeTargetWindowId = targetWindowId;
            _activeCanvasW = canvasWidthPt;
            _activeCanvasH = canvasHeightPt;
            _activePreferredBaseW = preferredBaseWidth;
            _activeHeightPolicy = heightOverflowPolicy;
            _disconnectGraceSecs = hasDisconnectGraceOverride ? Math.Min(disconnectGraceSecs, 120u) : 0u;

            CancelSwitchRestoreLocked(targetWindowId);

            foreach (var oldId in new List<uint>(_placedRecords.Keys))
            {
                if (oldId == targetWindowId) continue;
                if (!deferRestoreUntilDisconnect)
                {
                    ScheduleSwitchRestoreLocked(oldId, delayMs: 1500);
                }
                else
                {
                    CancelSwitchRestoreLocked(oldId);
                }
            }

            if (targetWindowId == 0 || resolvedHwnd == 0) return;

            FitTargetWindowLocked(
                targetWindowId,
                resolvedHwnd,
                appProcessOrBundle,
                canvasWidthPt,
                canvasHeightPt,
                preferredBaseWidth,
                deviceKind,
                fontZoomDelta,
                heightOverflowPolicy,
                prevUnchanged);
        }
    }

    // Leave placement intact during a quick return. An explicit session stop
    // has a short grace independent of the user's disconnect grace setting.
    public void ScheduleSessionRestore()
    {
        lock (_sync)
        {
            _activeEnabled = false;
            _activeTargetWindowId = 0;
            foreach (var id in _placedRecords.Keys) ScheduleSwitchRestoreLocked(id, 1200);
        }
    }

    public void ResumeWindow(uint id)
    {
        lock (_sync) CancelSwitchRestoreLocked(id);
    }

    public void ScheduleDisconnectRestore()
    {
        lock (_sync)
        {
            CancelDisconnectRestoreLocked();
            if (!_activeEnabled && _placedRecords.Count == 0) return;
            var grace = Math.Min(_disconnectGraceSecs, 120u);
            if (grace == 0)
            {
                RestoreAllNowLocked();
                return;
            }

            var cts = new CancellationTokenSource();
            _disconnectRestoreCts = cts;
            var ct = cts.Token;
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(TimeSpan.FromSeconds(grace), ct).ConfigureAwait(false);
                    lock (_sync)
                    {
                        if (!ct.IsCancellationRequested && _disconnectRestoreCts == cts) RestoreAllNowLocked();
                    }
                }
                catch (OperationCanceledException)
                {
                }
            }, ct);
        }
    }

    public void CancelDisconnectRestore()
    {
        lock (_sync)
        {
            CancelDisconnectRestoreLocked();
        }
    }

    public void RestoreAllNow()
    {
        lock (_sync)
        {
            RestoreAllNowLocked();
        }
    }

    private void CancelDisconnectRestoreLocked()
    {
        _disconnectRestoreCts?.Cancel();
        _disconnectRestoreCts?.Dispose();
        _disconnectRestoreCts = null;
    }

    private void CancelSwitchRestoreLocked(uint winId)
    {
        if (_switchRestoreCts.Remove(winId, out var cts))
        {
            cts.Cancel();
            cts.Dispose();
        }
    }

    private void ScheduleSwitchRestoreLocked(uint oldId, int delayMs)
    {
        if (!_placedRecords.ContainsKey(oldId) || _switchRestoreCts.ContainsKey(oldId)) return;
        var cts = new CancellationTokenSource();
        _switchRestoreCts[oldId] = cts;
        var ct = cts.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(delayMs, ct).ConfigureAwait(false);
                if (ct.IsCancellationRequested) return;
                lock (_sync)
                {
                    if (ct.IsCancellationRequested || !_switchRestoreCts.TryGetValue(oldId, out var owner) || owner != cts) return;
                    _switchRestoreCts.Remove(oldId);
                    cts.Dispose();
                    if (_activeEnabled && _activeTargetWindowId == oldId) return;
                    if (_placedRecords.Remove(oldId, out var rec))
                    {
                        RestoreSingleRecord(rec, forceRestore: true);
                        SaveOrDeleteLedgerLocked();
                    }
                }
            }
            catch (OperationCanceledException)
            {
            }
        }, ct);
    }

    private void RestoreAllNowLocked()
    {
        CancelDisconnectRestoreLocked();
        foreach (var cts in _switchRestoreCts.Values)
        {
            cts.Cancel();
            cts.Dispose();
        }
        _switchRestoreCts.Clear();
        _activeEnabled = false;
        _activeTargetWindowId = 0;

        foreach (var rec in _placedRecords.Values)
        {
            RestoreSingleRecord(rec, forceRestore: true);
        }
        _placedRecords.Clear();
        DeleteLedgerFile();
    }

    private void FitTargetWindowLocked(
        uint winId,
        ulong hwnd,
        string appProcessOrBundle,
        float canvasW,
        float canvasH,
        uint preferredBaseW,
        string deviceKind,
        int fontZoomDelta,
        uint heightOverflowPolicy,
        bool prevUnchanged)
    {
        if (WinMediaBridge.dp_win_get_window_placement_info(
                hwnd,
                out var x, out var y, out var w, out var h,
                out var isMin, out var isMax,
                out var workX, out var workY, out var workW, out var workH) != 0)
        {
            return;
        }

        if (!_placedRecords.TryGetValue(winId, out var record))
        {
            record = new PlacedMobileWindowRecord
            {
                WindowId = winId,
                Hwnd = hwnd,
                ProcessName = appProcessOrBundle,
                OriginalX = x,
                OriginalY = y,
                OriginalW = w,
                OriginalH = h,
                WasMinimized = isMin != 0,
                WasMaximized = isMax != 0,
                AppliedZoomSteps = 0,
                PlacedWidth = w,
                PlacedHeight = h,
                HasPlacedGeometry = false,
                UserOverridden = false,
                UpdatedAtEpochSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds()
            };
            _placedRecords[winId] = record;
            SaveOrDeleteLedgerLocked();
        }
        else if (record.HasPlacedGeometry && !record.UserOverridden && isMin == 0)
        {
            if (Math.Abs(w - record.PlacedWidth) > ManualOverrideThresholdPx
                || Math.Abs(h - record.PlacedHeight) > ManualOverrideThresholdPx)
            {
                record.UserOverridden = true;
                SaveOrDeleteLedgerLocked();
            }
        }

        if (!(prevUnchanged && record.HasPlacedGeometry) && !record.UserOverridden)
        {
            var availW = Math.Max(300, workW - 12);
            var availH = Math.Max(300, workH - 12);
            var ratio = Math.Clamp((double)canvasH / Math.Max(canvasW, 1f), 0.36, 2.25);

            var baseLogicalW = preferredBaseW > 0
                ? (double)Math.Clamp(preferredBaseW, 300u, 1920u)
                : string.Equals(deviceKind, "tablet", StringComparison.OrdinalIgnoreCase)
                    ? Math.Max(640.0, Math.Round(canvasW / 1.24))
                    : (ratio >= 1.0 ? 430.0 : Math.Max(760.0, Math.Round(430.0 / ratio)));

            var targetW = (int)Math.Min(availW, Math.Max(300.0, baseLogicalW));
            var targetH = (int)Math.Round(targetW * ratio);
            if (targetH > availH)
            {
                targetH = availH;
                if (heightOverflowPolicy == 0)
                {
                    targetW = (int)Math.Min(availW, Math.Max(300.0, Math.Round(targetH / ratio)));
                }
            }

            var anchorMidX = record.OriginalX + record.OriginalW * 0.5;
            var targetX = (int)Math.Clamp(Math.Round(anchorMidX - targetW * 0.5), workX + 6, Math.Max(workX + 6, workX + workW - 6 - targetW));
            var targetY = (int)Math.Clamp(record.OriginalY, workY + 6, Math.Max(workY + 6, workY + workH - 6 - targetH));

            WinMediaBridge.dp_win_set_window_rect(hwnd, targetX, targetY, targetW, targetH, restoreIfMinimized: 1);
            Thread.Sleep(150);

            if (WinMediaBridge.dp_win_get_window_placement_info(
                    hwnd,
                    out _, out _, out var settledW, out var settledH,
                    out _, out _, out _, out _, out _, out _) == 0)
            {
                if (heightOverflowPolicy == 0 && settledW > targetW + 8)
                {
                    var promotedH = (int)Math.Min(availH, Math.Round(settledW * ratio));
                    if (promotedH > settledH + 6)
                    {
                        var promoX = (int)Math.Clamp(Math.Round(anchorMidX - settledW * 0.5), workX + 6, Math.Max(workX + 6, workX + workW - 6 - settledW));
                        var promoY = (int)Math.Clamp(record.OriginalY, workY + 6, Math.Max(workY + 6, workY + workH - 6 - promotedH));
                        WinMediaBridge.dp_win_set_window_rect(hwnd, promoX, promoY, settledW, promotedH, restoreIfMinimized: 0);
                        settledH = promotedH;
                    }
                }
                record.PlacedWidth = settledW;
                record.PlacedHeight = settledH;
                record.HasPlacedGeometry = true;
                record.UpdatedAtEpochSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                SaveOrDeleteLedgerLocked();

                var zoomKeyTelemetry = ResolveZoomAppKey(hwnd, appProcessOrBundle);
                var zoomCat = MobileZoomBook.ClassifyCategory(zoomKeyTelemetry);
                var clamped = settledW > targetW + 40;
                _lastTelemetryByWindow[winId] = new ViewportAdaptTelemetry
                {
                    Status = clamped ? "min_width_clamped" : "snug_exact",
                    RequestedWidth = targetW,
                    ActualWidth = settledW,
                    ActualHeight = settledH,
                    ZoomSupported = zoomCat != ZoomAppCategory.Unsupported,
                    ZoomCategory = zoomCat,
                    RecommendedSplitFocus = clamped ? "right_chat" : null,
                    ReasonText = clamped
                        ? $"目标窗口存在最小宽度限制（目标 {targetW}px → 实际 {settledW}px），已建议移动端聚焦主内容区"
                        : "单窗比例已精准贴合手机视口"
                };
            }
        }

        var zoomKey = ResolveZoomAppKey(hwnd, appProcessOrBundle);
        if (MobileZoomBook.IsZoomable(zoomKey))
        {
            var desired = _zoomBook.TargetSteps(zoomKey, deviceKind);
            if (fontZoomDelta != 0)
            {
                desired = Math.Clamp(record.AppliedZoomSteps + fontZoomDelta, MobileZoomBook.MinStep, MobileZoomBook.MaxStep);
                _zoomBook.RecordSteps(desired, zoomKey, deviceKind);
                SaveZoomBookLocked();
            }
            var diff = desired - record.AppliedZoomSteps;
            if (diff != 0)
            {
                SendCtrlZoomSteps(hwnd, diff);
                record.AppliedZoomSteps = desired;
                record.UpdatedAtEpochSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                SaveOrDeleteLedgerLocked();
            }
        }
    }

    private static string ResolveZoomAppKey(ulong hwnd, string fallback)
    {
        try
        {
            GetWindowThreadProcessId((IntPtr)(nint)hwnd, out var pid);
            if (pid != 0)
            {
                using var proc = System.Diagnostics.Process.GetProcessById((int)pid);
                if (!string.IsNullOrWhiteSpace(proc.ProcessName))
                {
                    return proc.ProcessName;
                }
            }
        }
        catch
        {
        }
        return fallback;
    }

    private static void RestoreSingleRecord(PlacedMobileWindowRecord rec, bool forceRestore = false)
    {
        if (rec.Hwnd == 0) return;
        if (rec.AppliedZoomSteps != 0)
        {
            SendCtrlZoomSteps(rec.Hwnd, -rec.AppliedZoomSteps);
        }

        if (!forceRestore && (rec.UserOverridden || !rec.HasPlacedGeometry)) return;
        if (!rec.HasPlacedGeometry && !forceRestore) return;
        if (WinMediaBridge.dp_win_get_window_placement_info(
                rec.Hwnd,
                out _, out _, out var liveW, out var liveH,
                out var isMin, out _, out _, out _, out _, out _) != 0)
        {
            return;
        }

        if (!forceRestore && isMin == 0 && (Math.Abs(liveW - rec.PlacedWidth) > ManualOverrideThresholdPx
            || Math.Abs(liveH - rec.PlacedHeight) > ManualOverrideThresholdPx))
        {
            return;
        }

        if (rec.OriginalW >= 60 && rec.OriginalH >= 60)
        {
            WinMediaBridge.dp_win_set_window_rect(rec.Hwnd, rec.OriginalX, rec.OriginalY, rec.OriginalW, rec.OriginalH, restoreIfMinimized: 1);
            Thread.Sleep(60);
            if (WinMediaBridge.dp_win_get_window_placement_info(
                    rec.Hwnd,
                    out var afterX, out var afterY, out var afterW, out var afterH,
                    out _, out _, out _, out _, out _, out _) == 0
                && (Math.Abs(afterW - rec.OriginalW) > 6
                    || Math.Abs(afterH - rec.OriginalH) > 6
                    || Math.Abs(afterX - rec.OriginalX) > 8
                    || Math.Abs(afterY - rec.OriginalY) > 8))
            {
                WinMediaBridge.dp_win_set_window_rect(rec.Hwnd, rec.OriginalX, rec.OriginalY, rec.OriginalW, rec.OriginalH, restoreIfMinimized: 1);
            }
        }

        if (rec.WasMaximized)
        {
            ShowWindow((IntPtr)(nint)rec.Hwnd, SwMaximize);
        }
    }

    private static void SendCtrlZoomSteps(ulong hwnd, int steps)
    {
        if (steps == 0 || hwnd == 0) return;
        const uint modCtrl = 2; // MacModifiers/Ctrl bit understood by dp_win_inject_key
        uint vkCode = steps > 0 ? 0xBBu /* VK_OEM_PLUS */ : 0xBDu /* VK_OEM_MINUS */;
        var count = Math.Min(Math.Abs(steps), 12);
        for (var i = 0; i < count; i++)
        {
            WinMediaBridge.dp_win_inject_key(hwnd, vkCode, 1, 0, modCtrl);
            Thread.Sleep(14);
            WinMediaBridge.dp_win_inject_key(hwnd, vkCode, 0, 0, modCtrl);
            Thread.Sleep(18);
        }
    }

    private void SaveOrDeleteLedgerLocked()
    {
        if (_placedRecords.Count == 0)
        {
            DeleteLedgerFile();
            return;
        }
        try
        {
            Directory.CreateDirectory(_storageDir);
            var json = JsonSerializer.Serialize(new List<PlacedMobileWindowRecord>(_placedRecords.Values));
            File.WriteAllText(_ledgerPath, json);
        }
        catch
        {
        }
    }

    private void DeleteLedgerFile()
    {
        try
        {
            if (File.Exists(_ledgerPath)) File.Delete(_ledgerPath);
        }
        catch
        {
        }
    }

    private void LoadZoomBook()
    {
        try
        {
            if (!File.Exists(_zoomPath)) return;
            var book = JsonSerializer.Deserialize<MobileZoomBook>(File.ReadAllText(_zoomPath));
            if (book != null) _zoomBook = book;
        }
        catch
        {
        }
    }

    private void SaveZoomBookLocked()
    {
        try
        {
            Directory.CreateDirectory(_storageDir);
            File.WriteAllText(_zoomPath, JsonSerializer.Serialize(_zoomBook));
        }
        catch
        {
        }
    }
}
