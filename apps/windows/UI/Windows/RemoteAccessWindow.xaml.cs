using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Windows;

public partial class RemoteAccessWindow : Window
{
    [DllImport("user32.dll")]
    private static extern bool SetWindowDisplayAffinity(IntPtr hwnd, uint affinity);

    public event Action? StopRequested;
    private RemoteAccessState? _lastPresentedState;

    public RemoteAccessWindow()
    {
        InitializeComponent();
        SourceInitialized += (_, _) => SetWindowDisplayAffinity(new WindowInteropHelper(this).Handle, 0x11);
    }

    public void Present(RemoteAccessState state)
    {
        if (IsVisible && Equals(_lastPresentedState, state)) return;
        var privacyEntered = state.Privacy && _lastPresentedState?.Privacy != true;
        _lastPresentedState = state;
        var strings = L10nService.Instance;
        Device.Visibility = state.Privacy ? Visibility.Collapsed : Visibility.Visible;
        Device.Text = state.Privacy ? "" : string.IsNullOrWhiteSpace(state.Device) ? strings["remote.access.unknown"] : state.Device;
        var target = state.Target == RemoteHostController.FullDesktopBundleId ? strings["remote.access.desktop"] : state.Target;
        Detail.Text = state.Privacy || string.IsNullOrEmpty(target) ? strings["remote.access.connected"] :
            strings.Format(state.AllowsControl ? "remote.access.control" : "remote.access.view", target);
        Left = SystemParameters.WorkArea.Right - Width - 14;
        Top = SystemParameters.WorkArea.Top + 14;
        if (!IsVisible) Show();
        if (privacyEntered) { Topmost = false; Topmost = true; }
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        // Alt+F4 must not dismiss a live connection's only visible control.
        if (IsVisible && !Dispatcher.HasShutdownStarted) e.Cancel = true;
        base.OnClosing(e);
    }

    private void OnStop(object sender, RoutedEventArgs e) => StopRequested?.Invoke();
}
