using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Documents;
using System.Windows.Media;
using System.Text.RegularExpressions;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Styles;

namespace DingPin.Windows.UI.Windows;

public partial class MainWindow
{
    private string? _selectedConversation;
    private BotArtifact? _chat;
    private CancellationTokenSource? _asking;
    private void ResetQuestion()
    {
        _asking?.Cancel(); _asking = null; _chat = null;
        BotAnswer.Text = ""; BotQuestionOnly.IsChecked = false; BotProject.Text = "";
    }
    private async Task AskOnly(string question)
    {
        if (_asking != null || string.IsNullOrWhiteSpace(question)) return;
        using var request = new CancellationTokenSource();
        _asking = request;
        var record = _chat ?? new BotArtifact { Title = question[..Math.Min(36,question.Length)], App = "Tally", Project = BotProject.Text.Trim() };
        BotAnswer.Text = "正在思考…";
        try
        {
            await _watchEngine.AskConversation(record,question,request.Token,_preset);
            if (request.IsCancellationRequested) return;
            _chat = record; _recordKey = ""; RenderAnswer(BotAnswer,record.Excerpt);
            if (BotGoal.Text.Trim() == question) BotGoal.Clear();
            RefreshBots();
        }
        catch (OperationCanceledException) { if (!request.IsCancellationRequested) BotAnswer.Text = "回答超时，请重试。"; }
        catch (Exception ex) { if (!request.IsCancellationRequested) BotAnswer.Text = "无法回答：" + ex.Message; }
        finally { if (_asking == request) _asking = null; }
    }
    private string _conversationKey = "";
    private readonly HashSet<string> _foldedAppGroups = new(StringComparer.OrdinalIgnoreCase);
    private LiveWindow[] _offeredWindows = [];
    private Window? _cue;
    private string? _cueId;
    private TextBlock? _cueQuestion, _cueAnswer;
    private Button? _cuePause;

    private void ClearDraft()
    {
        _offeredWindows = []; _draftWindows.Clear(); _botTargets.Clear();
        CloseBotEditor(this,new());
    }

    private void NewBotConversation(object sender, RoutedEventArgs e)
    {
        ResetQuestion(); ClearDraft(); _selectedConversation = null; _preset = null; _target = null;
        BotArchive.Visibility = BotAttention.Visibility = Visibility.Collapsed;
        MentionBot.Content = "@ Bot"; BotCollection.IsExpanded = false;
        SwitchSection("bots"); BotWorkspace.ScrollToTop(); BotGoal.Focus();
    }

    private void ShowBotLibrary(object sender, RoutedEventArgs e)
    {
        NewBotConversation(sender,e); BotCollection.IsExpanded = true; BotCollection.BringIntoView();
    }

    private void ShowBotRecords(object sender, RoutedEventArgs e)
    {
        NewBotConversation(sender,e); BotArchive.Visibility = Visibility.Visible;
        BotWelcome.Visibility = Visibility.Collapsed; BotWorkspace.ScrollToTop();
    }

    private void ToggleBotInbox(object sender, RoutedEventArgs e)
    {
        BotAttention.Visibility = BotAttention.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
        BotWorkspace.ScrollToTop();
    }

    private void BotGoalKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || Keyboard.Modifiers != ModifierKeys.None) return;
        e.Handled = true;
        if (_botDraft == null) RecommendBot(sender,e);
    }

    private void SelectConversation(string id)
    {
        ResetQuestion(); ClearDraft(); _selectedConversation = id;
        BotAttention.Visibility = BotArchive.Visibility = Visibility.Collapsed;
        SwitchSection("bots"); BotWorkspace.ScrollToTop();
    }

    private void OpenStartedBot(PinSession first)
    {
        if (_watchEngine.BotControl(first).Id is not { } id) return;
        SelectConversation(id);
        if (_watchEngine.BotSnapshot().Tasks.Any(t => t.Id == id && t.Realtime)) ShowAssistance(id);
    }

    private static void RenderAnswer(TextBlock target, string source)
    {
        target.Inlines.Clear();
        var code = false;
        foreach (var line in source.Split('\n'))
        {
            if (line.StartsWith("```")) { code = !code; continue; }
            if (target.Inlines.Count != 0) target.Inlines.Add(new LineBreak());
            if (code) { target.Inlines.Add(new Run(line) { FontFamily = new("Consolas") }); continue; }
            var heading = Regex.Match(line, @"^#{1,6} (.+)");
            var value = heading.Success ? heading.Groups[1].Value : Regex.Replace(line, @"^[-*] ", "• ");
            foreach (var token in Regex.Split(value,@"(\*\*[^*]+\*\*|`[^`]+`)"))
            {
                var bold = token.Length >= 4 && token.StartsWith("**") && token.EndsWith("**");
                var mono = token.Length > 1 && token.StartsWith('`') && token.EndsWith('`');
                var run = new Run(bold ? token[2..^2] : mono ? token[1..^1] : token);
                if (bold || heading.Success) run.FontWeight = FontWeights.Bold;
                if (mono) run.FontFamily = new("Consolas");
                target.Inlines.Add(run);
            }
        }
    }

    private const string ConversationFormat = "Tally.Conversation";
    private void EnableConversationDrag(FrameworkElement row, string id)
    {
        Point? origin = null;
        row.PreviewMouseLeftButtonDown += (_,e) => origin = e.GetPosition(row);
        row.PreviewMouseMove += (_,e) =>
        {
            if (origin is not { } start || e.LeftButton != MouseButtonState.Pressed ||
                (e.GetPosition(row) - start).Length < SystemParameters.MinimumVerticalDragDistance) return;
            origin = null;
            DragDrop.DoDragDrop(row, new DataObject(ConversationFormat,id),DragDropEffects.Move);
        };
    }

    private void RefreshConversationList(WatchEngine.BotCard[] tasks, BotArtifact[] records, int alerts)
    {
        if (_selectedConversation != null && !tasks.Any(t => t.Id == _selectedConversation))
        {
            _selectedConversation = null;
            BotArchive.Visibility = Visibility.Visible;
        }
        if (_botDraft == null) BotWelcome.Visibility = _selectedConversation == null && BotArchive.Visibility != Visibility.Visible ? Visibility.Visible : Visibility.Collapsed;
        BotInboxButton.Content = $"提醒 · {alerts}";
        if (alerts == 0 && _lastHandled == null) BotAttention.Visibility = Visibility.Collapsed;
        var rail = string.Join(";", tasks.Select(t => $"{t.Id}:{t.Paused}"));
        if (_railKey != rail) { _railKey = rail; RefreshShortcutRail(); }
        var groupMode = _settings.Current.BotSidebarGroupMode;
        var foldKey = string.Join(",", _foldedAppGroups.OrderBy(x => x, StringComparer.OrdinalIgnoreCase));
        var key = $"{(int)groupMode}:{foldKey}:{rail}:{_selectedConversation}:" +
            string.Join(";", tasks.Select(t => $"{t.Id}:{t.App}:{t.Project}:{t.UnreadCount}")) + "|" +
            string.Join(";", records.Select(r => $"{r.Id}:{r.App}:{r.Project}:{r.Events.Count(e => e.Handled == false)}"));
        foreach (var (id,card) in _taskCards) card.Card.Visibility = id == _selectedConversation ? Visibility.Visible : Visibility.Collapsed;
        if (_conversationKey == key) return;
        _conversationKey = key; BotConversations.Children.Clear();

        var modeRow = new Grid { Margin = new Thickness(0, 2, 0, 6) };
        modeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        modeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        Button MakeModeBtn(string label, BotSidebarGroupMode targetMode, int col)
        {
            var btn = new Button
            {
                Content = label,
                Style = (Style)FindResource("FluidGhostButtonStyle"),
                Padding = new Thickness(4, 3, 4, 3),
                FontSize = 11,
                Margin = col == 0 ? new Thickness(0, 0, 2, 0) : new Thickness(2, 0, 0, 0)
            };
            FluidAttachedProps.SetIsActive(btn, groupMode == targetMode);
            btn.Click += (_, _) =>
            {
                if (_settings.Current.BotSidebarGroupMode == targetMode) return;
                _settings.Current.BotSidebarGroupMode = targetMode;
                _settings.Save();
                _conversationKey = "";
                RefreshBots();
            };
            Grid.SetColumn(btn, col);
            return btn;
        }
        modeRow.Children.Add(MakeModeBtn("按 App", BotSidebarGroupMode.ByApp, 0));
        modeRow.Children.Add(MakeModeBtn("按项目", BotSidebarGroupMode.ByProject, 1));
        BotConversations.Children.Add(modeRow);

        if (groupMode == BotSidebarGroupMode.ByApp)
        {
            BuildAppGroupedConversationList(tasks, records);
            return;
        }

        var projects = tasks.Select(t => t.Project).Concat(records.Select(r => r.Project)).Where(p => p.Length > 0).Distinct().Append("");
        foreach (var project in projects)
        {
            var section = new StackPanel { AllowDrop = true, Background = Brushes.Transparent };
            section.Children.Add(BotText(project.Length == 0 ? "独立对话" : project,12));
            section.DragOver += (_, e) =>
            {
                e.Effects = e.Data.GetDataPresent(ConversationFormat) ? DragDropEffects.Move : DragDropEffects.None;
                e.Handled = true;
            };
            section.Drop += (_,e) =>
            {
                if (e.Data.GetData(ConversationFormat) is not string id) return;
                try { _watchEngine.MoveConversation(id,project); _recordKey = ""; RefreshBots(); }
                catch (Exception error) { BotProblem(error.Message); }
            };
            foreach (var t in tasks.Where(t => t.Project == project))
            {
                var name = t.Focus.Length == 0 ? t.Title.Split('·')[0].Trim() : t.Focus;
                var button = BotButton((t.Paused ? "Ⅱ 已暂停  " : "● 关注中  ") + name, () => SelectConversation(t.Id));
                button.ToolTip = t.Title + " · " + t.Windows;
                EnableConversationDrag(button,t.Id);
                FluidAttachedProps.SetIsActive(button,t.Id == _selectedConversation);
                section.Children.Add(button);
            }
            foreach (var r in records.Where(r => r.Project == project))
            {
                var row = BotButton(r.Title, () =>
                {
                    BotSearch.Clear(); ShowBotRecords(this,new());
                    if (BotRecords.Children.OfType<Expander>().FirstOrDefault(x => x.Tag == r) is { } archive)
                    { archive.IsExpanded = true; archive.BringIntoView(); }
                });
                EnableConversationDrag(row,r.Id.ToString()); section.Children.Add(row);
            }
            BotConversations.Children.Add(section);
        }
    }

    private void BuildAppGroupedConversationList(WatchEngine.BotCard[] tasks, BotArtifact[] records)
    {
        const string standaloneKey = "__standalone__";
        static (string Key, string Name, bool IsStandalone) NormalizeApp(string? raw, bool isStandaloneHint)
        {
            var trimmed = raw?.Trim() ?? "";
            if (isStandaloneHint || trimmed.Length == 0 || string.Equals(trimmed, "Tally", StringComparison.OrdinalIgnoreCase))
            {
                return (standaloneKey, "独立对话", true);
            }
            return (trimmed.ToLowerInvariant(), trimmed, false);
        }

        var buckets = new Dictionary<string, (string Name, bool IsStandalone, List<WatchEngine.BotCard> Tasks, List<BotArtifact> Records)>(StringComparer.OrdinalIgnoreCase);

        void EnsureBucket(string key, string name, bool isStandalone)
        {
            if (!buckets.ContainsKey(key))
            {
                buckets[key] = (name, isStandalone, [], []);
            }
        }

        foreach (var t in tasks)
        {
            var info = NormalizeApp(t.App, isStandaloneHint: false);
            EnsureBucket(info.Key, info.Name, info.IsStandalone);
            buckets[info.Key].Tasks.Add(t);
        }

        foreach (var r in records)
        {
            var isStandalone = r.Recipe == null && string.Equals(r.App, "Tally", StringComparison.OrdinalIgnoreCase);
            var info = NormalizeApp(r.App, isStandaloneHint: isStandalone);
            EnsureBucket(info.Key, info.Name, info.IsStandalone);
            buckets[info.Key].Records.Add(r);
        }

        var orderedGroups = buckets.Select(pair =>
        {
            var b = pair.Value;
            var unread = b.Tasks.Sum(t => t.UnreadCount) + b.Records.Sum(r => r.Events.Count(e => e.Handled == false));
            var activeCount = b.Tasks.Count(t => !t.Paused);
            var latestAt = b.Records.Count > 0 ? b.Records.Max(r => r.LatestActivityAt()) : DateTime.MinValue;
            return (Key: pair.Key, b.Name, b.IsStandalone, b.Tasks, b.Records, Unread: unread, ActiveCount: activeCount, LatestAt: latestAt);
        })
        .OrderByDescending(g => g.Unread)
        .ThenByDescending(g => g.ActiveCount)
        .ThenBy(g => g.IsStandalone ? 1 : 0)
        .ThenByDescending(g => g.LatestAt)
        .ThenBy(g => g.Name, StringComparer.CurrentCultureIgnoreCase)
        .ToList();

        foreach (var g in orderedGroups)
        {
            var section = new StackPanel { Margin = new Thickness(0, 2, 0, 4) };
            var isExpanded = !_foldedAppGroups.Contains(g.Key);

            var headerContent = new DockPanel { LastChildFill = true };
            if (g.Unread > 0)
            {
                var badge = new Border
                {
                    Background = new SolidColorBrush(Color.FromRgb(239, 68, 68)),
                    CornerRadius = new CornerRadius(7),
                    Padding = new Thickness(5, 0, 5, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock
                    {
                        Text = g.Unread > 99 ? "99+" : g.Unread.ToString(),
                        Foreground = Brushes.White,
                        FontSize = 10,
                        FontWeight = FontWeights.Bold
                    }
                };
                DockPanel.SetDock(badge, Dock.Right);
                headerContent.Children.Add(badge);
            }
            else
            {
                var countText = new TextBlock
                {
                    Text = (g.Tasks.Count + g.Records.Count).ToString(),
                    FontSize = 10,
                    VerticalAlignment = VerticalAlignment.Center
                };
                countText.SetResourceReference(TextBlock.ForegroundProperty, "DpMutedBrush");
                DockPanel.SetDock(countText, Dock.Right);
                headerContent.Children.Add(countText);
            }

            var titlePanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            titlePanel.Children.Add(new TextBlock
            {
                Text = isExpanded ? "▾ " : "▸ ",
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center
            });
            titlePanel.Children.Add(new TextBlock
            {
                Text = g.Name,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center
            });
            if (g.ActiveCount > 0)
            {
                titlePanel.Children.Add(new TextBlock
                {
                    Text = " ●",
                    FontSize = 8.5,
                    Foreground = new SolidColorBrush(Color.FromRgb(22, 163, 74)),
                    VerticalAlignment = VerticalAlignment.Center
                });
            }
            headerContent.Children.Add(titlePanel);

            var headerBtn = new Button
            {
                Content = headerContent,
                Style = (Style)FindResource("FluidGhostButtonStyle"),
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(4, 3, 6, 3),
                Margin = new Thickness(0, 2, 0, 2)
            };
            var capturedKey = g.Key;
            headerBtn.Click += (_, _) =>
            {
                if (!_foldedAppGroups.Add(capturedKey)) _foldedAppGroups.Remove(capturedKey);
                _conversationKey = "";
                RefreshBots();
            };
            section.Children.Add(headerBtn);

            if (isExpanded)
            {
                foreach (var t in g.Tasks.OrderByDescending(x => x.UnreadCount).ThenBy(x => x.Paused))
                {
                    var name = t.Focus.Length == 0 ? t.Title.Split('·')[0].Trim() : t.Focus;
                    var prefix = t.UnreadCount > 0 ? $"🔴 {t.UnreadCount}  " : (t.Paused ? "Ⅱ 已暂停  " : "● 关注中  ");
                    var button = BotButton(prefix + name, () => SelectConversation(t.Id));
                    button.ToolTip = t.Title + " · " + t.Windows;
                    EnableConversationDrag(button, t.Id);
                    FluidAttachedProps.SetIsActive(button, t.Id == _selectedConversation);
                    section.Children.Add(button);
                }

                foreach (var r in g.Records.OrderByDescending(x => x.Events.Count(e => e.Handled == false)).ThenByDescending(x => x.LatestActivityAt()))
                {
                    var rowUnread = r.Events.Count(e => e.Handled == false);
                    var dormantPrefix = r.IsPersistent && !r.Archived ? "⏸ " : "";
                    var label = rowUnread > 0 ? $"🔴 {rowUnread}  {r.Title}" : dormantPrefix + r.Title;
                    var row = BotButton(label, () =>
                    {
                        BotSearch.Clear(); ShowBotRecords(this, new());
                        if (BotRecords.Children.OfType<Expander>().FirstOrDefault(x => x.Tag == r) is { } archive)
                        { archive.IsExpanded = true; archive.BringIntoView(); }
                    });
                    EnableConversationDrag(row, r.Id.ToString());
                    section.Children.Add(row);
                }
            }

            BotConversations.Children.Add(section);
        }
    }

    private void ShowAssistance(string id)
    {
        _cue?.Close(); _cueId = id;
        var bounds = SystemParameters.WorkArea;
        var window = new Window { Title = "Tally · 实时辅助", ShowInTaskbar = false, ShowActivated = false, Topmost = true,
            Width = 398, Height = 290, MinWidth = 340, MinHeight = 220, Left = bounds.Right - 428, Top = bounds.Top + 68,
            WindowStyle = WindowStyle.ToolWindow, ResizeMode = ResizeMode.CanResizeWithGrip };
        window.SetResourceReference(BackgroundProperty,"DpSurfaceBrush");
        window.Foreground = Foreground;
        var stack = new StackPanel { Margin = new Thickness(16,8,16,12) };
        _cueQuestion = BotText(""); _cueAnswer = BotText("",16);
        stack.Children.Add(_cueQuestion); stack.Children.Add(_cueAnswer);
        var tools = new WrapPanel();
        tools.Children.Add(BotButton("分析上句", () => _watchEngine.BotAction(id,"suggest")));
        tools.Children.Add(BotButton("记一下", () => _watchEngine.BotAction(id,"remember")));
        _cuePause = BotButton("暂停", () => _watchEngine.BotAction(id,_cuePause?.Tag as string ?? "botPause"));
        tools.Children.Add(_cuePause);
        tools.Children.Add(BotButton("工作台", () => { Show(); Activate(); SelectConversation(id); }));
        stack.Children.Add(tools);
        window.Content = new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        window.Closed += (_,_) => { if (_cue == window) { _cue = null; _cueId = null; } };
        _cue = window; window.Show(); RefreshAssistanceWindow();
    }

    private void RefreshAssistanceWindow()
    {
        if (_cue == null) return;
        var t = _watchEngine.BotSnapshot().Tasks.FirstOrDefault(t => t.Id == _cueId);
        if (t == null || t.Finishing) { _cue.Close(); return; }
        _cueQuestion!.Text = t.Paused ? t.Status : t.LastQuestion.Length == 0 ? "正在听，等待对方提问…" : t.LastQuestion;
        _cueAnswer!.Text = t.Paused ? "" : t.Error.Length > 0 ? t.Error : t.Thinking && t.Suggestion.Length == 0 ? "整理思路中…" : t.Suggestion;
        _cuePause!.Content = t.Paused ? "继续" : "暂停";
        _cuePause.Tag = t.Paused ? "botResume" : "botPause";
    }
}
