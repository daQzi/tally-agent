using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Styles;
using Microsoft.Win32;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow : Window
{
    private readonly MeetingSettingsStore _settings;
    private readonly DpapiSecretStore _secrets;
    private readonly CloudAccountService _cloudAccount;
    private readonly ListenEngine _listenEngine;

    private CancellationTokenSource? _installing;
    private string _installStatus = string.Empty;
    private bool _isRegister;
    private bool _initializing = true;

    private LocalSpeechModel SelectedModel =>
        ListenModelCombo.SelectedIndex == 1 ? LocalSpeechModel.SenseVoice : LocalSpeechModel.Qwen;

    public MeetingMainWindow(
        MeetingSettingsStore settings,
        DpapiSecretStore secrets,
        CloudAccountService cloudAccount,
        ListenEngine listenEngine)
    {
        InitializeComponent();
        _settings = settings;
        _secrets = secrets;
        _cloudAccount = cloudAccount;
        _listenEngine = listenEngine;

        _listenEngine.StateChanged += () => Dispatcher.BeginInvoke(RefreshListenUi);
        _cloudAccount.StateChanged += () => Dispatcher.BeginInvoke(RefreshAccountUi);

        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyWindowTheme(this, ThemeService.Instance.IsCurrentlyDark);
            ApplyStealthWindowAttribute();
        };
        ThemeService.Instance.ThemeApplied += isDark =>
            Dispatcher.BeginInvoke(() => DwmThemeHelper.ApplyWindowTheme(this, isDark));

        PopulateInitialControls();
        SwitchSection("listen");
        RefreshAccountUi();
        RefreshListenUi();
    }

    private void PopulateInitialControls()
    {
        _initializing = true;
        try
        {
            StealthToggleCheck.IsChecked = _settings.Current.StealthInScreenShare;
            ListenModelCombo.SelectedIndex = _settings.Current.ListenModel == LocalSpeechModel.SenseVoice.Id ? 1 : 0;
            HotwordsBox.Text = _settings.Current.ListenHotwords;
            UseCloudAiCheck.IsChecked = _settings.Current.UseTallyCloudManagedAi;
            AiBaseUrlBox.Text = _settings.Current.Ai.BaseUrl;
            AiModelNameBox.Text = _settings.Current.Ai.ModelName;
            AiApiKeyBox.Password = _secrets.GetSecret("ai_api_key");
            SelectComboTag(AiProviderCombo, _settings.Current.Ai.ChannelName);
            SelectComboTag(AppearanceCombo, _settings.Current.AppearanceMode switch
            {
                AppAppearanceMode.Light => "light",
                AppAppearanceMode.Dark => "dark",
                _ => "system"
            });
            SelectComboTag(LanguageCombo, _settings.Current.LanguageCode);
        }
        finally
        {
            _initializing = false;
        }
    }

    private static void SelectComboTag(ComboBox combo, string tag)
    {
        foreach (ComboBoxItem item in combo.Items)
        {
            if (string.Equals(item.Tag?.ToString(), tag, StringComparison.OrdinalIgnoreCase))
            {
                combo.SelectedItem = item;
                return;
            }
        }
        if (combo.Items.Count > 0) combo.SelectedIndex = 0;
    }

    private void SwitchSection(string section)
    {
        ListenPanel.Visibility = section == "listen" ? Visibility.Visible : Visibility.Collapsed;
        SpeechPanel.Visibility = section == "speech" ? Visibility.Visible : Visibility.Collapsed;
        AiPanel.Visibility = section == "ai" ? Visibility.Visible : Visibility.Collapsed;
        AccountPanel.Visibility = section == "account" ? Visibility.Visible : Visibility.Collapsed;

        foreach (var btn in new[] { NavListenBtn, NavSpeechBtn, NavAiBtn, NavAccountBtn })
        {
            var active = string.Equals(btn.Tag?.ToString(), section, StringComparison.OrdinalIgnoreCase);
            FluidAttachedProps.SetIsActive(btn, active);
        }
    }

    private void OnNavClicked(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is string tag)
            SwitchSection(tag);
    }

    private void ApplyStealthWindowAttribute()
    {
        DwmThemeHelper.SetExcludeFromCapture(this, _settings.Current.StealthInScreenShare);
    }

    private void OnStealthChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.StealthInScreenShare = StealthToggleCheck.IsChecked == true;
        _settings.Save();
        ApplyStealthWindowAttribute();
    }

    private void RefreshAccountUi()
    {
        var showGate = _cloudAccount.RequiresLoginGate;
        CloudLoginGate.Visibility = showGate ? Visibility.Visible : Visibility.Collapsed;
        SidebarPanel.IsEnabled = !showGate;
        MainContent.IsEnabled = !showGate;

        var name = _cloudAccount.User?.DisplayName ?? _cloudAccount.User?.Identifier ?? "未登录";
        SidebarAccountCard.Visibility = _cloudAccount.IsAuthenticated ? Visibility.Visible : Visibility.Collapsed;
        SidebarAccountNameText.Text = name;
        AccountTitleText.Text = _cloudAccount.IsAuthenticated ? $"{name} · 免费版" : "本地离线模式（未登录云端）";
    }

    private void RefreshListenUi()
    {
        var installing = _installing is not null;
        var ready = SelectedModel.Installed;
        HotwordsRow.Visibility = SelectedModel == LocalSpeechModel.Qwen ? Visibility.Visible : Visibility.Collapsed;
        HotwordsBox.IsEnabled = ListenModelCombo.IsEnabled = !_listenEngine.Busy && !installing;
        DownloadModelBtn.Visibility = ImportModelBtn.Visibility = ready && !installing ? Visibility.Collapsed : Visibility.Visible;
        DownloadModelBtn.Content = installing ? "取消安装" : "下载模型";
        ModelStatusText.Text = !string.IsNullOrEmpty(_installStatus)
            ? _installStatus
            : ready ? "模型已就绪，可直接开始听会。" : "尚未下载模型，请先下载或导入本地 ONNX 模型包。";

        var snap = _listenEngine.Snapshot();
        var busy = _listenEngine.Busy;
        var listening = _listenEngine.IsListening;
        var isLiveQa = string.Equals(_settings.Current.ListenMode, "interview", StringComparison.OrdinalIgnoreCase);

        StartSummaryBtn.IsEnabled = !busy;
        StartLiveQaBtn.IsEnabled = !busy;
        StopListenBtn.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        AskNowBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;

        ListenStatusText.Text = busy
            ? $"{(isLiveQa ? "实时解答中" : "会议总结录制中")} · {(_listenEngine.Status.Length > 0 ? _listenEngine.Status : "正在监听")}"
            : (_listenEngine.Status.Length > 0 ? _listenEngine.Status : "尚未开启实时听会，点击上方卡片即可直接开始。");

        var latestCard = snap.Cards.LastOrDefault();
        if (latestCard is not null)
        {
            var body = latestCard.IsStreaming ? "正在生成实时要点…" : latestCard.MarkdownAnswer;
            ListenPreviewText.Text = $"{latestCard.QuestionSummary}\n\n{body}";
        }
        else if (snap.Entries.Count > 0)
        {
            ListenPreviewText.Text = string.Join("\n", snap.Entries.TakeLast(10).Select(ListenEngine.FormatEntry));
        }
        else if (!busy)
        {
            ListenPreviewText.Text = "开始「会议总结」或「实时解答」后，实时转写与 AI 解答要点将自动显示在这里。";
        }
    }

    private void OnStartSummaryClicked(object sender, RoutedEventArgs e) => StartListenMode(isLiveQa: false);
    private void OnStartLiveQaClicked(object sender, RoutedEventArgs e) => StartListenMode(isLiveQa: true);

    private void StartListenMode(bool isLiveQa)
    {
        _settings.Current.ListenMode = isLiveQa ? "interview" : "meeting";
        _settings.Save();
        if (_listenEngine.Busy) return;

        var model = SelectedModel;
        if (!model.Installed)
        {
            ListenStatusText.Text = "尚未安装本地语音转写模型，请先在「本地语音模型」下载或导入模型。";
            SwitchSection("speech");
            return;
        }

        _ = _listenEngine.StartAsync(
            model,
            _settings.Current.ListenHotwords,
            isLiveQa: isLiveQa,
            microphone: true,
            autoFinish: true);
        RefreshListenUi();
    }

    private void OnStopListenClicked(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Busy)
            _listenEngine.Stop(summarize: true);
    }

    private void OnAskNowClicked(object sender, RoutedEventArgs e)
    {
        if (!_listenEngine.IsListening) return;
        _ = _listenEngine.AskCopilotAsync(
            "结合刚刚对话内容，直接给出清晰、可直接口播的回答要点。",
            instruction: "Output concise bullet points in the user's language.");
    }

    private void OnListenModelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        _installStatus = string.Empty;
        _settings.Current.ListenModel = SelectedModel.Id;
        _settings.Save();
        RefreshListenUi();
    }

    private async void OnInstallModelClicked(object sender, RoutedEventArgs e)
    {
        if (_installing is not null) { _installing.Cancel(); return; }
        var model = SelectedModel;
        string? file = null;
        if (sender == ImportModelBtn)
        {
            var dialog = new OpenFileDialog { Title = $"导入 {model.Package}.tar.bz2", Filter = "Sherpa ONNX|*.tar.bz2" };
            if (dialog.ShowDialog(this) != true) return;
            file = dialog.FileName;
        }
        using var cts = new CancellationTokenSource();
        _installing = cts;
        _installStatus = "准备安装模型…";
        RefreshListenUi();
        var progress = new Progress<string>(text => { if (_installing == cts) ModelStatusText.Text = text; });
        try
        {
            await Task.Run(() => model.InstallAsync(file, progress, cts.Token));
            _installStatus = "模型已就绪。";
        }
        catch (OperationCanceledException) { _installStatus = "已取消安装。"; }
        catch (Exception ex) { _installStatus = $"安装失败：{ex.Message}"; }
        finally { _installing = null; RefreshListenUi(); }
    }

    private void OnSaveHotwordsClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.ListenHotwords = HotwordsBox.Text;
        _settings.Save();
        _installStatus = "已保存热词。";
        RefreshListenUi();
    }

    private void OnAiCloudToggleChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.UseTallyCloudManagedAi = UseCloudAiCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnAiProviderChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        AiApiKeyBox.Clear();
        (AiBaseUrlBox.Text, AiModelNameBox.Text) = AiProviderCombo.SelectedIndex switch
        {
            2 => ("http://localhost:11434", ""),
            1 => ("https://api.anthropic.com", ""),
            _ => (AiProviderConfig.DefaultBaseUrl, "gpt-4o-mini")
        };
    }

    private void OnSaveAiClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.Ai.ChannelName = (AiProviderCombo.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "OpenAI-Compatible";
        _settings.Current.Ai.BaseUrl = AiBaseUrlBox.Text.Trim();
        _settings.Current.Ai.ModelName = AiModelNameBox.Text.Trim();
        _settings.Save();
        _secrets.SetSecret("ai_api_key", AiApiKeyBox.Password);
        AiSaveStatusText.Text = "已加密保存";
    }

    private void OnAppearanceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || AppearanceCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.AppearanceMode = item.Tag?.ToString() switch
        {
            "light" => AppAppearanceMode.Light,
            "dark" => AppAppearanceMode.Dark,
            _ => AppAppearanceMode.System
        };
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, _settings.Current.ThemePreset);
        _settings.Save();
    }

    private void OnLanguageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || LanguageCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.LanguageCode = item.Tag?.ToString() ?? "system";
        L10nService.Instance.SetLanguageCode(_settings.Current.LanguageCode);
        _settings.Save();
    }

    private void OnLoginModeChanged(object sender, RoutedEventArgs e)
    {
        if (LoginConfirmRow is null || LoginSubmitBtn is null) return;
        _isRegister = LoginRegisterRadio.IsChecked == true;
        LoginConfirmRow.Visibility = _isRegister ? Visibility.Visible : Visibility.Collapsed;
        LoginSubmitBtn.Content = _isRegister ? "注册并进入 Tally Meeting" : "登录并进入 Tally Meeting";
        LoginStatusText.Text = string.Empty;
    }

    private async void OnSubmitLoginClicked(object sender, RoutedEventArgs e)
    {
        if (_isRegister && LoginConfirmBox.Password != LoginPasswordBox.Password)
        {
            LoginStatusText.Text = "两次输入的密码不一致。";
            return;
        }
        LoginStatusText.Text = _isRegister ? "正在注册账号…" : "正在登录…";
        try
        {
            if (_isRegister)
                await _cloudAccount.RegisterWithPasswordAsync(LoginUserBox.Text, LoginPasswordBox.Password);
            else
                await _cloudAccount.LoginWithPasswordAsync(LoginUserBox.Text, LoginPasswordBox.Password);
            LoginStatusText.Text = string.Empty;
            RefreshAccountUi();
        }
        catch (Exception ex)
        {
            LoginStatusText.Text = ex.Message;
        }
    }

    private async void OnLogoutClicked(object sender, RoutedEventArgs e)
    {
        await _cloudAccount.LogoutAsync();
        RefreshAccountUi();
    }
}
