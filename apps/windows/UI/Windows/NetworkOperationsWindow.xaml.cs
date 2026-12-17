using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.Services.Service;

namespace DingPin.Windows.UI.Windows;

public partial class NetworkOperationsWindow : Window
{
    private readonly Func<Task<string>> _diagnosticLog;
    private L10nService L10n => L10nService.Instance;

    internal NetworkOperationsWindow(Func<Task<string>> diagnosticLog)
    {
        _diagnosticLog = diagnosticLog;
        InitializeComponent();
        SetDraft(DingPinTransportBridge.LoadNetworkOperations());
    }

    private NetworkOperationsSettings Draft => new(CoordBox.Text, RelayBox.Text, TokenBox.Password);

    private void SetDraft(NetworkOperationsSettings settings)
    {
        CoordBox.Text = settings.CoordUrl;
        RelayBox.Text = settings.RelayUrl;
        TokenBox.Password = settings.RelayToken;
    }

    private void OnDraftEdited(object sender, RoutedEventArgs e)
    {
        if (StatusText is not null) StatusText.Text = "";
    }

    private void OnRestoreClicked(object sender, RoutedEventArgs e) =>
        SetDraft(DingPinTransportBridge.GetDefaultNetworkOperations());

    private async void OnCheckClicked(object sender, RoutedEventArgs e)
    {
        var checkedDraft = Draft;
        CheckButton.IsEnabled = false;
        CheckingProgress.Visibility = Visibility.Visible;
        StatusText.Text = "";
        try
        {
            var result = await Task.Run(() => DingPinTransportBridge.CheckNetworkOperations(checkedDraft));
            if (checkedDraft != Draft) return;
            if (result < 0)
            {
                StatusText.Text = L10n[result == -3 ? "ops.network.invalid" : "ops.network.test_failed"];
                return;
            }
            var coord = L10n[(result & 1) != 0 ? "ops.network.reachable" : "ops.network.unreachable"];
            var relay = L10n[(result & 2) != 0 ? "ops.network.reachable" : "ops.network.unreachable"];
            StatusText.Text = $"{L10n["ops.network.coord"]} · {coord}\n{L10n["ops.network.relay"]} · {relay}";
        }
        finally
        {
            CheckButton.IsEnabled = true;
            CheckingProgress.Visibility = Visibility.Collapsed;
        }
    }

    private void OnSaveClicked(object sender, RoutedEventArgs e)
    {
        var result = DingPinTransportBridge.SaveNetworkOperations(Draft);
        StatusText.Text = result switch
        {
            0 when WindowsServiceManager.QueryStatus() == DingPinServiceStatus.Running => L10n["ops.network.saved_service"],
            0 => L10n["ops.network.saved"],
            -3 => L10n["ops.network.invalid"],
            _ => L10n["ops.network.save_failed"]
        };
    }

    private void OnDiagnosticsClicked(object sender, RoutedEventArgs e) => DialogResult = true;

    private async void OnExportClicked(object sender, RoutedEventArgs e)
    {
        var save = new Microsoft.Win32.SaveFileDialog
        {
            FileName = $"Tally-Diagnostics-{DateTime.Now:yyyy-MM-dd-HHmmss}.txt",
            DefaultExt = ".txt",
            Filter = "Text (*.txt)|*.txt"
        };
        if (save.ShowDialog(this) != true) return;
        var button = (System.Windows.Controls.Button)sender;
        button.IsEnabled = false;
        try
        {
            var log = await _diagnosticLog();
            await File.WriteAllTextAsync(save.FileName, log);
            StatusText.Text = L10n["ops.network.exported"];
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            StatusText.Text = L10n["ops.network.export_failed"];
        }
        finally
        {
            button.IsEnabled = true;
        }
    }
}
