using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal static class AgentHookNormalizer
{
    private static readonly Regex TokenPattern = new(
        @"\b(sk-[A-Za-z0-9_\-]{12,}|ghp_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,})",
        RegexOptions.Compiled);

    private static readonly Regex BearerPattern = new(
        @"(?i)\b(Bearer\s+)[A-Za-z0-9._\-]{12,}",
        RegexOptions.Compiled);

    private static readonly Regex SecretAssignPattern = new(
        @"(?i)\b(password|passwd|api_key|apikey|token|secret)\s*([:=])\s*\S+",
        RegexOptions.Compiled);

    internal static AgentHookEvent? Normalize(AgentHookRawPayload raw)
    {
        var agent = AgentKindExtensions.FromCliIdentifier(raw.Agent);
        using var doc = TryParseJson(raw.RawJson);
        JsonElement? root = doc?.RootElement.ValueKind == JsonValueKind.Object ? doc.RootElement : null;

        var rawEvent = FirstNonEmpty(
            raw.Event,
            StringField(root, "hook_event_name", "hookEventName", "event", "type"),
            raw.Phase ?? "");
        var lowerEvent = rawEvent.Trim().ToLowerInvariant();

        if (agent is AgentKind.ClaudeCode or AgentKind.WorkBuddy or AgentKind.DeepSeekHarness or AgentKind.QwenCode or AgentKind.IFlow or AgentKind.Augment &&
            lowerEvent == "stop" &&
            BoolField(root, "stop_hook_active", "stopHookActive") == true)
        {
            return null;
        }

        var phase = ParseExplicitPhase(raw.Phase) ?? InferPhase(agent, lowerEvent, root);

        var cwd = FirstNonEmpty(
            raw.Cwd ?? "",
            StringField(root, "cwd", "workspace_root", "workspace", "project_dir", "workingDirectory"),
            NestedString(root, "session", "cwd"),
            NestedString(root, "properties", "cwd"),
            FirstStringElement(root, "workspacePaths"));
        var projectName = ResolveProjectName(cwd, raw.Title, agent.DisplayName());

        var sessionId = FirstNonEmpty(
            StringField(root, "session_id", "sessionId", "conversation_id", "conversationId", "thread_id", "threadId"),
            NestedString(root, "properties", "sessionID"),
            $"{agent.CliIdentifier()}:{raw.Pid}:{(string.IsNullOrEmpty(cwd) ? projectName : cwd)}");

        var command = Sanitize(FirstNonEmpty(
            NestedString(root, "tool_input", "command"),
            NestedString(root, "toolInput", "command"),
            NestedString(root, "preToolUse", "parameters", "command"),
            NestedString(root, "parameters", "command"),
            NestedString(root, "toolCall", "args", "CommandLine"),
            NestedString(root, "toolCall", "args", "command"),
            NestedString(root, "properties", "command"),
            StringField(root, "command")), 140);

        var rawMessage = FirstNonEmpty(
            raw.Message ?? "",
            StringField(root, "message", "last_assistant_message", "last-assistant-message", "prompt_response", "reason", "error", "summary", "question", "lastUserInput"),
            NestedString(root, "tool_input", "question"),
            NestedString(root, "toolInput", "question"),
            NestedString(root, "preToolUse", "parameters", "question"),
            NestedString(root, "parameters", "question"),
            NestedString(root, "properties", "error"),
            NestedString(root, "properties", "message"));

        var rawTitle = FirstNonEmpty(
            raw.Title ?? "",
            StringField(root, "title", "tool_name", "toolName"),
            NestedString(root, "preToolUse", "toolName"),
            NestedString(root, "toolCall", "name"));

        var headline = BuildHeadline(agent, phase, projectName, rawTitle, command, lowerEvent);
        var detail = StripMarkdownForPreview(rawMessage, 240);
        if (detail.Length == 0 && !string.IsNullOrEmpty(command))
            detail = $"命令：{command}";
        var markdownBody = SanitizeMarkdown(rawMessage, 3200);
        if (markdownBody.Length == 0 && !string.IsNullOrEmpty(command))
            markdownBody = $"```sh\n{command}\n```";

        return new AgentHookEvent(
            Guid.NewGuid(),
            agent,
            phase,
            string.IsNullOrEmpty(rawEvent) ? phase.ToString().ToLowerInvariant() : rawEvent,
            sessionId,
            cwd,
            projectName,
            headline,
            detail,
            string.IsNullOrEmpty(command) ? null : command,
            raw.Pid,
            raw.AncestorPids ?? [],
            raw.TimestampMs,
            markdownBody);
    }

    private static AgentHookPhase InferPhase(AgentKind agent, string ev, JsonElement? root)
    {
        var notifType = StringField(root, "notification_type", "notificationType").ToLowerInvariant();
        switch (ev)
        {
            case "permissionrequest":
            case "permission_request":
            case "permission.asked":
            case "permission.ask":
            case "permission_prompt":
            case "toolpermission":
            case "awaiting_confirmation":
            case "needs_attention":
            case "question.asked":
            case "question_asked":
            case "input_required":
            case "elicitation":
                return AgentHookPhase.NeedsAttention;

            case "pretooluse":
            case "pre_tool_use":
            {
                var toolName = FirstNonEmpty(
                    NestedString(root, "toolCall", "name"),
                    NestedString(root, "preToolUse", "toolName"),
                    StringField(root, "tool_name", "toolName")).ToLowerInvariant();
                if (toolName is "ask_question" or "request_user_input" or "askuserquestion" or "ask_followup_question")
                    return AgentHookPhase.NeedsAttention;
                return AgentHookPhase.Working;
            }

            case "notification":
                if (notifType == "auth_success")
                    return AgentHookPhase.Idle;
                return (notifType.Contains("error") || notifType.Contains("fail"))
                    ? AgentHookPhase.Failed
                    : AgentHookPhase.NeedsAttention;

            case "stop":
                if (agent == AgentKind.Antigravity)
                {
                    var termReason = StringField(root, "terminationReason", "termination_reason").ToUpperInvariant();
                    var err = StringField(root, "error");
                    if (termReason == "USER_CANCELED")
                        return AgentHookPhase.Idle;
                    if (!string.IsNullOrEmpty(err) || termReason is "ERROR" or "MAX_INVOCATIONS" or
                        "MAX_FORCED_INVOCATIONS" or "MAX_TOKEN_BUDGET_EXCEEDED" or "TERMINAL_CUSTOM_HOOK")
                        return AgentHookPhase.Failed;
                }
                return AgentHookPhase.Completed;

            case "agent-turn-complete":
            case "afteragent":
            case "after_agent":
            case "session.idle":
            case "sessionend":
            case "session_end":
            case "agentstop":
            case "post_response":
            case "taskcomplete":
            case "task_complete":
            case "completed":
                return AgentHookPhase.Completed;

            case "session.error":
            case "error":
            case "failed":
            case "failure":
            case "stopfailure":
            case "stop_failure":
            case "interrupt":
            case "interrupted":
            case "erroroccurred":
            case "error_occurred":
            case "aborted":
                return AgentHookPhase.Failed;

            case "session.status":
            {
                var status = FirstNonEmpty(
                    NestedString(root, "properties", "status", "type"),
                    StringField(root, "status")).ToLowerInvariant();
                if (status == "idle") return AgentHookPhase.Completed;
                if (status is "error" or "failed") return AgentHookPhase.Failed;
                return AgentHookPhase.Working;
            }

            case "beforeshellexecution":
            case "beforemcpexecution":
            case "before_mcp_execution":
            case "beforetool":
            case "beforeagent":
            case "preinvocation":
            case "pre_invocation":
            case "postinvocation":
            case "post_invocation":
            case "agentspawn":
            case "agent_spawn":
            case "userpromptsubmit":
            case "userpromptsubmitted":
            case "user_prompt_submitted":
            case "sessionstart":
            case "session_start":
            case "posttooluse":
            case "post_tool_use":
            case "subagentstart":
            case "subagent_start":
            case "subagentstop":
            case "subagent_stop":
            case "taskstart":
            case "task_start":
            case "taskresume":
            case "task_resume":
            case "before_submit_prompt":
            case "pre_prompt":
            case "pre_run_command":
            case "working":
                return AgentHookPhase.Working;

            case "taskcancel":
            case "task_cancel":
            case "idle":
                return AgentHookPhase.Idle;

            default:
                if (ev.Contains("permission") || ev.Contains("approval") || ev.Contains("confirm"))
                    return AgentHookPhase.NeedsAttention;
                if (ev.Contains("error") || ev.Contains("fail"))
                    return AgentHookPhase.Failed;
                if (ev.Contains("stop") || ev.Contains("complete") || ev.Contains("idle") || ev.Contains("after"))
                    return AgentHookPhase.Completed;
                return AgentHookPhase.Working;
        }
    }

    private static AgentHookPhase? ParseExplicitPhase(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "working" or "running" or "busy" => AgentHookPhase.Working,
        "needs_attention" or "needsattention" or "waiting" or "approval" or "confirm" or "permission" => AgentHookPhase.NeedsAttention,
        "completed" or "complete" or "done" or "finished" or "stop" => AgentHookPhase.Completed,
        "failed" or "fail" or "error" => AgentHookPhase.Failed,
        "idle" => AgentHookPhase.Idle,
        _ => null
    };

    private static string BuildHeadline(AgentKind agent, AgentHookPhase phase, string projectName, string rawTitle, string? command, string rawEvent)
    {
        var prefix = string.IsNullOrWhiteSpace(projectName) ? agent.DisplayName() : projectName;
        var candidate = phase switch
        {
            AgentHookPhase.NeedsAttention => !string.IsNullOrEmpty(command)
                ? $"{prefix} 等待确认：{command}"
                : (rawTitle.Equals("ask_question", StringComparison.OrdinalIgnoreCase) ||
                   rawTitle.Equals("request_user_input", StringComparison.OrdinalIgnoreCase)
                    ? $"{prefix} 等待你回答问题"
                    : (!string.IsNullOrEmpty(rawTitle) ? $"{prefix} {rawTitle}" : $"{prefix} 正在等待你确认")),
            AgentHookPhase.Completed => string.IsNullOrEmpty(rawTitle) ? $"{prefix} 已完成本轮任务" : $"{prefix} · {rawTitle}",
            AgentHookPhase.Failed => !string.IsNullOrEmpty(rawTitle)
                ? $"{prefix} · {rawTitle}"
                : (rawEvent.Contains("interrupt", StringComparison.Ordinal) ? $"{prefix} 任务已中断" : $"{prefix} 执行出错"),
            AgentHookPhase.Working => string.IsNullOrEmpty(rawTitle) ? $"{prefix} 正在执行中" : $"{prefix} · {rawTitle}",
            _ => $"{prefix} 当前空闲"
        };
        return Sanitize(candidate, 80) ?? prefix;
    }

    private static string ResolveProjectName(string cwd, string? title, string fallback)
    {
        if (!string.IsNullOrWhiteSpace(cwd))
        {
            var leaf = Path.GetFileName(cwd.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            if (!string.IsNullOrWhiteSpace(leaf))
                return leaf[..Math.Min(40, leaf.Length)];
        }
        var trimmed = (title ?? "").Trim();
        return trimmed.Length > 0 ? trimmed[..Math.Min(40, trimmed.Length)] : fallback;
    }

    private static readonly Regex MarkdownLinkPattern = new(@"\[([^\]]+)\]\(([^)]+)\)", RegexOptions.Compiled);
    private static readonly Regex FencedMarkerPattern = new(@"```[A-Za-z0-9_+-]*", RegexOptions.Compiled);
    private static readonly Regex TableDividerPattern = new(@"^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$", RegexOptions.Compiled);
    private static readonly Regex HeadingPrefixPattern = new(@"^\s{0,3}#{1,6}\s+", RegexOptions.Compiled);
    private static readonly Regex QuotePrefixPattern = new(@"^\s{0,3}>\s*", RegexOptions.Compiled);
    private static readonly Regex MultiNewlinePattern = new(@"\n{3,}", RegexOptions.Compiled);

    internal static string StripMarkdownForPreview(string input, int maxLength = 240)
    {
        if (string.IsNullOrWhiteSpace(input)) return "";
        var normalized = input.Replace("\r\n", "\n").Replace("\r", "\n");
        var lines = new List<string>();
        foreach (var rawLine in normalized.Split('\n'))
        {
            var trimmed = rawLine.Trim();
            if (trimmed.Length == 0 || TableDividerPattern.IsMatch(trimmed)) continue;
            var line = HeadingPrefixPattern.Replace(trimmed, "");
            line = QuotePrefixPattern.Replace(line, "");
            line = FencedMarkerPattern.Replace(line, " ");
            line = MarkdownLinkPattern.Replace(line, "$1");
            line = line
                .Replace("**", "", StringComparison.Ordinal)
                .Replace("__", "", StringComparison.Ordinal)
                .Replace("~~", "", StringComparison.Ordinal)
                .Replace("`", "", StringComparison.Ordinal)
                .Replace("|", " ", StringComparison.Ordinal)
                .Trim();
            if (line.Length > 0) lines.Add(line);
        }
        return Sanitize(string.Join(" ", lines), maxLength) ?? "";
    }

    internal static string SanitizeMarkdown(string input, int maxLength = 3200)
    {
        var trimmed = (input ?? "").Replace("\r\n", "\n").Replace("\r", "\n").Trim();
        if (trimmed.Length == 0) return "";
        var collapsed = MultiNewlinePattern.Replace(trimmed, "\n\n");
        var current = RedactSecrets(collapsed);
        if (current.Length > maxLength)
        {
            var cutoff = maxLength;
            var lastNl = current.LastIndexOf('\n', cutoff - 1);
            if (lastNl >= 0 && cutoff - lastNl < 180)
                cutoff = lastNl;
            current = current[..cutoff].TrimEnd() + "…";
        }
        var fenceCount = current.Split('\n').Count(l => l.TrimStart().StartsWith("```", StringComparison.Ordinal));
        if (fenceCount % 2 == 1)
            current += "\n```";
        return current;
    }

    private static string RedactSecrets(string input)
    {
        var current = TokenPattern.Replace(input, "[REDACTED]");
        current = BearerPattern.Replace(current, "$1[REDACTED]");
        return SecretAssignPattern.Replace(current, "$1$2[REDACTED]");
    }

    private static string? Sanitize(string input, int maxLength)
    {
        var current = Regex.Replace((input ?? "").Trim(), @"\s+", " ");
        if (current.Length == 0) return null;
        current = RedactSecrets(current);
        return current[..Math.Min(maxLength, current.Length)];
    }

    private static JsonDocument? TryParseJson(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        try { return JsonDocument.Parse(raw); }
        catch (JsonException) { return null; }
    }

    private static string FirstNonEmpty(params string[] values)
    {
        foreach (var v in values)
        {
            var t = (v ?? "").Trim();
            if (t.Length > 0) return t;
        }
        return "";
    }

    private static string StringField(JsonElement? root, params string[] keys)
    {
        if (root is not { } obj) return "";
        foreach (var k in keys)
        {
            if (obj.TryGetProperty(k, out var prop) && prop.ValueKind == JsonValueKind.String)
            {
                var t = (prop.GetString() ?? "").Trim();
                if (t.Length > 0) return t;
            }
        }
        return "";
    }

    private static bool? BoolField(JsonElement? root, params string[] keys)
    {
        if (root is not { } obj) return null;
        foreach (var k in keys)
        {
            if (obj.TryGetProperty(k, out var prop) && prop.ValueKind is JsonValueKind.True or JsonValueKind.False)
                return prop.GetBoolean();
        }
        return null;
    }

    private static string NestedString(JsonElement? root, params string[] path)
    {
        if (root is not { } cursor) return "";
        foreach (var seg in path)
        {
            if (cursor.ValueKind != JsonValueKind.Object || !cursor.TryGetProperty(seg, out cursor))
                return "";
        }
        return cursor.ValueKind == JsonValueKind.String ? (cursor.GetString() ?? "").Trim() : "";
    }

    private static string FirstStringElement(JsonElement? root, string key)
    {
        if (root is not { } obj || !obj.TryGetProperty(key, out var arr) || arr.ValueKind != JsonValueKind.Array)
            return "";
        foreach (var item in arr.EnumerateArray())
        {
            if (item.ValueKind == JsonValueKind.String)
            {
                var s = (item.GetString() ?? "").Trim();
                if (s.Length > 0) return s;
            }
            break;
        }
        return "";
    }
}
