using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DingPin.Windows.Models;

internal sealed record BotTemplate(string Id, string Name, int Group, string Mode, bool Screen, bool Audio,
    string Apps, string Purpose, string Output, string[] Terms, string[]? Capabilities = null)
{
    internal bool IsPersistent => Group != 2;
    internal bool Supports(string feature) => Capabilities?.Contains(feature) == true;
    internal bool Compatible => Capabilities?.All(c => c is "sessionRows" or "newText" or "threshold" or "regionChange" or "stalled" or "spokenName" or "notes") != false;
    internal static readonly BotTemplate[] Catalog = Load();
    private static BotTemplate[] Load()
    {
        using var stream = typeof(BotTemplate).Assembly.GetManifestResourceStream("Tally.BotTemplates");
        return JsonSerializer.Deserialize<BotTemplate[]>(stream!, new JsonSerializerOptions(JsonSerializerDefaults.Web))!;
    }
    public override string ToString() => Name;
}

internal sealed record BotProfile(string TemplateId, string Name, string Purpose, string Mode, bool Screen, bool Audio)
{
    public string Id { get; init; } = Guid.NewGuid().ToString();
    public string DefaultFocus { get; init; } = "";
    public string Model { get; init; } = "";
    public string Keyword { get; init; } = "";
    public string Skill { get; init; } = "";
    public string[] Apps { get; init; } = [];
    public string[] Documents { get; init; } = [];
    public bool Pictures { get; init; }
    public bool Mic { get; init; }
    public bool Notify { get; init; } = true;
    public bool Share { get; init; }
    public double? Threshold { get; init; }
    public bool Below { get; init; }
    public BotArea Area { get; init; } = new(0, 0, 1, 1);
    internal BotTemplate Template => BotTemplate.Catalog.Single(t => t.Id == TemplateId);
    internal bool IsPersistent => Template.IsPersistent;
    internal static BotProfile? PhoneQuickStart(string bundle, string keyword = "")
    {
        var preset = BotShortcut.Recommend(bundle);
        var terms = keyword.Trim();
        var custom = terms.Length > 0 || preset is not ("coding" or "build" or "messages" or "page");
        var t = BotTemplate.Catalog.FirstOrDefault(t => t.Id == (custom ? "page" : preset));
        if (bundle.Length == 0 || terms.Length > 180 || t == null || t.Mode != "local" || !t.Screen || t.Audio) return null;
        var p = new BotProfile(t.Id, custom ? "关键词提醒" : t.Name, t.Purpose, t.Mode, true, false)
        {
            Apps = [bundle], Share = true,
            Keyword = custom && terms.Length == 0 ? "连接失败,已断开,异常,错误,超时,Failed,Disconnected,Error" : terms
        };
        return p.Ready && (!custom || p.Keywords.Length > 0) ? p : null;
    }
    internal string PhoneSummary
    {
        get
        {
            var terms = Keywords.Length > 0 ? Keywords : Template.Terms;
            return Name + " · " + string.Join("、", terms.Take(4)) + (terms.Length > 4 ? "…" : "");
        }
    }
    internal bool Local => Mode == "local";
    internal bool Notes => Pictures || Template.Supports("notes");
    internal string[] Keywords => Keyword.Split([',', '，', '\n'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
    internal BotProfile ReusableCopy() => this with
    {
        Id = Guid.NewGuid().ToString(), Share = false, Mic = false, Apps = [], Documents = [], Skill = "", Area = new(0,0,1,1)
    };
    internal bool Ready => BotTemplate.Catalog.Any(t => t.Id == TemplateId && t.Compatible) && Name.Trim().Length > 0 && (Screen || Audio) &&
        (!Template.Supports("threshold") || Screen && Threshold is double t && double.IsFinite(t)) &&
        (!Template.Supports("spokenName") || Audio && Keywords.Length > 0);
    public override string ToString() => Name;
}

internal record BotArea(double Left, double Top, double Width, double Height);
internal record ObservationEvent(DateTime At, string Source, string Text, string? Image = null)
{
    public string Id { get; init; } = Guid.NewGuid().ToString();
    public string? PinId { get; init; }
    public string? Role { get; init; }
    public string? Title { get; init; }
    public string? Markdown { get; init; }
    public string? Severity { get; init; }
    public bool? Handled { get; set; }
    internal string BodyMarkdown => !string.IsNullOrWhiteSpace(Markdown) ? Markdown : Text;
    internal string PlainSummary => DingPin.Windows.Services.AgentHookNormalizer.StripMarkdownForPreview(Text, 220);
    internal string Line => $"{At:HH:mm:ss} · {Source}　{PlainSummary}";
}

internal sealed class BotArtifact
{
    internal static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DingPin", "Bots");
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Title { get; init; } = "";
    public string App { get; init; } = "";
    public string? BundleId { get; set; }
    public bool Archived { get; set; }
    public BotProfile? Recipe { get; set; }
    public string Focus { get; set; } = "";
    public string Project { get; set; } = "";
    public DateTime Started { get; init; } = DateTime.Now;
    public List<ObservationEvent> Events { get; init; } = [];
    public string Notes { get; set; } = "";
    internal bool IsPersistent => Recipe?.IsPersistent == true && !string.Equals(App, "Tally", StringComparison.OrdinalIgnoreCase);
    internal string? EffectiveBundleId => !string.IsNullOrWhiteSpace(BundleId)
        ? BundleId.Trim()
        : Recipe?.Apps.FirstOrDefault(a => !string.IsNullOrWhiteSpace(a))?.Trim();
    internal DateTime LatestActivityAt() => Events.Count > 0 ? new[] { Started, Events.Max(e => e.At) }.Max() : Started;
    internal static string NormalizedFocus(string? raw, string templatePurpose)
    {
        var trimmed = (raw ?? "").Trim();
        var purpose = templatePurpose.Trim();
        return trimmed.Length == 0 || string.Equals(trimmed, purpose, StringComparison.Ordinal) ? "" : trimmed;
    }
    internal bool CanReuseForWatch(string bundleId, string appName, string templateId, string focus, string project, string templatePurpose)
    {
        if (!IsPersistent || Archived || Recipe == null || !string.Equals(Recipe.TemplateId, templateId, StringComparison.Ordinal))
            return false;
        var existingBundle = EffectiveBundleId;
        if (!string.IsNullOrEmpty(existingBundle))
        {
            if (!string.Equals(existingBundle, bundleId.Trim(), StringComparison.OrdinalIgnoreCase))
                return false;
        }
        else
        {
            var existingApp = App.Trim();
            var incomingApp = appName.Trim();
            var codexAlias = string.Equals(bundleId.Trim(), "codex.exe", StringComparison.OrdinalIgnoreCase) ? "Codex" : incomingApp;
            if (existingApp.Length == 0 ||
                (!string.Equals(existingApp, incomingApp, StringComparison.OrdinalIgnoreCase) &&
                 !string.Equals(existingApp, codexAlias, StringComparison.OrdinalIgnoreCase)))
                return false;
        }
        if (!string.Equals(Project.Trim(), project.Trim(), StringComparison.Ordinal))
            return false;
        return string.Equals(NormalizedFocus(Focus, templatePurpose), NormalizedFocus(focus, templatePurpose), StringComparison.Ordinal);
    }
    internal void TrimPersistentHistoryIfNeeded(int limit = 300)
    {
        if (!IsPersistent || !string.IsNullOrWhiteSpace(Notes) || Events.Count <= limit) return;
        var overflow = Events.Count - limit;
        var kept = new List<ObservationEvent>(limit);
        foreach (var ev in Events)
        {
            if (overflow > 0 && ev.Handled != false)
            {
                overflow--;
                continue;
            }
            kept.Add(ev);
        }
        Events.Clear();
        Events.AddRange(kept);
    }
    internal string Folder => Path.Combine(Root, Id.ToString());
    internal string Markdown => $"# {Title}\n\n{App} · {Started:g}\n\n{Notes}\n\n## 时间线\n\n" +
        string.Join("\n\n", Events.Select((item,i) => (item, i)).OrderBy(pair => pair.item.At).Select(pair => $"> [#{pair.i + 1}] " + pair.item.Line.Replace("\n", "\n> ").Replace("[", "\\[").Replace("<", "&lt;") +
            (pair.item.Image == null ? "" : $"\n\n![关键画面]({pair.item.Image})")));
    internal ObservationEvent? NoteSource(string line)
    {
        var text = line.TrimEnd();
        var start = text.LastIndexOf("[#",StringComparison.Ordinal);
        return start >= 0 && text.EndsWith(']') && int.TryParse(text[(start+2)..^1],out var number) &&
            number > 0 && number <= Events.Count ? Events[number-1] : null;
    }
    internal string Excerpt => string.Join("\n\n", new[] { Notes[..Math.Min(4500, Notes.Length)] }
        .Concat(Events.TakeLast(8).Select(e => e.Line[..Math.Min(275, e.Line.Length)]))).Trim();
    internal static void Write<T>(string path, T value)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path + ".tmp", JsonSerializer.Serialize(value));
        File.Move(path + ".tmp", path, true);
    }
    internal void Export(string path)
    {
        var destination = Path.Combine(path, "Tally-" + Id);
        if (Directory.Exists(destination)) throw new IOException("该目录已有同名笔记");
        Directory.CreateDirectory(destination);
        foreach (var e in Events)
            if (e.Image is { } file && Path.GetFileName(file) == file && file.EndsWith(".jpg"))
                File.Copy(Path.Combine(Folder, file), Path.Combine(destination, file));
        File.WriteAllText(Path.Combine(destination, "Tally.md"), Markdown);
    }
}

public sealed record BotLiveDto(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("status")] string Status,
    [property: JsonPropertyName("focus")] string Focus,
    [property: JsonPropertyName("result")] string Result,
    [property: JsonPropertyName("paused")] bool Paused,
    [property: JsonPropertyName("canAsk")] bool CanAsk,
    [property: JsonPropertyName("canResume")] bool CanResume,
    [property: JsonPropertyName("profiles")] Dictionary<string,string> Profiles,
    [property: JsonPropertyName("pending")] WatchTimelineDto[] Pending,
    [property: JsonPropertyName("quickStart")] string? QuickStart = null,
    [property: JsonPropertyName("canUnshare")] bool CanUnshare = false,
    [property: JsonPropertyName("notes")] string? Notes = null,
    [property: JsonPropertyName("recentEvents")] WatchTimelineDto[]? RecentEvents = null);
