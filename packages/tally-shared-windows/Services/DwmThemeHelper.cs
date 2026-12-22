using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace DingPin.Windows.Services;

public static class DwmThemeHelper
{
    private const int DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1 = 19;
    private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
    private const int DWMWCP_ROUND = 2;
    private const int GWL_EXSTYLE = -20;
    private const long WS_EX_TOOLWINDOW = 0x00000080L;
    private const long WS_EX_TRANSPARENT = 0x00000020L;
    private const long WS_EX_NOACTIVATE = 0x08000000L;
    private const uint WDA_NONE = 0x00000000;
    private const uint WDA_EXCLUDEFROMCAPTURE = 0x00000011;

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern IntPtr GetWindowLongPtr64(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    private static extern int GetWindowLong32(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static extern IntPtr SetWindowLongPtr64(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongW")]
    private static extern int SetWindowLong32(IntPtr hWnd, int nIndex, int dwNewLong);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowDisplayAffinity(IntPtr hwnd, uint dwAffinity);

    public static void ApplyWindowTheme(Window window, bool isDark)
    {
        try
        {
            var hwnd = new WindowInteropHelper(window).Handle;
            if (hwnd == IntPtr.Zero) return;

            var darkFlag = isDark ? 1 : 0;
            if (DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref darkFlag, sizeof(int)) != 0)
            {
                _ = DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE_BEFORE_20H1, ref darkFlag, sizeof(int));
            }

            var cornerPref = DWMWCP_ROUND;
            _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref cornerPref, sizeof(int));
        }
        catch
        {
            // Ignore on older Windows SKUs that do not implement newer DWM attributes.
        }
    }

    public static void SetExcludeFromCapture(Window window, bool excludeFromCapture)
    {
        try
        {
            var hwnd = new WindowInteropHelper(window).Handle;
            if (hwnd == IntPtr.Zero) return;
            _ = SetWindowDisplayAffinity(hwnd, excludeFromCapture ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE);
        }
        catch
        {
            // Ignore on OS SKUs where display affinity is restricted.
        }
    }

    public static void ApplyFloatingOverlayAttributes(Window window, bool excludeFromCapture = false, bool clickThrough = false) =>
        ApplyFloatingOverlayAttributes(new WindowInteropHelper(window).Handle, excludeFromCapture, clickThrough);

    internal static void ApplyFloatingOverlayAttributes(IntPtr hwnd, bool excludeFromCapture, bool clickThrough = false)
    {
        try
        {
            if (hwnd == IntPtr.Zero) return;

            if (IntPtr.Size == 8)
            {
                var exStyle = GetWindowLongPtr64(hwnd, GWL_EXSTYLE).ToInt64();
                exStyle |= WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | (clickThrough ? WS_EX_TRANSPARENT : 0);
                _ = SetWindowLongPtr64(hwnd, GWL_EXSTYLE, new IntPtr(exStyle));
            }
            else
            {
                var exStyle = GetWindowLong32(hwnd, GWL_EXSTYLE);
                exStyle |= unchecked((int)(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | (clickThrough ? WS_EX_TRANSPARENT : 0)));
                _ = SetWindowLong32(hwnd, GWL_EXSTYLE, exStyle);
            }

            _ = SetWindowDisplayAffinity(hwnd, excludeFromCapture ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE);
        }
        catch
        {
            // Ignore on OS SKUs where display affinity is restricted.
        }
    }
}
