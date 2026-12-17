using System.Globalization;
using System.Text.RegularExpressions;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal sealed class BotSignals
{
    private bool _started;
    internal bool Reading, Mark, Outside, Stalled;
    internal (DateTime At, string Text, string Frame)? Pending;
    internal DateTime Changed = DateTime.UtcNow;
    internal ulong? Signature;
    internal byte[]? Saved;
    internal string Text = "";
    private HashSet<string> Matches = [];
    private readonly Queue<HashSet<string>> _recent = new();
    internal Dictionary<string, bool> Rows = [];

    internal byte[]? PreviousGrid;
    internal readonly List<string> BufferedDeltas = [];

    private static readonly Regex[] StatusPrefixRegexes = [
        new Regex(@"^\d{1,2}:\d{2}(?::\d{2})?\s+", RegexOptions.Compiled),
        new Regex(@"^\[[^\]\r\n]{1,24}\]\s*", RegexOptions.Compiled),
        new Regex(@"^(?:status|state|result|状态|结果)\s*[:：]\s*", RegexOptions.Compiled | RegexOptions.IgnoreCase),
        new Regex(@"^\d+\s+(?=tests?\s+(?:passed|failed))", RegexOptions.Compiled | RegexOptions.IgnoreCase)
    ];

    private static readonly Regex TimeTokenRegex = new(@"\b\d{1,2}:\d{2}(?::\d{2})?\b", RegexOptions.Compiled);

    private static bool IsStatus(string line, string term)
    {
        var trimChars = "✓✔✗✘❌✅⚠️•*●▶▸→▪▫ ".ToCharArray();
        var label = line.Trim().Trim(trimChars);
        for (var i = 0; i < 3; i++)
        {
            var before = label;
            foreach (var regex in StatusPrefixRegexes)
            {
                var m = regex.Match(label);
                if (m.Success && m.Index == 0)
                    label = label[m.Length..].TrimStart(trimChars);
            }
            if (label == before) break;
        }
        if (!label.StartsWith(term, StringComparison.OrdinalIgnoreCase)) return false;
        var tail = label[term.Length..].Trim();
        return tail is "" or "。" or "." or "!" or "！" || term.EndsWith(':') ||
            "·：:(（—".Contains(tail[0]) || tail.StartsWith("- ");
    }

    internal IEnumerable<string> Check(BotProfile p, string text, Dictionary<string,bool> rows, IReadOnlyList<string>? intentKeywords = null)
    {
        var hits = new List<string>();
        if (p.Template.Id == "page" && string.IsNullOrWhiteSpace(text)) return hits;
        var first = !_started;
        _started = true;
        if (p.Template.Supports("sessionRows"))
        {
            foreach (var (key, unread) in rows)
                if (unread && Rows.TryGetValue(key, out var prior) && !prior) hits.Add("会话有新动态 · " + key);
            Rows = rows;
        }
        var lines = text.Split('\n');
        bool Has(string line, string term) => line.Contains(term, StringComparison.OrdinalIgnoreCase);
        if (p.Template.Id == "page")
        {
            // Deduplicate by condition even when prices and timers change on the same line.
            var terms = p.Keywords.Length == 0 ? p.Template.Terms : p.Keywords;
            var matched = terms.Where(term => lines.Any(line =>
            {
                var index = line.IndexOf(term, StringComparison.OrdinalIgnoreCase);
                if (index < 0) return false;
                if (!p.Template.Terms.Contains(term)) return true;
                var before = line[..index].TrimEnd();
                var after = line[(index + term.Length)..].TrimStart();
                return !new[] { "不", "没", "未", "无", "非", "尚未", "取消", "等待" }.Any(before.EndsWith) &&
                    !new[] { "提醒", "通知", "吗", "？", "?", "后通知", "时提醒", "倒计时" }.Any(after.StartsWith);
            })).ToHashSet();
            var added = matched.Except(Matches).Order(StringComparer.Ordinal).ToArray();
            if (_recent.Count == 8) _recent.Dequeue();
            _recent.Enqueue(matched);
            Matches = _recent.SelectMany(frame => frame).ToHashSet();
            if (!first && added.Length > 0) hits.Add(string.Join("、",added));
        }
        else if (p.Template.Supports("threshold") && p.Threshold is double limit)
        {
            var matching = lines.Where(l => Has(l, p.Keyword)).ToArray();
            var cleaned = string.Join("\n", matching.Select(l => TimeTokenRegex.Replace(l, " ")));
            var values = Regex.Matches(cleaned, @"[-+]?\d+(?:\.\d+)?");
            double? parsed = null;
            if (values.Count == 1 && double.TryParse(values[0].Value, CultureInfo.InvariantCulture, out var single))
            {
                parsed = single;
            }
            else if (p.Keyword.Length > 0 && matching.Length == 1)
            {
                var idx = matching[0].IndexOf(p.Keyword, StringComparison.OrdinalIgnoreCase);
                if (idx >= 0)
                {
                    var tail = TimeTokenRegex.Replace(matching[0][(idx + p.Keyword.Length)..], " ");
                    var tailMatch = Regex.Match(tail, @"[-+]?\d+(?:\.\d+)?");
                    if (tailMatch.Success && double.TryParse(tailMatch.Value, CultureInfo.InvariantCulture, out var firstAfter))
                        parsed = firstAfter;
                }
            }
            if (parsed is double number)
            {
                var outside = p.Below ? number < limit : number > limit;
                if (outside != Outside) hits.Add((outside ? "指标越界 · " : "指标恢复 · ") + number);
                Outside = outside;
            }
        }
        else if (p.Template.Supports("regionChange") && p.Keywords.Length == 0 && (intentKeywords == null || intentKeywords.Count == 0))
        {
            if (!first) hits.Add("关注区域出现变化");
        }
        else
        {
            var effectiveKeywords = p.Keywords.Length > 0 ? p.Keywords : (intentKeywords?.ToArray() ?? []);
            var terms = p.Template.Id == "messages" ? p.Template.Terms.Concat(effectiveKeywords) : effectiveKeywords.Length > 0 ? effectiveKeywords : p.Template.Terms;
            var statusOnly = p.Template.Supports("sessionRows") && effectiveKeywords.Length == 0;
            var matched = lines.Where(l => terms.Any(t => statusOnly ? IsStatus(l,t) : Has(l,t))).Select(l => l[..Math.Min(140,l.Length)]).ToHashSet();
            var newText = p.Template.Supports("newText") || effectiveKeywords.Length > 0;
            if (!first || !newText) hits.AddRange(matched.Except(Matches).Order().Take(3));
            if (newText)
            {
                if (_recent.Count == (statusOnly ? 2 : 8)) _recent.Dequeue();
                _recent.Enqueue(matched);
                Matches = _recent.SelectMany(page => page).ToHashSet();
            }
            else Matches = matched;
        }
        return hits;
    }

    private static readonly string[][] BotConditions = [
        ["失败", "错误", "报错", "异常", "fail", "error", "fatal"],
        ["确认", "审批", "授权", "approve", "approval", "allow once", "allow always", "[y/n]"],
        ["完成", "成功", "通过", "passed", "succeed", "success", "100%", "complete", "finished", "ready for review"]
    ];

    internal static bool Allows(string focus, string text)
    {
        static bool Matches(string line, string[] words) => words.Any(w => line.Contains(w, StringComparison.OrdinalIgnoreCase));
        if (!Matches(focus, ["只", "仅", "only"])) return true;
        var conditions = BotConditions.Where(words => Matches(focus, words)).ToArray();
        return conditions.Length == 0 || !text.StartsWith("会话有新动态 · ") && conditions.Any(words => Matches(text,words));
    }

    internal static bool IsNewQuestion(string text, string previous, TimeSpan elapsed) =>
        (text.Trim() != previous.Trim() || elapsed >= TimeSpan.FromSeconds(12)) &&
        new[] { "？", "?", "怎么", "为什么", "如何", "能否", "哪些", "谈谈", "讲一下", "介绍一下", "什么是", "吗", "呢" }.Any(text.Contains);
}
