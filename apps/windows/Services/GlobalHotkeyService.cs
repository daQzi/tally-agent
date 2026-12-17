using System;
using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace DingPin.Windows.Services;

/// <summary>
/// Registers Windows global hotkeys:
/// <c>Ctrl+Alt+P</c> (Visual Window Picker), <c>Ctrl+Alt+R</c> (Top Clothesline Toggle),
/// and <c>Ctrl+Alt+Shift+P</c> (Privacy Curtain).
/// </summary>
public sealed class GlobalHotkeyService : IDisposable
{
    private const int WmHotkey = 0x0312;
    private const uint ModAlt = 0x0001;
    private const uint ModControl = 0x0002;
    private const uint ModShift = 0x0004;
    private const uint ModNoRepeat = 0x4000;
    private const uint VkP = 0x50;
    private const uint VkR = 0x52;

    private const int HotkeyPinId = 0x4401;
    private const int HotkeyPrivacyId = 0x4402;
    private const int HotkeyClotheslineId = 0x4403;

    [DllImport("user32.dll")]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll")]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    private HwndSource? _source;
    private IntPtr _hwnd;

    public event Action? PinRequested;
    public event Action? PrivacyCurtainToggled;
    public event Action? ClotheslineToggled;

    public void Attach(IntPtr windowHandle)
    {
        Detach();
        if (windowHandle == IntPtr.Zero) return;
        _hwnd = windowHandle;
        _source = HwndSource.FromHwnd(windowHandle);
        _source?.AddHook(WndProc);

        RegisterHotKey(_hwnd, HotkeyPinId, ModControl | ModAlt | ModNoRepeat, VkP);
        RegisterHotKey(_hwnd, HotkeyPrivacyId, ModControl | ModAlt | ModShift | ModNoRepeat, VkP);
        RegisterHotKey(_hwnd, HotkeyClotheslineId, ModControl | ModAlt | ModNoRepeat, VkR);
    }

    public void Detach()
    {
        if (_hwnd != IntPtr.Zero)
        {
            UnregisterHotKey(_hwnd, HotkeyPinId);
            UnregisterHotKey(_hwnd, HotkeyPrivacyId);
            UnregisterHotKey(_hwnd, HotkeyClotheslineId);
            _hwnd = IntPtr.Zero;
        }
        if (_source != null)
        {
            _source.RemoveHook(WndProc);
            _source = null;
        }
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmHotkey)
        {
            var id = wParam.ToInt32();
            if (id == HotkeyPinId)
            {
                PinRequested?.Invoke();
                handled = true;
            }
            else if (id == HotkeyPrivacyId)
            {
                PrivacyCurtainToggled?.Invoke();
                handled = true;
            }
            else if (id == HotkeyClotheslineId)
            {
                ClotheslineToggled?.Invoke();
                handled = true;
            }
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        Detach();
        GC.SuppressFinalize(this);
    }
}
