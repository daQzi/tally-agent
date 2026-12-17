using System.IO;
using System.Text.Json;
using System.Windows;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

public sealed partial class RemoteHostController
{
    // Serialize studio changes on the dispatcher. Watch callbacks can hold the
    // engine lock, so never synchronously wait for the dispatcher from a callback.
    private long _studioGeneration = -1;
    private StudioSession _studio = new();
    private StudioLibrary _library = new([], []);
    private readonly Dictionary<string, StudioRecipe> _choices = [];
    private readonly List<StudioTurn> _turns = [];
    private readonly List<StudioFlow> _flows = [];
    private CancellationTokenSource? _asking;
    private string _result = "", _lastStudio = "";
    private bool _trustPrompt;
    private System.Windows.Threading.DispatcherTimer? _studioTimer;
    private static readonly string TrustPath = Path.Combine(BotArtifact.Root, "trusted-phones.json");
    private static readonly BotTemplate[] Templates = BotTemplate.Catalog.Where(t => t.Compatible && t.Screen && !t.Audio && t.Mode == "local" &&
        t.Id is "coding" or "build" or "messages" or "page" or "approval" or "render").ToArray();
    private static readonly Dictionary<string, string> Skills = new() { ["review"] = "报错分析", ["summary"] = "要点和待办" };
    private readonly HashSet<string> _trusted = ReadStudio<HashSet<string>>(TrustPath) ?? [];
    private string LibraryPath => Path.Combine(BotArtifact.Root, "mobile-" + _studio.Identity + ".json");
    private static T? ReadStudio<T>(string path) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllText(path)); } catch { return null; }
    }
    private bool StudioActive(long generation) => generation == Interlocked.Read(ref _shareSession) && _acceptingClients && !_paused &&
        IsClientConnected && _settings.Current.AllowRemoteControl && !SafeIsSecureDesktopActive();

    private void ResetStudio(long generation)
    {
        _studioTimer?.Stop(); _studioTimer = null;
        _studioGeneration = generation; _studio = new(); _library = new([], []);
        _asking?.Cancel(); _asking = null; _flows.Clear(); _choices.Clear(); _turns.Clear(); _result = _lastStudio = "";
    }
    internal void RevokePhones()
    {
        BotArtifact.Write(TrustPath, Array.Empty<string>());
        _trusted.Clear(); ResetStudio(-1); QueueStudio();
    }
    private void QueueStudio(string? json = null, bool force = false)
    {
        var generation = Interlocked.Read(ref _shareSession);
        System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
        {
            if (generation != Interlocked.Read(ref _shareSession)) return;
            if (!StudioActive(generation))
            {
                if (_studioGeneration >= 0) ResetStudio(-1);
                if (IsClientConnected) SendExt("workspace_studio_state", new { });
                return;
            }
            if (generation != _studioGeneration)
            {
                ResetStudio(generation);
                _studioTimer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
                _studioTimer.Tick += (_, _) => QueueStudio();
                _studioTimer.Start();
            }
            try
            {
                var fresh = _studio.Identity == "";
                var cmd = json == null ? null : _studio.Verify(json);
                if (fresh && _trusted.Contains(_studio.Identity)) _library = ReadStudio<StudioLibrary>(LibraryPath) ?? new([], []);
                if (cmd?.Op == "request" && !_trusted.Contains(_studio.Identity) && !_trustPrompt)
                {
                    var session = _studio;
                    _trustPrompt = true;
                    try
                    {
                        var yes = System.Windows.MessageBox.Show($"允许并记住这台手机？请核对设备码 {session.Identity[..12]}。\n\n这台手机可使用电脑模型、管理 Bot 和笔记。共享范围内切换应用无需再确认，窗口联动仍需逐次批准。", "Tally · 手机工作台授权",
                            MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes;
                        if (yes && session == _studio && StudioActive(generation))
                        {
                            BotArtifact.Write(TrustPath, _trusted.Append(session.Identity).ToArray()); _trusted.Add(session.Identity);
                            _library = ReadStudio<StudioLibrary>(LibraryPath) ?? new([], []);
                        }
                    }
                    finally { _trustPrompt = false; }
                }
                if (_trusted.Contains(_studio.Identity))
                {
                    if (_flows.RemoveAll(f => !_watchEngine.RefreshFlow(f)) > 0) _result = "expired";
                    if (cmd != null && cmd.Op is not ("hello" or "request")) ExecuteStudio(cmd);
                }
            }
            catch (Exception) { _result = "failed"; }
            if (StudioActive(generation)) PublishStudio(json != null || force);
        });
    }

    private void PublishStudio(bool force)
    {
        bool trusted = _trusted.Contains(_studio.Identity);
        StudioWindow[] windows = trusted ? _watchEngine.StudioWindows(_choices) : [];
        _turns.RemoveAll(t => t.Pin != "" && !windows.Any(w => w.Id == t.Pin && w.Run == t.Run));
        var state = new
        {
            nonce = _studio.Nonce, serial = _studio.Serial, fingerprint = _studio.Identity.Length == 0 ? "" : _studio.Identity[..12],
            customModel = trusted, status = trusted ? "trusted" : _studio.Identity == "" ? "hello" : "untrusted", result = _result, busy = _asking != null,
            windows, models = trusted ? _watchEngine.StudioModels() : [], skills = trusted ? Skills : new(),
            recipes = trusted ? _library.Recipes : [], notes = trusted ? _library.Notes : [], turns = trusted ? _turns : [],
            presets = trusted ? Templates.Select(t => new StudioRecipe(t.Id, t.Name, t.Id, t.Purpose)).ToArray() : [],
            plans = trusted ? _flows.Select(f => f.Plan).ToArray() : []
        };
        var payload = JsonSerializer.Serialize(state, StudioSession.Web);
        if (!force && _lastStudio == payload) return;
        _lastStudio = payload; _bridge?.SendDingPinExt("workspace_studio_state", payload);
    }

    private void ExecuteStudio(StudioCommand cmd)
    {
        _result = "failed";
        var id = cmd.Id;
        var name = cmd.Name.Trim(); var text = cmd.Text.Trim();
        bool validModel = _watchEngine.StudioModels().Contains(cmd.Model) || (cmd.Model.Length is > 0 and <= 120 && !cmd.Model.Contains("..") &&
            System.Text.RegularExpressions.Regex.IsMatch(cmd.Model, @"^[a-zA-Z0-9][a-zA-Z0-9_./:@-]*$"));
        if (cmd.Skill != "" && !Skills.ContainsKey(cmd.Skill)) return;
        var library = new StudioLibrary([.._library.Recipes], [.._library.Notes]);
        if (cmd.Op is "ask" or "watch" or "start" && !_watchEngine.MatchesStudioWindow(cmd)) return;
        switch (cmd.Op)
        {
            case "attach":
                if (!uint.TryParse(cmd.Window, out var wid) || string.IsNullOrEmpty(cmd.Bundle)) return;
                uint pid = 0;
                if (cmd.Pid != "" && !uint.TryParse(cmd.Pid, out pid)) return;
                var candidate = WatchEngine.EnumerateCandidateWindows(Array.Empty<ulong>()).FirstOrDefault(c =>
                    unchecked((uint)c.WindowId) == wid && c.BundleId.Equals(cmd.Bundle, StringComparison.OrdinalIgnoreCase));
                if (candidate == null || !HostAppLibraryCatalog.MatchesWindow(wid, pid, cmd.Bundle)) return;
                _watchEngine.PinWindow(candidate.WindowId, candidate.AppName, candidate.Title, candidate.BundleId, initialMode: PinDisplayMode.Clothesline);
                _result = ""; PushPinsSnapshot(); return;
            case "watch" when cmd.Bundle != "" && text.Length is > 0 and <= 600:
                if (_watchEngine.WatchStudioWindow(cmd) is { } turn)
                {
                    if (cmd.Run == "")
                        for (var i = 0; i < _turns.Count; i++)
                            if (_turns[i].Pin == turn.Pin && _turns[i].Run == "") _turns[i] = _turns[i] with { Run = turn.Run };
                    _turns.Add(turn); if (_turns.Count > 12) _turns.RemoveAt(0);
                    _result = "started";
                }
                return;
            case "saveBot" when name.Length is > 0 and <= 48 && text.Length <= 180 && (validModel || cmd.Model == "") && Templates.Any(t => t.Id == cmd.Preset):
                if (id == "" ? library.Recipes.Count >= 32 : library.Recipes.RemoveAll(b => b.Id == id) == 0) return;
                library.Recipes.Insert(0, new(id == "" ? Guid.NewGuid().ToString() : id, name, cmd.Preset, text, cmd.Model, cmd.Skill)); break;
            case "saveNote" when name.Length <= 80 && text.Length is > 0 and <= 3000:
                if (id == "" ? library.Notes.Count >= 32 : library.Notes.RemoveAll(n => n.Id == id) == 0) return;
                library.Notes.Insert(0, new(id == "" ? Guid.NewGuid().ToString() : id, name == "" ? text[..Math.Min(text.Length, 24)] : name, text)); break;
            case "deleteNote": library.Notes.RemoveAll(n => n.Id == id); break;
            case "deleteBot": library.Recipes.RemoveAll(b => b.Id == id); break;
            case "start":
                var recipe = library.Recipes.FirstOrDefault(b => b.Id == id);
                var template = Templates.FirstOrDefault(t => t.Id == (recipe?.Preset ?? id));
                if (template == null) return;
                recipe ??= new(template.Id, template.Name, template.Id, "");
                if (_watchEngine.StartStudioBot(cmd.Pin, recipe, template) is { } run) { _choices[run] = recipe; _result = "started"; }
                return;
            case "ask" when validModel && _asking == null && text.Length is > 0 and <= 2000:
                _result = ""; _ = AskStudio(cmd, _studio, _studioGeneration); return;
            case "plan" when text.Length is > 0 and <= 80 && cmd.Action is "raise" or "refresh" && cmd.Pin != cmd.Target && _flows.Count < 8:
                if (cmd.Run == "" || !_watchEngine.StudioWindows(_choices).Any(w => w.Id == cmd.Pin && w.Run == cmd.Run && w.Active) ||
                    _watchEngine.StudioBinding(cmd.Pin) is not { } source || _watchEngine.StudioBinding(cmd.Target) is not { } target) return;
                _flows.Add(new(new(Guid.NewGuid().ToString(), cmd.Pin, cmd.Target, text, cmd.Action), source, target, DateTime.UtcNow));
                _result = "armed"; return;
            case "cancel": _flows.RemoveAll(f => f.Plan.Id == id); _result = "cancelled"; return;
            case "approve" or "reject" when !string.IsNullOrEmpty(id):
                var flow = _flows.FirstOrDefault(f => f.Plan.Approval == id);
                if (flow == null) return;
                _flows.Remove(flow);
                if (cmd.Op == "reject") { _result = "cancelled"; return; }
                var plan = flow.Plan;
                var pin = _watchEngine.CompanionSessions().FirstOrDefault(p => p.Id == plan.Target);
                if (pin == null) return;
                var handle = pin.WindowHandle; var title = pin.Title;
                if (HostAppLibraryCatalog.StudioAction(handle, title, plan.Action, () => StudioActive(_studioGeneration) &&
                    flow.Consume(id, _watchEngine.StudioBinding(plan.Source), _watchEngine.StudioBinding(plan.Target), DateTime.UtcNow))) _result = "executed";
                return;
            default: return;
        }
        BotArtifact.Write(LibraryPath, library); _library = library; _result = "saved";
    }
    private async Task AskStudio(StudioCommand cmd, StudioSession session, long generation)
    {
        using var cts = new CancellationTokenSource(); _asking = cts;
        try
        {
            var history = string.Join("\n", _turns.Where(t => t.Pin == cmd.Pin && t.Run == cmd.Run).TakeLast(4).Select(t => t.Question + "\n" + t.Answer));
            var skill = cmd.Skill switch { "review" => "分析错误，列出证据与排查步骤。", "summary" => "归纳要点，区分结论、待办和负责人。", _ => "" };
            var binding = _watchEngine.StudioBinding(cmd.Pin);
            var answer = await _watchEngine.StudioReply(cmd, history, skill, cts.Token);
            if (session != _studio || !StudioActive(generation)) return;
            if (binding == null || binding != _watchEngine.StudioBinding(cmd.Pin)) { _result = "failed"; return; }
            _turns.Add(new(cmd.Pin, cmd.Run, cmd.Text, answer[..Math.Min(4000, answer.Length)]));
            if (_turns.Count > 12) _turns.RemoveAt(0);
        }
        catch { if (session == _studio) _result = "failed"; }
        finally { if (session == _studio) { _asking = null; QueueStudio(); } }
    }
}
