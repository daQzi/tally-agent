using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Styles;

namespace DingPin.Windows.UI.Windows;

public partial class MainWindow
{
    private readonly HostAppLibraryCatalog _shortcutCatalog = new();
    private readonly string _shortcutPath = Path.Combine(BotArtifact.Root, "shortcuts.json");
    private BotShortcut[] _shortcuts = [];
    private bool _loadingShortcuts;
    private string _railKey = "";
    private sealed record LiveWindow(CandidateWindowInfo Window, BotWindowKey Key);
    private readonly Dictionary<string,BotWindowKey> _draftWindows = [];

    private void InitializeShortcuts()
    {
        try
        {
            if (File.Exists(_shortcutPath)) _shortcuts = JsonSerializer.Deserialize<BotShortcut[]>(File.ReadAllText(_shortcutPath)) ?? [];
        }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException)
        { BotProblem("读取快捷方式失败，请重新选择窗口。"); }
        Activated += (_,_) => RefreshShortcutRail();
        UpdateCheckCompleted += RefreshShortcutRail;
    }

    private string ModelStamp(BotProfile profile) =>
        Convert.ToHexString(SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(PiModel.From(_settings.Current.Ai,profile.Model))));

    private static BotWindowKey? CurrentWindow(string bundle, ulong handle)
    {
        try
        {
            var pid = ApplicationAudio.Process(handle);
            if (!HostAppLibraryCatalog.MatchesWindow(unchecked((uint)handle),pid,bundle)) return null;
            using var process = Process.GetProcessById((int)pid);
            return new(bundle,handle,pid,process.StartTime.ToUniversalTime().Ticks);
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        { return null; }
    }

    private static LiveWindow[] LiveWindows(string bundle) => WatchEngine.EnumerateCandidateWindows([])
        .Where(w => w.BundleId == bundle && WatchEngine.BotEligible(new PinSession
            { WindowHandle = w.WindowId, BundleId = w.BundleId, AppName = w.AppName, Title = w.Title }))
        .Select(w => CurrentWindow(w.BundleId,w.WindowId) is { } key ? new LiveWindow(w,key) : null)
        .OfType<LiveWindow>().DistinctBy(w => w.Key).ToArray();

    private Window? _runningApps;
    private string _runningKey = "";
    private readonly HashSet<string> _hiddenApps = [];
    private void RefreshRunningApps()
    {
        if (!CanUseApp) { _runningApps?.Hide(); _runningKey = ""; return; }
        var tasks = _watchEngine.BotSnapshot().Tasks;
        _hiddenApps.IntersectWith(tasks.Select(t => t.Id));
        if (tasks.All(t => _hiddenApps.Contains(t.Id)))
        {
            _runningApps?.Hide(); _runningKey = ""; return;
        }
        var area = SystemParameters.WorkArea;
        var key = area + ":" + string.Join(";",tasks.Select(t => $"{t.Id}:{t.Paused}:{t.Finishing}"));
        if (_runningKey == key) return;
        _runningKey = key;
        if (_runningApps == null)
        {
            _runningApps = new Window { Title = "Tally · 关注", Topmost = true, ShowInTaskbar = false,
                ShowActivated = false, WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, Width = 86 };
            _runningApps.SetResourceReference(BackgroundProperty,"DpSurfaceBrush");
            _runningApps.Closed += (_,_) => { _runningApps = null; _runningKey = ""; };
        }
        var rail = _runningApps;
        var stack = new StackPanel { Margin = new Thickness(4) };
        foreach (var task in tasks)
        {
            var title = task.Title.Split('·').ElementAtOrDefault(1)?.Trim() ?? task.Bundle;
            var item = BotButton(title, () =>
            {
                if (!IsVisible) Show();
                if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
                Activate(); SelectConversation(task.Id);
            });
            item.Content = new TextBlock { Text = title + "\n" + (task.Finishing ? "整理中" : task.Paused ? "已暂停" : "● 关注中"),
                TextAlignment = TextAlignment.Center, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 66 };
            item.ToolTip = task.Title + " · " + task.Windows; item.Padding = new Thickness(3); item.Height = 46;
            stack.Children.Add(item);
        }
        stack.Children.Add(BotButton("收起", () => { _hiddenApps.UnionWith(tasks.Select(t => t.Id)); RefreshRunningApps(); }));
        rail.Height = Math.Min(Math.Min(area.Height - 20, 440), 58 + 54 * tasks.Length);
        rail.Left = area.Right - rail.Width - 6; rail.Top = area.Top + (area.Height-rail.Height)/2;
        rail.Content = new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        if (!rail.IsVisible) rail.Show();
    }

    private void ReloadShortcuts(object sender, RoutedEventArgs e) => RefreshShortcutRail();
    private async void RefreshShortcutRail()
    {
        if (_loadingShortcuts || !CanUseApp || BotsPanel.Visibility != Visibility.Visible) return;
        _loadingShortcuts = true;
        try
        {
            var apps = await Task.Run(() => _shortcutCatalog.BuildAppList(false));
            var grouped = apps.GroupBy(a => a.BundleId.ToLowerInvariant()).ToDictionary(g => g.Key, g => g.First());
            var (_,tasks,_) = _watchEngine.BotSnapshot();
            var available = await Task.Run(() => WatchEngine.EnumerateCandidateWindows([]).Select(w => w.BundleId).ToHashSet());
            var entries = _shortcuts.Where(s => available.Contains(s.Bundle)).Select(s => (s.Bundle,s.Recipe.TemplateId))
                .Concat(tasks.Select(t => (t.Bundle,t.Template)))
                .Concat(grouped.Keys.OrderBy(k => k == "codex.exe" ? 0 : 1).SelectMany(k =>
                {
                    var id = BotShortcut.Recommend(k);
                    return id == null || !available.Contains(k) ? Array.Empty<(string,string)>() : [(k,id)];
                })).DistinctBy(item => item.Item1).ToArray();
            BotShortcutRail.Children.Clear();
            foreach (var (bundle,templateId) in entries)
            {
                var shortcut = _shortcuts.FirstOrDefault(s => s.Bundle == bundle && s.Recipe.TemplateId == templateId);
                var app = grouped.GetValueOrDefault(bundle);
                var template = BotTemplate.Catalog.FirstOrDefault(t => t.Id == templateId);
                if (template == null) continue;
                var title = bundle == "codex.exe" ? "Codex" : app?.Name ?? shortcut?.App ?? Path.GetFileNameWithoutExtension(bundle);
                var name = templateId switch { "meeting" => "会议纪要", "interview" => "面试辅助", _ => title };
                var active = tasks.Where(t => t.Bundle == bundle).ToArray();
                var description = active.Length > 0 ? active.All(t => t.Paused) ? "已暂停" : "关注中" :
                    app == null ? "未打开" : shortcut == null ? "一键关注" : "已固定";
                var label = new StackPanel { Width = 70 };
                if (app?.IconPngB64 is { Length: > 0 } data)
                {
                    using var bytes = new MemoryStream(Convert.FromBase64String(data));
                    var icon = BitmapFrame.Create(bytes,BitmapCreateOptions.None,BitmapCacheOption.OnLoad);
                    label.Children.Add(new Image { Source = icon, Height = 30, Width = 30 });
                }
                else label.Children.Add(new TextBlock { Text = "\uECAA", FontFamily = new("Segoe MDL2 Assets"), FontSize = 25, TextAlignment = TextAlignment.Center });
                label.Children.Add(new TextBlock { Text = name, TextAlignment = TextAlignment.Center,
                    Margin = new Thickness(0,5,0,0), TextTrimming = TextTrimming.CharacterEllipsis });
                label.Children.Add(new TextBlock { Text = description, TextAlignment = TextAlignment.Center, FontSize = 11, Opacity = .75 });
                var button = BotButton(name,null);
                button.Margin = new Thickness(0,3,0,3); button.Padding = new Thickness(2,8,2,8);
                button.Content = label;
                button.ToolTip = $"{title} · {shortcut?.Recipe.Name ?? template.Name}\n{shortcut?.Recipe.DefaultFocus ?? template.Purpose}";
                System.Windows.Automation.AutomationProperties.SetName(button,$"{title} · {name} · {description}");
                FluidAttachedProps.SetIsActive(button,active.Length > 0);
                button.Click += (_,_) => UseShortcut(button,bundle,template,false);
                var menu = new ContextMenu();
                var edit = new MenuItem { Header = active.Length > 0 ? "新建同应用关注…" : "选择窗口或更改要求…" };
                edit.Click += (_,_) => UseShortcut(button,bundle,template,true,forceNew: active.Length > 0); menu.Items.Add(edit);
                if (shortcut != null)
                {
                    var remove = new MenuItem { Header = "取消固定并忘记授权" };
                    remove.Click += (_,_) => WriteShortcut(shortcut,true); menu.Items.Add(remove);
                }
                button.ContextMenu = menu;
                BotShortcutRail.Children.Add(button);
            }
        }
        catch (Exception) { BotError.Text = "无法获取运行中的应用，请刷新。"; }
        finally { _loadingShortcuts = false; }
    }

    private void WriteShortcut(BotShortcut entry, bool remove = false)
    {
        try
        {
            var rest = _shortcuts.Where(s => s.Bundle != entry.Bundle || s.Recipe.TemplateId != entry.Recipe.TemplateId);
            var updated = (remove ? rest : rest.Prepend(entry)).ToArray();
            BotArtifact.Write(_shortcutPath,updated); _shortcuts = updated;
            RefreshShortcutRail();
        }
        catch (Exception ex) { BotProblem("无法保存快捷方式：" + ex.Message); }
    }

    private PinSession AddDraftWindow(LiveWindow live)
    {
        var w = live.Window;
        if (CurrentWindow(w.BundleId,w.WindowId) != live.Key) throw new InvalidOperationException("窗口已变化，请重新选择。");
        var pin = _watchEngine.PinWindow(w.WindowId,w.AppName,w.Title,w.BundleId,PinDisplayMode.Background,observationOnly:true);
        if (pin.BundleId != w.BundleId) throw new InvalidOperationException("窗口已更换应用，请先关闭旧的置顶窗口。");
        if (pin.ObservationOnly) _draftSources.Add(pin);
        _draftWindows[pin.Id] = live.Key;
        return pin;
    }

    private void ArchiveAndStartNewBot(string taskId)
    {
        var task = _watchEngine.BotSnapshot().Tasks.FirstOrDefault(t => t.Id == taskId);
        _watchEngine.ArchivePersistentBot(taskId);
        if (task != null && BotTemplate.Catalog.FirstOrDefault(t => t.Id == task.Template) is { } template)
        {
            UseShortcut(BotConversations, task.Bundle, template, edit: true, forceNew: true);
        }
        else
        {
            NewBotConversation(this, new());
        }
    }

    private void ResumeDormantBotRecord(BotArtifact record)
    {
        if (!CanUseApp) return;
        var bundle = record.EffectiveBundleId;
        var templateId = record.Recipe?.TemplateId;
        var template = templateId != null ? BotTemplate.Catalog.FirstOrDefault(t => t.Id == templateId) : null;
        if (string.IsNullOrEmpty(bundle) || template == null)
        {
            BotProblem("该历史记录缺少原始应用信息，请从「新对话」重新开启。");
            return;
        }
        var windows = LiveWindows(bundle);
        if (windows.Length == 0)
        {
            BotProblem("这个应用没有可用窗口，请先打开它，再继续关注。");
            return;
        }
        var profile = (record.Recipe ?? NewProfile(template)) with { Apps = [bundle] };
        try
        {
            ClearDraft();
            _offeredWindows = windows;
            _forceNewBotSession = false;
            _resumingRecordId = record.Id;
            var selected = windows.Take(1).Select(AddDraftWindow).ToArray();
            RefreshPinsView();
            _target = selected.FirstOrDefault();
            var error = _watchEngine.StartBot(profile, selected, record.Focus, record.Project, reuseExisting: true, targetRecordId: record.Id);
            if (error.Length == 0)
            {
                _resumingRecordId = null;
                OpenStartedBot(selected[0]);
                return;
            }
            EditBot(profile with { DefaultFocus = record.Focus });
            BotProject.Text = record.Project;
            _botTargets.Clear(); _botTargets.UnionWith(selected.Select(p => p.Id));
            _botApps.Clear(); _botApps.Add(bundle);
            BotProblem(error);
            RefreshBotTargets();
        }
        catch (Exception ex) { ClearDraft(); BotProblem(ex.Message); }
    }

    private void UseShortcut(FrameworkElement sender, string bundle, BotTemplate template, bool edit, bool forceNew = false)
    {
        if (!CanUseApp) return;
        var active = _watchEngine.BotSnapshot().Tasks.Where(t => t.Bundle == bundle).ToArray();
        if (!edit && active.Length > 0)
        {
            if (active.Length == 1) { SelectConversation(active[0].Id); return; }
            var menu = new ContextMenu { PlacementTarget = sender };
            foreach (var task in active)
            {
                var item = new MenuItem { Header = task.Windows, MaxWidth = 420 };
                item.Click += (_,_) => SelectConversation(task.Id); menu.Items.Add(item);
            }
            menu.IsOpen = true; return;
        }
        var windows = LiveWindows(bundle);
        if (windows.Length == 0) { BotProblem("这个应用没有可用窗口，请先打开它。没有开始关注。"); return; }
        var shortcut = _shortcuts.FirstOrDefault(s => s.Bundle == bundle && s.Recipe.TemplateId == template.Id);
        var profile = shortcut?.Recipe ?? (NewProfile(template) with { Apps = [bundle], Mode = edit ? template.Mode : "local" });
        var matches = shortcut?.Matches(windows.Select(w => w.Key),ModelStamp(profile)) == true;
        try
        {
            ClearDraft();
            _forceNewBotSession = forceNew;
            _resumingRecordId = null;
            _offeredWindows = windows;
            var selected = windows.Where(w => matches ? shortcut!.Selected.Contains(w.Key) : shortcut == null && w == windows[0])
                .Select(AddDraftWindow).ToArray();
            RefreshPinsView();
            _target = selected.FirstOrDefault();
            if ((matches || shortcut == null) && !edit && !forceNew)
            {
                var error = _watchEngine.StartBot(profile,selected,profile.DefaultFocus);
                if (error.Length == 0) { OpenStartedBot(selected[0]); return; }
                BotProblem(error);
            }
            EditBot(profile);
            _botTargets.Clear(); _botTargets.UnionWith(selected.Select(p => p.Id));
            _botApps.Clear(); _botApps.Add(bundle);
            BotRemember.IsChecked = matches || profile.Local;
            if (shortcut != null && !matches) BotDescription.Text += "\n窗口或模型有变化，请重新选择并确认。";
            RefreshBotTargets();
        }
        catch (Exception ex) { ClearDraft(); BotProblem(ex.Message); }
    }
}
