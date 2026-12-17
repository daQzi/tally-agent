using System;
using System.Windows;
using System.Windows.Input;

namespace DingPin.Windows.UI.Windows;

public partial class PrivacyCurtainWindow : Window
{
    public event Action? ExitRequested;

    public PrivacyCurtainWindow()
    {
        InitializeComponent();
    }

    public void ShowAcrossVirtualScreen()
    {
        Left = SystemParameters.VirtualScreenLeft;
        Top = SystemParameters.VirtualScreenTop;
        Width = SystemParameters.VirtualScreenWidth;
        Height = SystemParameters.VirtualScreenHeight;
        Show();
        Activate();
    }

    private void OnKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            ExitRequested?.Invoke();
        }
    }
}
