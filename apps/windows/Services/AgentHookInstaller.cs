using System.IO;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal enum AgentInstallStatus
{
    NotDetected,
    Available,
    Installed,
    NeedsUpdate,
    Disabled,
    Unreadable
}

internal static class AgentInstallStatusExtensions
{
    internal static string Label(this AgentInstallStatus status) => status switch
    {
        AgentInstallStatus.NotDetected => "未检测到",
        AgentInstallStatus.Available => "可开启",
        AgentInstallStatus.Installed => "已配置",
        AgentInstallStatus.NeedsUpdate => "需更新配置",
        AgentInstallStatus.Disabled => "Codex 已关闭 Hook",
        AgentInstallStatus.Unreadable => "无法读取配置",
        _ => "可开启"
    };
}

internal sealed class AgentHookInstaller
{
    internal const string Marker = "tally-hook";
    private const string TomlBegin = "# >>> tally-hook >>>";
    private const string TomlEnd = "# <<< tally-hook <<<";
    private const string LegacyDshBegin = "# >>> tally-agent-hook >>>";
    private const string LegacyDshEnd = "# <<< tally-agent-hook <<<";

    private static readonly JsonSerializerOptions PrettyJsonOptions = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    private readonly string _homeDirectory;
    private readonly string _hookBinaryPath;
    private readonly Func<string, bool>? _executableLookup;

    internal AgentHookInstaller(string? homeDirectory = null, string? hookBinaryPath = null, Func<string, bool>? executableLookup = null)
    {
        _homeDirectory = homeDirectory ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        _hookBinaryPath = hookBinaryPath ?? DefaultHookBinaryPath();
        _executableLookup = executableLookup;
    }

    internal static string DefaultHookBinaryPath()
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Path.Combine(localAppData, "DingPin", "bin", "tally-hook.exe");
    }

    internal static string SampleEmitCommand(string? binaryPath = null) =>
        $"\"{binaryPath ?? DefaultHookBinaryPath()}\" emit --agent custom --phase needs_attention --title \"构建任务\" --message \"等待确认\" --cwd \"%CD%\"";

    internal static string[] ExpectedEventNames(AgentKind kind) => kind switch
    {
        AgentKind.ClaudeCode => ["PermissionRequest", "Notification", "Stop", "StopFailure"],
        AgentKind.Codex => ["PermissionRequest", "Stop", "Interrupt"],
        AgentKind.WorkBuddy => ["PermissionRequest", "Notification", "Stop", "StopFailure"],
        AgentKind.DeepSeekHarness => ["Notification", "Stop"],
        AgentKind.Antigravity => ["PreToolUse", "Stop"],
        AgentKind.GeminiCLI => ["Notification", "AfterAgent"],
        AgentKind.Cursor => ["stop"],
        AgentKind.Cline => ["TaskComplete", "TaskCancel"],
        AgentKind.OpenCode => ["permission.asked", "question.asked", "session.idle", "session.error"],
        AgentKind.CopilotCLI => ["permissionRequest", "errorOccurred", "sessionEnd"],
        AgentKind.KimiCode => ["Notification", "Stop", "StopFailure"],
        AgentKind.Qoder => ["Notification", "Stop"],
        AgentKind.QwenCode => ["Notification", "Stop"],
        AgentKind.IFlow => ["Notification", "Stop"],
        AgentKind.Augment => ["Notification", "Stop"],
        AgentKind.Windsurf => ["post_response"],
        AgentKind.Trae => ["Notification", "Stop"],
        AgentKind.FactoryDroid => ["Notification", "Stop"],
        AgentKind.Kiro => ["agentStop"],
        _ => []
    };

    private static readonly string[] LegacyClineEventNames = ["TaskStart", "UserPromptSubmit", "PreToolUse"];

    internal List<AgentKind> AutoInstallDetected(IEnumerable<string>? disabledAgents = null)
    {
        var disabled = (disabledAgents ?? [])
            .Select(s => (s ?? "").Trim().ToLowerInvariant())
            .Where(s => s.Length > 0)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        var installedNow = new List<AgentKind>();
        foreach (var kind in AgentKindExtensions.InstallableCases)
        {
            if (disabled.Contains(kind.CliIdentifier())) continue;
            try
            {
                var status = DetectStatus(kind);
                if (status is not (AgentInstallStatus.Available or AgentInstallStatus.NeedsUpdate)) continue;
                Install(kind);
                if (DetectStatus(kind) == AgentInstallStatus.Installed)
                    installedNow.Add(kind);
            }
            catch
            {
                // Keep best-effort startup auto-install resilient across independent agents.
            }
        }
        return installedNow;
    }

    internal AgentInstallStatus DetectStatus(AgentKind kind)
    {
        try { return ReadStatus(kind); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            return AgentInstallStatus.Unreadable;
        }
    }

    private AgentInstallStatus ReadStatus(AgentKind kind)
    {
        if (kind == AgentKind.Custom) return AgentInstallStatus.Available;
        var codexEnabled = kind == AgentKind.Codex ? CodexFeatures().Enabled : null;
        if (codexEnabled == false) return AgentInstallStatus.Disabled;
        if (kind == AgentKind.Cline) return DetectClineStatus();
        var primary = PrimaryConfigPath(kind);
        if (File.Exists(primary))
        {
            var text = File.ReadAllText(primary);
            if (text.Contains(Marker, StringComparison.Ordinal))
            {
                var expected = ExpectedEventNames(kind).ToHashSet(StringComparer.Ordinal);
                if (kind == AgentKind.Codex)
                {
                    if (codexEnabled != true || ReadJsonObject(primary)["hooks"] is not JsonObject map)
                        return AgentInstallStatus.NeedsUpdate;
                    var complete = expected.All(ev => map[ev] is JsonArray entries &&
                        entries.OfType<JsonObject>().Any(entry => entry["hooks"] is JsonArray leaves &&
                            leaves.OfType<JsonObject>().Any(leaf => leaf["type"]?.ToString() == "command" &&
                                leaf["command"]?.ToString() == CommandString(kind, ev))));
                    var hasStale = map.Any(kv => !expected.Contains(kv.Key) && ContainsTallyCommandInEntries(kv.Value));
                    return (complete && !hasStale) ? AgentInstallStatus.Installed : AgentInstallStatus.NeedsUpdate;
                }
                else if (kind == AgentKind.Antigravity)
                {
                    if (ReadJsonObject(primary)[Marker] is not JsonObject block)
                        return AgentInstallStatus.NeedsUpdate;
                    var blockKeys = block.Select(kv => kv.Key).ToHashSet(StringComparer.Ordinal);
                    if (!blockKeys.SetEquals(expected))
                        return AgentInstallStatus.NeedsUpdate;
                    if (block["PreToolUse"] is JsonArray preArr &&
                        preArr.OfType<JsonObject>().FirstOrDefault()?["matcher"]?.ToString() == "*")
                        return AgentInstallStatus.NeedsUpdate;
                }
                else if (kind == AgentKind.DeepSeekHarness)
                {
                    var dshProfiles = DshHookPluginProfilePatchPaths();
                    if (dshProfiles.Count > 0)
                    {
                        foreach (var patchPath in dshProfiles)
                        {
                            var patchText = File.Exists(patchPath) ? File.ReadAllText(patchPath) : "";
                            if (!patchText.Contains("@will2zhaoyc/dsh-hooks", StringComparison.Ordinal) ||
                                !patchText.Contains("--event Notification", StringComparison.Ordinal) ||
                                !patchText.Contains("--event Stop", StringComparison.Ordinal) ||
                                !patchText.Contains(_hookBinaryPath, StringComparison.Ordinal))
                            {
                                return AgentInstallStatus.NeedsUpdate;
                            }
                        }
                        if (File.Exists(DshCordisPatchPath))
                        {
                            var globalText = File.ReadAllText(DshCordisPatchPath);
                            if (globalText.Contains(LegacyDshBegin, StringComparison.Ordinal) ||
                                globalText.Contains("tally-agent-hooks", StringComparison.Ordinal))
                            {
                                return AgentInstallStatus.NeedsUpdate;
                            }
                        }
                    }
                    else
                    {
                        var patchText = File.Exists(DshCordisPatchPath) ? File.ReadAllText(DshCordisPatchPath) : "";
                        var yamlPath = primary.Replace("\\", "/");
                        if (!patchText.Contains("tally-agent-hooks", StringComparison.Ordinal) ||
                            (!patchText.Contains(primary, StringComparison.Ordinal) && !patchText.Contains(yamlPath, StringComparison.Ordinal)))
                        {
                            return AgentInstallStatus.NeedsUpdate;
                        }
                    }
                }
                var escapedPath = _hookBinaryPath.Replace("\\", "\\\\");
                if (!text.Contains(_hookBinaryPath, StringComparison.Ordinal) &&
                    !text.Contains(escapedPath, StringComparison.Ordinal))
                {
                    return AgentInstallStatus.NeedsUpdate;
                }
                foreach (var evName in expected)
                {
                    var markerToken = kind == AgentKind.OpenCode ? $"\"{evName}\"" : $"--event {evName}";
                    if (!text.Contains(markerToken, StringComparison.Ordinal))
                        return AgentInstallStatus.NeedsUpdate;
                }
                if (HasStaleTallyEvent(text, kind, expected))
                    return AgentInstallStatus.NeedsUpdate;
                return AgentInstallStatus.Installed;
            }
        }
        return Directory.Exists(ConfigDirectoryPath(kind)) || ExtraAgentDetected(kind) || HasCliExecutable(kind)
            ? AgentInstallStatus.Available
            : AgentInstallStatus.NotDetected;
    }

    private AgentInstallStatus DetectClineStatus()
    {
        var hooksDir = ConfigDirectoryPath(AgentKind.Cline);
        var tallyManaged = 0;
        var missing = 0;
        var needsUpdate = false;
        var escapedPath = _hookBinaryPath.Replace("\\", "\\\\");

        foreach (var evName in ExpectedEventNames(AgentKind.Cline))
        {
            var path = Path.Combine(hooksDir, evName + ".ps1");
            if (File.Exists(path))
            {
                var text = File.ReadAllText(path);
                if (text.Contains(Marker, StringComparison.Ordinal))
                {
                    tallyManaged++;
                    if (!text.Contains(_hookBinaryPath, StringComparison.Ordinal) &&
                        !text.Contains(escapedPath, StringComparison.Ordinal))
                    {
                        needsUpdate = true;
                    }
                }
            }
            else
            {
                missing++;
            }
        }

        foreach (var legacyEv in LegacyClineEventNames)
        {
            var legacyPath = Path.Combine(hooksDir, legacyEv + ".ps1");
            if (File.Exists(legacyPath) && File.ReadAllText(legacyPath).Contains(Marker, StringComparison.Ordinal))
            {
                tallyManaged++;
                needsUpdate = true;
            }
        }

        if (tallyManaged > 0)
            return (needsUpdate || missing > 0) ? AgentInstallStatus.NeedsUpdate : AgentInstallStatus.Installed;

        return Directory.Exists(hooksDir) || ExtraAgentDetected(AgentKind.Cline) || HasCliExecutable(AgentKind.Cline)
            ? AgentInstallStatus.Available
            : AgentInstallStatus.NotDetected;
    }

    private bool ExtraAgentDetected(AgentKind kind) => kind switch
    {
        AgentKind.Codex => File.Exists(Path.Combine(_homeDirectory, "AppData", "Local", "Microsoft", "WindowsApps", "codex.exe")) ||
                           File.Exists(Path.Combine(_homeDirectory, "AppData", "Local", "Programs", "Codex", "Codex.exe")),
        AgentKind.Antigravity => Directory.Exists(Path.Combine(_homeDirectory, ".gemini", "antigravity")),
        AgentKind.Cline => Directory.Exists(Path.Combine(_homeDirectory, "Documents", "Cline")) ||
                           Directory.Exists(Path.Combine(_homeDirectory, ".cline")),
        _ => false
    };

    internal void Install(AgentKind kind)
    {
        switch (kind)
        {
            case AgentKind.ClaudeCode:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.ClaudeCode), AgentKind.ClaudeCode,
                    [("PermissionRequest", ""), ("Notification", ""), ("Stop", ""), ("StopFailure", "")],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.Codex:
                if (CodexFeatures().Enabled == false) throw new InvalidOperationException(AgentInstallStatus.Disabled.Label());
                InstallMatcherHooksJson(PrimaryConfigPath(kind), kind,
                    ExpectedEventNames(kind).Select(ev => (ev, (string?)null)).ToArray(),
                    includeTimeout: false, useNamePrefix: false);
                InstallCodexFeatureFlag(CodexConfigTomlPath);
                break;
            case AgentKind.WorkBuddy:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.WorkBuddy), AgentKind.WorkBuddy,
                    [("PermissionRequest", null), ("Notification", null), ("Stop", null), ("StopFailure", null)],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.DeepSeekHarness:
            {
                var hooksPath = PrimaryConfigPath(AgentKind.DeepSeekHarness);
                InstallMatcherHooksJson(hooksPath, AgentKind.DeepSeekHarness,
                    [("Notification", "permission_prompt|question|error"), ("Stop", null)],
                    includeTimeout: false, useNamePrefix: false);
                var dshProfiles = DshHookPluginProfilePatchPaths();
                if (dshProfiles.Count > 0)
                {
                    foreach (var patchPath in dshProfiles)
                    {
                        InstallDeepSeekDshHooksPatch(patchPath);
                    }
                    RemoveManagedTomlBlock(DshCordisPatchPath);
                }
                else
                {
                    InstallDeepSeekCordisPatch(DshCordisPatchPath, hooksPath);
                }
                break;
            }
            case AgentKind.GeminiCLI:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.GeminiCLI), AgentKind.GeminiCLI,
                    [("Notification", "*"), ("AfterAgent", "*")],
                    includeTimeout: true, useNamePrefix: true);
                break;
            case AgentKind.Cursor:
                InstallCursorHooksJson(PrimaryConfigPath(AgentKind.Cursor));
                break;
            case AgentKind.Cline:
                InstallClineHookScripts(ConfigDirectoryPath(AgentKind.Cline));
                break;
            case AgentKind.OpenCode:
                WriteOpenCodePlugin(PrimaryConfigPath(AgentKind.OpenCode));
                break;
            case AgentKind.CopilotCLI:
                WriteCopilotHookFile(PrimaryConfigPath(AgentKind.CopilotCLI));
                break;
            case AgentKind.KimiCode:
                InstallTomlHooks(PrimaryConfigPath(AgentKind.KimiCode), AgentKind.KimiCode, ExpectedEventNames(AgentKind.KimiCode));
                break;
            case AgentKind.Qoder:
                InstallEventArrayHooksJson(PrimaryConfigPath(AgentKind.Qoder), AgentKind.Qoder, ExpectedEventNames(AgentKind.Qoder));
                break;
            case AgentKind.QwenCode:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.QwenCode), AgentKind.QwenCode,
                    [("Notification", null), ("Stop", null)],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.IFlow:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.IFlow), AgentKind.IFlow,
                    [("Notification", null), ("Stop", null)],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.Augment:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.Augment), AgentKind.Augment,
                    [("Notification", null), ("Stop", null)],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.Windsurf:
                InstallWindsurfHooksJson(PrimaryConfigPath(AgentKind.Windsurf));
                break;
            case AgentKind.Antigravity:
                InstallAntigravityHooksJson(PrimaryConfigPath(AgentKind.Antigravity));
                break;
            case AgentKind.Trae:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.Trae), AgentKind.Trae,
                    [("Notification", null), ("Stop", null)],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.FactoryDroid:
                InstallMatcherHooksJson(PrimaryConfigPath(AgentKind.FactoryDroid), AgentKind.FactoryDroid,
                    [("Notification", ""), ("Stop", "")],
                    includeTimeout: false, useNamePrefix: false);
                break;
            case AgentKind.Kiro:
                WriteKiroHookFile(PrimaryConfigPath(AgentKind.Kiro));
                break;
        }
    }

    internal void Uninstall(AgentKind kind)
    {
        switch (kind)
        {
            case AgentKind.ClaudeCode:
            case AgentKind.WorkBuddy:
            case AgentKind.GeminiCLI:
            case AgentKind.QwenCode:
            case AgentKind.IFlow:
            case AgentKind.Augment:
            case AgentKind.Trae:
            case AgentKind.FactoryDroid:
                RemoveTaggedMatcherEntriesJson(PrimaryConfigPath(kind));
                break;
            case AgentKind.Codex:
                RemoveTaggedMatcherEntriesJson(PrimaryConfigPath(AgentKind.Codex));
                RemoveManagedTomlBlock(CodexConfigTomlPath);
                break;
            case AgentKind.DeepSeekHarness:
                RemoveManagedTomlBlock(DshCordisPatchPath);
                foreach (var patchPath in AllDshProfilePatchPaths())
                {
                    RemoveManagedTomlBlock(patchPath);
                }
                var dshHooks = PrimaryConfigPath(AgentKind.DeepSeekHarness);
                if (File.Exists(dshHooks)) File.Delete(dshHooks);
                break;
            case AgentKind.Cline:
                RemoveClineHookScripts(ConfigDirectoryPath(AgentKind.Cline));
                break;
            case AgentKind.Antigravity:
                RemoveAntigravityHooksJson(PrimaryConfigPath(AgentKind.Antigravity));
                break;
            case AgentKind.Cursor:
            case AgentKind.Windsurf:
                RemoveTaggedMatcherEntriesJson(PrimaryConfigPath(kind));
                break;
            case AgentKind.OpenCode:
            case AgentKind.CopilotCLI:
            case AgentKind.Kiro:
                var dropIn = PrimaryConfigPath(kind);
                if (File.Exists(dropIn)) File.Delete(dropIn);
                break;
            case AgentKind.KimiCode:
                RemoveManagedTomlBlock(PrimaryConfigPath(AgentKind.KimiCode));
                break;
            case AgentKind.Qoder:
                RemoveEventArrayEntriesJson(PrimaryConfigPath(AgentKind.Qoder));
                break;
        }
    }

    private string CodexConfigTomlPath => Path.Combine(_homeDirectory, ".codex", "config.toml");
    private string DshCordisPatchPath => Path.Combine(_homeDirectory, ".dsh", "cordis.patch.yml");

    internal string ConfigDirectoryPath(AgentKind kind) => kind switch
    {
        AgentKind.ClaudeCode => Path.Combine(_homeDirectory, ".claude"),
        AgentKind.Codex => Path.Combine(_homeDirectory, ".codex"),
        AgentKind.WorkBuddy => Path.Combine(_homeDirectory, ".workbuddy"),
        AgentKind.DeepSeekHarness => Path.Combine(_homeDirectory, ".dsh"),
        AgentKind.Antigravity => Path.Combine(_homeDirectory, ".gemini", "config"),
        AgentKind.GeminiCLI => Path.Combine(_homeDirectory, ".gemini"),
        AgentKind.Cursor => Path.Combine(_homeDirectory, ".cursor"),
        AgentKind.Cline => Path.Combine(_homeDirectory, "Documents", "Cline", "Hooks"),
        AgentKind.OpenCode => Path.Combine(_homeDirectory, ".config", "opencode"),
        AgentKind.CopilotCLI => Path.Combine(_homeDirectory, ".copilot"),
        AgentKind.KimiCode => Path.Combine(_homeDirectory, ".kimi-code"),
        AgentKind.Qoder => Path.Combine(_homeDirectory, ".qoder"),
        AgentKind.QwenCode => Path.Combine(_homeDirectory, ".qwen"),
        AgentKind.IFlow => Path.Combine(_homeDirectory, ".iflow"),
        AgentKind.Augment => Path.Combine(_homeDirectory, ".augment"),
        AgentKind.Windsurf => Path.Combine(_homeDirectory, ".codeium", "windsurf"),
        AgentKind.Trae => Path.Combine(_homeDirectory, ".trae"),
        AgentKind.FactoryDroid => Path.Combine(_homeDirectory, ".factory"),
        AgentKind.Kiro => Path.Combine(_homeDirectory, ".kiro"),
        _ => _homeDirectory
    };

    internal string PrimaryConfigPath(AgentKind kind) => kind switch
    {
        AgentKind.ClaudeCode or AgentKind.WorkBuddy or AgentKind.GeminiCLI or AgentKind.QwenCode or AgentKind.IFlow or AgentKind.Augment or AgentKind.FactoryDroid => Path.Combine(ConfigDirectoryPath(kind), "settings.json"),
        AgentKind.Codex or AgentKind.Antigravity or AgentKind.Cursor or AgentKind.Qoder or AgentKind.Windsurf or AgentKind.Trae => Path.Combine(ConfigDirectoryPath(kind), "hooks.json"),
        AgentKind.DeepSeekHarness => Path.Combine(ConfigDirectoryPath(kind), "tally-hooks.json"),
        AgentKind.Cline => Path.Combine(ConfigDirectoryPath(kind), "TaskComplete.ps1"),
        AgentKind.OpenCode => Path.Combine(ConfigDirectoryPath(kind), "plugins", "tally-hook.js"),
        AgentKind.CopilotCLI => Path.Combine(ConfigDirectoryPath(kind), "hooks", "tally-hook.json"),
        AgentKind.Kiro => Path.Combine(ConfigDirectoryPath(kind), "hooks", "tally-hook.json"),
        AgentKind.KimiCode => Path.Combine(ConfigDirectoryPath(kind), "config.toml"),
        _ => _homeDirectory
    };

    private bool HasCliExecutable(AgentKind kind)
    {
        var name = kind switch
        {
            AgentKind.Antigravity => "agy",
            AgentKind.Augment => "auggie",
            _ => kind.CliIdentifier()
        };
        if (_executableLookup != null) return _executableLookup(name);
        var pathVar = Environment.GetEnvironmentVariable("PATH") ?? "";
        var dirs = pathVar.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Append(Path.Combine(_homeDirectory, ".local", "bin"))
            .Append(Path.Combine(_homeDirectory, "AppData", "Roaming", "npm"))
            .Where(Path.IsPathFullyQualified);
        foreach (var dir in dirs)
        {
            if (File.Exists(Path.Combine(dir, name + ".exe")) || File.Exists(Path.Combine(dir, name + ".cmd")) || File.Exists(Path.Combine(dir, name)))
                return true;
        }
        return false;
    }

    private string CommandString(AgentKind agent, string ev, bool? forceStdoutJson = null)
    {
        var useStdout = forceStdoutJson ?? agent.ExpectsStdoutJson();
        var stdout = useStdout ? " --json-stdout" : "";
        return $"\"{_hookBinaryPath}\" --agent {agent.CliIdentifier()} --event {ev}{stdout}";
    }

    private static JsonObject ReadJsonObject(string path)
    {
        if (!File.Exists(path)) return new JsonObject();
        var text = File.ReadAllText(path);
        if (string.IsNullOrWhiteSpace(text)) return new JsonObject();
        return JsonNode.Parse(text) as JsonObject
            ?? throw new InvalidOperationException($"配置文件不是有效的 JSON 对象：{Path.GetFileName(path)}");
    }

    private static void BackupAndEnsureDir(string path)
    {
        var dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        if (!File.Exists(path)) return;
        var bak = path + ".tally.bak";
        if (!File.Exists(bak)) File.Copy(path, bak);
    }

    private static void WriteJsonObject(string path, JsonObject obj)
    {
        BackupAndEnsureDir(path);
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, obj.ToJsonString(PrettyJsonOptions));
        File.Move(tmp, path, overwrite: true);
    }

    private static bool ContainsMarker(JsonNode? node)
    {
        if (node == null) return false;
        return node switch
        {
            JsonValue val => val.TryGetValue<string>(out var s) && s.Contains(Marker, StringComparison.Ordinal),
            JsonArray arr => arr.Any(ContainsMarker),
            JsonObject obj => obj.Any(kv => ContainsMarker(kv.Value)),
            _ => false
        };
    }

    private static bool IsTallyCommand(JsonObject leaf)
    {
        var command = leaf["command"]?.ToString()?.Replace('\\', '/');
        return command != null && System.Text.RegularExpressions.Regex.IsMatch(command,
            """^"[^"\r\n]*/tally-hook\.exe" --agent [a-z0-9-]+ --event [A-Za-z0-9_.-]+( --json-stdout)?$""");
    }

    private static bool ContainsTallyCommandInEntries(JsonNode? node)
    {
        if (node is not JsonArray arr) return false;
        foreach (var entry in arr.OfType<JsonObject>())
        {
            if (entry["hooks"] is JsonArray leaves)
            {
                if (leaves.OfType<JsonObject>().Any(IsTallyCommand)) return true;
            }
            else if (IsTallyCommand(entry))
            {
                return true;
            }
        }
        return false;
    }

    private static bool HasStaleTallyEvent(string text, AgentKind agent, HashSet<string> expected)
    {
        if (agent == AgentKind.OpenCode)
            return text.Contains("\"session.status\"", StringComparison.Ordinal);
        var pattern = "--agent " + System.Text.RegularExpressions.Regex.Escape(agent.CliIdentifier()) + " --event ([A-Za-z0-9_.-]+)";
        foreach (System.Text.RegularExpressions.Match match in System.Text.RegularExpressions.Regex.Matches(text, pattern))
        {
            var ev = match.Groups[1].Value;
            if (!expected.Contains(ev)) return true;
        }
        return false;
    }

    private void InstallMatcherHooksJson(string path, AgentKind agent, (string Name, string? Matcher)[] events, bool includeTimeout, bool useNamePrefix)
    {
        var root = ReadJsonObject(path);
        var hooksMap = (root["hooks"] ??= new JsonObject()).AsObject();
        var expectedSet = events.Select(e => e.Name).ToHashSet(StringComparer.Ordinal);
        var changed = false;

        foreach (var key in hooksMap.Select(kv => kv.Key).Where(k => !expectedSet.Contains(k)).ToArray())
        {
            if (hooksMap[key] is not JsonArray arr) continue;
            var keyModified = false;
            foreach (var entry in arr.OfType<JsonObject>().ToArray())
            {
                if (entry["hooks"] is JsonArray leaves)
                {
                    var before = leaves.Count;
                    foreach (var leaf in leaves.OfType<JsonObject>().Where(IsTallyCommand).ToArray()) leaves.Remove(leaf);
                    if (leaves.Count != before)
                    {
                        keyModified = true;
                        if (leaves.Count == 0) arr.Remove(entry);
                    }
                }
                else if (IsTallyCommand(entry))
                {
                    arr.Remove(entry);
                    keyModified = true;
                }
            }
            if (keyModified)
            {
                changed = true;
                if (arr.Count == 0) hooksMap.Remove(key);
            }
        }

        foreach (var (evName, matcher) in events)
        {
            var existing = (hooksMap[evName] ??= new JsonArray()).AsArray();
            // Keep Codex's wrapper and leaf indices stable when adding new events.
            var found = false;
            foreach (var entry in existing.OfType<JsonObject>())
            {
                if (entry["hooks"] is not JsonArray leaves) continue;
                foreach (var item in leaves.OfType<JsonObject>().Where(IsTallyCommand))
                {
                    found = true;
                    var command = CommandString(agent, evName);
                    if (item["command"]?.ToString() == command) continue;
                    item["command"] = command;
                    changed = true;
                }
            }
            if (found) continue;

            var leaf = new JsonObject
            {
                ["type"] = "command",
                ["command"] = CommandString(agent, evName)
            };
            if (useNamePrefix) leaf["name"] = $"{Marker}-{evName}";
            if (includeTimeout) leaf["timeout"] = 5000;

            var wrapper = new JsonObject();
            if (matcher != null) wrapper["matcher"] = matcher;
            wrapper["hooks"] = new JsonArray(leaf);

            existing.Add(wrapper);
            changed = true;
        }
        if (changed) WriteJsonObject(path, root);
    }

    private static void RemoveTaggedMatcherEntriesJson(string path)
    {
        if (!File.Exists(path)) return;
        var root = ReadJsonObject(path);
        if (root["hooks"] is not JsonObject hooksMap) return;
        foreach (var key in hooksMap.Select(kv => kv.Key).ToArray())
        {
            if (hooksMap[key] is not JsonArray arr) continue;
            foreach (var entry in arr.OfType<JsonObject>().ToArray())
            {
                if (entry["hooks"] is JsonArray leaves)
                {
                    var count = leaves.Count;
                    foreach (var leaf in leaves.OfType<JsonObject>().Where(IsTallyCommand).ToArray()) leaves.Remove(leaf);
                    if (count > 0 && leaves.Count == 0) arr.Remove(entry);
                }
                else if (IsTallyCommand(entry)) arr.Remove(entry);
            }
            if (arr.Count == 0) hooksMap.Remove(key);
        }
        if (hooksMap.Count == 0) root.Remove("hooks");
        WriteJsonObject(path, root);
    }

    private void InstallCursorHooksJson(string path)
    {
        var root = ReadJsonObject(path);
        root["version"] ??= 1;
        var hooksMap = root["hooks"] as JsonObject ?? new JsonObject();
        var expected = ExpectedEventNames(AgentKind.Cursor).ToHashSet(StringComparer.Ordinal);
        foreach (var key in hooksMap.Select(kv => kv.Key).Where(k => !expected.Contains(k)).ToArray())
        {
            if (hooksMap[key] is not JsonArray arr) continue;
            var keptLegacy = arr.Where(n => !ContainsMarker(n)).Select(n => n!.DeepClone()).ToArray();
            if (keptLegacy.Length == 0) hooksMap.Remove(key);
            else hooksMap[key] = new JsonArray(keptLegacy);
        }
        foreach (var evName in ExpectedEventNames(AgentKind.Cursor))
        {
            var existing = hooksMap[evName] as JsonArray ?? new JsonArray();
            var kept = new JsonArray(existing.Where(n => !ContainsMarker(n)).Select(n => n!.DeepClone()).ToArray());
            kept.Add(new JsonObject { ["command"] = CommandString(AgentKind.Cursor, evName) });
            hooksMap[evName] = kept;
        }
        root["hooks"] = hooksMap;
        WriteJsonObject(path, root);
    }

    private void InstallWindsurfHooksJson(string path)
    {
        var root = ReadJsonObject(path);
        var hooksMap = root["hooks"] as JsonObject ?? new JsonObject();
        var expected = ExpectedEventNames(AgentKind.Windsurf).ToHashSet(StringComparer.Ordinal);
        foreach (var key in hooksMap.Select(kv => kv.Key).Where(k => !expected.Contains(k)).ToArray())
        {
            if (hooksMap[key] is not JsonArray arr) continue;
            var keptLegacy = arr.Where(n => !ContainsMarker(n)).Select(n => n!.DeepClone()).ToArray();
            if (keptLegacy.Length == 0) hooksMap.Remove(key);
            else hooksMap[key] = new JsonArray(keptLegacy);
        }
        foreach (var evName in ExpectedEventNames(AgentKind.Windsurf))
        {
            var existing = hooksMap[evName] as JsonArray ?? new JsonArray();
            var kept = new JsonArray(existing.Where(n => !ContainsMarker(n)).Select(n => n!.DeepClone()).ToArray());
            kept.Add(new JsonObject
            {
                ["name"] = $"{Marker}-{evName}",
                ["command"] = CommandString(AgentKind.Windsurf, evName),
                ["enabled"] = true
            });
            hooksMap[evName] = kept;
        }
        root["hooks"] = hooksMap;
        WriteJsonObject(path, root);
    }

    private void InstallEventArrayHooksJson(string path, AgentKind agent, string[] events)
    {
        var root = ReadJsonObject(path);
        var existing = root["hooks"] as JsonArray ?? new JsonArray();
        var kept = new JsonArray(existing.Where(n => !ContainsMarker(n)).Select(n => n!.DeepClone()).ToArray());
        foreach (var evName in events)
        {
            kept.Add(new JsonObject
            {
                ["event"] = evName,
                ["type"] = "command",
                ["command"] = CommandString(agent, evName)
            });
        }
        root["hooks"] = kept;
        WriteJsonObject(path, root);
    }

    private static void RemoveEventArrayEntriesJson(string path)
    {
        if (!File.Exists(path)) return;
        var root = ReadJsonObject(path);
        if (root["hooks"] is not JsonArray arr) return;
        var kept = arr.Where(n => !ContainsMarker(n)).Select(n => n!.DeepClone()).ToArray();
        if (kept.Length == 0) root.Remove("hooks");
        else root["hooks"] = new JsonArray(kept);
        WriteJsonObject(path, root);
    }

    private void WriteOpenCodePlugin(string path)
    {
        var dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var escaped = _hookBinaryPath.Replace("\\", "\\\\").Replace("\"", "\\\"");
        var js =
            $"// Auto-managed by Tally (tally-hook). Safe to remove cleanly from Tally Settings.\n" +
            $"import {{ spawnSync }} from \"node:child_process\";\n\n" +
            $"const HOOK_BIN = \"{escaped}\";\n" +
            $"const TRACKED = new Set([\"permission.asked\", \"question.asked\", \"session.idle\", \"session.error\"]);\n\n" +
            $"export const TallyHookPlugin = async () => ({{\n" +
            $"  event: async ({{ event }}) => {{\n" +
            $"    if (!event || !TRACKED.has(event.type)) return;\n" +
            $"    try {{\n" +
            $"      spawnSync(HOOK_BIN, [\"--agent\", \"opencode\", \"--event\", event.type, \"--cwd\", process.cwd()], {{\n" +
            $"        input: JSON.stringify(event), timeout: 450, stdio: [\"pipe\", \"ignore\", \"ignore\"], windowsHide: true\n" +
            $"      }});\n" +
            $"    }} catch {{}}\n" +
            $"  }},\n" +
            $"}});\n";
        File.WriteAllText(path, js);
    }

    private void InstallAntigravityHooksJson(string path)
    {
        var root = ReadJsonObject(path);
        root[Marker] = new JsonObject
        {
            ["PreToolUse"] = new JsonArray(new JsonObject
            {
                ["matcher"] = "ask_question|request_user_input",
                ["hooks"] = new JsonArray(new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = CommandString(AgentKind.Antigravity, "PreToolUse", forceStdoutJson: false),
                    ["timeout"] = 5
                })
            }),
            ["Stop"] = new JsonArray(new JsonObject
            {
                ["type"] = "command",
                ["command"] = CommandString(AgentKind.Antigravity, "Stop", forceStdoutJson: true),
                ["timeout"] = 5
            })
        };
        WriteJsonObject(path, root);
    }

    private static void RemoveAntigravityHooksJson(string path)
    {
        if (!File.Exists(path)) return;
        var root = ReadJsonObject(path);
        if (!root.Remove(Marker)) return;
        WriteJsonObject(path, root);
    }

    private void WriteKiroHookFile(string path)
    {
        var list = new JsonArray();
        foreach (var ev in ExpectedEventNames(AgentKind.Kiro))
        {
            list.Add(new JsonObject
            {
                ["name"] = $"{Marker}-{ev}",
                ["enabled"] = true,
                ["when"] = new JsonObject { ["type"] = ev },
                ["then"] = new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = CommandString(AgentKind.Kiro, ev, forceStdoutJson: false)
                }
            });
        }
        WriteJsonObject(path, new JsonObject { ["version"] = "v1", ["hooks"] = list });
    }

    private void WriteCopilotHookFile(string path)
    {
        var list = new JsonArray();
        foreach (var ev in ExpectedEventNames(AgentKind.CopilotCLI))
        {
            list.Add(new JsonObject { ["event"] = ev, ["command"] = CommandString(AgentKind.CopilotCLI, ev) });
        }
        WriteJsonObject(path, new JsonObject { ["version"] = "1", ["hooks"] = list });
    }

    private void InstallClineHookScripts(string dir)
    {
        Directory.CreateDirectory(dir);
        foreach (var legacyEv in LegacyClineEventNames)
        {
            var legacyPath = Path.Combine(dir, legacyEv + ".ps1");
            if (File.Exists(legacyPath) && File.ReadAllText(legacyPath).Contains(Marker, StringComparison.Ordinal))
                File.Delete(legacyPath);
        }
        foreach (var ev in ExpectedEventNames(AgentKind.Cline))
        {
            var path = Path.Combine(dir, ev + ".ps1");
            if (File.Exists(path) && !File.ReadAllText(path).Contains(Marker, StringComparison.Ordinal))
                continue;

            var escapedBin = _hookBinaryPath.Replace("'", "''");
            var script = $$"""
                # Auto-managed by Tally ({{Marker}}). Safe to remove from Tally Settings.
                $inputJson = [Console]::In.ReadToEnd()
                try { $inputJson | & '{{escapedBin}}' --agent cline --event {{ev}} | Out-Null } catch {}
                [Console]::Out.Write('{"cancel":false}')
                """;
            File.WriteAllText(path, script);
        }
    }

    private static void RemoveClineHookScripts(string dir)
    {
        if (!Directory.Exists(dir)) return;
        foreach (var ev in ExpectedEventNames(AgentKind.Cline).Concat(LegacyClineEventNames))
        {
            var path = Path.Combine(dir, ev + ".ps1");
            if (File.Exists(path) && File.ReadAllText(path).Contains(Marker, StringComparison.Ordinal))
                File.Delete(path);
        }
    }

    private List<string> AllDshProfilePatchPaths()
    {
        var profilesRoot = Path.Combine(_homeDirectory, ".dsh", "profiles");
        if (!Directory.Exists(profilesRoot)) return [];
        var result = new List<string>();
        foreach (var dir in Directory.GetDirectories(profilesRoot))
        {
            result.Add(Path.Combine(dir, "cordis.patch.yml"));
        }
        return result;
    }

    private List<string> DshHookPluginProfilePatchPaths()
    {
        var profilesRoot = Path.Combine(_homeDirectory, ".dsh", "profiles");
        if (!Directory.Exists(profilesRoot)) return [];
        var result = new List<string>();
        foreach (var dir in Directory.GetDirectories(profilesRoot))
        {
            var pkgDir = Path.Combine(dir, "node_modules", "@will2zhaoyc", "dsh-hooks");
            var pkgJson = Path.Combine(dir, "package.json");
            var hasPlugin = Directory.Exists(pkgDir) ||
                (File.Exists(pkgJson) && File.ReadAllText(pkgJson).Contains("@will2zhaoyc/dsh-hooks", StringComparison.Ordinal));
            if (hasPlugin)
            {
                result.Add(Path.Combine(dir, "cordis.patch.yml"));
            }
        }
        return result;
    }

    private void InstallDeepSeekDshHooksPatch(string path)
    {
        var existing = File.Exists(path) ? File.ReadAllText(path) : "";
        BackupAndEnsureDir(path);
        var cleaned = StripManagedBlock(existing);
        var notifCmd = CommandString(AgentKind.DeepSeekHarness, "Notification").Replace("'", "''");
        var stopCmd = CommandString(AgentKind.DeepSeekHarness, "Stop").Replace("'", "''");
        var block = $"""
            {TomlBegin}
            - id: dsh-hooks
              name: '@will2zhaoyc/dsh-hooks'
              config:
                hooks:
                  Notification:
                    - matcher: 'permission_prompt|question|error'
                      hooks:
                        - type: command
                          command: '{notifCmd}'
                          async: true
                          timeout: 10
                  Stop:
                    - matcher: '*'
                      hooks:
                        - type: command
                          command: '{stopCmd}'
                          async: true
                          timeout: 10
            {TomlEnd}
            """;
        if (cleaned.Length > 0 && !cleaned.EndsWith('\n')) cleaned += "\n";
        cleaned += block + "\n";
        File.WriteAllText(path, cleaned);
    }

    private static void InstallDeepSeekCordisPatch(string path, string hooksFilePath)
    {
        var existing = File.Exists(path) ? File.ReadAllText(path) : "";
        BackupAndEnsureDir(path);
        var cleaned = StripManagedBlock(existing);
        var yamlPath = hooksFilePath.Replace("\\", "/").Replace("'", "''");
        var block = $"""
            {TomlBegin}
            - insert:
                - id: tally-agent-hooks
                  name: '@deepseek-ai/dsh-hooks-claude-code'
                  config:
                    configPath: '{yamlPath}'
            {TomlEnd}
            """;
        if (cleaned.Length > 0 && !cleaned.EndsWith('\n')) cleaned += "\n";
        cleaned += block + "\n";
        File.WriteAllText(path, cleaned);
    }

    private (bool? Enabled, int Section, List<string> Lines, string Newline) CodexFeatures()
    {
        var text = File.Exists(CodexConfigTomlPath) ? File.ReadAllText(CodexConfigTomlPath) : "";
        var newline = text.Contains("\r\n") ? "\r\n" : "\n";
        var lines = text.Split(newline).ToList();
        var section = -1;
        var table = "";
        bool? enabled = null;
        for (var i = 0; i < lines.Count; i++)
        {
            var token = lines[i].Split('#', 2)[0].Replace(" ", "").Replace("\t", "").Replace("\"", "").Replace("'", "");
            if (token.StartsWith('['))
            {
                table = token;
                if (table == "[features]") section = i;
                continue;
            }
            var pair = token.Split('=', 2);
            if (pair.Length != 2) continue;
            var key = table == "" ? pair[0] : table == "[features]" ? "features." + pair[0] : "";
            if (key is "features.hooks" or "features.codex_hooks")
            {
                if (pair[1] != "true") return (false, section, lines, newline);
                enabled = true;
            }
            else if (key == "features")
            {
                if (pair[1].Contains("hooks=false")) return (false, section, lines, newline);
                enabled = true;
            }
            else if (table == "" && key.StartsWith("features.", StringComparison.Ordinal))
                enabled = true;
        }
        return (enabled, section, lines, newline);
    }

    private void InstallCodexFeatureFlag(string path)
    {
        var (enabled, section, lines, newline) = CodexFeatures();
        if (enabled != null) return;
        if (section < 0) lines.Add("[features]");
        lines.InsertRange(section < 0 ? lines.Count : section + 1, [TomlBegin, "hooks = true", TomlEnd]);
        BackupAndEnsureDir(path);
        File.WriteAllText(path + ".tally.tmp", string.Join(newline, lines));
        File.Move(path + ".tally.tmp", path, overwrite: true);
    }

    private void InstallTomlHooks(string path, AgentKind agent, string[] events)
    {
        var existing = File.Exists(path) ? File.ReadAllText(path) : "";
        BackupAndEnsureDir(path);
        var cleaned = StripManagedBlock(existing);
        var blocks = string.Join("\n\n", events.Select(ev =>
        {
            var cmd = CommandString(agent, ev).Replace("\\", "\\\\").Replace("\"", "\\\"");
            return $"[[hooks]]\nevent = \"{ev}\"\ncommand = \"{cmd}\"\ntimeout = 3000";
        }));
        if (cleaned.Length > 0 && !cleaned.EndsWith('\n')) cleaned += "\n";
        cleaned += $"\n{TomlBegin}\n{blocks}\n{TomlEnd}\n";
        File.WriteAllText(path, cleaned);
    }

    private static void RemoveManagedTomlBlock(string path)
    {
        if (!File.Exists(path)) return;
        var existing = File.ReadAllText(path);
        var stripped = StripManagedBlock(existing);
        if (stripped != existing) File.WriteAllText(path, stripped);
    }

    private static string StripManagedBlock(string content)
    {
        var kept = new List<string>();
        var skipping = false;
        foreach (var line in content.Split(["\r\n", "\n"], StringSplitOptions.None))
        {
            var t = line.Trim();
            if (t == TomlBegin || t == LegacyDshBegin) { skipping = true; continue; }
            if (t == TomlEnd || t == LegacyDshEnd) { skipping = false; continue; }
            if (!skipping) kept.Add(line);
        }
        return string.Join("\n", kept);
    }
}
