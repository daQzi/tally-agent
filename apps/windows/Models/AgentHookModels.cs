using System.Text.Json.Serialization;

namespace DingPin.Windows.Models;

internal enum AgentKind
{
    ClaudeCode,
    Codex,
    WorkBuddy,
    DeepSeekHarness,
    Antigravity,
    GeminiCLI,
    Cursor,
    Cline,
    OpenCode,
    CopilotCLI,
    KimiCode,
    Qoder,
    QwenCode,
    IFlow,
    Augment,
    Windsurf,
    Trae,
    FactoryDroid,
    Kiro,
    Custom
}

internal enum AgentHookPhase
{
    Working,
    NeedsAttention,
    Completed,
    Failed,
    Idle
}

internal static class AgentKindExtensions
{
    internal static readonly AgentKind[] InstallableCases =
    [
        AgentKind.ClaudeCode,
        AgentKind.Codex,
        AgentKind.WorkBuddy,
        AgentKind.DeepSeekHarness,
        AgentKind.Antigravity,
        AgentKind.GeminiCLI,
        AgentKind.Cursor,
        AgentKind.Cline,
        AgentKind.OpenCode,
        AgentKind.CopilotCLI,
        AgentKind.KimiCode,
        AgentKind.Qoder,
        AgentKind.QwenCode,
        AgentKind.IFlow,
        AgentKind.Augment,
        AgentKind.Windsurf,
        AgentKind.Trae,
        AgentKind.FactoryDroid,
        AgentKind.Kiro
    ];

    internal static bool IsCoreTier(this AgentKind kind) => kind is
        AgentKind.ClaudeCode or
        AgentKind.Codex or
        AgentKind.WorkBuddy or
        AgentKind.DeepSeekHarness or
        AgentKind.Antigravity or
        AgentKind.GeminiCLI or
        AgentKind.Cursor or
        AgentKind.Cline or
        AgentKind.OpenCode;

    internal static string CliIdentifier(this AgentKind kind) => kind switch
    {
        AgentKind.ClaudeCode => "claude",
        AgentKind.Codex => "codex",
        AgentKind.WorkBuddy => "workbuddy",
        AgentKind.DeepSeekHarness => "dsh",
        AgentKind.Antigravity => "antigravity",
        AgentKind.GeminiCLI => "gemini",
        AgentKind.Cursor => "cursor",
        AgentKind.Cline => "cline",
        AgentKind.OpenCode => "opencode",
        AgentKind.CopilotCLI => "copilot",
        AgentKind.KimiCode => "kimi",
        AgentKind.Qoder => "qoder",
        AgentKind.QwenCode => "qwen",
        AgentKind.IFlow => "iflow",
        AgentKind.Augment => "augment",
        AgentKind.Windsurf => "windsurf",
        AgentKind.Trae => "trae",
        AgentKind.FactoryDroid => "droid",
        AgentKind.Kiro => "kiro",
        _ => "custom"
    };

    internal static string DisplayName(this AgentKind kind) => kind switch
    {
        AgentKind.ClaudeCode => "Claude Code",
        AgentKind.Codex => "Codex",
        AgentKind.WorkBuddy => "WorkBuddy",
        AgentKind.DeepSeekHarness => "DeepSeek Harness",
        AgentKind.Antigravity => "Antigravity (反重力)",
        AgentKind.GeminiCLI => "Gemini CLI",
        AgentKind.Cursor => "Cursor",
        AgentKind.Cline => "Cline",
        AgentKind.OpenCode => "OpenCode",
        AgentKind.CopilotCLI => "GitHub Copilot CLI",
        AgentKind.KimiCode => "Kimi Code",
        AgentKind.Qoder => "Qoder",
        AgentKind.QwenCode => "Qwen Code",
        AgentKind.IFlow => "iFlow CLI",
        AgentKind.Augment => "Augment Code",
        AgentKind.Windsurf => "Windsurf",
        AgentKind.Trae => "Trae",
        AgentKind.FactoryDroid => "Factory Droid",
        AgentKind.Kiro => "Kiro",
        _ => "自定义 CLI / 脚本"
    };

    internal static string ConfigSummary(this AgentKind kind) => kind switch
    {
        AgentKind.ClaudeCode => "~/.claude/settings.json",
        AgentKind.Codex => "~/.codex/hooks.json & config.toml",
        AgentKind.WorkBuddy => "~/.workbuddy/settings.json",
        AgentKind.DeepSeekHarness => "~/.dsh/cordis.patch.yml & tally-hooks.json",
        AgentKind.Antigravity => "~/.gemini/config/hooks.json",
        AgentKind.GeminiCLI => "~/.gemini/settings.json",
        AgentKind.Cursor => "~/.cursor/hooks.json",
        AgentKind.Cline => "~/Documents/Cline/Hooks/*.ps1",
        AgentKind.OpenCode => "~/.config/opencode/plugins/tally-hook.js",
        AgentKind.CopilotCLI => "~/.copilot/hooks/tally-hook.json",
        AgentKind.KimiCode => "~/.kimi-code/config.toml",
        AgentKind.Qoder => "~/.qoder/hooks.json",
        AgentKind.QwenCode => "~/.qwen/settings.json",
        AgentKind.IFlow => "~/.iflow/settings.json",
        AgentKind.Augment => "~/.augment/settings.json",
        AgentKind.Windsurf => "~/.codeium/windsurf/hooks.json",
        AgentKind.Trae => "~/.trae/hooks.json",
        AgentKind.FactoryDroid => "~/.factory/settings.json",
        AgentKind.Kiro => "~/.kiro/hooks/tally-hook.json",
        _ => "tally-hook.exe emit"
    };

    internal static bool ExpectsStdoutJson(this AgentKind kind) => kind is AgentKind.GeminiCLI or AgentKind.Cursor;

    internal static AgentKind FromCliIdentifier(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "claude" or "claude-code" or "claudecode" => AgentKind.ClaudeCode,
        "codex" or "codex-cli" => AgentKind.Codex,
        "workbuddy" or "work-buddy" or "codebuddy" or "code-buddy" => AgentKind.WorkBuddy,
        "dsh" or "deepseek" or "deepseek-harness" => AgentKind.DeepSeekHarness,
        "antigravity" or "agy" => AgentKind.Antigravity,
        "gemini" or "gemini-cli" => AgentKind.GeminiCLI,
        "cursor" or "cursor-cli" => AgentKind.Cursor,
        "cline" or "cline-bot" => AgentKind.Cline,
        "opencode" or "open-code" => AgentKind.OpenCode,
        "copilot" or "copilot-cli" or "github-copilot" => AgentKind.CopilotCLI,
        "kimi" or "kimi-code" or "kimicode" => AgentKind.KimiCode,
        "qoder" => AgentKind.Qoder,
        "qwen" or "qwen-code" or "qwencode" => AgentKind.QwenCode,
        "iflow" or "iflow-cli" => AgentKind.IFlow,
        "augment" or "auggie" or "augment-code" => AgentKind.Augment,
        "windsurf" or "cascade" => AgentKind.Windsurf,
        "trae" => AgentKind.Trae,
        "droid" or "factory" or "factory-droid" => AgentKind.FactoryDroid,
        "kiro" => AgentKind.Kiro,
        _ => AgentKind.Custom
    };

    internal static bool ShouldNotify(this AgentHookPhase phase, bool notifyOnCompletion) => phase switch
    {
        AgentHookPhase.NeedsAttention or AgentHookPhase.Failed => true,
        AgentHookPhase.Completed => notifyOnCompletion,
        _ => false
    };
}

internal sealed record AgentHookRawPayload
{
    [JsonPropertyName("agent")] public string Agent { get; init; } = "custom";
    [JsonPropertyName("event")] public string Event { get; init; } = "";
    [JsonPropertyName("rawJSON")] public string? RawJson { get; init; }
    [JsonPropertyName("title")] public string? Title { get; init; }
    [JsonPropertyName("message")] public string? Message { get; init; }
    [JsonPropertyName("phase")] public string? Phase { get; init; }
    [JsonPropertyName("cwd")] public string? Cwd { get; init; }
    [JsonPropertyName("pid")] public int Pid { get; init; }
    [JsonPropertyName("ancestorPIDs")] public int[] AncestorPids { get; init; } = [];
    [JsonPropertyName("consoleHwnd")] public ulong? ConsoleHwnd { get; init; }
    [JsonPropertyName("envContext")] public Dictionary<string, string>? EnvContext { get; init; }
    [JsonPropertyName("timestampMs")] public ulong TimestampMs { get; init; }
}

internal sealed record AgentHookEvent(
    Guid Id,
    AgentKind Agent,
    AgentHookPhase Phase,
    string RawEvent,
    string SessionId,
    string Cwd,
    string ProjectName,
    string Headline,
    string Detail,
    string? Command,
    int Pid,
    int[] AncestorPids,
    ulong TimestampMs,
    string MarkdownBody = "",
    string SessionTitle = "")
{
    internal string DisplayTitle => $"[{Agent.DisplayName()}] {Headline}";

    internal string MarkdownText
    {
        get
        {
            var trimmed = (MarkdownBody ?? "").Trim();
            if (trimmed.Length > 0) return trimmed;
            return Detail.Length > 0 ? Detail : Headline;
        }
    }

    internal string SummaryText =>
        string.IsNullOrWhiteSpace(Detail) || Headline.Contains(Detail, StringComparison.OrdinalIgnoreCase)
            ? $"[{Agent.DisplayName()}] {Headline}"
            : $"[{Agent.DisplayName()}] {Headline} · {Detail}";
}

internal sealed class AgentSessionSnapshot
{
    internal string Id { get; init; } = "";
    internal AgentKind Agent { get; set; }
    internal string SessionId { get; init; } = "";
    internal string Cwd { get; set; } = "";
    internal string ProjectName { get; set; } = "";
    internal string SessionTitle { get; set; } = "";
    internal AgentHookPhase Phase { get; set; }
    internal string Headline { get; set; } = "";
    internal string Detail { get; set; } = "";
    internal string MarkdownBody { get; set; } = "";
    internal string EffectiveMarkdown =>
        string.IsNullOrWhiteSpace(MarkdownBody) ? Detail : MarkdownBody.Trim();
    internal string? MatchedPinId { get; set; }
    internal ulong? MatchedWindowHandle { get; set; }
    internal uint? MatchedPid { get; set; }
    internal uint[] AncestorPids { get; set; } = [];
    internal Dictionary<string, string>? EnvContext { get; set; }
    internal DateTime UpdatedAtUtc { get; set; } = DateTime.UtcNow;
    internal DateTime? LastAlertAtUtc { get; set; }
}

public enum ExternalPushLinkMode
{
    // Preserve numeric values used by existing settings.
    AppScheme = 1,
    Disabled = 2
}

public enum WebhookProviderKind
{
    Disabled,
    Feishu,
    WeCom,
    Bark,
    Telegram,
    Ntfy,
    GenericJson
}

public sealed class AgentHookConfig
{
    public bool Enabled { get; set; } = true;
    /// <summary>Default true: notifies on Completed, NeedsAttention, Interrupt, and Failed (silenced while window is focused).</summary>
    public bool NotifyOnCompletion { get; set; } = true;
    public List<string> MutedDirectories { get; set; } = [];
    public int PresenceAwaySeconds { get; set; } = 45;
    public bool AlwaysDispatchExternalPush { get; set; } = false;
    public ExternalPushLinkMode ExternalPushLinkMode { get; set; } = ExternalPushLinkMode.AppScheme;
    /// <summary>Default true: automatically configure detected Agent CLIs/IDEs on startup.</summary>
    public bool AutoInstallDetectedAgents { get; set; } = true;
    public List<string> DisabledAgents { get; set; } = [];
}
