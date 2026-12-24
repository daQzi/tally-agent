using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

/// <summary>
/// Standalone Windows Coding Agent hook session registry, presence router, tray notifier,
/// webhook dispatcher, mobile voice-draft receiver, and one-tap jump-back activator.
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
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    private const int SwRestore = 9;

    private readonly SettingsStore _settings;
    private readonly object _lock = new();
    private readonly Dictionary<string, AgentSessionSnapshot> _sessions = new(StringComparer.Ordinal);
    private readonly System.Threading.Timer _staleSweepTimer;
    private volatile bool _disposed;

    internal Func<(bool HasConnectedMobile, string DeviceCode)>? RemotePresenceProvider { get; set; }
    internal event Action? SessionsChanged;
    internal event Action<string>? DesktopNotice;
    internal event Action<AgentHookEvent>? MobileAlertTriggered;

    internal AgentHookService(SettingsStore settings)
    {
        _settings = settings;
        _staleSweepTimer = new System.Threading.Timer(_ => ReconcileStaleWorkingSessions(), null, TimeSpan.FromSeconds(30), TimeSpan.FromSeconds(30));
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

    internal IReadOnlyList<AgentSessionSnapshot> GetSessionsSnapshot()
    {
        lock (_lock)
        {
            return _sessions.Values
                .OrderByDescending(s => s.UpdatedAtUtc)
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
            if (_sessions.TryGetValue(sessionId, out var existing) && existing.Phase != AgentHookPhase.Idle)
            {
                existing.Phase = AgentHookPhase.Idle;
                existing.UpdatedAtUtc = DateTime.UtcNow;
                changed = true;
            }
        }
        if (changed) SessionsChanged?.Invoke();
    }

    internal bool ActivateSessionWindow(AgentSessionSnapshot session)
    {
        if (session.MatchedPid is not uint targetPid || targetPid == 0) return false;
        IntPtr found = IntPtr.Zero;
        EnumWindows((hWnd, lParam) =>
        {
            if (!IsWindowVisible(hWnd)) return true;
            GetWindowThreadProcessId(hWnd, out var pid);
            if (pid == targetPid)
            {
                found = hWnd;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        if (found == IntPtr.Zero) return false;
        if (IsIconic(found)) ShowWindow(found, SwRestore);
        return SetForegroundWindow(found);
    }

    internal bool ReceiveMobileVoiceDraftReply(AgentVoiceReplyExt reply, bool allowInputInjection)
    {
        var text = (reply.Text ?? string.Empty).Trim();
        if (text.Length == 0) return false;

        AgentSessionSnapshot? target;
        lock (_lock)
        {
            if (_disposed) return false;
            target = !string.IsNullOrEmpty(reply.SessionId) && _sessions.TryGetValue(reply.SessionId, out var exact)
                ? exact
                : _sessions.Values
                    .OrderByDescending(s => s.UpdatedAtUtc)
                    .FirstOrDefault(s => string.IsNullOrWhiteSpace(reply.Agent) ||
                        s.Agent.CliIdentifier().Equals(reply.Agent, StringComparison.OrdinalIgnoreCase));
            if (target == null) return false;

            target.Phase = AgentHookPhase.Working;
            target.Headline = "已收到手机指令 · 正在执行";
            target.Detail = $"来自手机草稿：{(text.Length > 160 ? text[..160] : text)}";
            target.UpdatedAtUtc = DateTime.UtcNow;
        }

        var activated = ActivateSessionWindow(target);
        var dispatcher = System.Windows.Application.Current?.Dispatcher;
        if (dispatcher != null && !dispatcher.HasShutdownStarted)
        {
            dispatcher.BeginInvoke(() =>
            {
                try { System.Windows.Clipboard.SetText(text); } catch { }
            });
        }

        if (allowInputInjection && activated && target.MatchedPid is uint targetPid && targetPid != 0)
        {
            IntPtr found = IntPtr.Zero;
            EnumWindows((hWnd, lParam) =>
            {
                if (!IsWindowVisible(hWnd)) return true;
                GetWindowThreadProcessId(hWnd, out var pid);
                if (pid == targetPid)
                {
                    found = hWnd;
                    return false;
                }
                return true;
            }, IntPtr.Zero);
            if (found != IntPtr.Zero)
            {
                var ptr = Marshal.StringToCoTaskMemUTF8(text);
                try { WinMediaBridge.dp_win_inject_text(unchecked((ulong)found.ToInt64()), ptr); }
                catch { }
                finally { Marshal.FreeCoTaskMem(ptr); }
            }
        }

        SessionsChanged?.Invoke();
        return true;
    }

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
            var resolvedPid = ev.AncestorPids.Length > 0 ? (uint)ev.AncestorPids[0] : (uint)Math.Max(0, ev.Pid);
            var resolvedSessionTitle = string.IsNullOrWhiteSpace(ev.SessionTitle)
                ? (previous?.SessionTitle ?? "")
                : ev.SessionTitle;
            var resolvedMarkdownBody = string.IsNullOrWhiteSpace(ev.MarkdownBody) && ev.Phase != AgentHookPhase.Working
                ? (previous?.MarkdownBody ?? "")
                : ev.MarkdownBody;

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
                MatchedPid = resolvedPid > 0 ? resolvedPid : null,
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

            if (!_settings.Current.WatchAlertsPaused && !isMuted && ev.Phase.ShouldNotify(cfg.NotifyOnCompletion))
            {
                var pids = new[] { ev.Pid }.Concat(ev.AncestorPids).Where(p => p > 0).Select(p => (uint)p).ToArray();
                var routing = EvaluatePresence(pids, _settings.Current.AllowRemoteControl);
                var hideDetails = _settings.Current.HideNotificationDetails;
                if (routing.ShowDesktopBanner || routing.PushOnlineMobile)
                {
                    noticeTitle = hideDetails ? "有新的 Agent 提醒" : $"{ev.Agent.DisplayName()} · {ev.Headline}";
                }
                if (routing.PushOnlineMobile)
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

    private AlertRoutingDecision EvaluatePresence(uint[] pids, bool allowRemote)
    {
        var cfg = _settings.Current.AgentHooks;
        var locked = false;
        try { locked = WinMediaBridge.dp_win_is_secure_desktop_active() != 0; } catch { }

        var targetFocused = false;
        if (!locked && pids.Length > 0)
        {
            var fg = GetForegroundWindow();
            if (fg != IntPtr.Zero)
            {
                _ = GetWindowThreadProcessId(fg, out var fgPid);
                targetFocused = pids.Contains(fgPid);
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
                AlertsPaused: _settings.Current.WatchAlertsPaused),
            allowRemote: allowRemote,
            externalPushConfigured: webhookReady);
    }

    public void Dispose()
    {
        _disposed = true;
        _staleSweepTimer.Dispose();
    }
}
