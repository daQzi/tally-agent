using System.Windows;
using System.Windows.Controls;
using DingPin.Windows.Services;
using Microsoft.Win32;

namespace DingPin.Windows.UI.Windows;

public partial class MainWindow
{
    private CancellationTokenSource? _installing;
    private string _installStatus = "";
    private LocalSpeechModel SelectedModel => ListenModel.SelectedIndex == 1 ? LocalSpeechModel.SenseVoice : LocalSpeechModel.Qwen;

    private void OnListenModelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ListenTermsRow == null) return;
        _installStatus = "";
        ListenTermsRow.Visibility = SelectedModel == LocalSpeechModel.Qwen ? Visibility.Visible : Visibility.Collapsed;
        if (_settings.Current.ListenModel != SelectedModel.Id)
        {
            _settings.Current.ListenModel = SelectedModel.Id;
            _settings.Save();
        }
        RefreshListenView();
    }

    private async void OnInstallListenModel(object sender, RoutedEventArgs e)
    {
        if (_installing != null) { _installing.Cancel(); return; }
        var model = SelectedModel;
        string? file = null;
        if (sender == ListenImport)
        {
            var dialog = new OpenFileDialog { Title = $"导入 {model.Package}.tar.bz2", Filter = "Sherpa ONNX|*.tar.bz2" };
            if (dialog.ShowDialog(this) != true) return;
            file = dialog.FileName;
        }
        using var cts = new CancellationTokenSource();
        _installing = cts;
        _installStatus = "准备安装模型…";
        RefreshListenView();
        var progress = new Progress<string>(text => { if (_installing == cts) ListenStatusSummary.Text = text; });
        try
        {
            await Task.Run(() => model.InstallAsync(file, progress, cts.Token));
            _installStatus = "模型已就绪。";
        }
        catch (OperationCanceledException) { _installStatus = "已取消安装。"; }
        catch (Exception ex) { _installStatus = $"安装失败：{ex.Message} 可从 GitHub 下载 {model.Package}.tar.bz2 后导入。"; }
        finally { _installing = null; RefreshListenView(); }
    }

    private void SaveBotTerms(object sender, RoutedEventArgs e)
    {
        _settings.Current.ListenHotwords = ListenTerms.Text;
        _settings.Save(); _installStatus = "已保存热词。"; RefreshListenView();
    }

    private void RefreshListenView()
    {
        var installing = _installing != null;
        var ready = SelectedModel.Installed;
        ListenTerms.IsEnabled = ListenModel.IsEnabled = !_listenEngine.Busy && !installing;
        ListenDownload.Visibility = ListenImport.Visibility = ready && !installing ? Visibility.Collapsed : Visibility.Visible;
        ListenDownload.Content = installing ? "取消安装" : "下载模型";
        ListenDownload.ToolTip = SelectedModel.DownloadUrl;
        ListenImport.IsEnabled = !installing;
        ListenStatusSummary.Text = !string.IsNullOrEmpty(_installStatus) ? _installStatus : ready ? "模型已就绪。" : "请先下载或导入所选模型。";

        if (ListenWorkspaceStatusText == null) return;
        var snap = _listenEngine.Snapshot();
        var busy = _listenEngine.Busy;
        var listening = _listenEngine.IsListening;
        var isLiveQa = string.Equals(_settings.Current.ListenMode, "interview", StringComparison.OrdinalIgnoreCase);

        StartSummaryBtn.IsEnabled = !busy;
        StartLiveQaBtn.IsEnabled = !busy;
        StopListenWorkspaceBtn.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        AskLiveQaNowBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;

        ListenWorkspaceStatusText.Text = busy
            ? $"{(isLiveQa ? "实时解答中" : "会议总结录制中")} · {(_listenEngine.Status.Length > 0 ? _listenEngine.Status : "正在监听")}"
            : (_listenEngine.Status.Length > 0 ? _listenEngine.Status : "尚未开启实时听会，点击上方卡片即可直接开始。");

        var latestCard = snap.Cards.LastOrDefault();
        if (latestCard != null)
        {
            var body = latestCard.IsStreaming ? "正在生成实时要点…" : latestCard.MarkdownAnswer;
            ListenLivePreviewText.Text = $"{latestCard.QuestionSummary}\n\n{body}";
        }
        else if (snap.Entries.Count > 0)
        {
            ListenLivePreviewText.Text = string.Join("\n", snap.Entries.TakeLast(6).Select(ListenEngine.FormatEntry));
        }
        else if (!busy)
        {
            ListenLivePreviewText.Text = "开始「会议总结」或「实时解答」后，实时转写与 AI 解答要点将自动显示在这里。";
        }
    }
}
