using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal sealed record AgentTranscriptExtract(
    string? FirstUserPrompt = null,
    string? LatestUserPrompt = null,
    string? LatestAssistantReply = null)
{
    internal static readonly AgentTranscriptExtract Empty = new();
}

/// <summary>
/// Bounded, read-only reader for local coding-agent JSONL transcripts (Antigravity, Claude Code, Codex, etc.).
/// </summary>
internal static class AgentTranscriptReader
{
    private const int HeadReadLimit = 65_536;
    private const int TailReadLimit = 524_288;

    private static readonly Regex UserRequestPattern = new(
        @"<USER_REQUEST>\s*([\s\S]*?)\s*</USER_REQUEST>",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex AdditionalMetadataPattern = new(
        @"<ADDITIONAL_METADATA>[\s\S]*?</ADDITIONAL_METADATA>",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex UserSettingsChangePattern = new(
        @"<USER_SETTINGS_CHANGE>[\s\S]*?</USER_SETTINGS_CHANGE>",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    internal static AgentTranscriptExtract Extract(
        string transcriptPath,
        AgentKind agent,
        bool includeLatestReply,
        string? allowedRoot = null)
    {
        var trimmed = (transcriptPath ?? "").Trim();
        if (trimmed.Length == 0) return AgentTranscriptExtract.Empty;

        var root = allowedRoot ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var resolved = ResolveSafeJsonlPath(trimmed, root);
        if (resolved == null) return AgentTranscriptExtract.Empty;

        var target = PreferredTranscriptPath(resolved, root);
        try
        {
            using var stream = new FileStream(target, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var fileSize = stream.Length;
            if (fileSize <= 0) return AgentTranscriptExtract.Empty;

            var firstUserPrompt = ReadFirstUserPrompt(stream, fileSize, agent);
            if (!includeLatestReply)
                return new AgentTranscriptExtract(FirstUserPrompt: firstUserPrompt);

            var (latestUserPrompt, latestAssistantReply) = ReadTailTurn(stream, fileSize, agent);
            return new AgentTranscriptExtract(
                FirstUserPrompt: firstUserPrompt ?? latestUserPrompt,
                LatestUserPrompt: latestUserPrompt,
                LatestAssistantReply: latestAssistantReply);
        }
        catch
        {
            return AgentTranscriptExtract.Empty;
        }
    }

    private static string? ResolveSafeJsonlPath(string path, string? allowedRoot)
    {
        if (!path.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)) return null;
        try
        {
            var full = Path.GetFullPath(path);
            if (!full.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)) return null;
            if (!string.IsNullOrWhiteSpace(allowedRoot))
            {
                var normRoot = Path.GetFullPath(allowedRoot).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                var prefix = normRoot + Path.DirectorySeparatorChar;
                if (!full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return null;
            }
            if (!File.Exists(full)) return null;
            var attrs = File.GetAttributes(full);
            if (attrs.HasFlag(FileAttributes.Directory)) return null;
            if (attrs.HasFlag(FileAttributes.ReparsePoint))
            {
                var linkTarget = File.ResolveLinkTarget(full, returnFinalTarget: true)?.FullName;
                if (string.IsNullOrEmpty(linkTarget)) return null;
                if (!linkTarget.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)) return null;
                if (!string.IsNullOrWhiteSpace(allowedRoot))
                {
                    var normRoot = Path.GetFullPath(allowedRoot).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                    var prefix = normRoot + Path.DirectorySeparatorChar;
                    if (!Path.GetFullPath(linkTarget).StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return null;
                }
                return Path.GetFullPath(linkTarget);
            }
            return full;
        }
        catch
        {
            return null;
        }
    }

    private static string PreferredTranscriptPath(string resolvedPath, string? allowedRoot)
    {
        if (!string.Equals(Path.GetFileName(resolvedPath), "transcript.jsonl", StringComparison.OrdinalIgnoreCase))
            return resolvedPath;
        var dir = Path.GetDirectoryName(resolvedPath);
        if (string.IsNullOrEmpty(dir)) return resolvedPath;
        var sibling = Path.Combine(dir, "transcript_full.jsonl");
        return ResolveSafeJsonlPath(sibling, allowedRoot) ?? resolvedPath;
    }

    private static string? ReadFirstUserPrompt(FileStream stream, long fileSize, AgentKind agent)
    {
        stream.Seek(0, SeekOrigin.Begin);
        var toRead = (int)Math.Min(HeadReadLimit, fileSize);
        var buf = new byte[toRead];
        var read = ReadFully(stream, buf);
        if (read <= 0) return null;

        var lines = SplitUtf8Lines(buf.AsSpan(0, read));
        if (fileSize > HeadReadLimit && lines.Count > 0 && buf[read - 1] != (byte)'\n')
            lines.RemoveAt(lines.Count - 1);

        foreach (var line in lines)
        {
            var prompt = TryExtractUserPrompt(line, agent);
            if (!string.IsNullOrEmpty(prompt)) return prompt;
        }
        return null;
    }

    private static (string? LatestUserPrompt, string? LatestAssistantReply) ReadTailTurn(
        FileStream stream, long fileSize, AgentKind agent)
    {
        var startOffset = fileSize > TailReadLimit ? fileSize - TailReadLimit : 0;
        stream.Seek(startOffset, SeekOrigin.Begin);
        var toRead = (int)Math.Min(TailReadLimit, fileSize - startOffset);
        var buf = new byte[toRead];
        var read = ReadFully(stream, buf);
        if (read <= 0) return (null, null);

        var lines = SplitUtf8Lines(buf.AsSpan(0, read));
        if (startOffset > 0 && lines.Count > 0 && buf[0] != (byte)'\n')
            lines.RemoveAt(0);

        string? latestUserPrompt = null;
        string? latestAssistantReply = null;
        var sawUserInput = false;

        for (var i = lines.Count - 1; i >= 0; i--)
        {
            var line = lines[i];
            using var doc = TryParseObject(line);
            if (doc == null) continue;
            var root = doc.RootElement;

            var userPrompt = ExtractUserPrompt(root, agent);
            if (userPrompt != null)
            {
                sawUserInput = true;
                if (latestUserPrompt == null && userPrompt.Length > 0)
                    latestUserPrompt = userPrompt;
                break;
            }

            if (!sawUserInput && latestAssistantReply == null)
            {
                var reply = ExtractAssistantReply(root, agent);
                if (!string.IsNullOrEmpty(reply))
                    latestAssistantReply = reply;
            }
        }
        return (latestUserPrompt, latestAssistantReply);
    }

    private static int ReadFully(FileStream stream, byte[] buffer)
    {
        var total = 0;
        while (total < buffer.Length)
        {
            var n = stream.Read(buffer, total, buffer.Length - total);
            if (n <= 0) break;
            total += n;
        }
        return total;
    }

    private static List<string> SplitUtf8Lines(ReadOnlySpan<byte> data)
    {
        var lines = new List<string>();
        var start = 0;
        for (var i = 0; i < data.Length; i++)
        {
            if (data[i] == (byte)'\n')
            {
                if (i > start)
                    lines.Add(Encoding.UTF8.GetString(data.Slice(start, i - start)));
                start = i + 1;
            }
        }
        if (start < data.Length)
            lines.Add(Encoding.UTF8.GetString(data.Slice(start)));
        return lines;
    }

    private static JsonDocument? TryParseObject(string line)
    {
        if (string.IsNullOrWhiteSpace(line)) return null;
        try
        {
            var doc = JsonDocument.Parse(line);
            if (doc.RootElement.ValueKind == JsonValueKind.Object) return doc;
            doc.Dispose();
            return null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static string? TryExtractUserPrompt(string line, AgentKind agent)
    {
        using var doc = TryParseObject(line);
        if (doc == null) return null;
        return ExtractUserPrompt(doc.RootElement, agent);
    }

    private static string? ExtractUserPrompt(JsonElement obj, AgentKind agent)
    {
        var upperType = GetString(obj, "type").ToUpperInvariant();
        if (agent == AgentKind.Antigravity || upperType == "USER_INPUT")
        {
            if (upperType != "USER_INPUT") return null;
            var raw = obj.TryGetProperty("content", out var c) ? ExtractContentText(c) : "";
            var cleaned = CleanAntigravityUserRequest(raw);
            return cleaned.Length > 0 ? cleaned : null;
        }

        var lowerType = upperType.ToLowerInvariant();
        var role = GetString(obj, "role").ToLowerInvariant();
        var hasMessage = obj.TryGetProperty("message", out var msgObj) && msgObj.ValueKind == JsonValueKind.Object;
        var msgRole = hasMessage ? GetString(msgObj, "role").ToLowerInvariant() : "";
        if (lowerType != "user" && role != "user" && msgRole != "user") return null;

        JsonElement contentEl = default;
        var found = (hasMessage && msgObj.TryGetProperty("content", out contentEl))
            || obj.TryGetProperty("content", out contentEl)
            || obj.TryGetProperty("text", out contentEl);
        if (!found) return null;
        var text = CleanAntigravityUserRequest(ExtractContentText(contentEl));
        return text.Length > 0 ? text : null;
    }

    private static string? ExtractAssistantReply(JsonElement obj, AgentKind agent)
    {
        var upperType = GetString(obj, "type").ToUpperInvariant();
        if (agent == AgentKind.Antigravity || upperType == "PLANNER_RESPONSE")
        {
            if (upperType != "PLANNER_RESPONSE") return null;
            var raw = obj.TryGetProperty("content", out var c) ? ExtractContentText(c).Trim() : "";
            return raw.Length > 0 ? raw : null;
        }

        var lowerType = upperType.ToLowerInvariant();
        var role = GetString(obj, "role").ToLowerInvariant();
        var hasMessage = obj.TryGetProperty("message", out var msgObj) && msgObj.ValueKind == JsonValueKind.Object;
        var msgRole = hasMessage ? GetString(msgObj, "role").ToLowerInvariant() : "";
        if (lowerType != "assistant" && role != "assistant" && msgRole != "assistant") return null;

        JsonElement contentEl = default;
        var found = (hasMessage && msgObj.TryGetProperty("content", out contentEl))
            || obj.TryGetProperty("content", out contentEl)
            || obj.TryGetProperty("text", out contentEl);
        if (!found) return null;
        var text = ExtractContentText(contentEl).Trim();
        return text.Length > 0 ? text : null;
    }

    private static string ExtractContentText(JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.String) return value.GetString() ?? "";
        if (value.ValueKind == JsonValueKind.Array)
        {
            var parts = new List<string>();
            foreach (var item in value.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                var bt = GetString(item, "type").ToLowerInvariant();
                if (bt is "" or "text" or "output_text" or "input_text")
                {
                    var text = GetString(item, "text").Trim();
                    if (text.Length > 0) parts.Add(text);
                }
            }
            return string.Join("\n", parts);
        }
        return "";
    }

    private static string GetString(JsonElement obj, string key) =>
        obj.TryGetProperty(key, out var p) && p.ValueKind == JsonValueKind.String ? (p.GetString() ?? "") : "";

    private static string CleanAntigravityUserRequest(string input)
    {
        var trimmed = (input ?? "").Trim();
        if (trimmed.Length == 0) return "";

        var match = UserRequestPattern.Match(trimmed);
        if (match.Success && match.Groups.Count > 1)
        {
            var inner = match.Groups[1].Value.Trim();
            if (inner.Length > 0) return inner;
        }

        var cleaned = AdditionalMetadataPattern.Replace(trimmed, "");
        cleaned = UserSettingsChangePattern.Replace(cleaned, "");
        return cleaned.Trim();
    }
}
