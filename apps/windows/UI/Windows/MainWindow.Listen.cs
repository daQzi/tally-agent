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
    }
}
