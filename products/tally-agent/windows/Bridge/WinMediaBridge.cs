using System;
using System.Runtime.InteropServices;
using System.Threading;

namespace DingPin.Windows.Bridge;

/// <summary>
/// Managed P/Invoke wrapper for <c>dingpin_win_media.dll</c> (Win32 capture, Media Foundation H.264, WASAPI loopback & SendInput).
/// </summary>
public static class WinMediaBridge
{
    private const string NativeDll = "dingpin_win_media.dll";
    public const int DP_CAPTURE_UNCHANGED = 1;

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void AudioLoopbackCallback(
        IntPtr userCtx,
        byte channels,
        uint sampleRate,
        ulong timestampUs,
        IntPtr pcmData,
        int dataLen);

    [DllImport(NativeDll, EntryPoint = "dp_win_list_windows", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_list_windows(byte[] outJson, int outCap);

    [DllImport(NativeDll, EntryPoint = "dp_win_get_foreground_hwnd", CallingConvention = CallingConvention.Cdecl)]
    public static extern ulong dp_win_get_foreground_hwnd();

    [DllImport(NativeDll, EntryPoint = "dp_win_capture_window_bgra", CallingConvention = CallingConvention.Cdecl)]
    private static extern int CaptureWindowNative(
        ulong hwndVal,
        byte[] outBgra,
        int maxBytes,
        out int outW,
        out int outH,
        ref ulong outHash);

    [DllImport(NativeDll, EntryPoint = "dp_win_capture_desktop_bgra", CallingConvention = CallingConvention.Cdecl)]
    private static extern int CaptureDesktopNative(
        byte[] outBgra,
        int maxBytes,
        out int outW,
        out int outH,
        ref ulong outHash);

    public const int DP_CAPTURE_WINDOW_GONE = -7;
    private const int IdleTrimMs = 5000;
    private static int _trimScheduled;
    private static readonly Timer TrimTimer = new(_ =>
    {
        Interlocked.Exchange(ref _trimScheduled, 0);
        try
        {
            if (dp_win_trim_capture_cache(IdleTrimMs) != 0) ScheduleTrim();
        }
        catch (EntryPointNotFoundException) { } // Older native bridge.
    }, null, Timeout.Infinite, Timeout.Infinite);

    [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
    private static extern int dp_win_trim_capture_cache(uint idleMs);

    private static void ScheduleTrim()
    {
        if (Interlocked.Exchange(ref _trimScheduled, 1) == 0) TrimTimer.Change(IdleTrimMs, Timeout.Infinite);
    }

    public static int dp_win_capture_window_bgra(ulong hwndVal, byte[] outBgra, int maxBytes, out int outW, out int outH, ref ulong outHash)
    {
        var result = CaptureWindowNative(hwndVal, outBgra, maxBytes, out outW, out outH, ref outHash);
        ScheduleTrim();
        return result;
    }

    public static int dp_win_capture_desktop_bgra(byte[] outBgra, int maxBytes, out int outW, out int outH, ref ulong outHash)
    {
        var result = CaptureDesktopNative(outBgra, maxBytes, out outW, out outH, ref outHash);
        ScheduleTrim();
        return result;
    }

    internal static int CaptureWindow(ulong hwnd, ref byte[] scratch, out int w, out int h, ref ulong hash)
    {
        var rc = dp_win_capture_window_bgra(hwnd, scratch, scratch.Length, out w, out h, ref hash);
        const int maxPixels = 3840 * 2160;
        if (rc != -2 || scratch.Length >= maxPixels * 4) return rc;
        var pixels = w > 0 && h > 0 ? (long)w * h : maxPixels;
        if (pixels > maxPixels || pixels * 4 <= scratch.Length) return rc;
        scratch = GC.AllocateUninitializedArray<byte>((int)pixels * 4);
        return dp_win_capture_window_bgra(hwnd, scratch, scratch.Length, out w, out h, ref hash);
    }

    [DllImport(NativeDll, EntryPoint = "dp_win_encoder_create", CallingConvention = CallingConvention.Cdecl)]
    public static extern IntPtr dp_win_encoder_create(int width, int height, int fps, int bitrateKbps);

    [DllImport(NativeDll, EntryPoint = "dp_win_encoder_encode_bgra", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_encoder_encode_bgra(
        IntPtr enc,
        byte[] bgraData,
        int width,
        int height,
        int forceKeyframe,
        ulong timestampUs,
        byte[] outAnnexB,
        int maxOutBytes,
        out int outLen,
        out int outIsKeyframe);

    [DllImport(NativeDll, EntryPoint = "dp_win_encoder_set_bitrate", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_encoder_set_bitrate(IntPtr enc, int bitrateKbps);

    [DllImport(NativeDll, EntryPoint = "dp_win_encoder_destroy", CallingConvention = CallingConvention.Cdecl)]
    public static extern void dp_win_encoder_destroy(IntPtr enc);

    [DllImport(NativeDll, EntryPoint = "dp_win_audio_start_loopback", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_audio_start_loopback(AudioLoopbackCallback cb, IntPtr userCtx);

    [DllImport(NativeDll, EntryPoint = "dp_win_audio_stop", CallingConvention = CallingConvention.Cdecl)]
    public static extern void dp_win_audio_stop();

    [DllImport(NativeDll, EntryPoint = "dp_win_set_topmost", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_set_topmost(ulong hwndVal, int topmost);

    [DllImport(NativeDll, EntryPoint = "dp_win_resize_window", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_resize_window(ulong hwndVal, int width, int height);

    [DllImport(NativeDll, EntryPoint = "dp_win_set_keep_awake", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_set_keep_awake(int enabled);

    [DllImport(NativeDll, EntryPoint = "dp_win_lock_workstation", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_lock_workstation();

    [DllImport(NativeDll, EntryPoint = "dp_win_inject_mouse", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_inject_mouse(
        ulong hwndVal,
        float nx,
        float ny,
        byte eventType,
        uint button,
        uint clickCount,
        uint modifiers);

    [DllImport(NativeDll, EntryPoint = "dp_win_inject_scroll", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_inject_scroll(
        ulong hwndVal,
        float nx,
        float ny,
        float deltaX,
        float deltaY,
        uint modifiers);

    [DllImport(NativeDll, EntryPoint = "dp_win_inject_key", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_inject_key(
        ulong hwndVal,
        uint keyCode,
        int isDown,
        int isRepeat,
        uint modifiers);

    [DllImport(NativeDll, EntryPoint = "dp_win_inject_text", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_inject_text(ulong hwndVal, IntPtr utf8TextPtr);

    [DllImport(NativeDll, EntryPoint = "dp_win_is_secure_desktop_active", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_is_secure_desktop_active();

    [DllImport(NativeDll, EntryPoint = "dp_win_send_sas", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_send_sas();

    [DllImport(NativeDll, EntryPoint = "dp_win_get_window_placement_info", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_get_window_placement_info(
        ulong hwndVal,
        out int outX,
        out int outY,
        out int outW,
        out int outH,
        out int outIsMinimized,
        out int outIsMaximized,
        out int outWorkX,
        out int outWorkY,
        out int outWorkW,
        out int outWorkH);

    [DllImport(NativeDll, EntryPoint = "dp_win_set_window_rect", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_set_window_rect(
        ulong hwndVal,
        int x,
        int y,
        int width,
        int height,
        int restoreIfMinimized);

    [DllImport(NativeDll, EntryPoint = "dp_win_inject_scroll_phased", CallingConvention = CallingConvention.Cdecl)]
    public static extern int dp_win_inject_scroll_phased(
        ulong hwndVal,
        float nx,
        float ny,
        float deltaX,
        float deltaY,
        int isContinuous,
        uint modifiers,
        uint scrollPhase,
        uint momentumPhase);
}
