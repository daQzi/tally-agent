using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;

namespace DingPin.Windows.Bridge;

/// <summary>
/// Managed P/Invoke bridge over <c>dingpin_transport.dll</c> matching
/// <c>third_party/openuu/crates/openuu-core/include/openuu_core.h</c>.
/// </summary>
public sealed class DingPinTransportBridge : IDisposable
{
    private const string NativeDll = "dingpin_transport.dll";

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void ControlCallback(IntPtr userCtx, IntPtr eventJsonPtr);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void VideoCallback(
        IntPtr userCtx,
        byte codec,
        byte flags,
        uint windowId,
        ulong timestampUs,
        ushort width,
        ushort height,
        IntPtr dataPtr,
        nuint dataLen);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate void StatusCallback(IntPtr userCtx, IntPtr statusPtr);

    private static class Native
    {
        [DllImport(NativeDll, EntryPoint = "openuu_set_app_dirs", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_set_app_dirs(IntPtr configDir, IntPtr cacheDir);

        [DllImport(NativeDll, EntryPoint = "openuu_runtime_create_with_dir", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_runtime_create_with_dir(IntPtr deviceName, IntPtr configDir);

        [DllImport(NativeDll, EntryPoint = "openuu_runtime_destroy", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void openuu_runtime_destroy(IntPtr rt);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern ushort openuu_start_host_with_modes(
            IntPtr rt,
            ushort bindPort,
            [MarshalAs(UnmanagedType.I1)] bool allowDingPin,
            [MarshalAs(UnmanagedType.I1)] bool allowTailscale,
            byte[] outPinBuf,
            nuint outPinBufLen,
            ControlCallback onControl,
            VideoCallback onVideo,
            StatusCallback onStatus,
            IntPtr userCtx);

        [DllImport(NativeDll, EntryPoint = "openuu_stop_host", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void openuu_stop_host(IntPtr rt);

        [DllImport(NativeDll, EntryPoint = "openuu_disconnect", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void openuu_disconnect(IntPtr rt);

        [DllImport(NativeDll, EntryPoint = "openuu_get_identity_json", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_get_identity_json(IntPtr rt);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_get_managed_wan_config_json();

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_get_cloud_config_json();

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_cloud_http_request_json(IntPtr requestJson);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_verify_ed25519_b64(IntPtr pubkeyB64, IntPtr payloadB64, IntPtr sigB64);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_set_runtime_relay_auth_json(IntPtr rt, IntPtr json);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_get_network_override_json(IntPtr configDir);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_set_network_override_json(IntPtr configDir, IntPtr json);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_check_network_endpoints(IntPtr json);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_fetch_selfhosted_bootstrap_json(IntPtr coordUrl);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_get_tailscale_addresses_json();

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_check_app_update_json(IntPtr request);

        [DllImport(NativeDll, EntryPoint = "openuu_notify_network_change", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void openuu_notify_network_change(IntPtr rt);

        [DllImport(NativeDll, EntryPoint = "openuu_generate_access_code", CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr openuu_generate_access_code([MarshalAs(UnmanagedType.I1)] bool strongAlphanumeric);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_video_encode_budget(IntPtr rt, uint windowId, out uint maxKbps);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_set_video_unlimited_direct(IntPtr rt, [MarshalAs(UnmanagedType.I1)] bool enabled);

        [DllImport(NativeDll, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_set_remote_tools_policy(
            IntPtr rt,
            [MarshalAs(UnmanagedType.I1)] bool allowFiles,
            [MarshalAs(UnmanagedType.I1)] bool allowTerminal,
            IntPtr restrictedRootUtf8);

        [DllImport(NativeDll, EntryPoint = "openuu_send_video_frame", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_video_frame(
            IntPtr rt,
            byte codec,
            byte flags,
            uint windowId,
            ulong timestampUs,
            ushort width,
            ushort height,
            byte[] data,
            nuint dataLen);

        [DllImport(NativeDll, EntryPoint = "openuu_send_audio_frame", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_audio_frame(
            IntPtr rt,
            byte codec,
            byte flags,
            byte channels,
            uint sampleRate,
            ulong timestampUs,
            byte[] data,
            nuint dataLen);

        [DllImport(NativeDll, EntryPoint = "openuu_send_cursor_update", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_cursor_update(
            IntPtr rt,
            IntPtr kind,
            IntPtr pngData,
            nuint pngLen,
            float hotspotX,
            float hotspotY);

        [DllImport(NativeDll, EntryPoint = "openuu_send_window_topology_json", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_window_topology_json(IntPtr rt, IntPtr windowsJson);

        [DllImport(NativeDll, EntryPoint = "openuu_send_clipboard_text", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_clipboard_text(IntPtr rt, IntPtr contentHash, IntPtr utf8Text);

        [DllImport(NativeDll, EntryPoint = "openuu_send_notification", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_notification(
            IntPtr rt,
            IntPtr appBundleId,
            IntPtr title,
            IntPtr subtitle,
            IntPtr body,
            ulong timestampMs);

        [DllImport(NativeDll, EntryPoint = "openuu_send_dingpin_ext", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_dingpin_ext(IntPtr rt, IntPtr kind, IntPtr payloadJson);

        [DllImport(NativeDll, EntryPoint = "openuu_send_app_list_json", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_app_list_json(IntPtr rt, IntPtr appsJson);

        [DllImport(NativeDll, EntryPoint = "openuu_free_string", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void openuu_free_string(IntPtr ptr);

        [DllImport(NativeDll, EntryPoint = "openuu_update_host_diag_state", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_update_host_diag_state(
            IntPtr rt,
            uint activeStreams,
            uint targetFps,
            [MarshalAs(UnmanagedType.I1)] bool dynamicResEnabled,
            [MarshalAs(UnmanagedType.I1)] bool hasScreenPermission,
            [MarshalAs(UnmanagedType.I1)] bool hasInputPermission);

        [DllImport(NativeDll, EntryPoint = "openuu_diagnose_active_session", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_diagnose_active_session(
            IntPtr rt,
            StatusCallback onProgress,
            StatusCallback onResult,
            IntPtr userCtx);

        [DllImport(NativeDll, EntryPoint = "openuu_diagnose_target", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_diagnose_target(
            IntPtr rt,
            IntPtr target,
            ushort defaultPort,
            IntPtr pin,
            StatusCallback onProgress,
            StatusCallback onResult,
            IntPtr userCtx);

        [DllImport(NativeDll, EntryPoint = "openuu_cancel_diagnosis", CallingConvention = CallingConvention.Cdecl)]
        internal static extern void openuu_cancel_diagnosis(IntPtr rt);

        [DllImport(NativeDll, EntryPoint = "openuu_send_scroll_event_phased", CallingConvention = CallingConvention.Cdecl)]
        internal static extern int openuu_send_scroll_event_phased(
            IntPtr rt,
            uint windowId,
            float x,
            float y,
            float deltaX,
            float deltaY,
            [MarshalAs(UnmanagedType.I1)] bool isContinuous,
            uint modifiers,
            uint scrollPhase,
            uint momentumPhase);
    }

    private IntPtr _runtime = IntPtr.Zero;
    private readonly ControlCallback _pinnedControlCb;
    private readonly VideoCallback _pinnedVideoCb;
    private readonly StatusCallback _pinnedStatusCb;
    private readonly StatusCallback _pinnedDiagProgressCb;
    private readonly StatusCallback _pinnedDiagResultCb;
    private Action<string>? _activeDiagProgressHandler;
    private Action<string>? _activeDiagResultHandler;
    private bool _disposed;
    private bool _hasVideoBudget = true;
    private bool _hasVideoUnlimited = true;
    private bool _hasRemoteToolsPolicy = true;

    public event Action<string>? ControlEventReceived;
    public event Action<string>? StatusChanged;

    public bool IsNativeAvailable { get; private set; }

    public DingPinTransportBridge(string? deviceName = null)
    {
        _pinnedControlCb = OnNativeControl;
        _pinnedVideoCb = OnNativeVideo;
        _pinnedStatusCb = OnNativeStatus;
        _pinnedDiagProgressCb = OnNativeDiagProgress;
        _pinnedDiagResultCb = OnNativeDiagResult;

        try
        {
            var localRoot = Services.Service.ServicePathsAndConfig.ResolveTransportDataDir();
            var cfgDir = Path.Combine(localRoot, "config");
            var cacheDir = Path.Combine(localRoot, "cache");
            Directory.CreateDirectory(cfgDir);
            Directory.CreateDirectory(cacheDir);

            var name = string.IsNullOrWhiteSpace(deviceName)
                ? Environment.MachineName
                : deviceName.Trim();

            WithUtf8(cfgDir, cfgPtr =>
                WithUtf8(cacheDir, cachePtr =>
                {
                    Native.openuu_set_app_dirs(cfgPtr, cachePtr);
                    return 0;
                }));

            _runtime = WithUtf8(name, namePtr =>
                WithUtf8(cfgDir, cfgPtr => Native.openuu_runtime_create_with_dir(namePtr, cfgPtr)));

            IsNativeAvailable = _runtime != IntPtr.Zero;
        }
        catch (DllNotFoundException)
        {
            IsNativeAvailable = false;
            _runtime = IntPtr.Zero;
        }
        catch (EntryPointNotFoundException)
        {
            IsNativeAvailable = false;
            _runtime = IntPtr.Zero;
        }
    }

    public (ushort BoundPort, string Pin)? StartHost(ushort preferredPort, string preferredPin, bool allowDingPin, bool allowTailscale)
    {
        if (_runtime == IntPtr.Zero) return null;
        var pinBuf = new byte[Math.Max(16, Encoding.UTF8.GetByteCount(preferredPin) + 1)];
        Encoding.UTF8.GetBytes(preferredPin.AsSpan(), pinBuf.AsSpan());
        var port = Native.openuu_start_host_with_modes(
            _runtime,
            preferredPort,
            allowDingPin,
            allowTailscale,
            pinBuf,
            (nuint)pinBuf.Length,
            _pinnedControlCb,
            _pinnedVideoCb,
            _pinnedStatusCb,
            IntPtr.Zero);
        if (port == 0) return null;
        var nul = Array.IndexOf(pinBuf, (byte)0);
        var pin = Encoding.UTF8.GetString(pinBuf, 0, nul >= 0 ? nul : pinBuf.Length);
        return (port, pin);
    }

    public void StopHost()
    {
        if (_runtime == IntPtr.Zero) return;
        Native.openuu_stop_host(_runtime);
    }

    public void Disconnect()
    {
        if (_runtime == IntPtr.Zero) return;
        Native.openuu_disconnect(_runtime);
    }

    public string? GetIdentityJson()
    {
        if (_runtime == IntPtr.Zero) return null;
        var ptr = Native.openuu_get_identity_json(_runtime);
        if (ptr == IntPtr.Zero) return null;
        try
        {
            return Marshal.PtrToStringUTF8(ptr);
        }
        finally
        {
            Native.openuu_free_string(ptr);
        }
    }

    public static string? GetManagedNetworkEndpointsJson()
    {
        try
        {
            var ptr = Native.openuu_get_managed_wan_config_json();
            if (ptr == IntPtr.Zero) return null;
            try { return Marshal.PtrToStringUTF8(ptr); }
            finally { Native.openuu_free_string(ptr); }
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return null;
        }
    }

    internal static Models.NetworkOperationsSettings GetDefaultNetworkOperations()
    {
        var json = GetManagedNetworkEndpointsJson();
        var defaults = json is null ? null : System.Text.Json.JsonSerializer.Deserialize<Models.ManagedNetworkEndpoints>(json);
        return new(defaults?.CoordUrl ?? "", defaults?.RelayUrl ?? "");
    }

    private static string NetworkConfigDirectory =>
        Path.Combine(Services.Service.ServicePathsAndConfig.ResolveTransportDataDir(), "config");

    internal static Models.NetworkOperationsSettings LoadNetworkOperations()
    {
        try
        {
            var ptr = WithUtf8(NetworkConfigDirectory, Native.openuu_get_network_override_json);
            if (ptr != IntPtr.Zero)
            {
                try
                {
                    var json = Marshal.PtrToStringUTF8(ptr);
                    if (json is not null &&
                        System.Text.Json.JsonSerializer.Deserialize<Models.NetworkOperationsSettings>(json) is { } saved)
                        return saved;
                }
                finally { Native.openuu_free_string(ptr); }
            }
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { }
        return GetDefaultNetworkOperations();
    }

    internal static int SaveNetworkOperations(Models.NetworkOperationsSettings settings)
    {
        try
        {
            return WithUtf8(NetworkConfigDirectory, dir => WithUtf8(
                System.Text.Json.JsonSerializer.Serialize(settings),
                json => Native.openuu_set_network_override_json(dir, json)));
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { return -4; }
    }

    internal static int CheckNetworkOperations(Models.NetworkOperationsSettings settings)
    {
        try
        {
            return WithUtf8(System.Text.Json.JsonSerializer.Serialize(settings), Native.openuu_check_network_endpoints);
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { return -4; }
    }

    internal static Models.SelfHostedBootstrapResult FetchSelfHostedBootstrap(string coordUrl)
    {
        try
        {
            var ptr = WithUtf8((coordUrl ?? string.Empty).Trim(), Native.openuu_fetch_selfhosted_bootstrap_json);
            if (ptr == IntPtr.Zero) return new Models.SelfHostedBootstrapResult { Ok = false, Error = "null_response" };
            try
            {
                var json = Marshal.PtrToStringUTF8(ptr);
                return json is null
                    ? new Models.SelfHostedBootstrapResult { Ok = false, Error = "empty_response" }
                    : (System.Text.Json.JsonSerializer.Deserialize<Models.SelfHostedBootstrapResult>(json)
                        ?? new Models.SelfHostedBootstrapResult { Ok = false, Error = "decode_failed" });
            }
            finally { Native.openuu_free_string(ptr); }
        }
        catch (Exception ex) when (IsOperationsInteropError(ex))
        {
            return new Models.SelfHostedBootstrapResult { Ok = false, Error = ex.Message };
        }
    }

    internal static Models.CloudConfig GetCloudConfig()
    {
        try
        {
            var ptr = Native.openuu_get_cloud_config_json();
            if (ptr != IntPtr.Zero)
            {
                try
                {
                    var json = Marshal.PtrToStringUTF8(ptr);
                    if (json is not null &&
                        System.Text.Json.JsonSerializer.Deserialize<Models.CloudConfig>(json) is { } cfg)
                        return cfg;
                }
                finally { Native.openuu_free_string(ptr); }
            }
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { }
        return new Models.CloudConfig();
    }

    internal static bool VerifyEd25519(string pubkeyB64, string payloadB64, string sigB64)
    {
        try
        {
            return WithUtf8(pubkeyB64, pk =>
                WithUtf8(payloadB64, pl =>
                    WithUtf8(sigB64, sig => Native.openuu_verify_ed25519_b64(pk, pl, sig)))) == 1;
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { return false; }
    }

    internal static (int Status, string Body, string Error) CloudHttpRequest(
        string method,
        string url,
        System.Collections.Generic.Dictionary<string, string>? headers = null,
        string? body = null,
        int timeoutMs = 15000)
    {
        try
        {
            var payload = System.Text.Json.JsonSerializer.Serialize(new
            {
                method,
                url,
                headers = headers ?? new System.Collections.Generic.Dictionary<string, string>(),
                body,
                timeout_ms = timeoutMs
            });
            var ptr = WithUtf8(payload, Native.openuu_cloud_http_request_json);
            if (ptr == IntPtr.Zero) return (0, string.Empty, "native call failed");
            try
            {
                var raw = Marshal.PtrToStringUTF8(ptr) ?? string.Empty;
                using var doc = System.Text.Json.JsonDocument.Parse(raw);
                var root = doc.RootElement;
                var status = root.TryGetProperty("status", out var s) && s.TryGetInt32(out var st) ? st : 0;
                var respBody = root.TryGetProperty("body", out var b) ? (b.GetString() ?? string.Empty) : string.Empty;
                var err = root.TryGetProperty("error", out var e) ? (e.GetString() ?? string.Empty) : string.Empty;
                return (status, respBody, err);
            }
            finally
            {
                Native.openuu_free_string(ptr);
            }
        }
        catch (Exception ex) when (IsOperationsInteropError(ex))
        {
            return (0, string.Empty, ex.Message);
        }
    }

    public int ApplyRuntimeRelayAuth(
        Models.RelayTokenResponse? token,
        string cloudUrl = "",
        string cloudBearerToken = "",
        bool clearRelay = false,
        bool clearAll = false)
    {
        if (_runtime == IntPtr.Zero) return -1;
        try
        {
            var payload = System.Text.Json.JsonSerializer.Serialize(new
            {
                relay_url = token?.RelayUrl,
                relay_urls = token?.RelayUrls is { Count: > 0 } ? token.RelayUrls : null,
                relay_auth_token = token?.RelayAuthToken,
                relay_profile = token?.RelayProfile,
                udp_relay_enabled = token?.UdpRelayEnabled,
                udp_relay_port = token?.UdpRelayPort,
                cloud_url = string.IsNullOrEmpty(cloudUrl) ? null : cloudUrl,
                cloud_bearer_token = clearAll ? string.Empty : (string.IsNullOrEmpty(cloudBearerToken) ? null : cloudBearerToken),
                clear_relay = clearRelay,
                clear_all = clearAll
            });
            return WithUtf8(payload, json => Native.openuu_set_runtime_relay_auth_json(_runtime, json));
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { return -4; }
    }

    public int ApplyRuntimeNetworkConfig(Models.CloudNetworkConfig net)
    {
        if (_runtime == IntPtr.Zero) return -1;
        try
        {
            var payload = System.Text.Json.JsonSerializer.Serialize(new
            {
                coord_url = net.CoordUrl ?? string.Empty,
                direct_domains = net.DirectDomains ?? new List<string>()
            });
            return WithUtf8(payload, json => Native.openuu_set_runtime_relay_auth_json(_runtime, json));
        }
        catch (Exception ex) when (IsOperationsInteropError(ex)) { return -4; }
    }

    private static bool IsOperationsInteropError(Exception error) =>
        error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException or System.Text.Json.JsonException;

    public static string GetTailscaleAddress()
    {
        try
        {
            var ptr = Native.openuu_get_tailscale_addresses_json();
            if (ptr == IntPtr.Zero) return string.Empty;
            try
            {
                var json = Marshal.PtrToStringUTF8(ptr);
                return json is null ? string.Empty : System.Text.Json.JsonSerializer.Deserialize<string[]>(json)?.FirstOrDefault() ?? string.Empty;
            }
            finally { Native.openuu_free_string(ptr); }
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return string.Empty;
        }
    }

    public static string? CheckAppUpdateJson(string request)
    {
        return WithUtf8(request, encoded =>
        {
            var result = Native.openuu_check_app_update_json(encoded);
            if (result == IntPtr.Zero) return null;
            try { return Marshal.PtrToStringUTF8(result); }
            finally { Native.openuu_free_string(result); }
        });
    }

    public void NotifyNetworkChange()
    {
        if (!IsNativeAvailable || _runtime == IntPtr.Zero) return;
        Native.openuu_notify_network_change(_runtime);
    }

    public string GenerateAccessCode(bool strong = false)
    {
        if (!IsNativeAvailable)
        {
            return Random.Shared.Next(100000, 999999).ToString();
        }
        var ptr = Native.openuu_generate_access_code(strong);
        if (ptr == IntPtr.Zero)
        {
            return Random.Shared.Next(100000, 999999).ToString();
        }
        try
        {
            return Marshal.PtrToStringUTF8(ptr) ?? Random.Shared.Next(100000, 999999).ToString();
        }
        finally
        {
            Native.openuu_free_string(ptr);
        }
    }

    public (bool ShouldDefer, int MaxKbps) VideoEncodeBudget(uint windowId)
    {
        if (_runtime == IntPtr.Zero || !_hasVideoBudget) return default;
        try
        {
            var rc = Native.openuu_video_encode_budget(_runtime, windowId, out var maxKbps);
            return (rc == 1, (int)maxKbps);
        }
        catch (EntryPointNotFoundException)
        {
            _hasVideoBudget = false; // Older transport DLL during an in-place upgrade.
            return default;
        }
    }

    public void SetVideoUnlimitedDirect(bool enabled)
    {
        if (_runtime == IntPtr.Zero || !_hasVideoUnlimited) return;
        try
        {
            _ = Native.openuu_set_video_unlimited_direct(_runtime, enabled);
        }
        catch (EntryPointNotFoundException)
        {
            _hasVideoUnlimited = false;
        }
    }

    public void SetRemoteToolsPolicy(bool allowFiles, bool allowTerminal, string? restrictedRoot = null)
    {
        if (_runtime == IntPtr.Zero || !_hasRemoteToolsPolicy) return;
        IntPtr rootPtr = IntPtr.Zero;
        try
        {
            if (!string.IsNullOrWhiteSpace(restrictedRoot))
            {
                rootPtr = Marshal.StringToCoTaskMemUTF8(restrictedRoot);
            }
            _ = Native.openuu_set_remote_tools_policy(_runtime, allowFiles, allowTerminal, rootPtr);
        }
        catch (EntryPointNotFoundException)
        {
            _hasRemoteToolsPolicy = false;
        }
        finally
        {
            if (rootPtr != IntPtr.Zero) Marshal.FreeCoTaskMem(rootPtr);
        }
    }

    public bool SendVideoFrame(
        byte codec,
        byte flags,
        uint windowId,
        ulong timestampUs,
        ushort width,
        ushort height,
        byte[] annexBData,
        int length)
    {
        if (_runtime == IntPtr.Zero || length <= 0) return false;
        return Native.openuu_send_video_frame(
            _runtime,
            codec,
            flags,
            windowId,
            timestampUs,
            width,
            height,
            annexBData,
            (nuint)length) == 0;
    }

    public bool SendAudioFrame(
        byte codec,
        byte flags,
        byte channels,
        uint sampleRate,
        ulong timestampUs,
        byte[] data,
        int length)
    {
        if (_runtime == IntPtr.Zero || length <= 0) return false;
        return Native.openuu_send_audio_frame(
            _runtime,
            codec,
            flags,
            channels,
            sampleRate,
            timestampUs,
            data,
            (nuint)length) == 0;
    }

    public void SendWindowTopologyJson(string json)
    {
        if (_runtime == IntPtr.Zero) return;
        WithUtf8(json, ptr => Native.openuu_send_window_topology_json(_runtime, ptr));
    }

    public void SendAppListJson(string json)
    {
        if (_runtime == IntPtr.Zero) return;
        WithUtf8(json, ptr => Native.openuu_send_app_list_json(_runtime, ptr));
    }

    public bool SendDingPinExt(string kind, string payloadJson)
    {
        if (_runtime == IntPtr.Zero) return false;
        return WithUtf8(kind, kPtr =>
            WithUtf8(payloadJson, pPtr => Native.openuu_send_dingpin_ext(_runtime, kPtr, pPtr) == 0));
    }

    public void SendNotification(string bundleId, string title, string subtitle, string body, ulong timestampMs)
    {
        if (_runtime == IntPtr.Zero) return;
        WithUtf8(bundleId, bPtr =>
            WithUtf8(title, tPtr =>
                WithUtf8(subtitle, sPtr =>
                    WithUtf8(body, bodyPtr =>
                        Native.openuu_send_notification(_runtime, bPtr, tPtr, sPtr, bodyPtr, timestampMs)))));
    }

    public void SendClipboardText(string hash, string text)
    {
        if (_runtime == IntPtr.Zero) return;
        WithUtf8(hash, hPtr =>
            WithUtf8(text, tPtr => Native.openuu_send_clipboard_text(_runtime, hPtr, tPtr)));
    }

    public void UpdateHostDiagState(
        uint activeStreams,
        uint targetFps,
        bool dynamicResEnabled,
        bool hasScreenPermission,
        bool hasInputPermission)
    {
        if (_runtime == IntPtr.Zero) return;
        try
        {
            Native.openuu_update_host_diag_state(
                _runtime,
                activeStreams,
                targetFps,
                dynamicResEnabled,
                hasScreenPermission,
                hasInputPermission);
        }
        catch (EntryPointNotFoundException)
        {
        }
    }

    public bool DiagnoseActiveSession(Action<string> onProgress, Action<string> onResult)
    {
        if (_runtime == IntPtr.Zero) return false;
        _activeDiagProgressHandler = onProgress;
        _activeDiagResultHandler = onResult;
        try
        {
            return Native.openuu_diagnose_active_session(
                _runtime,
                _pinnedDiagProgressCb,
                _pinnedDiagResultCb,
                IntPtr.Zero) == 0;
        }
        catch (EntryPointNotFoundException)
        {
            return false;
        }
    }

    public bool DiagnoseTarget(string target, ushort defaultPort, string pin, Action<string> onProgress, Action<string> onResult)
    {
        if (_runtime == IntPtr.Zero) return false;
        _activeDiagProgressHandler = onProgress;
        _activeDiagResultHandler = onResult;
        try
        {
            return WithUtf8(target, tPtr =>
                WithUtf8(pin, pPtr =>
                    Native.openuu_diagnose_target(
                        _runtime,
                        tPtr,
                        defaultPort,
                        pPtr,
                        _pinnedDiagProgressCb,
                        _pinnedDiagResultCb,
                        IntPtr.Zero) == 0));
        }
        catch (EntryPointNotFoundException)
        {
            return false;
        }
    }

    public void CancelDiagnosis()
    {
        if (_runtime == IntPtr.Zero) return;
        try
        {
            Native.openuu_cancel_diagnosis(_runtime);
        }
        catch (EntryPointNotFoundException)
        {
        }
    }

    private void OnNativeDiagProgress(IntPtr userCtx, IntPtr msgPtr)
    {
        var msg = Marshal.PtrToStringUTF8(msgPtr);
        if (!string.IsNullOrEmpty(msg))
        {
            _activeDiagProgressHandler?.Invoke(msg);
        }
    }

    private void OnNativeDiagResult(IntPtr userCtx, IntPtr jsonPtr)
    {
        var json = Marshal.PtrToStringUTF8(jsonPtr);
        if (!string.IsNullOrEmpty(json))
        {
            _activeDiagResultHandler?.Invoke(json);
        }
    }

    private void OnNativeControl(IntPtr userCtx, IntPtr eventJsonPtr)
    {
        var json = Marshal.PtrToStringUTF8(eventJsonPtr);
        if (!string.IsNullOrEmpty(json))
        {
            ControlEventReceived?.Invoke(json);
        }
    }

    private void OnNativeVideo(
        IntPtr userCtx,
        byte codec,
        byte flags,
        uint windowId,
        ulong timestampUs,
        ushort width,
        ushort height,
        IntPtr dataPtr,
        nuint dataLen)
    {
        // Host only receives client acknowledgements/frames if any; ignore.
    }

    private void OnNativeStatus(IntPtr userCtx, IntPtr statusPtr)
    {
        var msg = Marshal.PtrToStringUTF8(statusPtr);
        if (!string.IsNullOrEmpty(msg))
        {
            StatusChanged?.Invoke(msg);
        }
    }

    private static T WithUtf8<T>(string value, Func<IntPtr, T> fn)
    {
        var ptr = Marshal.StringToCoTaskMemUTF8(value);
        try
        {
            return fn(ptr);
        }
        finally
        {
            Marshal.FreeCoTaskMem(ptr);
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        if (_runtime != IntPtr.Zero)
        {
            Native.openuu_stop_host(_runtime);
            Native.openuu_runtime_destroy(_runtime);
            _runtime = IntPtr.Zero;
        }
        GC.SuppressFinalize(this);
    }
}
