using System;
using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace DingPin.Windows.Services;

/// <summary>
/// Registers Windows global hotkeys:
/// <c>Ctrl+Alt+P</c> (Bring Tally Agent workspace forward),
/// <c>Ctrl+Alt+H</c> (Show/Hide desktop capsule),
/// and <c>Ctrl+Alt+Shift+P</c> (Privacy Curtain toggle).
/// </summary>
public sealed class GlobalHotkeyService : IDisposable
{
    private const int WmHotkey = 0x0312;
    private const uint ModAlt = 0x0001;
    private const uint ModControl = 0x0002;
    private const uint ModShift = 0x0004;
    private const uint ModNoRepeat = 0x4000;
    private const uint VkH = 0x48;
    private const uint VkP = 0x50;

    private const int HotkeyWorkspaceId = 0x4401;
    private const int HotkeyPrivacyId = 0x4402;
    private const int HotkeyCapsuleId = 0x4403;

    [DllImport("user32.dll")]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll")]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    private HwndSource? _source;
    private IntPtr _hwnd;

    public event Action? OpenWorkspaceRequested;
    public event Action? CapsuleToggled;
    public event Action? PrivacyCurtainToggled;

    public void Attach(IntPtr windowHandle)
    {
        Detach();
        if (windowHandle == IntPtr.Zero) return;
        _hwnd = windowHandle;
        _source = HwndSource.FromHwnd(windowHandle);
        _source?.AddHook(WndProc);

        RegisterHotKey(_hwnd, HotkeyWorkspaceId, ModControl | ModAlt | ModNoRepeat, VkP);
        RegisterHotKey(_hwnd, HotkeyCapsuleId, ModControl | ModAlt | ModNoRepeat, VkH);
        RegisterHotKey(_hwnd, HotkeyPrivacyId, ModControl | ModAlt | ModShift | ModNoRepeat, VkP);
    }

    public void Detach()
    {
        if (_hwnd != IntPtr.Zero)
        {
            UnregisterHotKey(_hwnd, HotkeyWorkspaceId);
            UnregisterHotKey(_hwnd, HotkeyCapsuleId);
            UnregisterHotKey(_hwnd, HotkeyPrivacyId);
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
            if (id == HotkeyWorkspaceId)
            {
                OpenWorkspaceRequested?.Invoke();
                handled = true;
            }
            else if (id == HotkeyCapsuleId)
            {
                CapsuleToggled?.Invoke();
                handled = true;
            }
            else if (id == HotkeyPrivacyId)
            {
                PrivacyCurtainToggled?.Invoke();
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
