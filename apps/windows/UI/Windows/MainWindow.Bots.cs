using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Controls;
using Microsoft.Win32;

namespace DingPin.Windows.UI.Windows;

public partial class MainWindow
{
    private BotProfile? _botDraft, _preset;
    private PinSession? _target;

    private void FillComposer(BotProfile profile)
    {
        NewBotConversation(this,new()); _preset = profile; MentionBot.Content = "@" + profile.Name;
        BotGoal.Text = profile.DefaultFocus.Length > 0 ? profile.DefaultFocus : profile.Purpose;
        BotGoal.CaretIndex = BotGoal.Text.Length;
    }

    internal void OpenReminders()
    {
        NavigateToBots(); BotAttention.Visibility = Visibility.Visible;
    }
    private readonly HashSet<PinSession> _draftSources = [];
    private WatchEngine.BotAlert? _lastHandled;

    public void NavigateToBots(string? pinId = null)
    {
        SwitchSection("bots");
        BotWorkspace.ScrollToTop();
        if (pinId == null || _activePins.FirstOrDefault(p => p.Id == pinId) is not { } pin) return;
        _target = pin;
        if (_watchEngine.BotControl(pin).Id is { } id)
        {
            SelectConversation(id);
            if (_watchEngine.BotAlerts().Any(a => a.Item.PinId == pinId)) BotAttention.Visibility = Visibility.Visible;
        }
        else if (pin.IsWatching || pin.IsListening) OpenReminders();
        else EditBot(_preset ?? NewProfile(RecommendedFor(pin)));
    }

    private static BotTemplate RecommendedFor(PinSession pin) => BotTemplate.Catalog.FirstOrDefault(t =>
        t.Apps.Split('、').Any(a => pin.AppName.Contains(a,StringComparison.OrdinalIgnoreCase))) ?? BotTemplate.Catalog.Single(t => t.Id == "region");
    private readonly HashSet<string> _botApps = [];
    private readonly HashSet<string> _botTargets = [];
    private string[] _botDocuments = [];
    private BotArea _botArea = new(0,0,1,1);
    private Point? _botDrag;
    private string _windowKey = "", _recordKey = "", _alertKey = "";
    private BotProfile[]? _savedProfiles;
    private sealed class TaskCardUi
    {
        internal required Border Card { get; init; }
        internal required TextBlock State { get; init; }
        internal required StackPanel TimelineHost { get; init; }
        internal required Button Pause { get; init; }
        internal required Button Finish { get; init; }
        internal required Button ArchiveNew { get; init; }
        internal required Button AcceptTitle { get; init; }
        internal required WrapPanel Tools { get; init; }
        internal required TextBox Input { get; init; }
        internal string TimelineKey { get; set; } = "";
    }

    private readonly Dictionary<string, TaskCardUi> _taskCards = [];
    private readonly Dictionary<string, HashSet<string>> _expandedCardEvents = [];
    private readonly HashSet<string> _showAllCardHistory = [];
    private bool _botModeManual, _syncingBotMode, _forceNewBotSession;
    private Guid? _resumingRecordId;

    private Button BotButton(string label, Action? action)
    {
        var button = new Button { Content = label, Style = (Style)FindResource("FluidGhostButtonStyle"), Margin = new Thickness(0,4,6,4) };
        if (action != null) button.Click += (_,_) =>
        {
            try { action?.Invoke(); }
            catch (Exception e) { BotProblem(e.Message); }
        };
        return button;
    }
    private void BotProblem(string text) => MessageBox.Show(this, text, "Tally", MessageBoxButton.OK, MessageBoxImage.Information);
    private static TextBlock BotText(string text, int size = 14) => new() { Text = text, FontSize = size,
        TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,5,0,5) };
    private static BotProfile NewProfile(BotTemplate t) => new(t.Id, t.Name, t.Purpose, t.Mode, t.Screen, t.Audio) { Pictures = t.Group == 2 && t.Screen };

    private void InitializeBots()
    {
        InitializeShortcuts();
        Closed += (_,_) => { _asking?.Cancel(); _cue?.Close(); _runningApps?.Close(); };
        BotMode.SelectionChanged += (_, _) => { if (!_syncingBotMode) _botModeManual = true; };
        BotGoal.TextChanged += (_, _) =>
        {
            if (_botDraft == null || _botModeManual || _syncingBotMode || BotMode.SelectedIndex != 0 || !_watchEngine.HasConfiguredAiModel) return;
            var intent = WatchIntentSpec.Compile(BotGoal.Text.Trim(), _botDraft.TemplateId, _botDraft.Template.Purpose);
            if (!intent.WantsSemanticAI) return;
            _syncingBotMode = true;
            BotMode.SelectedIndex = 1;
            BotConsent.IsChecked = true;
            _syncingBotMode = false;
        };
        BotSavedNew.Click += (_,_) => EditBot(NewProfile(BotTemplate.Catalog.Single(t => t.Id == "region")) with { Name = "" });
        foreach (var id in new[] { "coding", "meeting", "interview", "messages" })
        {
            var template = BotTemplate.Catalog.Single(t => t.Id == id);
            var button = BotButton(template.Name, () => FillComposer(NewProfile(template)));
            button.ToolTip = template.Purpose; BotRecommended.Children.Add(button);
        }
        foreach (var group in BotTemplate.Catalog.GroupBy(t => t.Group))
        {
            BotLibrary.Children.Add(BotText(new[] { "帮我看着", "有事叫我", "重要的帮我记下来" }[group.Key], 16));
            var panel = new WrapPanel();
            foreach (var t in group)
            {
                var button = BotButton(t.Name, () => FillComposer(NewProfile(t)));
                button.ToolTip = t.Apps + " · " + t.Purpose; panel.Children.Add(button);
            }
            BotLibrary.Children.Add(panel);
        }
    }

    private IEnumerable<BotProfile> MentionOptions() => _watchEngine.BotSnapshot().Profiles
        .Where(p => BotTemplate.Catalog.Any(t => t.Id == p.TemplateId && t.Compatible))
        .Concat(BotTemplate.Catalog.Where(t => t.Compatible).Select(NewProfile));

    private void OpenBotMentions(object sender, RoutedEventArgs e)
    {
        if (sender is not Button button) return;
        var menu = new ContextMenu { PlacementTarget = button, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (var profile in MentionOptions())
        {
            var option = new MenuItem { Header = profile.Name, ToolTip = profile.Purpose };
            option.Click += (_,_) =>
            {
                if (button.Tag is TextBox input)
                {
                    input.Text = "@" + profile.Name + " " + input.Text;
                    input.Focus(); input.CaretIndex = input.Text.Length; return;
                }
                _preset = profile; MentionBot.Content = "@" + profile.Name;
                if (string.IsNullOrWhiteSpace(BotGoal.Text.TrimStart('@','＠')))
                    BotGoal.Text = profile.DefaultFocus.Length > 0 ? profile.DefaultFocus : profile.Purpose;
                BotGoal.Focus(); BotGoal.CaretIndex = BotGoal.Text.Length;
            };
            menu.Items.Add(option);
        }
        menu.IsOpen = true;
    }

    private BotProfile? ReadMention(ref string goal)
    {
        if (!goal.StartsWith('@') && !goal.StartsWith('＠')) return null;
        foreach (var profile in MentionOptions().OrderByDescending(p => p.Name.Length))
        {
            var names = new List<string> { profile.Name };
            if (profile.Name == profile.Template.Name)
            {
                if (profile.Name.EndsWith("助手")) names.Add(profile.Name[..^2]);
                if (profile.TemplateId == "coding") names.AddRange(["Codex", "编程进度"]);
            }
            foreach (var name in names)
            {
                if (name.Length == 0 || !goal[1..].StartsWith(name,StringComparison.OrdinalIgnoreCase)) continue;
                var rest = goal[(name.Length+1)..];
                if (rest.Length > 0 && !char.IsWhiteSpace(rest[0]) && !"，,:：".Contains(rest[0])) continue;
                goal = rest.TrimStart(' ','\t','\n','\r','，',',',':','：');
                if (goal.Length == 0) goal = profile.DefaultFocus.Length > 0 ? profile.DefaultFocus : profile.Purpose;
                return profile;
            }
        }
        return null;
    }

    private void RemoveProject(object sender, RoutedEventArgs e)
    {
        var name = BotProject.Text.Trim();
        if (name.Length == 0) return;
        if (MessageBox.Show(this,$"删除项目「{name}」？保留所有对话，正在进行的关注会继续。","Tally",MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        try
        {
            _watchEngine.RemoveBotProject(name);
            BotProject.Text = ""; _recordKey = ""; RefreshBots();
        }
        catch (Exception error) { BotProblem(error.Message); }
    }

    private async void RecommendBot(object sender, RoutedEventArgs e)
    {
        var goal = BotGoal.Text.Trim();
        if (goal is "@" or "＠") { OpenBotMentions(MentionBot,e); return; }
        if (ReadMention(ref goal) is { } selected)
        {
            _preset = selected; MentionBot.Content = "@" + selected.Name; BotGoal.Text = goal;
        }
        if (BotQuestionOnly.IsChecked == true && _botDraft == null) { await AskOnly(goal.Trim()); return; }
        if (_preset != null) { EditBot(_preset with { DefaultFocus = goal }); return; }
        var match = BotTemplate.Catalog.FirstOrDefault(t => t.Apps.Split('、').Any(app => goal.Contains(app, StringComparison.OrdinalIgnoreCase)) ||
            goal.Contains(t.Name[..2]) || t.Terms.Any(term => goal.Contains(term, StringComparison.OrdinalIgnoreCase)));
        var id = goal.Contains("面试") ? "interview" : goal.Contains("纪要") ? "meeting" : goal.Contains("消息") ? "messages" : goal.Contains("会话") ? "coding" : match?.Id ?? "region";
        EditBot(NewProfile(BotTemplate.Catalog.Single(t => t.Id == id)));
    }

    private void EditBot(BotProfile p)
    {
        if (!BotTemplate.Catalog.Any(t => t.Id == p.TemplateId && t.Compatible)) { BotProblem("当前版本不支持这个 Bot，请升级后再试。"); return; }
        _selectedConversation = null; BotArchive.Visibility = Visibility.Collapsed;
        BotWelcome.Visibility = Visibility.Visible;
        if (_chat != null || _asking != null) ResetQuestion();
        BotQuestionOnly.IsChecked = false; BotQuestionOnly.IsEnabled = false;
        foreach (var card in _taskCards.Values) card.Card.Visibility = Visibility.Collapsed;
        BotConsent.IsChecked = BotRemember.IsChecked = false;
        BotConsentText.Text = "允许所选模型处理本次画面、原话及资料 · " + PiModel.From(_settings.Current.Ai,p.Model).Name;
        BotAdvanced.IsExpanded = p.Template.Supports("threshold") || p.Template.Supports("spokenName");
        if (p.DefaultFocus.Length > 0) BotGoal.Text = p.DefaultFocus;
        MentionBot.IsEnabled = false;
        _botDraft = p; _botArea = p.Area; _botApps.Clear(); _botApps.UnionWith(p.Apps); _botTargets.Clear();
        if (_target is PinSession pin && WatchEngine.BotEligible(pin) && (_botApps.Count == 0 || _botApps.Contains(pin.BundleId)))
        { _botTargets.Add(pin.Id); _botApps.Add(pin.BundleId); }
        BotDescription.Text = $"{p.Template.Name}  ·  {p.Template.Apps}\n{p.Template.Output}";
        BotName.Text = p.Name; BotPurpose.Text = p.Purpose; BotKeyword.Text = p.Keyword;
        BotMetric.Visibility = p.Template.Supports("threshold") ? Visibility.Visible : Visibility.Collapsed;
        BotLimit.Text = p.Threshold?.ToString() ?? ""; BotDirection.SelectedIndex = p.Below ? 1 : 0;
        BotScreen.IsChecked = p.Screen; BotAudio.IsChecked = p.Audio; BotPictures.IsChecked = p.Pictures;
        BotMic.IsChecked = p.Mic; BotNotify.IsChecked = p.Notify; BotShare.IsChecked = p.Share;
        var goalText = p.DefaultFocus.Length > 0 ? p.DefaultFocus : BotGoal.Text.Trim();
        var intent = WatchIntentSpec.Compile(goalText, p.TemplateId, p.Template.Purpose);
        var autoHybrid = p.Local && intent.WantsSemanticAI && _watchEngine.HasConfiguredAiModel;
        _botModeManual = false;
        _syncingBotMode = true;
        BotMode.SelectedIndex = (p.Local && !autoHybrid) ? 0 : (autoHybrid || p.Mode == "adaptive") ? 1 : 2;
        if (autoHybrid) BotConsent.IsChecked = true;
        _syncingBotMode = false;
        BotModel.Text = p.Model; BotSkill.Text = p.Skill; SetBotDocuments(p.Documents);
        BotEditor.Visibility = Visibility.Visible; RefreshBotTargets(); BotEditor.BringIntoView();
    }

    private async void PickBotWindow(object sender, RoutedEventArgs e)
    {
        if (!CanUseApp || sender is not Button button) return;
        var candidates = await Task.Run(() => WatchEngine.EnumerateCandidateWindows(Array.Empty<ulong>()));
        if (!button.IsVisible) return;
        var menu = new ContextMenu { PlacementTarget = button, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (var item in candidates.OrderBy(w => w.AppName).ThenBy(w => w.Title))
        {
            var candidate = new PinSession { WindowHandle = item.WindowId, BundleId = item.BundleId, AppName = item.AppName, Title = item.Title };
            if (!WatchEngine.BotEligible(candidate)) continue;
            var option = new MenuItem { Header = item.AppName + " · " + item.Title, MaxWidth = 580 };
            option.Click += (_,_) =>
            {
                var pin = _watchEngine.PinWindow(item.WindowId, item.AppName, item.Title, item.BundleId, PinDisplayMode.Background, observationOnly: true);
                if (pin.ObservationOnly) _draftSources.Add(pin);
                if (CurrentWindow(pin.BundleId,pin.WindowHandle) is { } key) _draftWindows[pin.Id] = key;
                RefreshPinsView();
                _target = pin;
                if (_botDraft == null) { NavigateToBots(pin.Id); return; }
                if (_activePins.Any(p => _botTargets.Contains(p.Id) && p.BundleId != pin.BundleId)) _botTargets.Clear();
                _botTargets.Add(pin.Id); _botApps.Add(pin.BundleId);
                RefreshBotTargets();
            };
            menu.Items.Add(option);
        }
        if (menu.Items.Count == 0) { BotProblem("未找到可用应用窗口，请打开应用后重试。"); return; }
        menu.IsOpen = true;
    }

    private void RefreshBotTargets()
    {
        var available = _activePins.Where(WatchEngine.BotEligible).ToArray();
        _botTargets.IntersectWith(available.Select(p => p.Id));
        BotWindows.Children.Clear(); BotGrants.Children.Clear();
        foreach (var live in _offeredWindows.Where(w => !available.Any(a => a.WindowHandle == w.Window.WindowId)))
            BotWindows.Children.Add(BotButton("＋ " + live.Window.Title, () =>
            {
                var pin = AddDraftWindow(live);
                _botTargets.Add(pin.Id); _botApps.Add(pin.BundleId); RefreshPinsView(); RefreshBotTargets();
            }));
        if (available.Length == 0 && _offeredWindows.Length == 0) BotWindows.Children.Add(BotText("请先添加应用窗口。不支持整屏，浏览器标题变化时会中断。"));
        foreach (var p in available)
        {
            var box = new CheckBox { Content = p.AppName + " · " + p.Title, IsChecked = _botTargets.Contains(p.Id), Margin = new Thickness(0,4,0,4) };
            box.Click += (_,_) =>
            {
                if (box.IsChecked == true)
                {
                    _botTargets.RemoveWhere(id => !available.Any(t => t.Id == id && t.BundleId == p.BundleId));
                    _botTargets.Add(p.Id); _botApps.Add(p.BundleId);
                }
                else _botTargets.Remove(p.Id);
                RefreshBotTargets();
            };
            BotWindows.Children.Add(box);
        }
        foreach (var app in _botApps) BotGrants.Children.Add(BotButton("移除授权 · " + app, () =>
        {
            _botApps.Remove(app); _botTargets.ExceptWith(available.Where(p => p.BundleId == app).Select(p => p.Id)); RefreshBotTargets();
        }));
        ShowBotPreview();
    }

    private BotProfile BotValues() => _botDraft! with
    {
        DefaultFocus = BotGoal.Text.Trim(), Name = BotName.Text.Trim(), Purpose = BotPurpose.Text, Keyword = BotKeyword.Text.Trim(), Model = BotModel.Text.Trim(), Skill = BotSkill.Text,
        Screen = BotScreen.IsChecked == true, Audio = BotAudio.IsChecked == true, Pictures = BotScreen.IsChecked == true && BotPictures.IsChecked == true,
        Notify = BotNotify.IsChecked == true, Share = BotShare.IsChecked == true, Mic = BotAudio.IsChecked == true && BotMic.IsChecked == true,
        Below = BotDirection.SelectedIndex == 1, Threshold = double.TryParse(BotLimit.Text,out var n) ? n : null,
        Apps = _botApps.ToArray(), Mode = new[] { "local", "adaptive", "realtime" }[BotMode.SelectedIndex], Documents = _botDocuments, Area = _botArea
    };

    private void BotModeChanged(object sender, SelectionChangedEventArgs e)
    {
        if (BotAI != null) BotAI.Visibility = BotMode.SelectedIndex == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (BotConsent != null) { BotConsent.IsChecked = false; BotConsent.Visibility = BotMode.SelectedIndex == 0 ? Visibility.Collapsed : Visibility.Visible; }
    }
    private void CloseBotEditor(object sender, RoutedEventArgs e)
    {
        BotQuestionOnly.IsEnabled = true;
        MentionBot.IsEnabled = true;
        _forceNewBotSession = false; _resumingRecordId = null;
        _draftWindows.Clear(); _offeredWindows = []; _botDraft = null; BotEditor.Visibility = Visibility.Collapsed; BotImage.Source = null;
        _watchEngine.ReleaseBotSources(_draftSources); _draftSources.Clear(); BotGoal.Clear();
    }
    private void DuplicateBot(object sender, RoutedEventArgs e) => EditBot(BotValues().ReusableCopy() with { Name = BotName.Text + " · 副本" });
    private void SaveBot(object sender, RoutedEventArgs e) => StoreBot(false);
    private void DeleteBot(object sender, RoutedEventArgs e) => StoreBot(true);
    private void StoreBot(bool delete)
    {
        var profile = BotValues();
        if (!delete && !profile.Ready) { BotProblem("请填写名称、选择画面或声音，并检查点名称呼或阈值"); return; }
        if (delete && MessageBox.Show(this,"删除助手并结束其任务？", "Tally", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
        try
        {
            _watchEngine.SaveBot(profile,delete);
            foreach (var old in _shortcuts.Where(s => s.Recipe.Id == profile.Id).ToArray()) WriteShortcut(old,true);
            CloseBotEditor(this,new());
        }
        catch (Exception e) { BotProblem(e.Message); }
    }
    private void StartBot(object sender, RoutedEventArgs e)
    {
        var profile = BotValues();
        if (!profile.Local && BotConsent.IsChecked != true) { BotProblem("请确认模型使用范围，或选择仅本地。"); return; }
        var pins = _activePins.Where(p => _botTargets.Contains(p.Id)).ToArray();
        if (pins.Length == 0 || pins.Length != _botTargets.Count) { BotProblem("请选择要关注的窗口。"); return; }
        var first = pins[0];
        var available = LiveWindows(first.BundleId).Select(w => w.Key).ToArray();
        var selected = pins.Select(p => CurrentWindow(p.BundleId,p.WindowHandle)).OfType<BotWindowKey>().ToArray();
        if (pins.Any(p => _draftWindows.TryGetValue(p.Id,out var old) && CurrentWindow(p.BundleId,p.WindowHandle) != old))
        { BotProblem("窗口已变化，请重新选择。"); return; }
        var message = _watchEngine.StartBot(
            profile,
            pins,
            profile.DefaultFocus,
            BotProject.Text.Trim(),
            reuseExisting: !_forceNewBotSession,
            targetRecordId: _resumingRecordId);
        if (message.Length > 0) { BotProblem(message); return; }
        if (BotRemember.IsChecked == true && selected.Length == pins.Length && selected.All(available.Contains))
            WriteShortcut(new(first.AppName,first.BundleId,profile with { Apps = [first.BundleId] },available,selected,ModelStamp(profile)));
        OpenStartedBot(first);
    }
    private void PickBotDocuments(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFileDialog { Multiselect = true, Filter = "文本资料 (*.md;*.txt;*.csv)|*.md;*.txt;*.csv" };
        if (picker.ShowDialog(this) == true) SetBotDocuments(picker.FileNames.Take(6).ToArray());
    }
    private void ClearBotDocuments(object sender, RoutedEventArgs e) => SetBotDocuments([]);
    private void SetBotDocuments(string[] files)
    {
        _botDocuments = files; BotFiles.Text = string.Join(" · ",files.Select(System.IO.Path.GetFileName));
    }

    private void PreviewBotWindow(object sender, RoutedEventArgs e) => ShowBotPreview();
    private void ShowBotPreview()
    {
        BotImage.Source = null; BotPreview.Width = BotPreview.Height = 0;
        if (_activePins.FirstOrDefault(p => _botTargets.Contains(p.Id))?.LastThumbnailBase64 is not { Length: > 0 } image) return;
        using var stream = new MemoryStream(Convert.FromBase64String(image));
        var bitmap = new BitmapImage(); bitmap.BeginInit(); bitmap.CacheOption = BitmapCacheOption.OnLoad; bitmap.StreamSource = stream; bitmap.EndInit();
        var scale = Math.Min(420.0/bitmap.PixelWidth, 220.0/bitmap.PixelHeight);
        BotPreview.Width = bitmap.PixelWidth*scale; BotPreview.Height = bitmap.PixelHeight*scale; BotImage.Source = bitmap;
        DrawBotBox();
    }
    private void DrawBotBox()
    {
        Canvas.SetLeft(BotBox, _botArea.Left * BotPreview.Width); Canvas.SetTop(BotBox, _botArea.Top * BotPreview.Height);
        BotBox.Width = _botArea.Width * BotPreview.Width; BotBox.Height = _botArea.Height * BotPreview.Height;
    }
    private void ResetBotArea(object sender, RoutedEventArgs e) { _botArea = new(0,0,1,1); DrawBotBox(); }
    private void BotDragStart(object sender, MouseButtonEventArgs e) { _botDrag = e.GetPosition(BotPreview); BotPreview.CaptureMouse(); }
    private void BotDragEnd(object sender, MouseButtonEventArgs e) { BotDragMove(sender,e); _botDrag = null; BotPreview.ReleaseMouseCapture(); }
    private void BotDragMove(object sender, MouseEventArgs e)
    {
        if (_botDrag is not { } start) return;
        var area = Rect.Intersect(new Rect(start,e.GetPosition(BotPreview)),new Rect(0,0,BotPreview.Width,BotPreview.Height));
        if (area.Width < 8 || area.Height < 8) return;
        _botArea = new(area.X/BotPreview.Width,area.Y/BotPreview.Height,area.Width/BotPreview.Width,area.Height/BotPreview.Height);
        DrawBotBox();
    }

    private void RefreshBots()
    {
        var (profiles,tasks,records) = _watchEngine.BotSnapshot();
        BotError.Text = _watchEngine.BotError;
        var windows = string.Join(",",_activePins.Select(p => p.Id));
        if (_windowKey != windows && _botDraft != null) RefreshBotTargets();
        _windowKey = windows;
        if (_savedProfiles != profiles)
        {
            _savedProfiles = profiles; BotSaved.Children.Clear();
            foreach (var p in profiles) BotSaved.Children.Add(BotButton(p.Name + " · 编辑", () => EditBot(p)));
        }
        var pending = _watchEngine.BotAlerts();
        var viewed = _watchEngine.BotAlerts(viewed: true);
        var key = string.Join(",", pending.Select(a => a.Item.Id + ":" + a.Item.PinId + ":" +
            (_activePins.FirstOrDefault(p => p.Id == a.Item.PinId) is { } pin && _watchEngine.BotControl(pin,a.Record.ToString()).CanOpen &&
             _watchEngine.BotControl(pin,a.Record.ToString()).Id == a.Record.ToString()))) + ":" + _lastHandled?.Item.Id + ":" + string.Join(",", viewed.Select(a => a.Item.Id));
        if (_alertKey != key)
        {
            BotAttention.Children.Clear(); _alertKey = key;
            if (pending.Length > 0) BotAttention.Children.Add(BotText($"{pending.Length} 条新提醒",17));
            var batch = new WrapPanel();
            if (pending.Length > 0) batch.Children.Add(BotButton("全部已读", () =>
                _watchEngine.UpdateInbox(pending.Select(a => a.Item.Id).ToHashSet())));
            if (viewed.Length > 0) batch.Children.Add(BotButton($"清空已读 ({viewed.Length})", () =>
            {
                _lastHandled = null;
                _watchEngine.UpdateInbox(viewed.Select(a => a.Item.Id).ToHashSet(), clearViewed: true);
            }));
            if (batch.Children.Count > 0) BotAttention.Children.Add(batch);
            if (_lastHandled is { } last) BotAttention.Children.Add(BotButton("标为未读", () =>
            {
                _lastHandled = null;
                _watchEngine.HandleBotAlert(last.Record,last.Item.Id,false);
            }));
            foreach (var alert in pending)
            {
                var actions = new WrapPanel();
                if (_activePins.FirstOrDefault(p => p.Id == alert.Item.PinId) is { } pin && _watchEngine.BotControl(pin,alert.Record.ToString()) is { CanOpen: true } state && state.Id == alert.Record.ToString())
                    actions.Children.Add(BotButton("打开原窗", () =>
                    {
                        if (_pinManager.OpenBotSource(pin,alert.Record.ToString(),alert.Item.Id)) _lastHandled = alert;
                        else BotProblem("没有确认切回原窗，提醒已保留。");
                    }));
                else actions.Children.Add(BotButton("移到历史", () =>
                {
                    _lastHandled = alert;
                    _watchEngine.HandleBotAlert(alert.Record,alert.Item.Id,true);
                }));
                BotAttention.Children.Add(BotText(alert.Title + " · " + alert.Item.Line));
                BotAttention.Children.Add(actions);
            }
        }
        foreach (var id in _taskCards.Keys.Except(tasks.Select(t => t.Id)).ToList())
        {
            BotTasks.Children.Remove(_taskCards[id].Card); _taskCards.Remove(id);
        }
        foreach (var t in tasks) UpdateBotCard(t);
        RefreshConversationList(tasks,records,pending.Length);
        var recordKey = records.Length + ":" + records.Count(r => r.Archived) + ":" + records.FirstOrDefault()?.Id + ":" + BotSearch.Text;
        if (_recordKey == recordKey) return;
        _recordKey = recordKey; BotRecords.Children.Clear();
        var project = BotProject.Text;
        BotProject.ItemsSource = tasks.Select(t => t.Project).Concat(records.Select(r => r.Project)).Where(p => p.Length > 0).Distinct().ToArray();
        BotProject.Text = project;
        foreach (var r in records.Where(r => BotSearch.Text.Length == 0 || r.Markdown.Contains(BotSearch.Text,StringComparison.OrdinalIgnoreCase)))
        {
            var body = new StackPanel();
            var tools = new WrapPanel(); body.Children.Add(tools);
            if (r.Recipe == null && r.App == "Tally") tools.Children.Add(BotButton("继续提问", () =>
            {
                NewBotConversation(this,new()); _chat = r; BotProject.Text = r.Project;
                BotQuestionOnly.IsChecked = true; RenderAnswer(BotAnswer,r.Excerpt);
            }));
            if (r.IsPersistent && !r.Archived)
            {
                tools.Children.Add(BotButton("继续关注", () => ResumeDormantBotRecord(r)));
                tools.Children.Add(BotButton("归档", () => _watchEngine.ArchivePersistentBot(r.Id.ToString())));
            }
            if (r.Recipe is { } recipe) tools.Children.Add(BotButton(r.IsPersistent ? "基于此模板新建" : "再用一次", () =>
            {
                _forceNewBotSession = true;
                _resumingRecordId = null;
                EditBot(recipe.ReusableCopy() with { DefaultFocus = r.Focus });
            }));
            tools.Children.Add(BotButton("导出 Markdown 与图片", () =>
            {
                var dialog = new OpenFolderDialog();
                if (dialog.ShowDialog(this) == true) r.Export(dialog.FolderName);
            }));
            tools.Children.Add(BotButton("删除", () =>
            {
                if (MessageBox.Show(this,"删除这份记录和附件？","Tally",MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
                if (_chat == r) ResetQuestion();
                _watchEngine.DeleteBotRecord(r);
                if (_lastHandled?.Record == r.Id) _lastHandled = null;
            }));
            var section = new Expander { Tag = r, Header = $"{r.Project}  {r.Title} · {r.App} · {r.Started:g}", Content = body, Margin = new Thickness(0,8,0,0) };
            section.Expanded += (_,_) =>
            {
                if (body.Children.Count > 1) return;
                var frames = new Dictionary<string, FrameworkElement>();
                foreach (var item in r.Events)
                {
                    frames[item.Id] = item.Handled != null
                        ? MarkdownBlockRenderer.Build($"{item.At:HH:mm:ss} · {item.Title ?? item.Source}\n\n{item.BodyMarkdown}", collapsible: true)
                        : BotText(item.Line);
                }
                foreach (var line in r.Notes.Split('\n', StringSplitOptions.RemoveEmptyEntries))
                {
                    if (r.NoteSource(line) is { } source)
                        body.Children.Add(BotButton(line, () => frames[source.Id].BringIntoView()));
                    else body.Children.Add(BotText(line));
                }
                foreach (var item in r.Events.OrderBy(e => e.At))
                {
                    body.Children.Add(frames[item.Id]);
                    if (item.Image is not { } file || System.IO.Path.GetFileName(file) != file || !file.EndsWith(".jpg")) continue;
                    var path = System.IO.Path.Combine(r.Folder,file);
                    if (!File.Exists(path)) continue;
                    try
                    {
                        var bitmap = new BitmapImage(); bitmap.BeginInit(); bitmap.CacheOption = BitmapCacheOption.OnLoad;
                        bitmap.UriSource = new Uri(path); bitmap.DecodePixelWidth = 580; bitmap.EndInit();
                        body.Children.Add(new Image { Source = bitmap, MaxWidth = 580 });
                    }
                    catch (Exception) { body.Children.Add(BotText("图片无法读取")); }
                }
            };
            section.Collapsed += (_,_) => body.Children.RemoveRange(1,body.Children.Count-1);
            BotRecords.Children.Add(section);
        }
    }

    private void SearchBots(object sender, TextChangedEventArgs e) { if (IsLoaded) RefreshBots(); }
    private void UpdateBotCard(WatchEngine.BotCard task)
    {
        var id = task.Id;
        if (!_taskCards.TryGetValue(id, out var card))
        {
            var body = new StackPanel(); body.Children.Add(BotText(task.Title,17));
            var block = new Border { CornerRadius = new CornerRadius(12), Child = body, Margin = new Thickness(0,6,0,6), Padding = new Thickness(14) };
            block.SetResourceReference(Border.BackgroundProperty, "DpSurfaceBrush");
            var state = BotText(""); body.Children.Add(state);
            var actions = new WrapPanel(); body.Children.Add(actions);
            var pause = BotButton("暂停", null); actions.Children.Add(pause);
            pause.Click += (_,_) => _watchEngine.BotAction(id,(string)pause.Tag);
            var acceptTitle = BotButton("继续关注当前页", () => _watchEngine.BotAction(id, "acceptTitle"));
            acceptTitle.Visibility = Visibility.Collapsed;
            actions.Children.Add(acceptTitle);
            var finish = BotButton("结束", null);
            finish.Click += (_, _) =>
            {
                if (Equals(finish.Tag, "stopPersistent")) _watchEngine.StopPersistentBot(id);
                else _watchEngine.BotAction(id, "botFinish");
            };
            actions.Children.Add(finish);
            var archiveNew = BotButton("归档并新建", () => ArchiveAndStartNewBot(id));
            actions.Children.Add(archiveNew);
            actions.Children.Add(BotButton("删除对话…", () =>
            {
                if (MessageBox.Show(this,"结束关注并删除对话、提醒和附件？原应用不会关闭。","Tally",MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
                _watchEngine.DeleteRunningConversation(id);
                _expandedCardEvents.Remove(id);
                _showAllCardHistory.Remove(id);
                if (_lastHandled?.Record.ToString() == id) _lastHandled = null;
                NewBotConversation(this,new());
            }));
            if (task.Realtime) actions.Children.Add(BotButton("实时浮窗", () => ShowAssistance(id)));
            var timelineHost = new StackPanel { Margin = new Thickness(0, 6, 0, 6) };
            body.Children.Add(timelineHost);
            var input = new TextBox { ToolTip = "提问或更新要求", Padding = new Thickness(6), Margin = new Thickness(0,6,0,2) };
            body.Children.Add(input);
            var tools = new WrapPanel(); body.Children.Add(tools);
            void Send(string action)
            {
                if (string.IsNullOrWhiteSpace(input.Text)) return;
                var text = input.Text.Trim();
                if (action == "botAsk")
                {
                    if (ReadMention(ref text) is { } persona)
                        text = $"按照{persona.Name}场景回答：{persona.Purpose}。{persona.DefaultFocus}。输出：{persona.Template.Output}。\n{text}";
                    if (task.Local) action = "askOnce";
                }
                _watchEngine.BotAction(id,action,text); input.Clear();
            }
            input.KeyDown += (_,e) => { if (e.Key == Key.Enter) { e.Handled = true; Send("botAsk"); } };
            var mention = BotButton("@ Bot",null); mention.Tag = input; mention.Click += OpenBotMentions;
            tools.Children.Add(mention);
            tools.Children.Add(BotButton("提问", () => Send("botAsk")));
            tools.Children.Add(BotText(task.Model + " · 仅引用对话记录与笔记",11));
            tools.Children.Add(BotButton("更新要求", () => Send("botFocus")));
            if (task.Screen) tools.Children.Add(BotButton("标记画面", () => _watchEngine.BotAction(id,"mark")));
            tools.Children.Add(BotButton("撤销修改", () => _watchEngine.BotAction(id,"undo")));
            BotTasks.Children.Add(block);
            _taskCards[id] = card = new TaskCardUi
            {
                Card = block,
                State = state,
                TimelineHost = timelineHost,
                Pause = pause,
                Finish = finish,
                ArchiveNew = archiveNew,
                AcceptTitle = acceptTitle,
                Tools = tools,
                Input = input
            };
        }
        card.Pause.Tag = task.Paused ? "botResume" : "botPause";
        card.Pause.Content = task.IsPersistent
            ? (task.Paused ? "继续关注" : "暂停关注")
            : (task.Paused ? "继续" : "暂停");
        card.Pause.IsEnabled = !task.Finishing;
        card.Finish.Tag = task.IsPersistent ? "stopPersistent" : "botFinish";
        card.Finish.Content = task.IsPersistent ? "停止关注" : "结束";
        card.Finish.IsEnabled = !task.Finishing;
        card.ArchiveNew.Visibility = task.IsPersistent && !task.Finishing ? Visibility.Visible : Visibility.Collapsed;
        card.AcceptTitle.Visibility = task.TitleChanged.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        card.State.Text = (task.TitleChanged.Length > 0 ? $"标题已变更({task.TitleChanged}) · " : "") + task.Status + "   " + task.Focus;

        if (!_expandedCardEvents.TryGetValue(id, out var expandedSet))
        {
            expandedSet = new HashSet<string>(StringComparer.Ordinal);
            _expandedCardEvents[id] = expandedSet;
        }
        var timelineKey = string.Join("|",
            task.Paused,
            task.Thinking,
            task.Partial.Length,
            task.Partial,
            _showAllCardHistory.Contains(id),
            string.Join(",", expandedSet),
            string.Join(",", task.Dialog.Select(e => $"{e.Id}:{e.Handled}:{e.Text.Length}")));
        if (card.TimelineKey != timelineKey)
        {
            card.TimelineKey = timelineKey;
            RebuildTaskTimeline(card, task, expandedSet);
        }

        card.Input.Visibility = card.Tools.Visibility = task.Paused ? Visibility.Collapsed : Visibility.Visible;
        card.Tools.Children[card.Tools.Children.Count-1].Visibility = task.Undo ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RebuildTaskTimeline(TaskCardUi card, WatchEngine.BotCard task, HashSet<string> expandedSet)
    {
        var host = card.TimelineHost;
        host.Children.Clear();
        var id = task.Id;
        var alertEvents = task.Dialog.Where(e => e.Handled != null).ToArray();
        var latestAlertId = alertEvents.LastOrDefault()?.Id;
        bool IsExpanded(ObservationEvent e) => e.Handled == false || e.Id == latestAlertId || expandedSet.Contains(e.Id);

        var collapsedHistory = alertEvents.Where(e => !IsExpanded(e)).ToArray();
        var hiddenIds = (!_showAllCardHistory.Contains(id) && collapsedHistory.Length > 5)
            ? collapsedHistory[..^5].Select(e => e.Id).ToHashSet(StringComparer.Ordinal)
            : new HashSet<string>(StringComparer.Ordinal);

        if (hiddenIds.Count > 0)
        {
            var expandHistory = BotButton($"展开更早的 {hiddenIds.Count} 条历史提醒", () =>
            {
                _showAllCardHistory.Add(id);
                card.TimelineKey = "";
                RebuildTaskTimeline(card, task, expandedSet);
            });
            expandHistory.HorizontalAlignment = HorizontalAlignment.Center;
            host.Children.Add(expandHistory);
        }

        Brush Res(string key, Color fallback) =>
            Application.Current?.TryFindResource(key) as Brush ?? new SolidColorBrush(fallback);

        var visibleAlertMinAt = alertEvents.Where(e => !hiddenIds.Contains(e.Id)).Select(e => (DateTime?)e.At).Min();
        var renderedEvents = task.Dialog.Where(ev =>
        {
            if (ev.Role is "user" or "assistant" or "hint") return true;
            if (ev.Severity == "lifecycle" && ev.Handled == null)
                return visibleAlertMinAt == null || ev.At >= visibleAlertMinAt.Value;
            return !hiddenIds.Contains(ev.Id);
        }).ToArray();

        var spansMultipleOrPast = renderedEvents.Length > 0 &&
            (renderedEvents[0].At.Date != DateTime.Today || renderedEvents.Any(e => e.At.Date != renderedEvents[0].At.Date));
        DateTime? lastDay = null;

        void MaybeAddDayDivider(DateTime dt)
        {
            var day = dt.Date;
            if (lastDay == null && !spansMultipleOrPast) { lastDay = day; return; }
            if (lastDay == day) return;
            lastDay = day;
            var dayText = day == DateTime.Today ? "今天" : day == DateTime.Today.AddDays(-1) ? "昨天" : day.Year == DateTime.Today.Year ? day.ToString("M月d日") : day.ToString("yyyy年M月d日");
            host.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(10, 2, 10, 2),
                Margin = new Thickness(0, 4, 0, 2),
                HorizontalAlignment = HorizontalAlignment.Center,
                Background = Res("DpElevatedBrush", Color.FromRgb(235, 238, 243)),
                Child = new TextBlock { Text = dayText, FontSize = 11, FontWeight = FontWeights.Medium, Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)) }
            });
        }

        Brush DotBrush(ObservationEvent e) => e.Severity switch
        {
            "critical" => Res("DpAlertBrush", Color.FromRgb(229, 72, 77)),
            "warning" => Res("DpUpdateAmberBrush", Color.FromRgb(199, 119, 0)),
            "success" => Res("DpSuccessBrush", Color.FromRgb(21, 128, 61)),
            _ => e.Handled == false ? Res("DpAccentBrush", Color.FromRgb(37, 99, 235)) : Res("DpMutedBrush", Color.FromRgb(86, 90, 102))
        };

        foreach (var ev in renderedEvents)
        {
            MaybeAddDayDivider(ev.At);

            if (ev.Severity == "lifecycle" && ev.Handled == null && ev.Role == null)
            {
                host.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(10, 2, 10, 2),
                    Margin = new Thickness(0, 4, 0, 4),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Background = Res("DpElevatedBrush", Color.FromRgb(235, 238, 243)),
                    Child = new TextBlock
                    {
                        Text = $"{ev.At:HH:mm} · {ev.Text}",
                        FontSize = 11,
                        Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102))
                    }
                });
                continue;
            }

            if (ev.Role == "user")
            {
                var bubble = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(10, 7, 10, 7),
                    Margin = new Thickness(44, 4, 0, 4),
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Background = Res("DpAccentSoftBrush", Color.FromArgb(26, 37, 99, 235)),
                    Child = new TextBlock { Text = ev.Text, TextWrapping = TextWrapping.Wrap, FontSize = 13.5, Foreground = Res("DpInkBrush", Colors.Black) }
                };
                host.Children.Add(bubble);
                continue;
            }

            if (ev.Role is "assistant" or "hint")
            {
                var stack = new StackPanel();
                stack.Children.Add(MarkdownBlockRenderer.Build(ev.BodyMarkdown, collapsible: false));
                stack.Children.Add(new TextBlock
                {
                    Text = $"{ev.Source} · {ev.At:HH:mm}",
                    FontSize = 11,
                    Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)),
                    Margin = new Thickness(0, 4, 0, 0)
                });
                host.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(12, 8, 12, 8),
                    Margin = new Thickness(0, 4, 0, 4),
                    BorderBrush = Res("DpBorderBrush", Color.FromArgb(30, 17, 18, 20)),
                    BorderThickness = new Thickness(1),
                    Background = Res("DpSurfaceBrush", Colors.White),
                    Child = stack
                });
                continue;
            }

            if (hiddenIds.Contains(ev.Id)) continue;

            if (!IsExpanded(ev))
            {
                var rowPanel = new DockPanel { LastChildFill = true };
                var dot = new Ellipse
                {
                    Width = 7,
                    Height = 7,
                    Fill = DotBrush(ev),
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 5, 8, 0)
                };
                DockPanel.SetDock(dot, Dock.Left);
                rowPanel.Children.Add(dot);

                var chevron = new TextBlock
                {
                    Text = "展开",
                    FontSize = 11,
                    Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)),
                    Margin = new Thickness(8, 0, 0, 0)
                };
                DockPanel.SetDock(chevron, Dock.Right);
                rowPanel.Children.Add(chevron);

                var textCol = new StackPanel();
                textCol.Children.Add(new TextBlock
                {
                    Text = $"{ev.At:HH:mm}  {ev.Title ?? ev.Source}",
                    FontSize = 12.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = Res("DpInkBrush", Colors.Black),
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
                textCol.Children.Add(new TextBlock
                {
                    Text = ev.PlainSummary,
                    FontSize = 12,
                    Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)),
                    TextWrapping = TextWrapping.Wrap,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    MaxHeight = 36
                });
                rowPanel.Children.Add(textCol);

                var rowCard = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(10, 7, 10, 7),
                    Margin = new Thickness(0, 3, 0, 3),
                    Background = Res("DpElevatedBrush", Color.FromRgb(235, 238, 243)),
                    Cursor = System.Windows.Input.Cursors.Hand,
                    Child = rowPanel
                };
                rowCard.MouseLeftButtonUp += (_, _) =>
                {
                    expandedSet.Add(ev.Id);
                    card.TimelineKey = "";
                    RebuildTaskTimeline(card, task, expandedSet);
                };
                host.Children.Add(rowCard);
                continue;
            }

            var cardBody = new StackPanel();
            var header = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var statusDot = new Ellipse
            {
                Width = 8,
                Height = 8,
                Fill = DotBrush(ev),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 7, 0)
            };
            DockPanel.SetDock(statusDot, Dock.Left);
            header.Children.Add(statusDot);

            var timeLabel = new TextBlock
            {
                Text = ev.At.ToString("HH:mm"),
                FontSize = 11,
                FontFamily = new FontFamily("Consolas"),
                Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)),
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(timeLabel, Dock.Right);
            header.Children.Add(timeLabel);

            header.Children.Add(new TextBlock
            {
                Text = ev.Title ?? $"{task.App} · {(ev.Handled == false ? "窗口提醒" : "窗口提醒 · 已查看")}",
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = Res("DpInkBrush", Colors.Black),
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            cardBody.Children.Add(header);

            cardBody.Children.Add(MarkdownBlockRenderer.Build(ev.BodyMarkdown, collapsible: true));

            cardBody.Children.Add(new TextBlock
            {
                Text = $"{ev.Source} · {ev.At:g}",
                FontSize = 11.5,
                Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102)),
                Margin = new Thickness(0, 4, 0, 2)
            });

            var evActions = new WrapPanel { Margin = new Thickness(0, 4, 0, 0) };
            if (ev.PinId != null && _activePins.FirstOrDefault(p => p.Id == ev.PinId) is { } pin &&
                _watchEngine.BotControl(pin, id) is { CanOpen: true } ctl && ctl.Id == id)
            {
                evActions.Children.Add(BotButton("打开原窗", () =>
                {
                    if (!_pinManager.OpenBotSource(pin, id, ev.Id))
                        BotProblem("没有确认切回原窗，提醒已保留。");
                }));
            }
            if (!task.Paused)
            {
                evActions.Children.Add(BotButton("追问这条", () =>
                {
                    if (string.IsNullOrWhiteSpace(card.Input.Text))
                        card.Input.Text = $"针对「{ev.Title ?? ev.Source}」（{ev.At:HH:mm}），请帮我解读重点或确认下一步：";
                    card.Input.CaretIndex = card.Input.Text.Length;
                    card.Input.Focus();
                }));
            }
            if (ev.Handled == false)
            {
                evActions.Children.Add(BotButton("标为已读", () =>
                {
                    if (Guid.TryParse(id, out var gid)) _watchEngine.HandleBotAlert(gid, ev.Id, true);
                }));
            }
            else if (ev.Handled == true)
            {
                evActions.Children.Add(BotButton("标为未读", () =>
                {
                    if (Guid.TryParse(id, out var gid)) _watchEngine.HandleBotAlert(gid, ev.Id, false);
                }));
            }
            if (ev.Handled == true && ev.Id != latestAlertId)
            {
                evActions.Children.Add(BotButton("收起", () =>
                {
                    expandedSet.Remove(ev.Id);
                    card.TimelineKey = "";
                    RebuildTaskTimeline(card, task, expandedSet);
                }));
            }
            if (evActions.Children.Count > 0) cardBody.Children.Add(evActions);

            var borderBrush = ev.Handled == false
                ? DotBrush(ev)
                : Res("DpBorderBrush", Color.FromArgb(30, 17, 18, 20));
            host.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(12, 10, 12, 10),
                Margin = new Thickness(0, 4, 0, 4),
                BorderBrush = borderBrush,
                BorderThickness = new Thickness(ev.Handled == false ? 1.4 : 1),
                Background = Res("DpSurfaceBrush", Colors.White),
                Child = cardBody
            });
        }

        if (task.Partial.Length > 0 || task.Thinking)
        {
            host.Children.Add(MarkdownBlockRenderer.Build(task.Partial.Length > 0 ? task.Partial : "正在分析…", collapsible: false));
        }

        if (!task.Paused)
        {
            var footer = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 2) };
            footer.Children.Add(new Ellipse
            {
                Width = 7,
                Height = 7,
                Fill = Res("DpSuccessBrush", Color.FromRgb(21, 128, 61)),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 6, 0)
            });
            footer.Children.Add(new TextBlock
            {
                Text = $"正在关注 {task.App} · 有新动态会自动出现在这里",
                FontSize = 12,
                Foreground = Res("DpMutedBrush", Color.FromRgb(86, 90, 102))
            });
            host.Children.Add(footer);
        }
    }
}
