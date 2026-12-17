using System.Text.Json;
using System.Text.RegularExpressions;

namespace DingPin.Windows.Models;

internal sealed record WatchIntentSpec(
    string RawFocus,
    string[] ExtractedKeywords,
    bool WantsSemanticAI,
    bool AlertOnInitialState,
    bool VisualChangeTriggersAI)
{
    private static readonly string[] PresetLocalFocuses =
    [
        "只在失败时提醒",
        "只在需要确认时提醒",
        "只在完成时提醒",
        "只在失败或等我确认时提醒",
        "新动态、失败或等我确认时提醒",
        "只看失败",
        "只等确认",
        "只看完成",
        "全部动态"
    ];

    private static readonly HashSet<string> StopPhrases = new(StringComparer.OrdinalIgnoreCase)
    {
        "提醒我", "叫我", "通知我", "告诉我", "报错", "失败", "完成", "确认", "消息",
        "页面", "变化", "提醒", "通知", "时候", "如果", "或者", "的时候", "就提醒", "问题"
    };

    private static readonly string[] DeltaOnlyMarkers = ["新增", "新出现", "接下来", "以后", "之后再", "下次"];

    private static readonly string[] VisualCueWords =
    [
        "颜色", "变绿", "变红", "进度条", "图标", "红点", "蓝点", "弹窗", "画面",
        "图表", "曲线", "按钮", "显示", "闪烁", "加载完", "转圈", "绿色", "红色", "消失", "出现"
    ];

    private static readonly Regex[] ExtractionPatterns =
    [
        new(@"[「“""『']([^「」“”""『』'\r\n]{1,40})[」”""』']", RegexOptions.Compiled),
        new(@"(?:出现|提到|包含|看到|收到)\s*[「“""']?([^\s，,。；;！？?!」”""']{1,24}?)(?=(?:的时候|时|后)?(?:就|再)?(?:提醒|叫我|通知|告诉我)|[，,。；;！？?!」”""'\s]|$)", RegexOptions.Compiled),
        new(@"有\s*([^\s，,。；;！？?!]{1,18}?)\s*(?:就|时|后)\s*(?:提醒|叫我|通知|告诉我)", RegexOptions.Compiled),
        new(@"[@＠]([A-Za-z0-9_\-\u4e00-\u9fa5]{1,24})", RegexOptions.Compiled)
    ];

    internal static WatchIntentSpec Compile(string focus, string templateId = "", string templatePurpose = "")
    {
        var trimmed = (focus ?? "").Trim();
        if (trimmed.Length == 0)
        {
            return new WatchIntentSpec(
                "",
                [],
                false,
                templateId is "coding" or "build" or "data" or "approval",
                false);
        }

        var keywords = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        void AddKeyword(string raw)
        {
            var kw = raw.Trim().Trim(' ', '\t', '，', ',', '。', '：', ':', '「', '」', '“', '”', '"', '\'');
            if (kw.Length is < 1 or > 40) return;
            if (kw is "我" or "@我") return;
            if (StopPhrases.Contains(kw)) return;
            if (seen.Add(kw)) keywords.Add(kw);
        }

        foreach (var regex in ExtractionPatterns)
        {
            foreach (Match m in regex.Matches(trimmed))
            {
                if (m.Groups.Count > 1 && m.Groups[1].Success) AddKeyword(m.Groups[1].Value);
            }
        }

        var isPresetFilter = PresetLocalFocuses.Contains(trimmed, StringComparer.Ordinal) ||
                             trimmed.StartsWith("关键词：", StringComparison.Ordinal) ||
                             trimmed.StartsWith("关键词:", StringComparison.Ordinal) ||
                             trimmed.Equals(templatePurpose.Trim(), StringComparison.Ordinal);

        var wantsSemanticAI = !isPresetFilter;
        var deltaOnly = DeltaOnlyMarkers.Any(trimmed.Contains);
        var alertOnInitial = !deltaOnly || templateId is "coding" or "build" or "data" or "approval";
        var visualTrigger = wantsSemanticAI || VisualCueWords.Any(trimmed.Contains);

        return new WatchIntentSpec(trimmed, [.. keywords], wantsSemanticAI, alertOnInitial, visualTrigger);
    }
}

internal sealed record BotAIDecision(
    bool ShouldAlert,
    double Confidence,
    string Category,
    string Headline,
    string Evidence,
    string Reason)
{
    internal string DisplayMessage
    {
        get
        {
            var head = Headline.Trim();
            var detail = !string.IsNullOrWhiteSpace(Evidence) ? Evidence.Trim() : Reason.Trim();
            if (detail.Length == 0 || detail.Equals(head, StringComparison.OrdinalIgnoreCase) || head.Contains(detail, StringComparison.OrdinalIgnoreCase))
                return head[..Math.Min(180, head.Length)];
            var combined = $"{head} · {detail}";
            return combined[..Math.Min(200, combined.Length)];
        }
    }

    internal static BotAIDecision? Parse(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var text = StripMarkdownFences(raw.Trim());
        if (text.Length == 0) return null;

        var start = text.IndexOf('{');
        var end = text.LastIndexOf('}');
        if (start >= 0 && end > start)
        {
            var json = text[start..(end + 1)];
            try
            {
                using var doc = JsonDocument.Parse(json);
                var root = doc.RootElement;
                if (root.ValueKind == JsonValueKind.Object)
                {
                    var shouldAlert = GetBool(root, "shouldAlert") ?? false;
                    var confidence = GetDouble(root, "confidence") ?? 1.0;
                    var category = GetString(root, "category") ?? "custom";
                    var headline = (GetString(root, "headline") ?? GetString(root, "summary") ?? "").Trim();
                    var evidence = (GetString(root, "evidence") ?? "").Trim();
                    var reason = (GetString(root, "reason") ?? "").Trim();
                    if (headline.Length == 0 && reason.Length > 0) headline = reason[..Math.Min(60, reason.Length)];
                    var active = shouldAlert && confidence >= 0.55 && headline.Length > 0;
                    return new BotAIDecision(active, confidence, category, headline, evidence, reason);
                }
            }
            catch (JsonException) { }
        }

        // Plain-text fallback: tolerate "SILENT.", "`SILENT`", "SILENT (无变化)"
        var compact = Regex.Replace(text, @"[\s`'""\.。!！,，:：\-—\(\)（）]+", "").ToUpperInvariant();
        if (compact.StartsWith("SILENT", StringComparison.Ordinal) ||
            compact is "无变化" or "无需提醒" or "暂无需提醒" or "无需打扰" or "NONE")
        {
            return new BotAIDecision(false, 1.0, "none", "", "", "");
        }

        return new BotAIDecision(true, 0.8, "custom", text[..Math.Min(160, text.Length)], "", "");
    }

    private static string StripMarkdownFences(string text)
    {
        if (!text.StartsWith("```", StringComparison.Ordinal)) return text;
        var newline = text.IndexOf('\n');
        if (newline >= 0) text = text[(newline + 1)..];
        var closing = text.LastIndexOf("```", StringComparison.Ordinal);
        if (closing >= 0) text = text[..closing];
        return text.Trim();
    }

    private static bool? GetBool(JsonElement root, string name) =>
        root.TryGetProperty(name, out var prop) && prop.ValueKind is JsonValueKind.True or JsonValueKind.False
            ? prop.GetBoolean()
            : null;

    private static double? GetDouble(JsonElement root, string name) =>
        root.TryGetProperty(name, out var prop) && prop.ValueKind == JsonValueKind.Number && prop.TryGetDouble(out var v)
            ? v
            : null;

    private static string? GetString(JsonElement root, string name) =>
        root.TryGetProperty(name, out var prop) && prop.ValueKind == JsonValueKind.String
            ? prop.GetString()
            : null;
}

internal static class BotObservationContext
{
    internal static string Build(string previousText, string currentText, IReadOnlyList<string>? recentDeltas = null, int maxBudget = 3200)
    {
        var added = ExtractAddedLines(previousText, currentText);
        var parts = new List<string>();
        var deltaItems = new List<string>();
        if (recentDeltas != null)
        {
            foreach (var d in recentDeltas)
                if (!string.IsNullOrWhiteSpace(d) && !deltaItems.Contains(d, StringComparer.Ordinal))
                    deltaItems.Add(d.Trim());
        }
        if (!string.IsNullOrWhiteSpace(added) && !deltaItems.Contains(added, StringComparer.Ordinal))
            deltaItems.Add(added);

        if (deltaItems.Count > 0)
        {
            var joined = string.Join("\n---\n", deltaItems);
            if (joined.Length > 1100) joined = joined[^1100..];
            parts.Add("[刚刚变化]\n" + joined);
        }

        var trimmed = (currentText ?? "").Trim();
        if (trimmed.Length <= 2000)
        {
            if (trimmed.Length > 0) parts.Add("[当前窗口全文]\n" + trimmed);
        }
        else
        {
            var head = trimmed[..Math.Min(400, trimmed.Length)];
            var tailBudget = Math.Max(1200, maxBudget - head.Length - 1100);
            var tail = trimmed[^Math.Min(tailBudget, trimmed.Length)..];
            parts.Add($"[窗口顶部上下文]\n{head}\n...\n[窗口底部最新内容]\n{tail}");
        }

        var combined = string.Join("\n\n", parts);
        return combined.Length <= maxBudget ? combined : combined[^maxBudget..];
    }

    internal static string ExtractAddedLines(string previousText, string currentText)
    {
        if (string.IsNullOrWhiteSpace(currentText)) return "";
        if (string.IsNullOrWhiteSpace(previousText))
        {
            var trimmed = currentText.Trim();
            return trimmed.Length <= 1000 ? trimmed : trimmed[^1000..];
        }

        var prevLines = previousText
            .Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
            .Select(l => l.Trim())
            .Where(l => l.Length > 0)
            .ToHashSet(StringComparer.Ordinal);

        var added = currentText
            .Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
            .Select(l => l.Trim())
            .Where(l => l.Length > 0 && !prevLines.Contains(l))
            .ToArray();

        if (added.Length == 0) return "";
        var joined = string.Join("\n", added);
        return joined.Length <= 1000 ? joined : joined[^1000..];
    }

    internal static string TailWindowText(string text, int maxLength = 2400)
    {
        if (string.IsNullOrEmpty(text) || text.Length <= maxLength) return text;
        var head = text[..Math.Min(400, text.Length)];
        var tailLen = Math.Max(400, maxLength - head.Length - 5);
        return head + "\n...\n" + text[^Math.Min(tailLen, text.Length)..];
    }
}

internal static class BrowserTitleMatcher
{
    private static readonly Regex LeadingBadge = new(
        @"^(?:\(\s*\d+\+?\s*\)|\[\s*\d+\+?\s*\]|[（【]\s*\d+\+?\s*[）】]|[•●·*🔴🔔])\s*",
        RegexOptions.Compiled);

    internal static string Normalize(string? title)
    {
        if (string.IsNullOrWhiteSpace(title)) return "";
        var current = title.Trim();
        for (var i = 0; i < 4; i++)
        {
            var next = LeadingBadge.Replace(current, "").TrimStart();
            if (next == current) break;
            current = next;
        }
        return Regex.Replace(current, @"\s+", " ").Trim();
    }

    internal static bool Matches(string? expected, string? live)
    {
        var normExpected = Normalize(expected);
        var normLive = Normalize(live);
        if (normExpected.Length == 0 || normLive.Length == 0)
            return string.Equals((expected ?? "").Trim(), (live ?? "").Trim(), StringComparison.Ordinal);
        return string.Equals(normExpected, normLive, StringComparison.Ordinal);
    }
}
