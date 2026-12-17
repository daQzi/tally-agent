using System.Windows;
using System.Windows.Media;

namespace DingPin.Windows.UI.Controls;

/// Stationary grain placeholder kept for XAML compatibility; Cloud Slate renders clean smooth surfaces.
public sealed class BrushedGrain : FrameworkElement
{
    protected override void OnRender(DrawingContext dc)
    {
    }
}
