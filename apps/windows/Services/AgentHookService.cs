using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

/// <summary>
/// Standalone Windows Coding Agent hook session registry, presence router, focus auto-dismiss monitor,
/// tray notifier, webhook dispatcher, mobile voice-draft receiver, and one-tap jump-back activator.
/// </summary>
internal sealed class AgentHookService : IDisposable
{
    [StructLayout(LayoutKind.Sequential)]
    private struct LastInputInfo
    {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    private static extern bool GetLastInputInfo(ref LastInputInfo plii);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowTextW(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    private static extern int GetWindowTextLengthW(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    private const int SwRestore = 9;
    private const uint MacKeyReturn = 36;

    private readonly SettingsStore _settings;
    private readonly object _lock = new();
    private readonly Dictionary<string, AgentSessionSnapshot> _sessions = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTime> _alertCooldownByKey = new(StringComparer.Ordinal);
    private readonly System.Threading.Timer _staleSweepTimer;
    private readonly System.Threading.Timer _focusCheckTimer;
    private volatile bool _disposed;

    internal Func<(bool HasConnectedMobile, string DeviceCode)>? RemotePresenceProvider { get; set; }
    internal event Action? SessionsChanged;
    internal event Action<string>? DesktopNotice;
    internal event Action<AgentHookEvent>? MobileAlertTriggered;

    internal AgentHookService(SettingsStore settings)
    {
        _settings = settings;
        _staleSweepTimer = new System.Threading.Timer(_ => ReconcileStaleWorkingSessions(), null, TimeSpan.FromSeconds(30), TimeSpan.FromSeconds(30));
        _focusCheckTimer = new System.Threading.Timer(_ => ReconcileFocusedWindowAutoDismiss(), null, TimeSpan.FromMilliseconds(900), TimeSpan.FromMilliseconds(900));
    }

    internal bool IsAlertsMutedEffective
    {
        get
        {
            if (_settings.Current.WatchAlertsPaused) return true;
            return _settings.Current.AlertsMutedUntilUtc is { } until && until > DateTime.UtcNow;
        }
    }

    internal void MuteAlertsFor(int minutes)
    {
        _settings.Current.AlertsMutedUntilUtc = DateTime.UtcNow.AddMinutes(Math.Max(1, minutes));
        _settings.Save();
        SessionsChanged?.Invoke();
    }

    internal void ResumeAlerts()
    {
        _settings.Current.WatchAlertsPaused = false;
        _settings.Current.AlertsMutedUntilUtc = null;
        _settings.Save();
        SessionsChanged?.Invoke();
    }

    internal bool ReconcileStaleWorkingSessions(DateTime? nowUtc = null, double timeoutSeconds = 180, bool notify = true)
    {
        var now = nowUtc ?? DateTime.UtcNow;
        var changed = false;
        lock (_lock)
        {
            if (_disposed) return false;
            foreach (var session in _sessions.Values)
            {
                if (session.Phase != AgentHookPhase.Working || (now - session.UpdatedAtUtc).TotalSeconds < timeoutSeconds)
                    continue;
                session.Phase = AgentHookPhase.Idle;
                var subject = !string.IsNullOrWhiteSpace(session.SessionTitle)
                    ? session.SessionTitle
                    : (!string.IsNullOrWhiteSpace(session.ProjectName) ? session.ProjectName : session.Agent.DisplayName());
                var idx = session.Headline.IndexOf(" · 正在", StringComparison.Ordinal);
                if (idx >= 0)
                    session.Headline = session.Headline[..idx] + " · 已暂停或等待中";
                else if ((idx = session.Headline.IndexOf(" 正在", StringComparison.Ordinal)) >= 0)
                    session.Headline = session.Headline[..idx] + " · 已暂停或等待中";
                else
                    session.Headline = $"{subject} · 已暂停或等待中";
                changed = true;
            }
        }
        if (changed && notify) SessionsChanged?.Invoke();
        return changed;
    }

    /// <summary>
    /// Automatically clears pending alerts when the user clicks back into the originating app/window.
    /// </summary>
    internal void ReconcileFocusedWindowAutoDismiss()
    {
        if (_disposed || !_settings.Current.AutoDismissAlertsOnFocus) return;
        IntPtr fg;
        try { fg = GetForegroundWindow(); } catch { return; }
        if (fg == IntPtr.Zero) return;

        _ = GetWindowThreadProcessId(fg, out var fgPid);
        if (fgPid == 0 || fgPid == (uint)Environment.ProcessId) return;

        var fgTitle = ReadWindowTitle(fg);
        var fgHandle = unchecked((ulong)fg.ToInt64());
        var changed = false;

        lock (_lock)
        {
            if (_disposed) return;
            foreach (var session in _sessions.Values)
            {
                if (session.Phase is not (AgentHookPhase.NeedsAttention or AgentHookPhase.Failed))
                    continue;

                var handleMatch = session.MatchedWindowHandle is { } h && h != 0 && h == fgHandle;
                var pidMatch = (session.MatchedPid is { } mp && mp == fgPid)
                    || session.AncestorPids.Contains(fgPid);
                var titleMatch = TitleMatchesSession(fgTitle, session.ProjectName, session.Cwd);

                if (handleMatch || (pidMatch && (titleMatch || string.IsNullOrWhiteSpace(fgTitle))) || titleMatch)
                {
                    session.Phase = AgentHookPhase.Completed;
                    changed = true;
                }
            }
        }

        if (changed) SessionsChanged?.Invoke();
    }

    internal IReadOnlyList<AgentSessionSnapshot> GetSessionsSnapshot()
    {
        lock (_lock)
        {
            return _sessions.Values
                .OrderByDescending(s => s.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed)
                .ThenByDescending(s => s.UpdatedAtUtc)
                .ToList();
        }
    }

    internal AgentSessionSnapshot? LastAgentSession(AgentKind kind)
    {
        lock (_lock)
        {
            return _sessions.Values
                .Where(s => s.Agent == kind)
                .MaxBy(s => s.UpdatedAtUtc);
        }
    }

    internal void MarkSessionHandled(string sessionId)
    {
        var changed = false;
        lock (_lock)
        {
            if (_sessions.TryGetValue(sessionId, out var existing) &&
                existing.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed)
            {
                existing.Phase = AgentHookPhase.Completed;
                changed = true;
            }
        }
        if (changed) SessionsChanged?.Invoke();
    }

    internal void MarkAllSessionsHandled()
    {
        var changed = false;
        lock (_lock)
        {
            foreach (var session in _sessions.Values)
            {
                if (session.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed)
                {
                    session.Phase = AgentHookPhase.Completed;
                    changed = true;
                }
            }
        }
        if (changed) SessionsChanged?.Invoke();
    }

    internal void DismissSession(string sessionId)
    {
        if (string.IsNullOrWhiteSpace(sessionId)) return;
        var changed = false;
        lock (_lock)
        {
            if (_sessions.Remove(sessionId))
            {
                changed = true;
            }
            var prefix = sessionId + ":";
            foreach (var key in _alertCooldownByKey.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToArray())
            {
                _alertCooldownByKey.Remove(key);
            }
        }
        if (changed) SessionsChanged?.Invoke();
    }

    internal void ClearSessions(bool keepWorking = false)
    {
        var changed = false;
        lock (_lock)
        {
            if (keepWorking)
            {
                foreach (var key in _sessions.Where(kv => kv.Value.Phase != AgentHookPhase.Working).Select(kv => kv.Key).ToArray())
                {
                    _sessions.Remove(key);
                    changed = true;
                }
            }
            else if (_sessions.Count > 0)
            {
                _sessions.Clear();
                _alertCooldownByKey.Clear();
                changed = true;
            }
        }
        if (changed) SessionsChanged?.Invoke();
    }

    internal bool JumpToLatestPendingSession()
    {
        AgentSessionSnapshot? latest;
        lock (_lock)
        {
            latest = _sessions.Values
                .Where(s => s.Phase is AgentHookPhase.NeedsAttention or AgentHookPhase.Failed)
                .OrderByDescending(s => s.UpdatedAtUtc)
                .FirstOrDefault()
                ?? _sessions.Values.OrderByDescending(s => s.UpdatedAtUtc).FirstOrDefault();
        }
        if (latest == null) return false;
        var ok = ActivateSessionWindow(latest);
        MarkSessionHandled(latest.SessionId);
        return ok;
    }

    internal bool ActivateSessionWindow(AgentSessionSnapshot session)
    {
        var hwnd = ResolveSessionWindowHandle(session);
        if (hwnd == IntPtr.Zero) return false;
        return ForceActivateWindow(hwnd);
    }

    internal (bool Ok, string Reason) ReceiveMobileVoiceDraftReplyDetailed(AgentVoiceReplyExt reply, bool allowInputInjection)
    {
        var text = (reply.Text ?? string.Empty).Trim();
        if (text.Length == 0) return (false, "empty_text");
        if (!allowInputInjection) return (false, "control_disabled");

        AgentSessionSnapshot? target;
        lock (_lock)
        {
            if (_disposed) return (false, "host_stopped");
            target = !string.IsNullOrEmpty(reply.SessionId) && _sessions.TryGetValue(reply.SessionId, out var exact)
                ? exact
                : _sessions.Values
                    .OrderByDescending(s => s.UpdatedAtUtc)
                    .FirstOrDefault(s => string.IsNullOrWhiteSpace(reply.Agent) ||
                        s.Agent.CliIdentifier().Equals(reply.Agent, StringComparison.OrdinalIgnoreCase));
            if (target == null) return (false, "session_not_found");
        }

        var hwnd = ResolveSessionWindowHandle(target);
        if (hwnd == IntPtr.Zero) return (false, "window_not_found");
        var activated = ForceActivateWindow(hwnd);
        if (!activated) return (false, "window_activation_failed");

        // Allow Electron / Chromium desktop apps (DeepSeek Harness, Antigravity, Cursor, Codex)
        // enough time to settle foreground focus before injecting text and Return.
        System.Threading.Thread.Sleep(120);

        var hwndVal = unchecked((ulong)hwnd.ToInt64());
        var ptr = Marshal.StringToCoTaskMemUTF8(text);
        try
        {
            var rc = WinMediaBridge.dp_win_inject_text(hwndVal, ptr);
            if (rc != 0) return (false, "text_injection_failed");
        }
        catch
        {
            return (false, "text_injection_exception");
        }
        finally
        {
            Marshal.FreeCoTaskMem(ptr);
        }

        if (reply.Submit)
        {
            System.Threading.Thread.Sleep(150);
            try
            {
                WinMediaBridge.dp_win_inject_key(hwndVal, MacKeyReturn, 1, 0, 0);
                WinMediaBridge.dp_win_inject_key(hwndVal, MacKeyReturn, 0, 0, 0);
            }
            catch { }
        }

        lock (_lock)
        {
            target.Phase = AgentHookPhase.Working;
            target.Headline = "已收到手机指令 · 正在执行";
            target.Detail = $"来自手机草稿：{(text.Length > 160 ? text[..160] : text)}";
            target.MarkdownBody = "";
            target.UpdatedAtUtc = DateTime.UtcNow;
        }
        SessionsChanged?.Invoke();
        return (true, "ok");
    }

    internal bool ReceiveMobileVoiceDraftReply(AgentVoiceReplyExt reply, bool allowInputInjection) =>
        ReceiveMobileVoiceDraftReplyDetailed(reply, allowInputInjection).Ok;

    internal void ReceiveAgentHookEvent(AgentHookRawPayload raw)
    {
        string? existingTitle = null;
        var probe = AgentHookNormalizer.Normalize(raw);
        if (probe != null)
        {
            lock (_lock)
            {
                if (_sessions.TryGetValue(probe.SessionId, out var prev))
                    existingTitle = prev.SessionTitle;
            }
        }
        var ev = existingTitle != null
            ? AgentHookNormalizer.Normalize(raw, _ => existingTitle)
            : probe;
        if (ev == null) return;
        string? noticeTitle = null;
        AgentHookEvent? mobileAlert = null;

        var candidatePids = new[] { ev.Pid }.Concat(ev.AncestorPids)
            .Where(p => p > 0)
            .Select(p => (uint)p)
            .Distinct()
            .ToArray();
        var snappedHwnd = SnapshotWindowHandle(candidatePids, raw.ConsoleHwnd, ev.ProjectName, ev.Cwd);
        uint resolvedGuiPid = 0;
        if (snappedHwnd != IntPtr.Zero)
        {
            _ = GetWindowThreadProcessId(snappedHwnd, out resolvedGuiPid);
        }
        if (resolvedGuiPid == 0)
        {
            resolvedGuiPid = candidatePids.FirstOrDefault();
        }

        lock (_lock)
        {
            if (_disposed || !_settings.Current.AgentHooks.Enabled) return;
            var cfg = _settings.Current.AgentHooks;
            if (cfg.DisabledAgents.Contains(ev.Agent.CliIdentifier(), StringComparer.OrdinalIgnoreCase)) return;

            var isMuted = cfg.MutedDirectories.Any(dir =>
            {
                var clean = (dir ?? "").Trim();
                return clean.Length > 0 &&
                    (string.Equals(ev.Cwd, clean, StringComparison.OrdinalIgnoreCase) ||
                     ev.Cwd.StartsWith(clean + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
                     ev.Cwd.StartsWith(clean + "/", StringComparison.OrdinalIgnoreCase));
            });

            var previous = _sessions.GetValueOrDefault(ev.SessionId);
            var resolvedSessionTitle = string.IsNullOrWhiteSpace(ev.SessionTitle)
                ? (previous?.SessionTitle ?? "")
                : ev.SessionTitle;
            var resolvedMarkdownBody = string.IsNullOrWhiteSpace(ev.MarkdownBody) && ev.Phase != AgentHookPhase.Working
                ? (previous?.MarkdownBody ?? "")
                : ev.MarkdownBody;
            var effectiveHwnd = snappedHwnd != IntPtr.Zero
                ? unchecked((ulong)snappedHwnd.ToInt64())
                : previous?.MatchedWindowHandle;

            _sessions[ev.SessionId] = new AgentSessionSnapshot
            {
                Id = ev.SessionId,
                Agent = ev.Agent,
                SessionId = ev.SessionId,
                Cwd = ev.Cwd,
                ProjectName = ev.ProjectName,
                SessionTitle = resolvedSessionTitle,
                Phase = ev.Phase,
                Headline = ev.Headline,
                Detail = ev.Detail,
                MarkdownBody = resolvedMarkdownBody,
                MatchedWindowHandle = effectiveHwnd,
                MatchedPid = resolvedGuiPid > 0 ? resolvedGuiPid : previous?.MatchedPid,
                AncestorPids = candidatePids.Length > 0 ? candidatePids : (previous?.AncestorPids ?? []),
                EnvContext = raw.EnvContext ?? previous?.EnvContext,
                UpdatedAtUtc = DateTime.UtcNow,
                LastAlertAtUtc = ev.Phase.ShouldNotify(cfg.NotifyOnCompletion)
                    ? DateTime.UtcNow
                    : previous?.LastAlertAtUtc
            };

            if (_sessions.Count > 40)
            {
                var cutoff = DateTime.UtcNow.AddHours(-6);
                foreach (var oldKey in _sessions.Where(kv => kv.Value.UpdatedAtUtc < cutoff).Select(kv => kv.Key).ToArray())
                    _sessions.Remove(oldKey);
            }

            if (!IsAlertsMutedEffective && !isMuted && ev.Phase.ShouldNotify(cfg.NotifyOnCompletion))
            {
                var dedupKey = $"{ev.SessionId}:{ev.Phase}";
                var nowUtc = DateTime.UtcNow;
                var inCooldown = _alertCooldownByKey.TryGetValue(dedupKey, out var lastAt) && (nowUtc - lastAt).TotalSeconds < 30;
                if (!inCooldown)
                {
                    _alertCooldownByKey[dedupKey] = nowUtc;
                    var routing = EvaluatePresence(candidatePids, effectiveHwnd, ev.ProjectName, ev.Cwd, _settings.Current.AllowRemoteControl);
                    var hideDetails = _settings.Current.HideNotificationDetails;
                    if (routing.ShowDesktopBanner)
                    {
                        noticeTitle = hideDetails ? "有新的 Agent 提醒" : $"{ev.Agent.DisplayName()} · {ev.Headline}";
                    }
                    // Agent alert delivery to mobile (online P2P or offline Cloud inbox) does not require desktop input control.
                    if (routing != AlertRoutingDecision.Silent)
                    {
                        mobileAlert = ev;
                    }
                    if (routing.DispatchExternalWebhook &&
                        _settings.Current.WebhookProvider != WebhookProviderKind.Disabled &&
                        !string.IsNullOrWhiteSpace(_settings.Current.WebhookUrl))
                    {
                        var severity = ev.Phase == AgentHookPhase.Failed ? "warning" : (ev.Phase == AgentHookPhase.Completed ? "success" : "warning");
                        var richTitle = !string.IsNullOrWhiteSpace(ev.ProjectName) && ev.ProjectName != ev.Agent.DisplayName()
                            ? $"{ev.Agent.DisplayName()} · {ev.ProjectName}"
                            : ev.Agent.DisplayName();
                        WebhookDispatcher.DispatchBackground(
                            _settings.Current,
                            richTitle,
                            ev.Headline,
                            ev.Detail,
                            severity,
                            MakeExternalRemoteUrl(),
                            ev.MarkdownText);
                    }
                }
            }
        }

        _ = ReconcileStaleWorkingSessions(notify: false);
        SessionsChanged?.Invoke();
        if (noticeTitle != null) DesktopNotice?.Invoke(noticeTitle);
        if (mobileAlert != null) MobileAlertTriggered?.Invoke(mobileAlert);
    }

    internal string? MakeExternalRemoteUrl()
    {
        if (_settings.Current.AgentHooks.ExternalPushLinkMode == ExternalPushLinkMode.Disabled) return null;
        var code = RemotePresenceProvider?.Invoke().DeviceCode ?? string.Empty;
        var digits = new string(code.Where(char.IsDigit).ToArray());
        return digits.Length == 9 ? $"tally://remote?code={digits}" : null;
    }

    private IntPtr ResolveSessionWindowHandle(AgentSessionSnapshot session)
    {
        if (session.MatchedWindowHandle is { } saved && saved != 0)
        {
            var savedPtr = new IntPtr(unchecked((long)saved));
            if (IsWindow(savedPtr) && IsWindowVisible(savedPtr)) return savedPtr;
        }
        var pids = new List<uint>();
        if (session.MatchedPid is { } mp && mp > 0) pids.Add(mp);
        foreach (var p in session.AncestorPids)
        {
            if (p > 0 && !pids.Contains(p)) pids.Add(p);
        }
        return SnapshotWindowHandle(pids.ToArray(), null, session.ProjectName, session.Cwd);
    }

    private static IntPtr SnapshotWindowHandle(uint[] pids, ulong? consoleHwnd, string projectName, string cwd)
    {
        if (consoleHwnd is { } ch && ch != 0)
        {
            var ptr = new IntPtr(unchecked((long)ch));
            if (IsWindow(ptr) && IsWindowVisible(ptr)) return ptr;
        }

        var pidSet = new HashSet<uint>(pids);
        var byPid = new List<(IntPtr Hwnd, uint Pid, string Title)>();
        var byTitle = new List<IntPtr>();

        EnumWindows((hWnd, _) =>
        {
            if (!IsWindowVisible(hWnd)) return true;
            _ = GetWindowThreadProcessId(hWnd, out var pid);
            if (pid == (uint)Environment.ProcessId) return true;
            var title = ReadWindowTitle(hWnd);
            if (pidSet.Contains(pid))
            {
                byPid.Add((hWnd, pid, title));
            }
            else if (TitleMatchesSession(title, projectName, cwd))
            {
                byTitle.Add(hWnd);
            }
            return true;
        }, IntPtr.Zero);

        // Prefer matching both PID and project/cwd title.
        foreach (var candidatePid in pids)
        {
            var titleHit = byPid.FirstOrDefault(w => w.Pid == candidatePid && TitleMatchesSession(w.Title, projectName, cwd));
            if (titleHit.Hwnd != IntPtr.Zero) return titleHit.Hwnd;
        }
        foreach (var candidatePid in pids)
        {
            var pidHit = byPid.FirstOrDefault(w => w.Pid == candidatePid);
            if (pidHit.Hwnd != IntPtr.Zero) return pidHit.Hwnd;
        }
        return byTitle.FirstOrDefault();
    }

    private static bool ForceActivateWindow(IntPtr target)
    {
        if (target == IntPtr.Zero || !IsWindow(target)) return false;
        if (IsIconic(target)) ShowWindow(target, SwRestore);
        if (SetForegroundWindow(target)) return true;

        var fg = GetForegroundWindow();
        var fgThread = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out _) : 0;
        var myThread = GetCurrentThreadId();
        var attached = false;
        if (fgThread != 0 && fgThread != myThread)
        {
            attached = AttachThreadInput(myThread, fgThread, true);
        }
        try
        {
            BringWindowToTop(target);
            return SetForegroundWindow(target);
        }
        finally
        {
            if (attached) AttachThreadInput(myThread, fgThread, false);
        }
    }

    private static string ReadWindowTitle(IntPtr hWnd)
    {
        var len = GetWindowTextLengthW(hWnd);
        if (len <= 0) return "";
        var sb = new StringBuilder(Math.Min(len + 1, 512));
        _ = GetWindowTextW(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    private static bool TitleMatchesSession(string title, string projectName, string cwd)
    {
        if (string.IsNullOrWhiteSpace(title)) return false;
        if (!string.IsNullOrWhiteSpace(projectName) && projectName.Length >= 2 &&
            title.Contains(projectName, StringComparison.OrdinalIgnoreCase))
            return true;
        if (!string.IsNullOrWhiteSpace(cwd))
        {
            var folder = Path.GetFileName(cwd.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            if (!string.IsNullOrWhiteSpace(folder) && folder.Length >= 2 &&
                title.Contains(folder, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    private AlertRoutingDecision EvaluatePresence(uint[] pids, ulong? matchedHwnd, string projectName, string cwd, bool allowRemote)
    {
        var cfg = _settings.Current.AgentHooks;
        var locked = false;
        try { locked = WinMediaBridge.dp_win_is_secure_desktop_active() != 0; } catch { }

        var targetFocused = false;
        if (!locked)
        {
            var fg = GetForegroundWindow();
            if (fg != IntPtr.Zero)
            {
                var fgVal = unchecked((ulong)fg.ToInt64());
                _ = GetWindowThreadProcessId(fg, out var fgPid);
                var fgTitle = ReadWindowTitle(fg);
                targetFocused = (matchedHwnd is { } h && h != 0 && h == fgVal)
                    || pids.Contains(fgPid)
                    || TitleMatchesSession(fgTitle, projectName, cwd);
            }
        }

        double idleSec = 0;
        var lii = new LastInputInfo { cbSize = (uint)Marshal.SizeOf<LastInputInfo>() };
        if (GetLastInputInfo(ref lii))
        {
            idleSec = Math.Max(0, unchecked((uint)Environment.TickCount - lii.dwTime) / 1000.0);
        }

        var hasMobile = RemotePresenceProvider?.Invoke().HasConnectedMobile ?? false;
        var webhookReady = _settings.Current.WebhookProvider != WebhookProviderKind.Disabled &&
            !string.IsNullOrWhiteSpace(_settings.Current.WebhookUrl);
        return AlertPresenceRouter.Route(
            new PresenceSnapshot(
                IsScreenLocked: locked,
                IdleSeconds: idleSec,
                IsTargetWindowFocused: targetFocused,
                HasConnectedMobile: hasMobile,
                AwayThresholdSeconds: cfg.PresenceAwaySeconds,
                AlwaysExternalPush: cfg.AlwaysDispatchExternalPush,
                AlertsPaused: IsAlertsMutedEffective),
            allowRemote: allowRemote,
            externalPushConfigured: webhookReady);
    }

    public void Dispose()
    {
        _disposed = true;
        _staleSweepTimer.Dispose();
        _focusCheckTimer.Dispose();
    }
}
