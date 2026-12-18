using System;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using DingPin.Windows.Services;

namespace DingPin.Windows.UI.Controls;

public partial class LaunchIntroOverlay : System.Windows.Controls.UserControl
{
    private bool _started;
    private bool _completed;
    private DispatcherTimer? _staticSceneTimer;

    public event Action? Finished;

    public LaunchIntroOverlay()
    {
        InitializeComponent();
    }

    public void Play()
    {
        if (_started || _completed || !IsVisible) return;
        _started = true;
        if (!SystemParameters.ClientAreaAnimation)
        {
            Camera.Progress = 1;
            _staticSceneTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(700) };
            _staticSceneTimer.Tick += (_, _) => CompleteNow();
            _staticSceneTimer.Start();
            return;
        }

        var motion = TimeSpan.FromMilliseconds(BrushedReelTokens.LaunchMs - BrushedReelTokens.LaunchFadeMs);
        Camera.BeginAnimation(LaunchCamera.ProgressProperty, new DoubleAnimation(0, 1, motion));
        var fadeOut = new DoubleAnimation(1, 0, TimeSpan.FromMilliseconds(BrushedReelTokens.LaunchFadeMs))
        {
            BeginTime = motion
        };
        fadeOut.Completed += (_, _) =>
        {
            if (_started) CompleteNow();
        };
        BeginAnimation(OpacityProperty, fadeOut);
    }

    public void ResetWhileHidden()
    {
        if (!_started || _completed) return;
        _started = false;
        StopAnimations();
    }

    public void DismissIfEsc(Key key)
    {
        if (key == Key.Escape) CompleteNow();
    }

    private void OnSurfaceClicked(object sender, MouseButtonEventArgs e)
    {
        CompleteNow();
    }

    private void OnSkipClicked(object sender, RoutedEventArgs e) => CompleteNow();

    private void CompleteNow()
    {
        if (_completed) return;
        _completed = true;
        StopAnimations();
        Visibility = Visibility.Collapsed;
        Finished?.Invoke();
    }

    private void StopAnimations()
    {
        _staticSceneTimer?.Stop();
        _staticSceneTimer = null;
        BeginAnimation(OpacityProperty, null);
        Camera.BeginAnimation(LaunchCamera.ProgressProperty, null);
        Camera.Progress = 0;
    }
}
